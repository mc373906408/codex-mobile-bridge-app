use std::path::PathBuf;
use std::sync::Mutex;
use std::time::Duration;

use rusqlite::{Connection, OptionalExtension, Transaction, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};

use crate::adapters;
use crate::api::history_archive::*;
use crate::api::types::*;
use crate::api::workbench::DownloadChunk;
use crate::error::{BridgeError, Result};
use crate::persistence::DeliveryOwner;
use crate::security::{fingerprint, validate_session};

pub const CHUNK_BYTES: i64 = 524_288;
const MAX_RECORD_BYTES: i64 = 32 * 1024 * 1024;

mod accounts;
mod inspections;
mod live;
mod process_pages;
mod read_pages;

pub struct Archive {
    path: PathBuf,
    db: Mutex<Connection>,
    pending_access: Mutex<Vec<(String, Option<String>, String)>>,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct Task {
    pub progress: HistoryTransferProgress,
    pub manifest: String,
    pub requested_at: i64,
    pub clear_revision: i64,
    pub cursor: String,
    pub index: usize,
    #[serde(default)]
    pub part: usize,
    pub incomplete: Vec<String>,
    pub sessions: Vec<(SessionRef, String)>,
    #[serde(default)]
    pub read_target: Option<ArchiveReadTarget>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Item {
    pub id: String,
    pub version: String,
    pub bytes: i64,
    pub chunk_bytes: i64,
    pub kind: String,
    pub turn_id: String,
    pub question_time: i64,
    #[serde(default)]
    pub mime: String,
    pub cache_session_id: String,
    pub session: Source,
    #[serde(default)]
    pub chunks: Vec<Chunk>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Source {
    pub session_id: String,
    pub client: String,
    pub entry: String,
    pub host: String,
    pub title: String,
}

#[derive(Deserialize)]
pub struct Chunk {
    pub index: i64,
    pub sha256: String,
    pub offset: i64,
    pub bytes: i64,
}

pub fn invalid_archive() -> BridgeError {
    BridgeError::Protocol("Invalid history transfer response".into())
}

pub fn is_hex(text: &str, length: usize) -> bool {
    text.len() == length
        && text
            .bytes()
            .all(|byte| matches!(byte, b'0'..=b'9' | b'a'..=b'f'))
}

impl Item {
    pub fn validate(&self, computer: &str) -> Result<SessionRef> {
        if !is_hex(&self.id, 64)
            || !is_hex(&self.version, 64)
            || self.chunk_bytes != CHUNK_BYTES
            || self.bytes <= 0
            || self.bytes > 8_796_093_022_208
            || !matches!(self.kind.as_str(), "record" | "attachment")
            || self.kind == "record" && self.bytes > MAX_RECORD_BYTES
            || self.turn_id.is_empty()
            || self.turn_id.len() > 4096
            || self.question_time < 0
            || self.cache_session_id.len() > 4096
        {
            return Err(invalid_archive());
        }
        let provider = match self.session.client.as_str() {
            "codex" => Provider::Codex,
            "claude" => Provider::Claude,
            "deepseek" => Provider::Deepseek,
            "zcode" => Provider::Zcode,
            "antigravity" => Provider::Antigravity,
            _ => return Err(invalid_archive()),
        };
        let entry = if self.session.entry == self.session.client
            || self.session.entry == "local"
            || provider == Provider::Codex
                && self.session.entry == self.session.host
                && !self.session.entry.starts_with("codex:")
                && !self.session.entry.starts_with("wsl:")
        {
            String::new()
        } else {
            self.session.entry.clone()
        };
        let session = SessionRef {
            computer_id: computer.into(),
            provider,
            entry,
            environment: self.session.host.clone(),
            id: self.session.session_id.clone(),
        };
        validate_session(&session, computer)?;
        Ok(session)
    }
}

impl Archive {
    pub(crate) fn shared(state: &str) -> Result<std::sync::Arc<Self>> {
        use std::collections::HashMap;
        use std::sync::{Arc, OnceLock, Weak};
        static OPEN: OnceLock<Mutex<HashMap<PathBuf, Weak<Archive>>>> = OnceLock::new();
        if state == ":memory:" {
            return Ok(Arc::new(Self::open(state)?));
        }
        let key = std::fs::canonicalize(state)
            .map_err(|_| BridgeError::Invalid("Local history storage is unavailable".into()))?;
        let mut open = OPEN.get_or_init(Default::default).lock().unwrap();
        if let Some(archive) = open.get(&key).and_then(Weak::upgrade) {
            return Ok(archive);
        }
        open.retain(|_, archive| archive.strong_count() > 0);
        let archive = Arc::new(Self::open(&key.to_string_lossy())?);
        open.insert(key, Arc::downgrade(&archive));
        Ok(archive)
    }

    pub fn path(state: &str) -> PathBuf {
        PathBuf::from(format!("{state}.history"))
    }

    pub fn open(state: &str) -> Result<Self> {
        let path = if state == ":memory:" {
            PathBuf::from(state)
        } else {
            Self::path(state)
        };
        let db = Connection::open(&path)?;
        db.busy_timeout(Duration::from_secs(5))?;
        db.execute_batch(
            "PRAGMA foreign_keys=ON; PRAGMA secure_delete=ON; PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;
             CREATE TABLE IF NOT EXISTS authorities(scope TEXT PRIMARY KEY,computer TEXT NOT NULL,namespace TEXT NOT NULL,clear_revision INTEGER NOT NULL DEFAULT 0);
             CREATE TABLE IF NOT EXISTS authority_access(scope TEXT PRIMARY KEY REFERENCES authorities(scope) ON DELETE CASCADE,name TEXT NOT NULL,status TEXT NOT NULL,epoch INTEGER NOT NULL DEFAULT 0);
             CREATE TABLE IF NOT EXISTS routes(computer TEXT PRIMARY KEY,scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE);
             CREATE TABLE IF NOT EXISTS tasks(scope TEXT PRIMARY KEY REFERENCES authorities(scope) ON DELETE CASCADE,data TEXT NOT NULL);
             CREATE TABLE IF NOT EXISTS clear_dates(scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE,revision INTEGER NOT NULL,start INTEGER NOT NULL,end INTEGER NOT NULL,PRIMARY KEY(scope,revision));
             CREATE TABLE IF NOT EXISTS sessions(scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE,id TEXT NOT NULL,title TEXT NOT NULL,synced INTEGER NOT NULL,complete INTEGER NOT NULL DEFAULT 0,PRIMARY KEY(scope,id));
             CREATE TABLE IF NOT EXISTS chat_accounts(scope TEXT NOT NULL,session TEXT NOT NULL,account TEXT NOT NULL,synced INTEGER NOT NULL,PRIMARY KEY(scope,session),FOREIGN KEY(scope,session) REFERENCES sessions(scope,id) ON DELETE CASCADE);
             CREATE TABLE IF NOT EXISTS chunks(scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE,version TEXT NOT NULL,part INTEGER NOT NULL,body BLOB NOT NULL,PRIMARY KEY(scope,version,part));
             CREATE TABLE IF NOT EXISTS staging(scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE,version TEXT NOT NULL,item TEXT NOT NULL,asked INTEGER NOT NULL,PRIMARY KEY(scope,item));
             CREATE TABLE IF NOT EXISTS items(scope TEXT NOT NULL,session TEXT NOT NULL,turn TEXT NOT NULL,asked INTEGER NOT NULL,version TEXT NOT NULL,item TEXT NOT NULL,kind TEXT NOT NULL,size INTEGER NOT NULL,mime TEXT NOT NULL,PRIMARY KEY(scope,session,item),FOREIGN KEY(scope,session) REFERENCES sessions(scope,id) ON DELETE CASCADE);
             CREATE INDEX IF NOT EXISTS item_dates ON items(scope,asked);
             CREATE INDEX IF NOT EXISTS item_versions ON items(scope,version);
             CREATE TABLE IF NOT EXISTS records(scope TEXT NOT NULL,session TEXT NOT NULL,key TEXT NOT NULL,turn TEXT NOT NULL,asked INTEGER NOT NULL,position REAL NOT NULL,data TEXT NOT NULL,synced INTEGER NOT NULL,PRIMARY KEY(scope,session,key),FOREIGN KEY(scope,session) REFERENCES sessions(scope,id) ON DELETE CASCADE);
             CREATE INDEX IF NOT EXISTS records_latest ON records(scope,session,asked,position,key);
             CREATE TABLE IF NOT EXISTS live_chats(scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE,session TEXT NOT NULL,account TEXT NOT NULL,title TEXT NOT NULL,epoch TEXT NOT NULL,observed INTEGER NOT NULL,complete INTEGER NOT NULL,rows TEXT NOT NULL,PRIMARY KEY(scope,session));",
        )?;
        read_pages::schema(&db)?;
        inspections::schema(&db)?;
        db.execute("INSERT OR IGNORE INTO authority_access(scope,name,status) SELECT scope,computer,CASE WHEN EXISTS(SELECT 1 FROM routes WHERE routes.scope=authorities.scope) THEN 'valid' ELSE 'unknownRejected' END FROM authorities", [])?;
        Ok(Self {
            path,
            db: Mutex::new(db),
            pending_access: Mutex::new(Vec::new()),
        })
    }

    pub fn bind(&self, computer: &str, owner: &DeliveryOwner) -> Result<String> {
        self.flush_access_changes()?;
        let scope = fingerprint(&(computer, owner));
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        Self::bind_owner(&tx, computer, owner, &scope)?;
        tx.commit()?;
        Ok(scope)
    }

    fn bind_owner(
        tx: &Transaction<'_>,
        computer: &str,
        owner: &DeliveryOwner,
        scope: &str,
    ) -> Result<()> {
        tx.execute(
            "INSERT OR IGNORE INTO authorities(scope,computer,namespace) VALUES(?1,?2,?3)",
            params![scope, computer, owner.namespace],
        )?;
        tx.execute("UPDATE authority_access SET status='loggedOut',epoch=epoch+1 WHERE status='valid' AND scope IN (SELECT scope FROM routes WHERE computer=?1 AND scope<>?2)", params![computer,scope])?;
        tx.execute("INSERT INTO authority_access(scope,name,status) VALUES(?1,?2,'valid') ON CONFLICT(scope) DO UPDATE SET status='valid',epoch=epoch+CASE WHEN status<>'valid' THEN 1 ELSE 0 END", params![scope,computer])?;
        tx.execute("INSERT INTO routes VALUES(?1,?2) ON CONFLICT(computer) DO UPDATE SET scope=excluded.scope", params![computer,scope])?;
        Ok(())
    }

    pub fn route(&self, computer: &str, namespace: Option<&str>) -> Result<Option<String>> {
        self.flush_access_changes()?;
        let db = self.db.lock().unwrap();
        Ok(db.query_row("SELECT routes.scope FROM routes JOIN authorities USING(scope) JOIN authority_access USING(scope) WHERE routes.computer=?1 AND status='valid' AND (?2 IS NULL OR namespace=?2)",
            params![computer,namespace], |row| row.get(0)).optional()?)
    }

    pub fn forget_route(&self, computer: &str) -> Result<()> {
        self.db
            .lock()
            .unwrap()
            .execute("DELETE FROM routes WHERE computer=?1", [computer])?;
        Ok(())
    }

    pub fn remove_computer(&self, computer: &str) -> Result<()> {
        let db = self.db.lock().unwrap();
        db.execute("DELETE FROM authorities WHERE computer=?1", [computer])?;
        Ok(())
    }

    pub fn revision(&self, scope: &str) -> Result<i64> {
        Ok(self.db.lock().unwrap().query_row(
            "SELECT clear_revision FROM authorities WHERE scope=?1",
            [scope],
            |row| row.get(0),
        )?)
    }

    pub fn task(&self, scope: &str) -> Result<Option<Task>> {
        Self::load_task(&self.db.lock().unwrap(), scope)
    }

    fn matches(db: &Connection, scope: &str, expected: Option<&Task>) -> Result<bool> {
        Ok(serde_json::to_string(&Self::load_task(db, scope)?)?
            == serde_json::to_string(&expected)?)
    }

    fn load_task(db: &Connection, scope: &str) -> Result<Option<Task>> {
        let raw: Option<String> = db
            .query_row("SELECT data FROM tasks WHERE scope=?1", [scope], |row| {
                row.get(0)
            })
            .optional()?;
        raw.map(|raw| serde_json::from_str(&raw).map_err(BridgeError::from))
            .transpose()
    }

    pub fn replace_task(
        &self,
        scope: &str,
        expected: Option<&Task>,
        task: Option<&Task>,
    ) -> Result<bool> {
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !Self::matches(&tx, scope, expected)? {
            return Ok(false);
        }
        if let Some(task) = task {
            tx.execute("INSERT INTO tasks VALUES(?1,?2) ON CONFLICT(scope) DO UPDATE SET data=excluded.data", params![scope,serde_json::to_string(task)?])?;
        } else {
            tx.execute("DELETE FROM tasks WHERE scope=?1", [scope])?;
        }
        tx.commit()?;
        Ok(true)
    }

    fn cleared(db: &Connection, scope: &str, asked: i64, revision: i64) -> Result<bool> {
        Ok(db.query_row("SELECT EXISTS(SELECT 1 FROM clear_dates WHERE scope=?1 AND revision>?2 AND start<=?3 AND end>?3)",
            params![scope,revision,asked], |row| row.get(0))?)
    }

    pub fn is_cleared(&self, scope: &str, item: &Item, revision: i64) -> Result<bool> {
        Self::cleared(
            &self.db.lock().unwrap(),
            scope,
            item.question_time,
            revision,
        )
    }

    pub fn has_chunk(&self, scope: &str, version: &str, part: i64, size: i64) -> Result<bool> {
        Ok(self.db.lock().unwrap().query_row("SELECT EXISTS(SELECT 1 FROM chunks WHERE scope=?1 AND version=?2 AND part=?3 AND length(body)=?4)",
            params![scope,version,part,size], |row| row.get(0))?)
    }

    pub fn published(&self, scope: &str, session: &SessionRef, item: &Item) -> Result<bool> {
        Ok(self.db.lock().unwrap().query_row("SELECT EXISTS(SELECT 1 FROM items WHERE scope=?1 AND session=?2 AND item=?3 AND version=?4)",
            params![scope,serde_json::to_string(session)?,item.id,item.version], |row| row.get(0))?)
    }

    pub fn put_chunk(
        &self,
        scope: &str,
        item: &Item,
        revision: i64,
        part: i64,
        body: &[u8],
    ) -> Result<bool> {
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if Self::cleared(&tx, scope, item.question_time, revision)? {
            return Ok(false);
        }
        tx.execute(
            "INSERT OR IGNORE INTO staging VALUES(?1,?2,?3,?4)",
            params![scope, item.version, item.id, item.question_time],
        )?;
        tx.execute(
            "INSERT OR IGNORE INTO chunks VALUES(?1,?2,?3,?4)",
            params![scope, item.version, part, body],
        )?;
        tx.commit()?;
        Ok(true)
    }

    pub fn publish(
        &self,
        scope: &str,
        session: &SessionRef,
        item: &Item,
        task: &Task,
    ) -> Result<bool> {
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !Self::matches(&tx, scope, Some(task))? {
            return Err(BridgeError::Cancelled);
        }
        if Self::cleared(&tx, scope, item.question_time, task.clear_revision)? {
            return Ok(false);
        }
        let id = serde_json::to_string(session)?;
        let published: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM items WHERE scope=?1 AND session=?2 AND item=?3 AND version=?4)",
            params![scope,id,item.id,item.version], |row| row.get(0))?;
        let stamp_record = item.kind == "record"
            && task
                .read_target
                .as_ref()
                .is_some_and(|target| &target.session == session);
        if !published || stamp_record {
            let mut record = Vec::new();
            let mut digest = Sha256::new();
            let mut processed = 0;
            let mut part = 0;
            {
                let mut statement = tx.prepare(
                    "SELECT part,body FROM chunks WHERE scope=?1 AND version=?2 ORDER BY part",
                )?;
                let mut chunks = statement.query(params![scope, item.version])?;
                while let Some(row) = chunks.next()? {
                    let index: i64 = row.get(0)?;
                    let block: Vec<u8> = row.get(1)?;
                    let expected = (item.bytes - processed).min(CHUNK_BYTES);
                    if index != part || block.len() as i64 != expected || expected <= 0 {
                        return Err(invalid_archive());
                    }
                    digest.update(&block);
                    if item.kind == "record" {
                        record.extend(block);
                    }
                    processed += expected;
                    part += 1;
                }
            }
            let checksum: String = digest
                .finalize()
                .iter()
                .map(|byte| format!("{byte:02x}"))
                .collect();
            if processed != item.bytes || checksum != item.version {
                return Err(invalid_archive());
            }
            tx.execute("INSERT INTO sessions(scope,id,title,synced) VALUES(?1,?2,?3,?4)
                ON CONFLICT(scope,id) DO UPDATE SET title=excluded.title,synced=excluded.synced,complete=0 WHERE excluded.synced>=sessions.synced",
                params![scope,id,item.session.title.chars().take(512).collect::<String>(),task.requested_at])?;
            if item.kind == "record" {
                Self::publish_records(&tx, scope, &id, item, task.requested_at, &record)?;
            }
            let mime = item.mime.chars().take(128).collect::<String>();
            tx.execute(
                "INSERT OR IGNORE INTO items VALUES(?1,?2,?3,?4,?5,?6,?7,?8,?9)",
                params![
                    scope,
                    id,
                    item.turn_id,
                    item.question_time,
                    item.version,
                    item.id,
                    item.kind,
                    item.bytes,
                    mime
                ],
            )?;
        }
        tx.execute(
            "DELETE FROM staging WHERE scope=?1 AND item=?2",
            params![scope, item.id],
        )?;
        tx.commit()?;
        Ok(true)
    }

    fn publish_records(
        tx: &Transaction<'_>,
        scope: &str,
        session: &str,
        item: &Item,
        synced: i64,
        bytes: &[u8],
    ) -> Result<()> {
        let value: Value = serde_json::from_slice(bytes)?;
        if value["id"] != item.turn_id || value["questionTime"] != item.question_time {
            return Err(invalid_archive());
        }
        let messages = value["messages"]
            .as_array()
            .filter(|rows| !rows.is_empty() && rows.len() <= 64)
            .ok_or_else(invalid_archive)?;
        for message in messages {
            let key = message["key"]
                .as_str()
                .filter(|key| !key.is_empty() && key.len() <= 4096)
                .ok_or_else(invalid_archive)?;
            let order = message["order"]
                .as_f64()
                .filter(|number| number.is_finite())
                .ok_or_else(invalid_archive)?;
            let mut row = message["row"].clone();
            if !row.is_object() || row["key"] != key {
                return Err(invalid_archive());
            }
            if let Some(parts) = message["bodyParts"]
                .as_object()
                .filter(|parts| !parts.is_empty())
            {
                let mut parts = parts
                    .values()
                    .map(|part| {
                        Ok((
                            part["offset"].as_u64().ok_or_else(invalid_archive)?,
                            part["text"].as_str().ok_or_else(invalid_archive)?,
                        ))
                    })
                    .collect::<Result<Vec<_>>>()?;
                parts.sort_by_key(|part| part.0);
                let mut text = String::new();
                let mut expected = 0;
                for (offset, part) in parts {
                    if offset != expected {
                        return Err(invalid_archive());
                    }
                    expected += part.chars().count() as u64;
                    text.push_str(part);
                }
                row["text"] = Value::String(text);
                let fields = row.as_object_mut().unwrap();
                fields.remove("detail");
                fields.remove("truncated");
            }
            tx.execute("INSERT INTO records VALUES(?1,?2,?3,?4,?5,?6,?7,?8)
                ON CONFLICT(scope,session,key) DO UPDATE SET turn=excluded.turn,asked=excluded.asked,position=excluded.position,
                  data=excluded.data,synced=excluded.synced WHERE excluded.synced>=records.synced",
                params![scope,session,key,item.turn_id,item.question_time,order,row.to_string(),synced])?;
        }
        Ok(())
    }

    pub fn chats(&self, scope: &str) -> Result<Vec<ArchivedChat>> {
        let db = self.db.lock().unwrap();
        let mut query = db.prepare("WITH downloaded AS (
                SELECT id,title,synced,complete FROM sessions AS chat WHERE scope=?1 AND EXISTS(SELECT 1 FROM records WHERE scope=chat.scope AND session=chat.id)
            ), read AS (
                SELECT session AS id,title,observed/1000000 AS synced,0 AS complete FROM read_chats WHERE scope=?1
                AND EXISTS(SELECT 1 FROM read_pages WHERE read_pages.scope=read_chats.scope AND read_pages.session=read_chats.session AND cursor='' AND json_array_length(rows)>0)
                AND session NOT IN (SELECT id FROM downloaded)
            ) SELECT * FROM downloaded UNION ALL SELECT * FROM read UNION ALL
            SELECT session,title,observed/1000000,0 FROM live_chats WHERE scope=?1 AND json_array_length(rows)>0
              AND session NOT IN (SELECT id FROM downloaded UNION SELECT id FROM read) ORDER BY 3 DESC,1")?;
        query
            .query_map([scope], |row| {
                Ok((
                    row.get::<_, String>(0)?,
                    row.get::<_, String>(1)?,
                    row.get(2)?,
                    row.get(3)?,
                ))
            })?
            .map(|row| {
                let (session, title, stored_at, complete) = row?;
                Ok(ArchivedChat {
                    session: serde_json::from_str(&session)?,
                    title,
                    stored_at,
                    complete,
                })
            })
            .collect()
    }

    pub fn history(&self, scope: &str, session: &SessionRef, offset: u32) -> Result<HistoryPage> {
        if offset > u32::MAX - 40 {
            return Err(invalid_archive());
        }
        let db = self.db.lock().unwrap();
        let session = serde_json::to_string(session)?;
        let revision = db.query_row(
            "SELECT clear_revision FROM authorities WHERE scope=?1",
            [scope],
            |row| row.get::<_, i64>(0),
        )?;
        let downloaded: bool = db.query_row(
            "SELECT EXISTS(SELECT 1 FROM records WHERE scope=?1 AND session=?2)",
            params![scope, session],
            |row| row.get(0),
        )?;
        if !downloaded {
            if let Some(page) = Self::read_cached_page(&db, scope, &session, revision, offset)? {
                return Ok(page);
            }
            return Self::live_reader(&db, scope, &session, revision, offset);
        }
        let mut query = db.prepare("SELECT data FROM records WHERE scope=?1 AND session=?2 ORDER BY asked DESC,position DESC,key DESC LIMIT 41 OFFSET ?3")?;
        let mut rows = query
            .query_map(params![scope, session, offset], |row| {
                row.get::<_, String>(0)
            })?
            .map(|row| serde_json::from_str(&row?).map_err(BridgeError::from))
            .collect::<Result<Vec<Value>>>()?;
        let has_more = rows.len() > 40;
        rows.truncate(40);
        rows.reverse();
        Ok(HistoryPage {
            messages: adapters::messages(&rows),
            has_more,
            before: has_more.then(|| (offset + 40).to_string()),
            epoch: fingerprint(&(scope, &session, revision, "downloaded")),
            reset: false,
        })
    }

    fn read_access(
        db: &Connection,
        scope: &str,
        session: &SessionRef,
        id: &str,
        account: &str,
    ) -> Result<Option<ArchiveReadAccess>> {
        let downloaded = db
            .query_row(
                "SELECT clear_revision,sessions.synced FROM routes
             JOIN authorities ON authorities.scope=routes.scope
             JOIN authority_access ON authority_access.scope=routes.scope AND authority_access.status='valid'
             JOIN sessions ON sessions.scope=routes.scope
             JOIN chat_accounts ON chat_accounts.scope=sessions.scope AND chat_accounts.session=sessions.id AND chat_accounts.synced=sessions.synced
             WHERE routes.computer=?1 AND routes.scope=?2 AND sessions.id=?3 AND complete=1 AND chat_accounts.account=?4",
                params![session.computer_id, scope, id, account],
                |row| {
                    Ok(ArchiveReadAccess {
                        scope: scope.into(),
                        session: session.clone(),
                        account: account.into(),
                        clear_revision: row.get(0)?,
                        stored_at: row.get(1)?,
                        cache_epoch: String::new(),
                    })
                },
            )
            .optional()?;
        if downloaded.is_some() {
            return Ok(downloaded);
        }
        Self::read_cached_access(db, scope, session, id, account)
    }

    pub fn history_access(
        &self,
        scope: &str,
        session: &SessionRef,
        account: &str,
    ) -> Result<Option<ArchiveReadAccess>> {
        self.flush_access_changes()?;
        let db = self.db.lock().unwrap();
        Self::read_access(
            &db,
            scope,
            session,
            &serde_json::to_string(session)?,
            account,
        )
    }

    fn matches_access(
        db: &Connection,
        access: &ArchiveReadAccess,
        session: &SessionRef,
        id: &str,
    ) -> Result<bool> {
        Ok(&access.session == session
            && Self::read_access(db, &access.scope, session, id, &access.account)?.is_some_and(
                |current| {
                    current.clear_revision == access.clear_revision
                        && current.cache_epoch == access.cache_epoch
                        && (!current.cache_epoch.is_empty()
                            || current.stored_at == access.stored_at)
                },
            ))
    }

    pub fn history_before(
        &self,
        access: &ArchiveReadAccess,
        session: &SessionRef,
        key: &str,
        version: &str,
    ) -> Result<Option<HistoryPage>> {
        if key.is_empty() || key.len() > 4096 || version.is_empty() || version.len() > 512 {
            return Err(invalid_archive());
        }
        self.flush_access_changes()?;
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction()?;
        let id = serde_json::to_string(session)?;
        if !Self::matches_access(&tx, access, session, &id)? {
            return Ok(None);
        }
        if !access.cache_epoch.is_empty() {
            return Self::read_cached_before(&tx, access, &id, key, version);
        }
        let boundary: Option<(i64, f64, String)> = tx
            .query_row(
                "SELECT asked,position,data FROM records WHERE scope=?1 AND session=?2 AND key=?3 AND synced=?4",
                params![access.scope, id, key, access.stored_at],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
            )
            .optional()?;
        let Some((asked, position, data)) = boundary else {
            return Ok(None);
        };
        if serde_json::from_str::<Value>(&data)?["version"] != version {
            return Ok(None);
        }
        let mut query = tx.prepare(
            "SELECT data FROM records WHERE scope=?1 AND session=?2 AND (asked,position,key)<(?3,?4,?5) AND synced=?6
             ORDER BY asked DESC,position DESC,key DESC LIMIT 41",
        )?;
        let mut rows = query
            .query_map(
                params![access.scope, id, asked, position, key, access.stored_at],
                |row| row.get::<_, String>(0),
            )?
            .map(|row| serde_json::from_str(&row?).map_err(BridgeError::from))
            .collect::<Result<Vec<Value>>>()?;
        let has_more = rows.len() > 40;
        rows.truncate(40);
        rows.reverse();
        let messages = adapters::messages(&rows);
        Ok(Some(HistoryPage {
            before: has_more.then(|| messages[0].id.clone()),
            messages,
            has_more,
            epoch: access.scope.clone(),
            reset: false,
        }))
    }

    pub fn attachment(
        &self,
        scope: &str,
        session: &SessionRef,
        version: &str,
        offset: i64,
        access: Option<&ArchiveReadAccess>,
        record_key: Option<&str>,
    ) -> Result<DownloadChunk> {
        if !is_hex(version, 64) || offset < 0 || offset % CHUNK_BYTES != 0 {
            return Err(invalid_archive());
        }
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction()?;
        let id = serde_json::to_string(session)?;
        if let Some(access) = access {
            let Some(key) = record_key.filter(|key| !key.is_empty() && key.len() <= 4096) else {
                return Err(invalid_archive());
            };
            if access.scope != scope || !Self::matches_access(&tx, access, session, &id)? {
                return Err(BridgeError::Cancelled);
            }
            let linked: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM records, json_each(records.data,'$.attachments') AS attachment
                 WHERE records.scope=?1 AND records.session=?2 AND records.key=?3 AND records.synced=?4
                 AND json_extract(attachment.value,'$.offlineVersion')=?5)",
                params![scope, id, key, access.stored_at, version],
                |row| row.get(0),
            )?;
            if !linked {
                return Err(BridgeError::Cancelled);
            }
        }
        let (total, content_type): (i64, String) = tx.query_row(
            "SELECT size,mime FROM items WHERE scope=?1 AND session=?2 AND version=?3 AND kind='attachment' LIMIT 1",
            params![scope,id,version], |row| Ok((row.get(0)?,row.get(1)?)),
        ).optional()?.ok_or_else(|| BridgeError::Invalid("This attachment has not been saved to this phone".into()))?;
        if offset >= total {
            return Err(invalid_archive());
        }
        let data: Vec<u8> = tx.query_row(
            "SELECT body FROM chunks WHERE scope=?1 AND version=?2 AND part=?3",
            params![scope, version, offset / CHUNK_BYTES],
            |row| row.get(0),
        )?;
        if data.len() as i64 != (total - offset).min(CHUNK_BYTES) {
            return Err(invalid_archive());
        }
        Ok(DownloadChunk {
            data,
            offset,
            total,
            content_type,
            etag: format!("\"sha256-{version}\""),
        })
    }

    pub fn finish(
        &self,
        scope: &str,
        task: &Task,
        verified_target: Option<&ArchiveReadTarget>,
    ) -> Result<()> {
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !Self::matches(&tx, scope, Some(task))? {
            return Ok(());
        }
        let revision: i64 = tx.query_row(
            "SELECT clear_revision FROM authorities WHERE scope=?1",
            [scope],
            |row| row.get(0),
        )?;
        if task.progress.cleared_items == 0
            && task.progress.failed_sessions == 0
            && revision == task.clear_revision
        {
            for (session, cache_id) in &task.sessions {
                if !task.incomplete.contains(cache_id) {
                    let session_id = serde_json::to_string(session)?;
                    tx.execute(
                        "UPDATE sessions SET complete=1 WHERE scope=?1 AND id=?2 AND synced<=?3",
                        params![scope, session_id, task.requested_at],
                    )?;
                    if let Some(target) =
                        verified_target.filter(|target| &target.session == session)
                    {
                        tx.execute(
                            "INSERT INTO chat_accounts(scope,session,account,synced)
                             SELECT scope,id,?3,synced FROM sessions WHERE scope=?1 AND id=?2 AND synced=?4
                             ON CONFLICT(scope,session) DO UPDATE SET account=excluded.account,synced=excluded.synced",
                            params![scope, session_id, target.account, task.requested_at],
                        )?;
                    }
                }
            }
        }
        let mut next = task.clone();
        next.progress.state = "completed".into();
        next.progress.title.clear();
        tx.execute(
            "UPDATE tasks SET data=?1 WHERE scope=?2",
            params![serde_json::to_string(&next)?, scope],
        )?;
        tx.commit()?;
        Ok(())
    }

    fn disk_bytes(&self) -> i64 {
        ["", "-wal", "-shm"]
            .into_iter()
            .filter_map(|suffix| {
                let mut path = self.path.as_os_str().to_owned();
                path.push(suffix);
                std::fs::metadata(path).ok().map(|value| value.len() as i64)
            })
            .sum()
    }

    pub fn clear(&self, scope: &str, start: i64, end: i64) -> Result<HistoryCleanup> {
        self.clear_checked(scope, start, end, None)
    }

    fn clear_checked(
        &self,
        scope: &str,
        start: i64,
        end: i64,
        expected: Option<&LocalArchiveAccount>,
    ) -> Result<HistoryCleanup> {
        self.clear_ranges(scope, &[ArchiveDateRange { start, end }], expected)
    }

    pub fn clear_ranges(
        &self,
        scope: &str,
        ranges: &[ArchiveDateRange],
        expected: Option<&LocalArchiveAccount>,
    ) -> Result<HistoryCleanup> {
        if ranges.is_empty()
            || ranges.len() > 36_600
            || ranges
                .iter()
                .any(|range| range.start < 0 || range.end <= range.start)
            || ranges.windows(2).any(|pair| pair[0].end > pair[1].start)
        {
            return Err(BridgeError::Invalid("Invalid history cleanup dates".into()));
        }
        self.flush_access_changes()?;
        let mut db = self.db.lock().unwrap();
        db.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?;
        let before = self.disk_bytes();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if let Some(expected) = expected {
            Self::check_cleanup_account(&tx, expected)?;
        }
        Self::refresh_read_dates(&tx, scope)?;
        let mut turns: u32 = 0;
        for range in ranges {
            let start = range.start;
            let end = range.end;
            turns += tx.query_row("SELECT count(*) FROM (
            SELECT session,turn FROM records WHERE scope=?1 AND asked>=?2 AND asked<?3
            UNION SELECT session,json_extract(value,'$.turn') FROM live_chats,json_each(rows)
              WHERE scope=?1 AND json_extract(value,'$.asked')>=?2 AND json_extract(value,'$.asked')<?3
            UNION SELECT session,json_extract(value,'$.turn') FROM read_pages,json_each(rows)
              WHERE scope=?1 AND json_extract(value,'$.asked')>=?2 AND json_extract(value,'$.asked')<?3
            )", params![scope,start,end], |row| row.get::<_, u32>(0))?;
            tx.execute(
                "UPDATE authorities SET clear_revision=clear_revision+1 WHERE scope=?1",
                [scope],
            )?;
            tx.execute("INSERT INTO clear_dates SELECT scope,clear_revision,?2,?3 FROM authorities WHERE scope=?1", params![scope,start,end])?;
            tx.execute("UPDATE sessions SET complete=0 WHERE scope=?1 AND id IN (SELECT session FROM records WHERE scope=?1 AND asked>=?2 AND asked<?3)", params![scope,start,end])?;
            for table in ["records", "items", "staging"] {
                tx.execute(
                    &format!("DELETE FROM {table} WHERE scope=?1 AND asked>=?2 AND asked<?3"),
                    params![scope, start, end],
                )?;
            }
            tx.execute(
                "DELETE FROM inspections WHERE scope=?1 AND synced>=?2 AND synced<?3",
                params![scope, start, end],
            )?;
            Self::clear_live(&tx, scope, start, end)?;
            Self::clear_read_pages(&tx, scope, start, end)?;
        }
        tx.execute("DELETE FROM chunks WHERE scope=?1 AND NOT EXISTS(SELECT 1 FROM items WHERE scope=?1 AND version=chunks.version) AND NOT EXISTS(SELECT 1 FROM staging WHERE scope=?1 AND version=chunks.version)", [scope])?;
        tx.commit()?;
        db.execute_batch("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")?;
        Ok(HistoryCleanup {
            turns,
            freed_bytes: (before - self.disk_bytes()).max(0),
        })
    }
}
