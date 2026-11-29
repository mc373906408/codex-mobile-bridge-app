use flutter_rust_bridge::frb;
use serde::{Deserialize, Serialize};

use super::types::{HistoryPage, SessionRef};

#[frb]
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct HistoryTransferProgress {
    pub state: String,
    pub title: String,
    pub error: String,
    #[serde(default)]
    #[frb(default = "")]
    pub pause_reason: String,
    pub selected_count: u32,
    #[serde(default)]
    #[frb(default = "const []")]
    pub selection: Vec<String>,
    pub prepared_count: u32,
    pub failed_sessions: u32,
    pub incomplete_sessions: u32,
    pub expected_bytes: i64,
    pub processed_bytes: i64,
    pub downloaded_bytes: i64,
    pub cleared_items: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HistoryTransferControl {
    Adjust,
    Start,
    Pause,
    Resume,
    Cancel,
    Dismiss,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ArchivedChat {
    pub session: SessionRef,
    pub title: String,
    pub stored_at: i64,
    pub complete: bool,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct CachedChatPreview {
    pub title: String,
    pub account: String,
    pub history: HistoryPage,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ArchiveReadTarget {
    pub session: SessionRef,
    pub account: String,
}

#[frb]
#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct ArchiveReadAccess {
    pub scope: String,
    pub session: SessionRef,
    pub account: String,
    pub clear_revision: i64,
    pub stored_at: i64,
    #[serde(default)]
    #[frb(default = "")]
    pub cache_epoch: String,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct HistoryCleanup {
    pub turns: u32,
    pub freed_bytes: i64,
}

#[derive(Clone, Debug)]
pub struct ArchiveDateRange {
    pub start: i64,
    pub end: i64,
}

#[derive(Clone, Debug, Deserialize, Serialize)]
pub struct LocalArchiveAccount {
    pub scope: String,
    pub computer_id: String,
    pub name: String,
    pub status: String,
    pub epoch: i64,
    pub clear_revision: i64,
}

#[flutter_rust_bridge::frb(opaque)]
pub struct LocalArchiveReader {
    pub(crate) archive: std::sync::Arc<crate::archive::Archive>,
    pub(crate) account: LocalArchiveAccount,
    pub(crate) authenticated: bool,
    pub(crate) closed: std::sync::atomic::AtomicBool,
}

impl LocalArchiveReader {
    fn current(&self) -> crate::error::Result<LocalArchiveAccount> {
        if self.closed.load(std::sync::atomic::Ordering::Acquire) {
            return Err(crate::error::BridgeError::Cancelled);
        }
        self.archive
            .check_account(&self.account, self.authenticated)
    }

    fn finish<T>(&self, start: LocalArchiveAccount, value: T) -> anyhow::Result<T> {
        if start.clear_revision != self.current()?.clear_revision {
            anyhow::bail!("Archive changed; reopen this chat");
        }
        Ok(value)
    }

    pub async fn chats(&self) -> anyhow::Result<Vec<ArchivedChat>> {
        let account = self.current()?;
        let chats = self.archive.chats(&account.scope)?;
        self.finish(account, chats)
    }

    pub async fn history(&self, session: SessionRef, offset: u32) -> anyhow::Result<HistoryPage> {
        let account = self.current()?;
        crate::security::validate_session(&session, &account.computer_id)?;
        let page = self.archive.history(&account.scope, &session, offset)?;
        self.finish(account, page)
    }

    pub async fn inspections(&self, session: SessionRef) -> anyhow::Result<String> {
        let account = self.current()?;
        crate::security::validate_session(&session, &account.computer_id)?;
        let value = self.archive.inspections(&account.scope, &session, None)?;
        self.finish(account, value)
    }

    pub async fn attachment(
        &self,
        session: SessionRef,
        version: String,
        offset: i64,
    ) -> anyhow::Result<super::workbench::DownloadChunk> {
        let account = self.current()?;
        crate::security::validate_session(&session, &account.computer_id)?;
        let data =
            self.archive
                .attachment(&account.scope, &session, &version, offset, None, None)?;
        self.finish(account, data)
    }

    pub async fn close(&self) {
        self.closed
            .store(true, std::sync::atomic::Ordering::Release);
    }
}
