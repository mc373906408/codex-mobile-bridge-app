use std::collections::{HashMap, HashSet};

use super::*;

pub(super) fn schema(db: &Connection) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS read_chats(scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE,session TEXT NOT NULL,account TEXT NOT NULL,title TEXT NOT NULL,epoch TEXT NOT NULL,observed INTEGER NOT NULL,PRIMARY KEY(scope,session));
         CREATE TABLE IF NOT EXISTS read_pages(scope TEXT NOT NULL,session TEXT NOT NULL,cursor TEXT NOT NULL,before_cursor TEXT,has_more INTEGER NOT NULL,observed INTEGER NOT NULL,rows TEXT NOT NULL,PRIMARY KEY(scope,session,cursor),FOREIGN KEY(scope,session) REFERENCES read_chats(scope,session) ON DELETE CASCADE);
         CREATE TABLE IF NOT EXISTS read_turns(scope TEXT NOT NULL,session TEXT NOT NULL,turn TEXT NOT NULL,asked INTEGER NOT NULL,PRIMARY KEY(scope,session,turn),FOREIGN KEY(scope,session) REFERENCES read_chats(scope,session) ON DELETE CASCADE);
         CREATE TABLE IF NOT EXISTS read_heads(scope TEXT NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,version TEXT NOT NULL,observed INTEGER NOT NULL,data TEXT NOT NULL,PRIMARY KEY(scope,session,key),FOREIGN KEY(scope,session) REFERENCES read_chats(scope,session) ON DELETE CASCADE);
         CREATE TABLE IF NOT EXISTS read_bodies(scope TEXT NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,version TEXT NOT NULL,offset INTEGER NOT NULL,body TEXT NOT NULL,next INTEGER,PRIMARY KEY(scope,session,key,version,offset),FOREIGN KEY(scope,session) REFERENCES read_chats(scope,session) ON DELETE CASCADE);",
    )?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS read_process_pages(scope TEXT NOT NULL,session TEXT NOT NULL,group_key TEXT NOT NULL,version TEXT NOT NULL,cursor TEXT NOT NULL,previous TEXT,next TEXT,observed INTEGER NOT NULL,rows TEXT NOT NULL,PRIMARY KEY(scope,session,group_key,cursor),FOREIGN KEY(scope,session,group_key) REFERENCES read_heads(scope,session,key) ON DELETE CASCADE);")?;
    db.execute_batch("CREATE TABLE IF NOT EXISTS read_deleted(scope TEXT NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,observed INTEGER NOT NULL,PRIMARY KEY(scope,session,key),FOREIGN KEY(scope,session) REFERENCES read_chats(scope,session) ON DELETE CASCADE);")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn owner() -> DeliveryOwner {
        DeliveryOwner {
            gateway: "a".repeat(32),
            identity: "b".repeat(64),
            namespace: "c".repeat(64),
        }
    }

    fn snapshot(start: u32, end: u32, before: Option<&str>) -> SessionSnapshot {
        let session = SessionRef {
            computer_id: "computer".into(),
            provider: Provider::Codex,
            environment: "local".into(),
            entry: String::new(),
            id: "11111111-1111-4111-8111-111111111111".into(),
        };
        let rows = (start..end).map(|n| json!({"key":format!("row-{n}"),"version":"v1","role":"user","text":format!("Message {n}"),"turnId":format!("turn-{n}"),"timestamp":"2026-11-24T10:00:00Z"})).collect::<Vec<_>>();
        let mut snapshot = adapters::history_snapshot(
            &session,
            HistoryPage {
                messages: adapters::messages(&rows),
                before: before.map(str::to_owned),
                has_more: before.is_some(),
                epoch: "epoch".into(),
                reset: false,
            },
        );
        snapshot.account_identity = "d".repeat(64);
        snapshot.metadata = json!({"draftAccountIdentity":"e".repeat(64)}).to_string();
        snapshot.title = "Read history".into();
        snapshot
    }

    fn save(archive: &Archive, snapshot: &SessionSnapshot, cursor: Option<&str>, observed: i64) {
        archive
            .cache_read_page(snapshot, &owner(), cursor, 0, observed, || true)
            .unwrap();
    }

    #[test]
    fn reopen_reads_only_contiguous_pages_and_hot_read_checks_boundary() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("archive.sqlite");
        let archive = Archive::open(path.to_str().unwrap()).unwrap();
        let recent = snapshot(80, 120, Some("epoch.row-80"));
        let scope = archive.bind("computer", &owner()).unwrap();
        save(&archive, &recent, None, 1);
        save(&archive, &snapshot(0, 40, None), Some("epoch.row-40"), 2);
        let page = archive.history(&scope, &recent.session, 0).unwrap();
        assert_eq!(page.messages.first().unwrap().id, "row-80");
        assert!(!page.has_more, "do not skip the missing middle page");
        save(
            &archive,
            &snapshot(40, 80, Some("epoch.row-40")),
            Some("epoch.row-80"),
            3,
        );
        drop(archive);
        let archive = Archive::open(path.to_str().unwrap()).unwrap();
        let first = archive.history(&scope, &recent.session, 0).unwrap();
        assert!(first.has_more);
        let middle = archive.history(&scope, &recent.session, 40).unwrap();
        assert_eq!(middle.messages.first().unwrap().id, "row-40");
        assert!(middle.has_more);
        let oldest = archive.history(&scope, &recent.session, 80).unwrap();
        assert_eq!(oldest.messages.first().unwrap().id, "row-0");
        assert!(!oldest.has_more);
        let access = archive
            .history_access(&scope, &recent.session, &recent.account_identity)
            .unwrap()
            .unwrap();
        let older = archive
            .history_before(&access, &recent.session, "row-80", "v1")
            .unwrap()
            .unwrap();
        assert_eq!(older.messages.last().unwrap().id, "row-79");
        assert!(older.has_more);
        save(&archive, &recent, None, 4);
        assert!(
            archive
                .history_before(&access, &recent.session, "row-80", "v1")
                .unwrap()
                .is_some()
        );
        assert!(
            archive
                .history_before(&access, &recent.session, "row-80", "changed")
                .unwrap()
                .is_none()
        );
        assert!(
            archive
                .history_before(&access, &recent.session, "absent", "v1")
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn account_epoch_and_request_order_do_not_join_old_pages() {
        let archive = Archive::open(":memory:").unwrap();
        let recent = snapshot(40, 80, Some("epoch.row-40"));
        let scope = archive.bind("computer", &owner()).unwrap();
        save(&archive, &recent, None, 5);
        save(&archive, &snapshot(0, 40, None), Some("epoch.row-40"), 6);
        let access = archive
            .history_access(&scope, &recent.session, &recent.account_identity)
            .unwrap()
            .unwrap();
        let mut changed = recent.clone();
        changed.account_identity = "f".repeat(64);
        changed.history.messages[0].text = "Other account".into();
        save(&archive, &changed, None, 10);
        save(&archive, &snapshot(0, 40, None), Some("epoch.row-40"), 11);
        save(&archive, &recent, None, 7);
        assert!(
            !archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .has_more
        );
        assert!(
            archive
                .history_before(&access, &recent.session, "row-40", "v1")
                .unwrap()
                .is_none()
        );
        changed.history.epoch = "new-epoch".into();
        save(&archive, &changed, None, 12);
        let mut old_epoch = snapshot(0, 40, None);
        old_epoch.account_identity = changed.account_identity.clone();
        save(&archive, &old_epoch, Some("epoch.row-40"), 13);
        assert!(
            !archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .has_more
        );
        let mut denied = changed.clone();
        denied.metadata = "{}".into();
        archive
            .cache_read_page(&denied, &owner(), None, 0, 14, || true)
            .unwrap();
        archive
            .cache_read_page(&recent, &owner(), None, 0, 15, || false)
            .unwrap();
        assert!(
            archive
                .history_access(&scope, &recent.session, &recent.account_identity)
                .unwrap()
                .is_none()
        );
    }

    fn body(
        archive: &Archive,
        scope: &str,
        session: &SessionRef,
        offset: i64,
        text: &str,
        next: Option<i64>,
        revision: i64,
        observed: i64,
    ) {
        archive
            .cache_read_body(
                scope,
                session,
                &json!({"key":"epoch.row-0","version":"v1","offset":offset}),
                &json!({"key":"row-0","version":"v1","offset":offset,"text":text,"next":next}),
                revision,
                observed,
                || true,
            )
            .unwrap();
    }

    #[test]
    fn full_body_requires_contiguous_versioned_unicode_parts() {
        let archive = Archive::open(":memory:").unwrap();
        let mut recent = snapshot(0, 1, None);
        recent.history.messages = adapters::messages(&[
            json!({"key":"row-0","version":"v1","role":"assistant","text":"Summary","output":"short output","truncated":true}),
        ]);
        let scope = archive.bind("computer", &owner()).unwrap();
        save(&archive, &recent, None, 1);
        body(&archive, &scope, &recent.session, 0, "中😀", Some(2), 0, 2);
        body(&archive, &scope, &recent.session, 3, "end", None, 0, 3);
        assert!(
            archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .messages[0]
                .truncated
        );
        body(&archive, &scope, &recent.session, 2, "文", Some(3), 0, 4);
        let full = archive.history(&scope, &recent.session, 0).unwrap();
        assert_eq!(full.messages[0].text, "中😀文end");
        assert!(!full.messages[0].truncated);
        assert!(full.messages[0].output.is_empty());
        let mut row: Value = serde_json::from_str(&recent.history.messages[0].metadata).unwrap();
        row["version"] = json!("v2");
        recent.history.messages = adapters::messages(&[row]);
        save(&archive, &recent, None, 5);
        body(
            &archive,
            &scope,
            &recent.session,
            0,
            "Old response",
            None,
            0,
            4,
        );
        assert!(
            archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .messages[0]
                .truncated
        );
        let count: i64 = archive
            .db
            .lock()
            .unwrap()
            .query_row("SELECT count(*) FROM read_bodies", [], |row| row.get(0))
            .unwrap();
        assert_eq!(count, 0);
    }

    #[test]
    fn cleanup_covers_a_question_read_after_its_reply_and_rejects_late_writes() {
        let archive = Archive::open(":memory:").unwrap();
        let scope = archive.bind("computer", &owner()).unwrap();
        let mut recent = snapshot(0, 1, Some("epoch.question"));
        recent.history.messages = adapters::messages(&[
            json!({"key":"row-0","version":"v1","role":"assistant","turnId":"turn-0","text":"Summary","truncated":true}),
        ]);
        save(&archive, &recent, None, 1);
        archive
            .cache_live(&recent, &owner(), 1, 0, || true)
            .unwrap();
        body(
            &archive,
            &scope,
            &recent.session,
            0,
            "Full body",
            None,
            0,
            2,
        );
        let question = snapshot(0, 1, None);
        let mut row: Value = serde_json::from_str(&question.history.messages[0].metadata).unwrap();
        row["key"] = json!("question");
        let mut question = question;
        question.history.messages = adapters::messages(&[row]);
        save(&archive, &question, Some("epoch.question"), 3);
        let start = 1795478400000;
        let result = archive.clear(&scope, start, start + 86400000).unwrap();
        assert_eq!(result.turns, 1);
        assert!(
            archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .messages
                .is_empty()
        );
        save(&archive, &recent, None, 4);
        body(
            &archive,
            &scope,
            &recent.session,
            0,
            "Late body",
            None,
            0,
            5,
        );
        archive
            .cache_read_page(&recent, &owner(), None, 1, 6, || true)
            .unwrap();
        assert!(
            archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .messages
                .is_empty()
        );
        assert!(
            archive
                .live_preview(&scope, &recent.session, &recent.account_identity)
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn late_cache_writer_cannot_restore_an_unlinked_or_revoked_route() {
        let archive = Archive::open(":memory:").unwrap();
        let recent = snapshot(0, 1, None);
        let scope = archive.bind("computer", &owner()).unwrap();
        save(&archive, &recent, None, 1);
        let access = archive
            .history_access(&scope, &recent.session, &recent.account_identity)
            .unwrap()
            .unwrap();
        archive.unlink("computer", false).unwrap();
        save(&archive, &recent, None, 2);
        archive
            .cache_live(&recent, &owner(), 2, 0, || true)
            .unwrap();
        assert!(archive.route("computer", None).unwrap().is_none());
        assert_eq!(archive.account(&scope).unwrap().unwrap().status, "unlinked");
        assert!(
            archive
                .history_before(&access, &recent.session, "row-0", "v1")
                .unwrap()
                .is_none()
        );
        archive
            .set_account_status("computer", Some(&owner().namespace), "revoked")
            .unwrap();
        save(&archive, &recent, None, 3);
        assert_eq!(archive.account(&scope).unwrap().unwrap().status, "revoked");
    }

    #[test]
    fn range_insertions_and_deletions_survive_reopen_without_reviving_old_rows() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("range.sqlite");
        let archive = Archive::open(path.to_str().unwrap()).unwrap();
        let mut recent = snapshot(0, 3, None);
        recent.history.epoch = adapters::conversation_sync::EPOCH.into();
        let scope = archive.bind("computer", &owner()).unwrap();
        save(&archive, &recent, None, 1);
        let first: Value = serde_json::from_str(&recent.history.messages[0].metadata).unwrap();
        let last: Value = serde_json::from_str(&recent.history.messages[2].metadata).unwrap();
        let inserted = json!({"key":"inserted","version":"v2","turnId":"turn-0","role":"assistant","text":"Late answer","phase":"final_answer"});
        archive
            .cache_range_rows(
                &scope,
                &recent.session,
                &recent.account_identity,
                &json!({"index":[first,inserted,last],"rows":[inserted],"deleted":["row-1"]}),
                0,
                3,
                || true,
            )
            .unwrap();
        // An old page arrives after the deletion receipt.
        save(&archive, &recent, Some("stale"), 2);
        let page = archive.history(&scope, &recent.session, 0).unwrap();
        assert_eq!(
            page.messages
                .iter()
                .map(|m| m.id.as_str())
                .collect::<Vec<_>>(),
            ["row-0", "inserted", "row-2"]
        );
        drop(archive);
        let archive = Archive::open(path.to_str().unwrap()).unwrap();
        let page = archive.history(&scope, &recent.session, 0).unwrap();
        assert_eq!(
            page.messages
                .iter()
                .map(|m| m.text.as_str())
                .collect::<Vec<_>>(),
            ["Message 0", "Late answer", "Message 2"]
        );
        archive.clear(&scope, 1795478400000, 1795564800000).unwrap();
        archive
            .cache_range_rows(
                &scope,
                &recent.session,
                &recent.account_identity,
                &json!({"index":[first,inserted,last],"rows":[inserted]}),
                0,
                4,
                || true,
            )
            .unwrap();
        assert!(
            archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .messages
                .is_empty()
        );
    }

    #[test]
    fn process_cache_keeps_only_contiguous_current_version_pages() {
        let archive = Archive::open(":memory:").unwrap();
        let mut recent = snapshot(0, 1, None);
        recent.history.epoch = adapters::conversation_sync::EPOCH.into();
        let key = "process-aaaaaaaaaaaaaaaaaaaaaaaa";
        recent.history.messages = adapters::messages(&[
            json!({"key":"question","version":"v1","role":"user","text":"Question","turnId":"turn","timestamp":"2026-11-24T10:00:00Z"}),
            json!({"key":key,"version":"group-v1","role":"activity","kind":"processPage","turnId":"turn","turnStatus":"completed"}),
            json!({"key":"answer","version":"v1","role":"assistant","text":"Answer","turnId":"turn","phase":"final_answer","turnStatus":"completed"}),
        ]);
        let scope = archive.bind("computer", &owner()).unwrap();
        save(&archive, &recent, None, 1);
        let page = |start, end, previous: Option<&str>, next: Option<&str>| {
            let rows: Vec<Value> = (start..end).map(|n|json!({"key":format!("step-{n}"),"version":"v1","turnId":"turn","role":"activity","text":format!("Step {n}")})).collect();
            json!({"index":rows,"rows":rows,"previous":previous,"next":next})
        };
        let write = |params: Value, page: Value, observed| {
            archive
                .cache_process_page(
                    &scope,
                    &recent.session,
                    &recent.account_identity,
                    &params,
                    &page,
                    0,
                    observed,
                    || true,
                )
                .unwrap()
        };
        write(
            json!({"key":key,"groupVersion":"group-v1","after":"latest"}),
            page(25, 45, Some("step-25"), None),
            2,
        );
        write(
            json!({"key":key,"groupVersion":"group-v1","before":"step-5"}),
            page(0, 5, None, Some("step-4")),
            3,
        );
        let saved = archive.history(&scope, &recent.session, 0).unwrap();
        assert!(saved.messages.iter().any(|row| row.id == "step-44"));
        assert!(!saved.messages.iter().any(|row| row.id == "step-0"));
        assert!(
            saved
                .messages
                .iter()
                .any(|row| row.metadata.contains("\"pageVisible\":true"))
        );
        write(
            json!({"key":key,"groupVersion":"group-v1","before":"step-25"}),
            page(5, 25, Some("step-5"), Some("step-24")),
            4,
        );
        let first = archive.history(&scope, &recent.session, 0).unwrap();
        let second = archive.history(&scope, &recent.session, 40).unwrap();
        let keys: HashSet<_> = first
            .messages
            .iter()
            .chain(second.messages.iter())
            .map(|row| row.id.as_str())
            .collect();
        assert_eq!(
            (0..45)
                .filter(|n| keys.contains(format!("step-{n}").as_str()))
                .count(),
            45
        );
        let mut row: Value = serde_json::from_str(&recent.history.messages[1].metadata).unwrap();
        row["version"] = "group-v2".into();
        recent.history.messages[1] = adapters::messages(&[row]).remove(0);
        save(&archive, &recent, None, 5);
        archive
            .cache_process_page(
                &scope,
                &recent.session,
                &recent.account_identity,
                &json!({"key":key,"groupVersion":"group-v1"}),
                &page(0, 20, None, Some("step-19")),
                0,
                6,
                || true,
            )
            .unwrap();
        assert!(
            !archive
                .history(&scope, &recent.session, 0)
                .unwrap()
                .messages
                .iter()
                .any(|row| row.id.starts_with("step-"))
        );
        archive.unlink("computer", false).unwrap();
        archive
            .cache_process_page(
                &scope,
                &recent.session,
                &recent.account_identity,
                &json!({"key":key,"groupVersion":"group-v2"}),
                &page(0, 20, None, Some("step-19")),
                0,
                7,
                || true,
            )
            .unwrap();
        assert!(archive.route("computer", None).unwrap().is_none());
    }
}

#[derive(Serialize, Deserialize)]
pub(super) struct SavedRow {
    pub(super) turn: String,
    pub(super) asked: i64,
    pub(super) row: Value,
}

impl Archive {
    pub(super) fn cache_write_allowed(db: &Connection, scope: &str, revision: i64) -> Result<bool> {
        let access: Option<(i64, String, bool)> = db.query_row(
            "SELECT clear_revision,status,EXISTS(SELECT 1 FROM routes WHERE routes.scope=authorities.scope AND routes.computer=authorities.computer) FROM authorities JOIN authority_access USING(scope) WHERE scope=?1",
            [scope], |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
        ).optional()?;
        Ok(match access {
            Some((saved, status, routed)) => saved == revision && status == "valid" && routed,
            None => revision == 0,
        })
    }

    pub(crate) fn cache_read_page(
        &self,
        snapshot: &SessionSnapshot,
        owner: &DeliveryOwner,
        cursor: Option<&str>,
        revision: i64,
        observed: i64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        self.flush_access_changes()?;
        let metadata: Value = serde_json::from_str(&snapshot.metadata)?;
        let account = metadata["draftAccountIdentity"]
            .as_str()
            .or_else(|| metadata["session"]["draftAccountIdentity"].as_str());
        if !account.is_some_and(|account| is_hex(account, 64))
            || !is_hex(&snapshot.account_identity, 64)
            || metadata["temporary"] == true
            || metadata["session"]["temporary"] == true
            || snapshot.history.epoch.is_empty()
            || snapshot.history.epoch.len() > 512
            || cursor.is_some_and(|value| value.is_empty() || value.len() > 16_384)
            || snapshot
                .history
                .before
                .as_ref()
                .is_some_and(|value| value.is_empty() || value.len() > 16_384)
            || observed <= 0
            || !current()
        {
            return Ok(());
        }
        let scope = fingerprint(&(&snapshot.session.computer_id, owner));
        let session = serde_json::to_string(&snapshot.session)?;
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !current() {
            return Ok(());
        }
        if !Self::cache_write_allowed(&tx, &scope, revision)? {
            return Ok(());
        }
        let prior: Option<(String, String, i64)> = tx
            .query_row(
                "SELECT account,epoch,observed FROM read_chats WHERE scope=?1 AND session=?2",
                params![scope, session],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()?;
        let different = prior.as_ref().is_some_and(|(account, epoch, _)| {
            account != &snapshot.account_identity || epoch != &snapshot.history.epoch
        });
        if different
            && (cursor.is_some() || prior.as_ref().is_some_and(|(_, _, time)| *time > observed))
        {
            return Ok(());
        }
        let page_time: Option<i64> = tx
            .query_row(
                "SELECT observed FROM read_pages WHERE scope=?1 AND session=?2 AND cursor=?3",
                params![scope, session, cursor.unwrap_or("")],
                |row| row.get(0),
            )
            .optional()?;
        if page_time.is_some_and(|time| time > observed) {
            return Ok(());
        }
        Self::bind_owner(&tx, &snapshot.session.computer_id, owner, &scope)?;
        if different {
            tx.execute(
                "DELETE FROM read_chats WHERE scope=?1 AND session=?2",
                params![scope, session],
            )?;
        }
        tx.execute("INSERT INTO read_chats VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(scope,session) DO UPDATE SET title=excluded.title,observed=MAX(observed,excluded.observed)",
            params![scope,session,snapshot.account_identity,snapshot.title.chars().take(512).collect::<String>(),snapshot.history.epoch,observed])?;
        let mut dates = HashMap::new();
        for message in &snapshot.history.messages {
            let row: Value = serde_json::from_str(&message.metadata)?;
            let turn = row["turnId"].as_str().unwrap_or(&message.id);
            let asked = if message.role == "user"
                && row["originalQuestion"] != false
                && row["interaction"] != "response"
            {
                live::date_ms(&tx, &row["timestamp"])
            } else {
                live::date_ms(&tx, &row["turnStartedAt"])
            };
            if asked > 0 {
                dates.entry(turn.to_owned()).or_insert(asked);
            }
        }
        for (turn, asked) in &dates {
            tx.execute("INSERT INTO read_turns VALUES(?1,?2,?3,?4) ON CONFLICT(scope,session,turn) DO UPDATE SET asked=excluded.asked", params![scope,session,turn,asked])?;
        }
        for asked in dates.values() {
            if Self::cleared(&tx, &scope, *asked, 0)? {
                Self::clear_read_pages(&tx, &scope, *asked, asked.saturating_add(1))?;
            }
        }
        let mut rows = Vec::new();
        let mut seen = HashSet::new();
        for message in &snapshot.history.messages {
            let mut row: Value = serde_json::from_str(&message.metadata)?;
            if tx.query_row("SELECT EXISTS(SELECT 1 FROM read_deleted WHERE scope=?1 AND session=?2 AND key=?3 AND observed>=?4)",params![scope,session,message.id,observed],|r|r.get::<_,bool>(0))? {
                continue;
            }
            let Some(fields) = row.as_object_mut() else {
                return Ok(());
            };
            if message.id.is_empty()
                || message.id.len() > 4096
                || !seen.insert(&message.id)
                || !fields
                    .get("version")
                    .and_then(Value::as_str)
                    .is_some_and(|version| !version.is_empty() && version.len() <= 512)
            {
                return Ok(());
            }
            let turn = fields
                .get("turnId")
                .and_then(Value::as_str)
                .unwrap_or(&message.id)
                .to_owned();
            let asked = tx
                .query_row(
                    "SELECT asked FROM read_turns WHERE scope=?1 AND session=?2 AND turn=?3",
                    params![scope, session, turn],
                    |row| row.get(0),
                )
                .optional()?
                .unwrap_or(0);
            if Self::cleared(&tx, &scope, asked, 0)? {
                continue;
            }
            if message.role == "assistant" && fields.get("forkable") == Some(&Value::Bool(true)) {
                fields
                    .entry("phase")
                    .or_insert_with(|| Value::String("final_answer".into()));
            }
            fields.insert("key".into(), Value::String(message.id.clone()));
            if message.truncated {
                fields.insert("truncated".into(), Value::Bool(true));
            }
            fields.retain(|key, _| live::DISPLAY_FIELDS.contains(&key.as_str()));
            let saved = SavedRow { turn, asked, row };
            tx.execute("INSERT INTO read_heads VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(scope,session,key) DO UPDATE SET version=excluded.version,observed=excluded.observed,data=excluded.data WHERE excluded.observed>=read_heads.observed", params![scope,session,message.id,saved.row["version"].as_str(),observed,serde_json::to_string(&saved)?])?;
            tx.execute("DELETE FROM read_bodies WHERE scope=?1 AND session=?2 AND key=?3 AND version<>(SELECT version FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3)", params![scope,session,message.id])?;
            tx.execute("DELETE FROM read_process_pages WHERE scope=?1 AND session=?2 AND group_key=?3 AND version<>(SELECT version FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3)", params![scope,session,message.id])?;
            rows.push(saved);
        }
        let data = serde_json::to_string(&rows)?;
        if data.len() > MAX_RECORD_BYTES as usize {
            return Ok(());
        }
        tx.execute("INSERT INTO read_pages VALUES(?1,?2,?3,?4,?5,?6,?7) ON CONFLICT(scope,session,cursor) DO UPDATE SET before_cursor=excluded.before_cursor,has_more=excluded.has_more,observed=excluded.observed,rows=excluded.rows WHERE excluded.observed>=read_pages.observed",
            params![scope,session,cursor.unwrap_or(""),snapshot.history.before,snapshot.history.has_more,observed,data])?;
        if current() {
            tx.commit()?;
        }
        Ok(())
    }

    // Visit newest to oldest and retain only the requested window. A missing page
    // ends the chain; unrelated saved pages are never joined across that gap.
    fn read_cached_window(
        db: &Connection,
        scope: &str,
        session: &str,
        offset: u32,
        boundary: Option<(&str, &str)>,
    ) -> Result<Option<Vec<Value>>> {
        let mut cursor = String::new();
        let mut cursors = HashSet::new();
        let mut keys = HashSet::new();
        let mut rows = Vec::new();
        let mut skipped = 0;
        let mut found = boundary.is_none();
        while cursors.insert(cursor.clone()) {
            let page: Option<(Option<String>, bool, String)> = db.query_row("SELECT before_cursor,has_more,rows FROM read_pages WHERE scope=?1 AND session=?2 AND cursor=?3", params![scope,session,cursor], |row| Ok((row.get(0)?,row.get(1)?,row.get(2)?))).optional()?;
            let Some((before, more, data)) = page else {
                break;
            };
            let saved: Vec<SavedRow> = serde_json::from_str(&data)?;
            let mut page_keys = Vec::new();
            for saved in saved {
                let key = saved.row["key"].as_str().unwrap_or("").to_owned();
                if saved.row["kind"] == "processPage" {
                    let head: Option<String> = db
                        .query_row(
                            "SELECT data FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3",
                            params![scope, session, key],
                            |row| row.get(0),
                        )
                        .optional()?;
                    if let Some(head) = head {
                        let head: SavedRow = serde_json::from_str(&head)?;
                        let (children, partial) =
                            Self::cached_process_keys(db, scope, session, &head.row)?;
                        page_keys.push((key, Some(partial)));
                        page_keys.extend(children.into_iter().map(|child| (child, None)));
                    }
                } else {
                    page_keys.push((key, None));
                }
            }
            for (key, partial) in page_keys.into_iter().rev() {
                if !keys.insert(key.clone()) {
                    continue;
                }
                let head: Option<String> = db
                    .query_row(
                        "SELECT data FROM read_heads WHERE scope=?1 AND session=?2 AND key=?3",
                        params![scope, session, key],
                        |row| row.get(0),
                    )
                    .optional()?;
                let Some(head) = head else {
                    continue;
                };
                let mut saved: SavedRow = serde_json::from_str(&head)?;
                if let Some(partial) = partial {
                    saved.row["kind"] = "offlineProcessPage".into();
                    saved.row["pageVisible"] = partial.into();
                }
                if !found {
                    if let Some((target, version)) = boundary
                        && target == key
                    {
                        if saved.row["version"] != version {
                            return Ok(None);
                        }
                        found = true;
                    }
                    continue;
                }
                if skipped < offset {
                    skipped += 1;
                    continue;
                }
                rows.push(saved.row);
                if rows.len() == 41 {
                    return Ok(Some(rows));
                }
            }
            if !more {
                break;
            }
            let Some(before) = before.filter(|before| !before.is_empty()) else {
                break;
            };
            cursor = before;
        }
        Ok(found.then_some(rows))
    }

    pub(super) fn read_cached_page(
        db: &Connection,
        scope: &str,
        session: &str,
        revision: i64,
        offset: u32,
    ) -> Result<Option<HistoryPage>> {
        let epoch: Option<String> = db.query_row("SELECT epoch FROM read_chats WHERE scope=?1 AND session=?2 AND EXISTS(SELECT 1 FROM read_pages WHERE read_pages.scope=?1 AND read_pages.session=?2 AND cursor='')", params![scope,session], |row| row.get(0)).optional()?;
        let Some(epoch) = epoch else {
            return Ok(None);
        };
        let mut rows =
            Self::read_cached_window(db, scope, session, offset, None)?.unwrap_or_default();
        let has_more = rows.len() > 40;
        rows.truncate(40);
        rows.reverse();
        for row in &mut rows {
            Self::fill_cached_body(db, scope, session, row)?;
        }
        Ok(Some(HistoryPage {
            messages: adapters::messages(&rows),
            has_more,
            before: has_more.then(|| (offset + 40).to_string()),
            epoch: fingerprint(&(scope, session, revision, epoch, "read-pages")),
            reset: false,
        }))
    }

    pub(super) fn read_cached_access(
        db: &Connection,
        scope: &str,
        session: &SessionRef,
        id: &str,
        account: &str,
    ) -> Result<Option<ArchiveReadAccess>> {
        Ok(db.query_row("SELECT clear_revision,observed/1000000,read_chats.epoch FROM routes JOIN authorities USING(scope) JOIN authority_access USING(scope) JOIN read_chats USING(scope) WHERE routes.computer=?1 AND scope=?2 AND session=?3 AND account=?4 AND status='valid' AND EXISTS(SELECT 1 FROM read_pages WHERE read_pages.scope=?2 AND read_pages.session=?3 AND cursor='')", params![session.computer_id,scope,id,account], |row| Ok(ArchiveReadAccess {scope: scope.into(), session: session.clone(), account: account.into(), clear_revision: row.get(0)?, stored_at: row.get(1)?,cache_epoch: row.get(2)?})).optional()?)
    }

    pub(super) fn read_cached_before(
        db: &Connection,
        access: &ArchiveReadAccess,
        session: &str,
        key: &str,
        version: &str,
    ) -> Result<Option<HistoryPage>> {
        let Some(mut rows) =
            Self::read_cached_window(db, &access.scope, session, 0, Some((key, version)))?
        else {
            return Ok(None);
        };
        let has_more = rows.len() > 40;
        rows.truncate(40);
        rows.reverse();
        for row in &mut rows {
            Self::fill_cached_body(db, &access.scope, session, row)?;
        }
        let messages = adapters::messages(&rows);
        Ok(Some(HistoryPage {
            before: has_more.then(|| messages[0].id.clone()),
            messages,
            has_more,
            epoch: access.scope.clone(),
            reset: false,
        }))
    }

    pub(crate) fn cache_read_body(
        &self,
        scope: &str,
        session: &SessionRef,
        parameters: &Value,
        value: &Value,
        revision: i64,
        observed: i64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        self.flush_access_changes()?;
        let cursor = parameters["key"].as_str().unwrap_or("");
        let Some((epoch, key)) = cursor.split_once('.') else {
            return Ok(());
        };
        let version = parameters["version"].as_str().unwrap_or("");
        let Some(offset) = parameters["offset"].as_i64().filter(|offset| *offset >= 0) else {
            return Ok(());
        };
        let Some(body) = value["text"].as_str() else {
            return Ok(());
        };
        if value.get("next").is_none()
            || value["key"] != key
            || value["version"] != version
            || value["offset"] != offset
            || body.len() > MAX_RECORD_BYTES as usize
        {
            return Ok(());
        }
        let next = if value["next"].is_null() {
            None
        } else {
            Some(
                value["next"]
                    .as_i64()
                    .filter(|next| *next > offset)
                    .ok_or_else(invalid_archive)?,
            )
        };
        if next.is_some_and(|next| next != offset + body.chars().count() as i64) {
            return Ok(());
        }
        let id = serde_json::to_string(session)?;
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !current() || !Self::cache_write_allowed(&tx, scope, revision)? {
            return Ok(());
        }
        let valid: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM read_chats JOIN authorities USING(scope) JOIN read_heads USING(scope,session) WHERE scope=?1 AND session=?2 AND epoch=?3 AND clear_revision=?4 AND key=?5 AND version=?6 AND read_chats.observed<=?7)", params![scope,id,epoch,revision,key,version,observed], |row| row.get(0))?;
        if !valid {
            return Ok(());
        }
        tx.execute("INSERT INTO read_bodies VALUES(?1,?2,?3,?4,?5,?6,?7) ON CONFLICT(scope,session,key,version,offset) DO UPDATE SET body=excluded.body,next=excluded.next", params![scope,id,key,version,offset,body,next])?;
        if current() {
            tx.commit()?;
        }
        Ok(())
    }

    fn fill_cached_body(
        db: &Connection,
        scope: &str,
        session: &str,
        row: &mut Value,
    ) -> Result<()> {
        if row["truncated"] != true {
            return Ok(());
        }
        let mut offset = 0i64;
        let mut text = String::new();
        loop {
            let part: Option<(String,Option<i64>)> = db.query_row("SELECT body,next FROM read_bodies WHERE scope=?1 AND session=?2 AND key=?3 AND version=?4 AND offset=?5", params![scope,session,row["key"].as_str(),row["version"].as_str(),offset], |row| Ok((row.get(0)?,row.get(1)?))).optional()?;
            let Some((body, next)) = part else {
                return Ok(());
            };
            if text.len() + body.len() > MAX_RECORD_BYTES as usize {
                return Ok(());
            }
            text.push_str(&body);
            match next {
                Some(next) if next > offset => offset = next,
                Some(_) => return Err(invalid_archive()),
                None => {
                    row["text"] = Value::String(text);
                    row["truncated"] = Value::Bool(false);
                    row["output"] = Value::String(String::new());
                    return Ok(());
                }
            }
        }
    }

    pub(super) fn refresh_read_dates(tx: &Transaction<'_>, scope: &str) -> Result<()> {
        tx.execute("UPDATE read_heads SET data=json_set(data,'$.asked',COALESCE((SELECT asked FROM read_turns WHERE read_turns.scope=read_heads.scope AND read_turns.session=read_heads.session AND turn=json_extract(data,'$.turn')),json_extract(data,'$.asked'))) WHERE scope=?1", [scope])?;
        for table in ["read_pages", "live_chats"] {
            tx.execute(&format!("UPDATE {table} SET rows=(SELECT json_group_array(json_set(value,'$.asked',COALESCE((SELECT asked FROM read_turns WHERE read_turns.scope={table}.scope AND read_turns.session={table}.session AND turn=json_extract(value,'$.turn')),json_extract(value,'$.asked')))) FROM json_each(rows)) WHERE scope=?1"), [scope])?;
        }
        Ok(())
    }

    pub(super) fn clear_read_pages(
        tx: &Transaction<'_>,
        scope: &str,
        start: i64,
        end: i64,
    ) -> Result<()> {
        Self::refresh_read_dates(tx, scope)?;
        Self::clear_live(tx, scope, start, end)?;
        tx.execute("DELETE FROM read_bodies WHERE scope=?1 AND EXISTS(SELECT 1 FROM read_heads WHERE read_heads.scope=read_bodies.scope AND read_heads.session=read_bodies.session AND read_heads.key=read_bodies.key AND CAST(json_extract(data,'$.asked') AS INTEGER)>=?2 AND CAST(json_extract(data,'$.asked') AS INTEGER)<?3)", params![scope,start,end])?;
        tx.execute("DELETE FROM read_heads WHERE scope=?1 AND CAST(json_extract(data,'$.asked') AS INTEGER)>=?2 AND CAST(json_extract(data,'$.asked') AS INTEGER)<?3", params![scope,start,end])?;
        tx.execute("UPDATE read_pages SET rows=(SELECT json_group_array(json(value)) FROM json_each(rows) WHERE json_extract(value,'$.asked')<?2 OR json_extract(value,'$.asked')>=?3) WHERE scope=?1", params![scope,start,end])?;
        Ok(())
    }
}
