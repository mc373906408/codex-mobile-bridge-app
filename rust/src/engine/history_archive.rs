use std::time::{SystemTime, UNIX_EPOCH};

use crate::api::history_archive::*;
use crate::archive::{Archive, CHUNK_BYTES, Chunk, Item, Task, invalid_archive, is_hex};
use crate::security::sha256_hex;

use super::*;

const CATALOG: &str = "/api/history-transfer/catalog";
const MANIFEST: &str = "/api/history-transfer/manifest";
const CHUNK: &str = "/api/history-transfer/chunk";
const CONTENT: &str = "/api/history-transfer/content";

fn valid_cursor(cursor: &str, manifest: bool) -> bool {
    cursor.is_empty() || {
        let digits = if manifest {
            if !cursor.starts_with(['r', 'a']) {
                return false;
            }
            &cursor[1..]
        } else {
            cursor
        };
        !digits.is_empty() && digits.len() <= 15 && digits.bytes().all(|byte| byte.is_ascii_digit())
    }
}

fn wire_count(value: &Value) -> u32 {
    value
        .as_u64()
        .and_then(|number| u32::try_from(number).ok())
        .unwrap_or_default()
}

fn inactive() -> BridgeError {
    BridgeError::Invalid("Reconnect to the original computer to continue the transfer".into())
}

pub(crate) fn archive_access_denied(state: &str) -> bool {
    matches!(
        state,
        "access_denied" | "login_required" | "entitlement_required"
    )
}

impl Engine {
    pub(super) async fn read_inspection_resource(
        self: &Arc<Self>,
        session: &SessionRef,
        kind: &str,
        path: &str,
        query: &[(&str, String)],
    ) -> Result<String> {
        let authority = self.transfer_epoch();
        let ticket = self.read_cache_ticket();
        let observed = Self::cache_observed();
        let before = self.snapshot(session).await?;
        let value = self.transport.get(path, query).await?;
        let after = self.snapshot(session).await?;
        self.transfer_current(authority)?;
        if before.account_identity.is_empty() || before.account_identity != after.account_identity {
            return Err(BridgeError::Invalid(
                "Account changed; reopen the chat".into(),
            ));
        }
        let meta: Value = serde_json::from_str(&after.metadata)?;
        let state = meta.get("session").unwrap_or(&meta);
        let expected = meta
            .get("modelCatalogIdentity")
            .or_else(|| state.get("modelCatalogIdentity"));
        let verified_catalog = kind != "models"
            || expected.and_then(Value::as_str).is_none_or(|identity| {
                identity.is_empty() || value["cache"]["identity"] == identity
            });
        if let Some((owner, revision)) = ticket.filter(|_| verified_catalog) {
            let kind = kind.to_owned();
            let saved = value.clone();
            self.queue_cache(move |engine| {
                let current = || engine.transfer_current(authority).is_ok();
                if current()
                    && let Ok(archive) = engine.store.open_archive()
                {
                    let _ = archive.cache_inspection(
                        &after, &owner, &kind, &saved, revision, observed, current,
                    );
                    if kind == "models" {
                        let _ = archive.cache_inspection(
                            &after, &owner, "quota", &saved, revision, observed, current,
                        );
                    }
                }
            });
        }
        Ok(value.to_string())
    }

    pub(super) async fn read_conversation_resource(
        self: &Arc<Self>,
        session: &SessionRef,
        mode: &str,
        parameters: &Value,
    ) -> Result<String> {
        let authority = self.transfer_epoch();
        let ticket = self.read_cache_ticket();
        let observed = Self::cache_observed();
        let account = self.snapshot(session).await?.account_identity;
        let mut wire = parameters.clone();
        wire.as_object_mut().unwrap().remove("groupVersion");
        let value =
            adapters::conversation_sync::read(&self.transport, session, mode, &wire).await?;
        self.transfer_current(authority)?;
        if self.snapshot(session).await?.account_identity != account {
            return Err(BridgeError::Invalid(
                "Account changed; reopen the chat".into(),
            ));
        }
        if mode == "process" {
            let key = &parameters["key"];
            let descriptor = adapters::conversation_sync::read(
                &self.transport,
                session,
                "range",
                &json!({"start":key,"end":key,"limit":1}),
            )
            .await?;
            if parameters["groupVersion"].as_str().is_none()
                || !adapters::array(&descriptor, "index")
                    .iter()
                    .any(|row| &row["key"] == key && row["version"] == parameters["groupVersion"])
            {
                return Err(BridgeError::Invalid(
                    "Process changed; refresh the chat".into(),
                ));
            }
        }
        self.transfer_current(authority)?;
        if mode == "body" && parameters.get("fileIndex").is_some() {
            return Ok(value.to_string());
        }
        if let Some((owner, revision)) = ticket {
            let session = session.clone();
            let parameters = parameters.clone();
            let mode = mode.to_owned();
            let saved = value.clone();
            self.queue_cache(move |engine| {
                let current = || engine.transfer_current(authority).is_ok();
                if current()
                    && let Ok(Some(archive)) = engine.store.existing_archive()
                {
                    let scope = crate::security::fingerprint(&(&engine.computer.id, &owner));
                    if mode == "body" {
                        let mut params = parameters;
                        params["key"] = format!(
                            "{}.{}",
                            adapters::conversation_sync::EPOCH,
                            params["key"].as_str().unwrap_or_default()
                        )
                        .into();
                        let _ = archive.cache_read_body(
                            &scope, &session, &params, &saved, revision, observed, current,
                        );
                    } else if mode == "process" {
                        let _ = archive.cache_process_page(
                            &scope,
                            &session,
                            &account,
                            &parameters,
                            &saved,
                            revision,
                            observed,
                            current,
                        );
                    } else if mode == "range" {
                        let _ = archive.cache_range_rows(
                            &scope, &session, &account, &saved, revision, observed, current,
                        );
                    }
                }
            });
        }
        Ok(value.to_string())
    }

    pub(super) fn transfer_epoch(&self) -> (u64, u64) {
        (
            self.offline_generation.load(Ordering::Acquire),
            self.transport.authentication_epoch(),
        )
    }

    pub(super) fn transfer_current(&self, (generation, epoch): (u64, u64)) -> Result<()> {
        if self.offline_current(generation, epoch) {
            Ok(())
        } else {
            Err(BridgeError::Cancelled)
        }
    }

    async fn verified_archive(
        &self,
        authority: (u64, u64),
    ) -> Result<(Arc<Archive>, crate::persistence::DeliveryOwner)> {
        let owner = self
            .offline_owner(authority.0, authority.1)
            .await?
            .ok_or_else(inactive)?;
        Ok((self.store.open_archive()?, owner))
    }

    pub(crate) fn offline_archive(&self) -> Result<Option<(Arc<Archive>, String)>> {
        let Some(archive) = self.store.existing_archive()? else {
            return Ok(None);
        };
        let namespace = if self.computer.connection_type == ConnectionType::Direct {
            if self.transport.export_credentials()?.is_none() {
                return Ok(None);
            }
            Some(self.transport.identity())
        } else {
            None
        };
        if self
            .transport
            .relay()
            .is_ok_and(|relay| archive_access_denied(&relay.connection_status().borrow()))
        {
            return Ok(None);
        }
        let scope = archive.route(&self.computer.id, namespace.as_deref())?;
        if self.transport.sync_owner().is_some_and(|owner| {
            scope.as_ref() != Some(&crate::security::fingerprint(&(&self.computer.id, owner)))
        }) {
            return Ok(None);
        }
        Ok(scope.map(|scope| (archive, scope)))
    }

    pub(crate) fn suspend_archive(&self, status: &str) -> Result<()> {
        self.cancel_offline_delivery();
        if let Some(archive) = self.store.existing_archive()? {
            archive.set_account_status(&self.computer.id, None, status)?;
        }
        Ok(())
    }

    pub(super) fn cache_observed() -> i64 {
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos()
            .min(i64::MAX as u128) as i64
    }

    // Enqueue before returning the online result. FIFO keeps a page ahead of the
    // body it exposed, while disk writes never hold the network or stop locks.
    pub(super) fn queue_cache(self: &Arc<Self>, write: impl FnOnce(&Engine) + Send + 'static) {
        let mut sender = self.cache_writer.lock().unwrap();
        if sender.is_none() {
            let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel::<CacheWrite>();
            let engine = Arc::downgrade(self);
            tokio::spawn(async move {
                while let Some(write) = rx.recv().await {
                    let Some(engine) = engine.upgrade() else {
                        break;
                    };
                    let _ = tokio::task::spawn_blocking(move || write(&engine)).await;
                }
            });
            *sender = Some(tx);
        }
        let _ = sender.as_ref().unwrap().send(Box::new(write));
    }

    pub(super) fn read_cache_ticket(&self) -> Option<(crate::persistence::DeliveryOwner, i64)> {
        let owner = self.transport.sync_owner()?;
        let scope = crate::security::fingerprint(&(&self.computer.id, &owner));
        let revision = match self.store.existing_archive().ok()? {
            Some(archive) => archive
                .account(&scope)
                .ok()?
                .map(|account| account.clear_revision)
                .unwrap_or(0),
            None => 0,
        };
        Some((owner, revision))
    }

    pub(crate) async fn view_snapshot(
        self: &Arc<Self>,
        session: &SessionRef,
    ) -> Result<SessionSnapshot> {
        self.view_page(session, None).await
    }

    pub(crate) async fn view_history(
        self: &Arc<Self>,
        session: &SessionRef,
        before: &str,
    ) -> Result<HistoryPage> {
        Ok(self.view_page(session, Some(before)).await?.history)
    }

    async fn view_page(
        self: &Arc<Self>,
        session: &SessionRef,
        before: Option<&str>,
    ) -> Result<SessionSnapshot> {
        let authority = self.transfer_epoch();
        let ticket = self.read_cache_ticket();
        let observed = Self::cache_observed();
        let snapshot = self.snapshot_page(session, before).await?;
        if let Some((owner, revision)) = ticket.filter(|_| self.transfer_current(authority).is_ok())
        {
            let value = snapshot.clone();
            let before = before.map(str::to_owned);
            self.queue_cache(move |engine| {
                let current = || engine.transfer_current(authority).is_ok();
                if current()
                    && let Ok(archive) = engine.store.open_archive()
                {
                    let scope = crate::security::fingerprint(&(&engine.computer.id, &owner));
                    let unchanged = archive
                        .account(&scope)
                        .ok()
                        .flatten()
                        .map(|account| account.clear_revision)
                        .unwrap_or(0)
                        == revision;
                    if unchanged
                        && archive
                            .cache_read_page(
                                &value,
                                &owner,
                                before.as_deref(),
                                revision,
                                observed,
                                current,
                            )
                            .is_ok()
                    {
                        if before.is_none() {
                            let _ = archive.cache_live(&value, &owner, observed, revision, current);
                            if let Ok(meta) = serde_json::from_str::<Value>(&value.metadata) {
                                let state = meta.get("session").unwrap_or(&meta);
                                let _ = archive.cache_inspection(
                                    &value, &owner, "usage", state, revision, observed, current,
                                );
                                if value.session.provider != Provider::Codex {
                                    let _ = archive.cache_inspection(
                                        &value, &owner, "quota", state, revision, observed, current,
                                    );
                                }
                            }
                        }
                        let _ = archive.name_account(&scope, &engine.computer.name);
                    }
                }
            });
        }
        Ok(snapshot)
    }

    pub(crate) async fn cached_chat_preview(
        self: &Arc<Self>,
        session: SessionRef,
        account: String,
    ) -> Result<Option<CachedChatPreview>> {
        validate_session(&session, &self.computer.id)?;
        let Some(owner) = self.transport.sync_owner().filter(|_| is_hex(&account, 64)) else {
            return Ok(None);
        };
        let authority = self.transfer_epoch();
        let engine = self.clone();
        tokio::task::spawn_blocking(move || {
            let Some(archive) = engine.store.existing_archive()? else {
                return Ok(None);
            };
            let scope = crate::security::fingerprint(&(&engine.computer.id, owner));
            let preview = archive.live_preview(&scope, &session, &account)?;
            Ok(if engine.transfer_current(authority).is_ok() {
                preview
            } else {
                None
            })
        })
        .await
        .map_err(|_| BridgeError::Cancelled)?
    }

    pub(crate) async fn verify_archive_read(
        &self,
        session: &SessionRef,
        account: &str,
    ) -> Result<Option<ArchiveReadAccess>> {
        validate_session(session, &self.computer.id)?;
        let Some((archive, scope)) = self.offline_archive()? else {
            return Ok(None);
        };
        if !is_hex(account, 64) || archive.history_access(&scope, session, account)?.is_none() {
            return Ok(None);
        }
        let authority = self.transfer_epoch();
        let Some(owner) = self.offline_owner(authority.0, authority.1).await? else {
            return Ok(None);
        };
        if crate::security::fingerprint(&(&self.computer.id, &owner)) != scope
            || !self.verify_archive_account(session, account).await?
        {
            return Ok(None);
        }
        self.transfer_current(authority)?;
        archive.history_access(&scope, session, account)
    }

    async fn verify_archive_account(&self, session: &SessionRef, account: &str) -> Result<bool> {
        let snapshot = self.snapshot(session).await?;
        let metadata: Value = serde_json::from_str(&snapshot.metadata)?;
        let wire_account = metadata["draftAccountIdentity"]
            .as_str()
            .or_else(|| metadata["session"]["draftAccountIdentity"].as_str());
        Ok(snapshot.account_identity == account
            && wire_account.is_some_and(|value| is_hex(value, 64)))
    }

    pub(crate) fn archived_history_before(
        &self,
        session: &SessionRef,
        access: &ArchiveReadAccess,
        key: &str,
        version: &str,
    ) -> Result<Option<HistoryPage>> {
        validate_session(session, &self.computer.id)?;
        match self.offline_archive()? {
            Some((archive, scope)) if scope == access.scope => {
                archive.history_before(access, session, key, version)
            }
            _ => Ok(None),
        }
    }

    pub(crate) async fn history_catalog(&self, cursor: &str) -> Result<Option<String>> {
        if !valid_cursor(cursor, false) {
            return Err(invalid_archive());
        }
        let authority = self.transfer_epoch();
        let Some(owner) = self.offline_owner(authority.0, authority.1).await? else {
            return Ok(None);
        };
        let query = if cursor.is_empty() {
            vec![]
        } else {
            vec![("cursor", cursor.into())]
        };
        let catalog = match self.transport.get(CATALOG, &query).await {
            Ok(value) => value,
            Err(BridgeError::Http {
                status: 404 | 501, ..
            }) => return Ok(None),
            Err(error) => return Err(error),
        };
        if !catalog["sessions"].is_array() {
            return Err(invalid_archive());
        }
        self.transfer_current(authority)?;
        self.store.open_archive()?.bind(&self.computer.id, &owner)?;
        Ok(Some(catalog.to_string()))
    }

    pub(crate) async fn history_transfer_usage(&self) -> Result<String> {
        let authority = self.transfer_epoch();
        self.transfer_current(authority)?;
        let value = self.transport.get("/api/session-transfers", &[]).await?;
        self.transfer_current(authority)?;
        if !value["sessions"].is_array() || value["totalBytes"].as_u64().is_none() {
            return Err(invalid_archive());
        }
        Ok(value.to_string())
    }

    pub(crate) async fn prepare_history(
        &self,
        ids: Vec<String>,
        priority: Option<String>,
        read_target: Option<ArchiveReadTarget>,
    ) -> Result<HistoryTransferProgress> {
        let authority = self.transfer_epoch();
        let _lock = self.history_transfer.lock().await;
        self.transfer_current(authority)?;
        if ids.is_empty()
            || ids.len() > 7_000
            || ids.iter().any(|id| !is_hex(id, 64))
            || priority.as_ref().is_some_and(|id| id.len() > 512)
        {
            return Err(BridgeError::Invalid(
                "Select chats from the transfer catalog".into(),
            ));
        }
        let (archive, owner) = self.verified_archive(authority).await?;
        let scope = archive.bind(&self.computer.id, &owner)?;
        archive.name_account(&scope, &self.computer.name)?;
        let existing = archive.task(&scope)?;
        if existing.as_ref().is_some_and(|task| {
            matches!(task.progress.state.as_str(), "paused" | "running")
                || task.progress.state == "preparing" && !task.manifest.is_empty()
        }) {
            return Err(BridgeError::Invalid(
                "A history transfer is already in progress".into(),
            ));
        }
        let read_target = match read_target {
            Some(target)
                if priority.as_deref() == Some(target.session.id.as_str())
                    && is_hex(&target.account, 64)
                    && validate_session(&target.session, &self.computer.id).is_ok()
                    && self
                        .verify_archive_account(&target.session, &target.account)
                        .await
                        .unwrap_or(false) =>
            {
                Some(target)
            }
            _ => None,
        };
        self.transfer_current(authority)?;
        let mut task = Task {
            progress: HistoryTransferProgress {
                state: "preparing".into(),
                title: String::new(),
                error: String::new(),
                pause_reason: String::new(),
                selected_count: ids.len() as u32,
                selection: ids.clone(),
                prepared_count: 0,
                failed_sessions: 0,
                incomplete_sessions: 0,
                expected_bytes: 0,
                processed_bytes: 0,
                downloaded_bytes: 0,
                cleared_items: 0,
            },
            manifest: String::new(),
            requested_at: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap_or_default()
                .as_millis() as i64,
            clear_revision: archive.revision(&scope)?,
            cursor: String::new(),
            index: 0,
            part: 0,
            incomplete: vec![],
            sessions: vec![],
            read_target,
        };
        if !archive.replace_task(&scope, existing.as_ref(), Some(&task))? {
            return Err(BridgeError::Cancelled);
        }
        self.transfer_current(authority)?;
        let mut body = json!({"ids":ids,"batchRecords":true});
        if let Some(priority) = priority {
            body["prioritySession"] = json!(priority);
        }
        let result = self.transport.post(MANIFEST, &[], &body).await;
        let expected = task.clone();
        match result {
            Ok(value) if value["id"].as_str().is_some_and(|id| is_hex(id, 32)) => {
                task.manifest = text(&value, "id");
                task.progress.selected_count = wire_count(&value["sessionCount"]);
            }
            result => {
                task.progress.state = "prepare-error".into();
                task.progress.error = result.err().unwrap_or_else(invalid_archive).to_string();
            }
        }
        archive.replace_task(&scope, Some(&expected), Some(&task))?;
        self.transfer_current(authority)?;
        Ok(task.progress)
    }

    pub(crate) fn history_progress(&self) -> Result<Option<HistoryTransferProgress>> {
        let Some((archive, scope)) = self.offline_archive()? else {
            return Ok(None);
        };
        Ok(archive.task(&scope)?.map(|task| task.progress))
    }

    pub(crate) fn control_history(&self, control: HistoryTransferControl) -> Result<()> {
        let (archive, scope) = self.offline_archive()?.ok_or_else(inactive)?;
        let task = archive.task(&scope)?.ok_or_else(inactive)?;
        let state = task.progress.state.as_str();
        let mut next = task.clone();
        next.progress.state = match (control, state) {
            (HistoryTransferControl::Adjust, "ready") => "selecting",
            (HistoryTransferControl::Start, "ready")
            | (HistoryTransferControl::Resume, "paused") => "running",
            (HistoryTransferControl::Pause, "running") => "paused",
            (HistoryTransferControl::Cancel, "running" | "paused" | "ready" | "preparing") => {
                "cancelled"
            }
            (HistoryTransferControl::Dismiss, "completed" | "cancelled" | "prepare-error") => {
                if !archive.replace_task(&scope, Some(&task), None)? {
                    return Err(BridgeError::Cancelled);
                }
                return Ok(());
            }
            _ => {
                return Err(BridgeError::Invalid(
                    "The transfer changed; refresh and try again".into(),
                ));
            }
        }
        .into();
        next.progress.error.clear();
        next.progress.pause_reason = if next.progress.state == "paused" {
            "manual".into()
        } else {
            String::new()
        };
        if archive.replace_task(&scope, Some(&task), Some(&next))? {
            Ok(())
        } else {
            Err(BridgeError::Cancelled)
        }
    }

    pub(crate) async fn advance_history(
        &self,
        free_bytes: Option<i64>,
    ) -> Result<Option<HistoryTransferProgress>> {
        let authority = self.transfer_epoch();
        let Ok(_lock) = self.history_transfer.try_lock() else {
            return self.history_progress();
        };
        let Some((archive, scope)) = self.offline_archive()? else {
            return Ok(None);
        };
        let Some(saved) = archive.task(&scope)? else {
            return Ok(None);
        };
        if !matches!(saved.progress.state.as_str(), "running" | "preparing") {
            return Ok(Some(saved.progress));
        }
        let Some(owner) = self.offline_owner(authority.0, authority.1).await? else {
            return Ok(Some(saved.progress));
        };
        if crate::security::fingerprint(&(&self.computer.id, &owner)) != scope {
            return Err(inactive());
        }
        let result = self
            .advance_history_task(&archive, &scope, &saved, authority, free_bytes)
            .await;
        if let Err(error) = result {
            if matches!(error, BridgeError::Cancelled) {
                return self.history_progress();
            }
            let mut changed = archive.task(&scope)?.unwrap_or_else(|| saved.clone());
            if matches!(changed.progress.state.as_str(), "preparing" | "running") {
                let previous = changed.clone();
                changed.progress.state = if previous.progress.state == "preparing" {
                    "prepare-error"
                } else {
                    "paused"
                }
                .into();
                changed.progress.error = error.to_string();
                changed.progress.pause_reason = "error".into();
                archive.replace_task(&scope, Some(&previous), Some(&changed))?;
            }
        }
        self.history_progress()
    }

    async fn advance_history_task(
        &self,
        archive: &Archive,
        scope: &str,
        saved: &Task,
        authority: (u64, u64),
        free_bytes: Option<i64>,
    ) -> Result<()> {
        if !is_hex(&saved.manifest, 32) || !valid_cursor(&saved.cursor, true) {
            return Err(invalid_archive());
        }
        let mut query = vec![("id", saved.manifest.clone())];
        if !saved.cursor.is_empty() {
            query.push(("cursor", saved.cursor.clone()));
        }
        let page = self.transport.get(MANIFEST, &query).await?;
        self.transfer_current(authority)?;
        if page["id"] != saved.manifest {
            return Err(invalid_archive());
        }
        if saved.progress.state == "preparing" {
            let mut next = saved.clone();
            next.progress.title = text(&page["summary"], "currentTitle");
            next.progress.selected_count = wire_count(&page["sessionCount"]);
            next.progress.prepared_count = wire_count(&page["summary"]["processed"]);
            match page["status"].as_str() {
                Some("ready") if page["estimate"] == false => {
                    next.progress.state = "ready".into();
                    next.progress.expected_bytes = page["summary"]["textBytes"]
                        .as_i64()
                        .unwrap_or_default()
                        .checked_add(
                            page["summary"]["attachmentBytes"]
                                .as_i64()
                                .unwrap_or_default(),
                        )
                        .filter(|size| *size >= 0)
                        .ok_or_else(invalid_archive)?;
                    next.progress.failed_sessions = wire_count(&page["failedSessions"]);
                    next.incomplete = array(&page, "warnings")
                        .iter()
                        .map(|row| text(row, "cacheSessionId"))
                        .filter(|id| !id.is_empty())
                        .collect();
                    next.progress.incomplete_sessions = next.incomplete.len() as u32;
                }
                Some("preparing") => {}
                _ => {
                    next.progress.state = "prepare-error".into();
                    next.progress.error = text(&page, "error");
                }
            }
            archive.replace_task(scope, Some(saved), Some(&next))?;
            return Ok(());
        }
        if page["status"] != "ready" || page["estimate"] != false {
            return Err(invalid_archive());
        }
        let rows = page["items"].as_array().ok_or_else(invalid_archive)?;
        if let Some(row) = rows.get(saved.index) {
            let item: Item = serde_json::from_value(row.clone())?;
            let session = item.validate(&self.computer.id)?;
            let mut next = saved.clone();
            next.progress.title = item.session.title.chars().take(512).collect();
            if !archive.is_cleared(scope, &item, saved.clear_revision)?
                && !archive.published(scope, &session, &item)?
            {
                for (index, offset) in (0..item.bytes)
                    .step_by(CHUNK_BYTES as usize)
                    .enumerate()
                    .skip(saved.part)
                {
                    self.transfer_current(authority)?;
                    if archive.is_cleared(scope, &item, saved.clear_revision)? {
                        break;
                    }
                    let size = (item.bytes - offset).min(CHUNK_BYTES);
                    if archive.has_chunk(scope, &item.version, index as i64, size)? {
                        continue;
                    }
                    if free_bytes.is_some_and(|available| available < size) {
                        next.progress.state = "paused".into();
                        next.progress.pause_reason = "space".into();
                        next.progress.error = "Not enough space to continue the transfer".into();
                        archive.replace_task(scope, Some(saved), Some(&next))?;
                        return Ok(());
                    }
                    let data = self
                        .history_chunk(&saved.manifest, &item, index, offset, size)
                        .await?;
                    self.transfer_current(authority)?;
                    if !archive.put_chunk(
                        scope,
                        &item,
                        saved.clear_revision,
                        index as i64,
                        &data,
                    )? {
                        break;
                    }
                    next.progress.downloaded_bytes =
                        saved.progress.downloaded_bytes.saturating_add(size);
                    next.part = index + 1;
                    archive.replace_task(scope, Some(saved), Some(&next))?;
                    return Ok(());
                }
            }
            self.transfer_current(authority)?;
            if archive.publish(scope, &session, &item, saved)? {
                if item.kind == "record" && !next.sessions.iter().any(|(seen, _)| seen == &session)
                {
                    next.sessions.push((session, item.cache_session_id));
                }
            } else {
                next.progress.cleared_items = next.progress.cleared_items.saturating_add(1);
            }
            next.progress.processed_bytes =
                next.progress.processed_bytes.saturating_add(item.bytes);
            next.index += 1;
            next.part = 0;
            archive.replace_task(scope, Some(saved), Some(&next))?;
        } else if let Some(cursor) = page["nextCursor"].as_str() {
            if !valid_cursor(cursor, true) || cursor == saved.cursor || cursor.is_empty() {
                return Err(invalid_archive());
            }
            let mut next = saved.clone();
            next.cursor = cursor.into();
            next.index = 0;
            archive.replace_task(scope, Some(saved), Some(&next))?;
        } else {
            let verified_target = match &saved.read_target {
                Some(target)
                    if saved
                        .sessions
                        .iter()
                        .any(|(session, _)| session == &target.session)
                        && self
                            .verify_archive_account(&target.session, &target.account)
                            .await
                            .unwrap_or(false) =>
                {
                    Some(target)
                }
                _ => None,
            };
            self.transfer_current(authority)?;
            archive.finish(scope, saved, verified_target)?;
        }
        Ok(())
    }

    async fn history_chunk(
        &self,
        manifest: &str,
        item: &Item,
        index: usize,
        offset: i64,
        size: i64,
    ) -> Result<Vec<u8>> {
        let base = [("id", manifest.into()), ("item", item.id.clone())];
        let metadata: Chunk;
        let expected = if let Some(chunk) = item.chunks.get(index) {
            chunk
        } else {
            let mut query = base.to_vec();
            query.push(("index", index.to_string()));
            metadata = serde_json::from_value(self.transport.get(CHUNK, &query).await?)?;
            &metadata
        };
        if expected.index != index as i64
            || expected.offset != offset
            || expected.bytes != size
            || !is_hex(&expected.sha256, 64)
        {
            return Err(invalid_archive());
        }
        let mut query = base.to_vec();
        query.extend([("offset", offset.to_string()), ("length", size.to_string())]);
        let response = self
            .transport
            .request(Method::GET, CONTENT, &query, None, "")
            .await?;
        if !response.status().is_success() {
            Transport::decode(response).await?;
            return Err(invalid_archive());
        }
        let header = |key| {
            response
                .headers()
                .get(key)
                .and_then(|value| value.to_str().ok())
        };
        if response.status().as_u16() != 206
            || match header("x-chunk-sha256") {
                Some(digest) => digest != expected.sha256,
                None => self.computer.connection_type != ConnectionType::Relay,
            }
            || header("content-range")
                != Some(format!("bytes {offset}-{}/{}", offset + size - 1, item.bytes).as_str())
            || header("etag") != Some(format!("\"sha256-{}\"", item.version).as_str())
        {
            return Err(invalid_archive());
        }
        let body = Transport::bounded_bytes(response, size as usize).await?;
        if body.len() != size as usize || sha256_hex(&body) != expected.sha256 {
            return Err(invalid_archive());
        }
        Ok(body)
    }
}
