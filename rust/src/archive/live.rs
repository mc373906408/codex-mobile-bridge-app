use std::collections::{HashMap, HashSet};

use super::*;

const MAX_CHATS: i64 = 20;
const MAX_ROWS: usize = 40;
const MAX_WINDOW_BYTES: usize = 192 * 1024;
pub(super) const DISPLAY_FIELDS: &[&str] = &[
    "key",
    "version",
    "id",
    "role",
    "kind",
    "turnId",
    "turnStatus",
    "order",
    "status",
    "title",
    "text",
    "output",
    "timestamp",
    "phase",
    "truncated",
    "totalChars",
    "textLength",
    "byteLength",
    "fileSummary",
    "activityFiles",
    "toolName",
    "model",
    "effort",
    "turnStartedAt",
    "turnCompletedAt",
    "turnCompletionKnown",
    "turnError",
    "originalQuestion",
    "interaction",
    "processCount",
    "count",
];

#[derive(Serialize, Deserialize)]
struct LiveRow {
    turn: String,
    asked: i64,
    row: Value,
}

struct LiveWindow {
    account: String,
    title: String,
    epoch: String,
    complete: bool,
    rows: Vec<LiveRow>,
}

pub(super) fn date_ms(db: &Connection, value: &Value) -> i64 {
    if let Some(number) = value.as_f64().or_else(|| value.as_str()?.parse().ok()) {
        return if number.is_finite() && number > 0.0 {
            (if number < 1e12 {
                number * 1000.0
            } else {
                number
            }) as i64
        } else {
            0
        };
    }
    value
        .as_str()
        .and_then(|stamp| {
            db.query_row(
                "SELECT CAST(unixepoch(?1,'subsec')*1000 AS INTEGER)",
                [stamp],
                |row| row.get::<_, Option<i64>>(0),
            )
            .ok()
            .flatten()
        })
        .unwrap_or_default()
        .max(0)
}

impl LiveWindow {
    fn project(db: &Connection, snapshot: &SessionSnapshot) -> Option<Self> {
        let metadata: Value = serde_json::from_str(&snapshot.metadata).ok()?;
        let account = metadata["draftAccountIdentity"]
            .as_str()
            .or_else(|| metadata["session"]["draftAccountIdentity"].as_str())?;
        if !is_hex(account, 64)
            || !is_hex(&snapshot.account_identity, 64)
            || metadata["temporary"] == true
            || metadata["session"]["temporary"] == true
            || snapshot.history.epoch.is_empty()
            || snapshot.history.epoch.len() > 512
        {
            return None;
        }
        let mut turns = HashMap::new();
        let mut seen = HashSet::new();
        let mut remaining = MAX_WINDOW_BYTES;
        let mut rows = vec![];
        for message in snapshot.history.messages.iter().rev().take(MAX_ROWS) {
            if message.metadata.len() > remaining {
                break;
            }
            let Ok(mut row) = serde_json::from_str::<Value>(&message.metadata) else {
                break;
            };
            let Some(fields) = row.as_object_mut() else {
                break;
            };
            if message.id.is_empty()
                || message.id.len() > 4096
                || !seen.insert(&message.id)
                || !fields
                    .get("version")
                    .and_then(Value::as_str)
                    .is_some_and(|version| !version.is_empty() && version.len() <= 512)
            {
                break;
            }
            let turn = fields
                .get("turnId")
                .and_then(Value::as_str)
                .filter(|id| !id.is_empty() && id.len() <= 4096)
                .unwrap_or(&message.id)
                .to_owned();
            if message.role == "user" {
                let asked = date_ms(db, fields.get("timestamp").unwrap_or(&Value::Null));
                if asked > 0 {
                    turns.insert(turn.clone(), asked);
                }
            }
            let asked = date_ms(db, fields.get("turnStartedAt").unwrap_or(&Value::Null));
            if message.role == "assistant" && fields.get("forkable") == Some(&Value::Bool(true)) {
                fields
                    .entry("phase")
                    .or_insert_with(|| Value::String("final_answer".into()));
            }
            fields.insert("key".into(), Value::String(message.id.clone()));
            if message.truncated {
                fields.insert("truncated".into(), Value::Bool(true));
            }
            fields.retain(|key, _| DISPLAY_FIELDS.contains(&key.as_str()));
            remaining -= message.metadata.len();
            rows.push(LiveRow { turn, asked, row });
        }
        rows.reverse();
        for row in &mut rows {
            if let Some(asked) = turns.get(&row.turn) {
                row.asked = *asked;
            }
        }
        Some(Self {
            account: snapshot.account_identity.clone(),
            title: snapshot.title.chars().take(512).collect(),
            epoch: snapshot.history.epoch.clone(),
            complete: !snapshot.history.has_more && rows.len() == snapshot.history.messages.len(),
            rows,
        })
    }
}

impl Archive {
    pub(crate) fn cache_live(
        &self,
        snapshot: &SessionSnapshot,
        owner: &DeliveryOwner,
        observed: i64,
        revision: i64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        self.flush_access_changes()?;
        let mut db = self.db.lock().unwrap();
        if !current() {
            return Ok(());
        }
        let Some(mut window) = LiveWindow::project(&db, snapshot) else {
            return Ok(());
        };
        let computer = &snapshot.session.computer_id;
        let scope = fingerprint(&(computer, owner));
        let session = serde_json::to_string(&snapshot.session)?;
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !current() || !Self::cache_write_allowed(&tx, &scope, revision)? {
            return Ok(());
        }
        Self::bind_owner(&tx, computer, owner, &scope)?;
        let mut retained = Vec::with_capacity(window.rows.len());
        for row in window.rows {
            let cleared = Self::cleared(&tx, &scope, row.asked, 0)?;
            window.complete &= !cleared;
            if !cleared {
                retained.push(row);
            }
        }
        let payload = serde_json::to_string(&retained)?;
        if payload.len() > MAX_WINDOW_BYTES + MAX_ROWS * 4_200 {
            return Ok(());
        }
        tx.execute("INSERT INTO live_chats VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
            ON CONFLICT(scope,session) DO UPDATE SET account=excluded.account,title=excluded.title,
              epoch=excluded.epoch,observed=excluded.observed,complete=excluded.complete,rows=excluded.rows
            WHERE excluded.observed>=live_chats.observed AND (excluded.account,excluded.title,excluded.epoch,excluded.complete,excluded.rows)
              IS NOT (live_chats.account,live_chats.title,live_chats.epoch,live_chats.complete,live_chats.rows)",
            params![scope,session,window.account,window.title,window.epoch,observed,window.complete,payload])?;
        tx.execute("DELETE FROM live_chats WHERE scope=?1 AND session NOT IN
            (SELECT session FROM live_chats WHERE scope=?1 ORDER BY observed DESC,session LIMIT ?2)", params![scope,MAX_CHATS])?;
        if current() {
            tx.commit()?;
        }
        Ok(())
    }

    fn live_page(rows: &str, epoch: String) -> Result<HistoryPage> {
        let parsed = serde_json::from_str::<Vec<LiveRow>>(rows)?;
        let rows: Vec<_> = parsed.into_iter().map(|item| item.row).collect();
        Ok(HistoryPage {
            messages: adapters::messages(&rows),
            before: None,
            has_more: false,
            epoch,
            reset: false,
        })
    }

    pub(crate) fn live_preview(
        &self,
        scope: &str,
        session: &SessionRef,
        expected_account: &str,
    ) -> Result<Option<CachedChatPreview>> {
        self.flush_access_changes()?;
        let db = self.db.lock().unwrap();
        let id = serde_json::to_string(session)?;
        let saved = db.query_row("SELECT title,epoch,rows FROM live_chats
            JOIN routes USING(scope) WHERE routes.computer=?1 AND scope=?2 AND session=?3 AND account=?4 AND json_array_length(rows)>0",
            params![session.computer_id,scope,id,expected_account], |row| {
                Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?, row.get::<_, String>(2)?))
            }).optional()?;
        saved
            .map(|(title, epoch, rows)| {
                Ok(CachedChatPreview {
                    title,
                    account: expected_account.into(),
                    history: Self::live_page(&rows, epoch)?,
                })
            })
            .transpose()
    }

    pub(super) fn live_reader(
        db: &Connection,
        scope: &str,
        session: &str,
        revision: i64,
        offset: u32,
    ) -> Result<HistoryPage> {
        let saved = db
            .query_row(
                "SELECT account,epoch,rows FROM live_chats WHERE scope=?1 AND session=?2",
                params![scope, session],
                |row| {
                    Ok((
                        row.get::<_, String>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                    ))
                },
            )
            .optional()?;
        let (account, epoch, rows) =
            saved.unwrap_or_else(|| (String::new(), String::new(), "[]".into()));
        Self::live_page(
            if offset == 0 { &rows } else { "[]" },
            fingerprint(&(scope, session, revision, account, epoch)),
        )
    }

    pub(super) fn clear_live(
        tx: &Transaction<'_>,
        scope: &str,
        start: i64,
        end: i64,
    ) -> Result<()> {
        tx.execute("UPDATE live_chats SET complete=0,rows=(SELECT json_group_array(json(value)) FROM json_each(rows)
                 WHERE json_extract(value,'$.asked')<?2 OR json_extract(value,'$.asked')>=?3)
             WHERE scope=?1 AND EXISTS(SELECT 1 FROM json_each(rows) WHERE json_extract(value,'$.asked')>=?2
                 AND json_extract(value,'$.asked')<?3)", params![scope,start,end])?;
        Ok(())
    }
}
