use std::collections::{HashMap, HashSet};

use super::read_pages::SavedRow;
use super::*;

impl Archive {
    #[allow(clippy::too_many_arguments)]
    pub(crate) fn cache_range_rows(
        &self,
        scope: &str,
        session: &SessionRef,
        account: &str,
        value: &Value,
        revision: i64,
        observed: i64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        self.flush_access_changes()?;
        let id = serde_json::to_string(session)?;
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !current() || !Self::cache_write_allowed(&tx, scope, revision)? {
            return Ok(());
        }
        let valid: bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM read_chats WHERE scope=?1 AND session=?2 AND account=?3 AND epoch=?4)",params![scope,id,account,adapters::conversation_sync::EPOCH],|row|row.get(0))?;
        if !valid {
            return Ok(());
        }
        for key in adapters::array(value, "deleted")
            .iter()
            .filter_map(Value::as_str)
        {
            tx.execute("INSERT INTO read_deleted VALUES(?1,?2,?3,?4) ON CONFLICT(scope,session,key) DO UPDATE SET observed=MAX(observed,excluded.observed)",params![scope,id,key,observed])?;
            tx.execute("DELETE FROM read_bodies WHERE scope=?1 AND session=?2 AND key=?3 AND EXISTS(SELECT 1 FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3 AND observed<=?4)",params![scope,id,key,observed])?;
            tx.execute(
                "DELETE FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3 AND observed<=?4",
                params![scope, id, key, observed],
            )?;
        }
        let mut ordered = Vec::new();
        let mut unique = HashSet::new();
        for item in adapters::array(value, "index") {
            let key = item["key"].as_str().ok_or_else(invalid_archive)?;
            if key.is_empty() || key.len() > 4096 || !unique.insert(key) {
                return Err(invalid_archive());
            }
            ordered.push(key.to_owned());
        }
        if ordered.len() > 100 {
            return Err(invalid_archive());
        }
        for row in adapters::array(value, "rows") {
            let key = row["key"].as_str().unwrap_or_default();
            if !unique.contains(key)
                || !adapters::array(value, "index")
                    .iter()
                    .any(|item| item["key"] == key && item["version"] == row["version"])
            {
                return Err(invalid_archive());
            }
            let stale: bool=tx.query_row("SELECT EXISTS(SELECT 1 FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3 AND observed>?4) OR EXISTS(SELECT 1 FROM read_deleted WHERE scope=?1 AND session=?2 AND key=?3 AND observed>=?4)",params![scope,id,key,observed],|row|row.get(0))?;
            if stale {
                continue;
            }
            let prior: Option<String>=tx.query_row("SELECT data FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3 AND observed<=?4",params![scope,id,key,observed],|row|row.get(0)).optional()?;
            let mut saved: Value = if let Some(prior) = prior {
                serde_json::from_str(&prior)?
            } else {
                let turn = row["turnId"].as_str().ok_or_else(invalid_archive)?;
                let asked: Option<i64> = tx
                    .query_row(
                        "SELECT asked FROM read_turns WHERE scope=?1 AND session=?2 AND turn=?3",
                        params![scope, id, turn],
                        |row| row.get(0),
                    )
                    .optional()?;
                let asked = asked.unwrap_or_else(|| {
                    live::date_ms(
                        &tx,
                        if row["role"] == "user" && row["originalQuestion"] != false {
                            &row["timestamp"]
                        } else {
                            &row["turnStartedAt"]
                        },
                    )
                });
                if asked <= 0 {
                    continue;
                }
                serde_json::json!({"turn":turn,"asked":asked})
            };
            if saved["turn"] != row["turnId"]
                || Self::cleared(&tx, scope, saved["asked"].as_i64().unwrap_or(0), revision)?
            {
                continue;
            }
            let mut display = row.clone();
            display
                .as_object_mut()
                .ok_or_else(invalid_archive)?
                .retain(|key, _| live::DISPLAY_FIELDS.contains(&key.as_str()));
            saved["row"] = display;
            let version = row["version"].as_str().ok_or_else(invalid_archive)?;
            tx.execute("INSERT INTO read_heads VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(scope,session,key) DO UPDATE SET version=excluded.version,observed=excluded.observed,data=excluded.data WHERE excluded.observed>=read_heads.observed",params![scope,id,key,version,observed,saved.to_string()])?;
            tx.execute(
                "DELETE FROM read_bodies WHERE scope=?1 AND session=?2 AND key=?3 AND version<>?4",
                params![scope, id, key, version],
            )?;
            tx.execute("DELETE FROM read_process_pages WHERE scope=?1 AND session=?2 AND group_key=?3 AND version<>?4",params![scope,id,key,version])?;
        }
        // Keep each saved page's continuity. Assign a newly read insertion to
        // the page containing its next native neighbour, or its previous one
        // at the end of the observed interval; never bridge a missing page.
        let pages: Vec<(String,i64,String)>=tx.prepare("SELECT cursor,observed,rows FROM read_pages WHERE scope=?1 AND session=?2 ORDER BY observed DESC")?.query_map(params![scope,id],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?)))?.collect::<std::result::Result<_,_>>()?;
        let mut ownership = HashMap::new();
        for (cursor, _, data) in &pages {
            for row in serde_json::from_str::<Vec<SavedRow>>(data)? {
                if let Some(key) = row.row["key"].as_str() {
                    ownership
                        .entry(key.to_owned())
                        .or_insert_with(|| cursor.clone());
                }
            }
        }
        for (i, key) in ordered.iter().enumerate() {
            if ownership.contains_key(key) {
                continue;
            }
            let cursor = ordered[i + 1..]
                .iter()
                .find_map(|key| ownership.get(key))
                .or_else(|| ordered[..i].iter().rev().find_map(|key| ownership.get(key)))
                .cloned();
            if let Some(cursor) = cursor {
                ownership.insert(key.clone(), cursor);
            }
        }
        for (cursor, page_observed, data) in pages {
            if page_observed > observed {
                continue;
            }
            let prior: Vec<SavedRow> = serde_json::from_str(&data)?;
            let positions: HashMap<_, _> = prior
                .iter()
                .enumerate()
                .filter_map(|(i, row)| row.row["key"].as_str().map(|key| (key.to_owned(), i)))
                .collect();
            let incoming: Vec<_> = ordered
                .iter()
                .filter(|key| positions.contains_key(*key) || ownership.get(*key) == Some(&cursor))
                .collect();
            if incoming.is_empty() {
                continue;
            }
            let keys: HashSet<_> = incoming.iter().map(|key| key.as_str()).collect();
            let mut merged: Vec<Value> = Vec::new();
            let mut pending = Vec::new();
            let mut boundary = 0;
            for key in incoming {
                let saved: Option<String> = tx
                    .query_row(
                        "SELECT data FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3",
                        params![scope, id, key],
                        |r| r.get(0),
                    )
                    .optional()?;
                let Some(saved) = saved else {
                    continue;
                };
                let saved: Value = serde_json::from_str(&saved)?;
                if let Some(position) = positions.get(key).copied().filter(|p| *p >= boundary) {
                    for row in &prior[boundary..position] {
                        if !keys.contains(row.row["key"].as_str().unwrap_or_default()) {
                            merged.push(serde_json::to_value(row)?);
                        }
                    }
                    merged.append(&mut pending);
                    merged.push(saved);
                    boundary = position + 1;
                } else {
                    pending.push(saved);
                }
            }
            merged.append(&mut pending);
            for row in &prior[boundary..] {
                if !keys.contains(row.row["key"].as_str().unwrap_or_default()) {
                    merged.push(serde_json::to_value(row)?);
                }
            }
            let data = serde_json::to_string(&merged)?;
            if data.len() > MAX_RECORD_BYTES as usize {
                return Err(invalid_archive());
            }
            tx.execute("UPDATE read_pages SET rows=?4,observed=?5 WHERE scope=?1 AND session=?2 AND cursor=?3",params![scope,id,cursor,data,observed])?;
        }
        if current() {
            tx.commit()?;
        }
        Ok(())
    }

    #[allow(clippy::too_many_arguments)]
    pub(crate) fn cache_process_page(
        &self,
        scope: &str,
        session: &SessionRef,
        account: &str,
        parameters: &Value,
        value: &Value,
        revision: i64,
        observed: i64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        self.flush_access_changes()?;
        let Some(key) = parameters["key"].as_str() else {
            return Ok(());
        };
        let Some(version) = parameters["groupVersion"].as_str() else {
            return Ok(());
        };
        let rows = adapters::conversation_sync::projected_rows(value)?;
        if rows.len() > 100 || observed <= 0 {
            return Ok(());
        }
        let cursor = if let Some(before) = parameters["before"].as_str() {
            format!("before:{before}")
        } else if let Some(after) = parameters["after"]
            .as_str()
            .filter(|after| *after != "latest")
        {
            format!("after:{after}")
        } else {
            String::new()
        };
        let session = serde_json::to_string(session)?;
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !current() || !Self::cache_write_allowed(&tx, scope, revision)? {
            return Ok(());
        }
        let head: Option<String> = tx.query_row("SELECT data FROM read_heads JOIN read_chats USING(scope,session) WHERE scope=?1 AND session=?2 AND key=?3 AND version=?4 AND account=?5 AND epoch=?6 AND read_heads.observed<=?7", params![scope,session,key,version,account,adapters::conversation_sync::EPOCH,observed], |row| row.get(0)).optional()?;
        let Some(head) = head else {
            return Ok(());
        };
        let descriptor: Value = serde_json::from_str(&head)?;
        let turn = descriptor["turn"].as_str().unwrap_or_default();
        let asked = descriptor["asked"].as_i64().unwrap_or_default();
        if Self::cleared(&tx, scope, asked, revision)? {
            return Ok(());
        }
        let mut keys = Vec::new();
        for mut row in rows {
            if row["turnId"] != turn {
                return Ok(());
            }
            let fields = row.as_object_mut().ok_or_else(invalid_archive)?;
            fields.retain(|key, _| live::DISPLAY_FIELDS.contains(&key.as_str()));
            for field in [
                "turnStatus",
                "turnStartedAt",
                "turnCompletedAt",
                "turnCompletionKnown",
                "turnError",
            ] {
                if let Some(value) = descriptor["row"].get(field) {
                    row[field] = value.clone();
                }
            }
            let child = row["key"].as_str().ok_or_else(invalid_archive)?.to_owned();
            let child_version = row["version"]
                .as_str()
                .ok_or_else(invalid_archive)?
                .to_owned();
            let saved = serde_json::json!({"turn":turn,"asked":asked,"row":row});
            tx.execute("INSERT INTO read_heads VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(scope,session,key) DO UPDATE SET version=excluded.version,observed=excluded.observed,data=excluded.data WHERE excluded.observed>=read_heads.observed",params![scope,session,child,child_version,observed,saved.to_string()])?;
            tx.execute("DELETE FROM read_bodies WHERE scope=?1 AND session=?2 AND key=?3 AND version<>(SELECT version FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3)",params![scope,session,child])?;
            keys.push(child);
        }
        tx.execute("INSERT INTO read_process_pages VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9) ON CONFLICT(scope,session,group_key,cursor) DO UPDATE SET version=excluded.version,previous=excluded.previous,next=excluded.next,observed=excluded.observed,rows=excluded.rows WHERE excluded.observed>=read_process_pages.observed",params![scope,session,key,version,cursor,value["previous"].as_str(),value["next"].as_str(),observed,serde_json::to_string(&keys)?])?;
        if current() {
            tx.commit()?;
        }
        Ok(())
    }

    // Only native, contiguous pages attached to the currently saved descriptor
    // are readable. Return keys so a long read process never loads all bodies.
    pub(super) fn cached_process_keys(
        db: &Connection,
        scope: &str,
        session: &str,
        row: &Value,
    ) -> Result<(Vec<String>, bool)> {
        let key = row["key"].as_str().unwrap_or_default();
        let version = row["version"].as_str().unwrap_or_default();
        let read = |cursor: &str| -> Result<Option<(Option<String>, Option<String>, Vec<String>)>> {
            let page: Option<(Option<String>,Option<String>,String)> = db.query_row("SELECT previous,next,rows FROM read_process_pages WHERE scope=?1 AND session=?2 AND group_key=?3 AND version=?4 AND cursor=?5",params![scope,session,key,version,cursor],|r|Ok((r.get(0)?,r.get(1)?,r.get(2)?))).optional()?;
            page.map(|(previous, next, keys)| Ok((previous, next, serde_json::from_str(&keys)?)))
                .transpose()
        };
        let Some((mut previous, mut next, keys)) = read("")? else {
            return Ok((vec![], true));
        };
        let mut pages = std::collections::VecDeque::from([keys]);
        let mut cursors = HashSet::new();
        let mut partial = false;
        while let Some(before) = previous {
            if !cursors.insert(before.clone()) {
                partial = true;
                break;
            }
            let Some((earlier, _, keys)) = read(&format!("before:{before}"))? else {
                partial = true;
                break;
            };
            pages.push_front(keys);
            previous = earlier;
        }
        cursors.clear();
        while let Some(after) = next {
            if !cursors.insert(after.clone()) {
                partial = true;
                break;
            }
            let Some((_, later, keys)) = read(&format!("after:{after}"))? else {
                partial = true;
                break;
            };
            pages.push_back(keys);
            next = later;
        }
        let mut seen = HashSet::new();
        Ok((
            pages
                .into_iter()
                .flatten()
                .filter(|key| seen.insert(key.clone()))
                .collect(),
            partial,
        ))
    }
}
