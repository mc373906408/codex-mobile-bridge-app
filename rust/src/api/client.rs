use std::sync::Arc;

use flutter_rust_bridge::frb;

use super::history_archive::*;
use super::types::*;
use super::workbench::*;
use crate::frb_generated::StreamSink;
use crate::{adapters, engine::Engine, persistence::Store, security};

#[frb(opaque)]
pub struct LocalDatabase {
    store: Arc<Store>,
}

impl LocalDatabase {
    pub async fn open(path: String) -> anyhow::Result<Self> {
        Ok(Self {
            store: Arc::new(Store::open(&path)?),
        })
    }

    pub async fn computers(&self) -> anyhow::Result<Vec<Computer>> {
        Ok(self.store.computers()?)
    }
    pub async fn preferences(&self) -> anyhow::Result<UiPreferences> {
        Ok(self.store.preferences()?)
    }
    pub async fn save_preferences(&self, value: UiPreferences) -> anyhow::Result<()> {
        Ok(self.store.save_preferences(&value)?)
    }
    pub async fn save_computer(&self, computer: Computer) -> anyhow::Result<()> {
        Ok(self.store.save_computer(&computer)?)
    }
    pub async fn remove_computer(&self, id: String) -> anyhow::Result<()> {
        Ok(self.store.remove_computer(&id)?)
    }

    pub async fn unlink_computer(&self, id: String, erase_archive: bool) -> anyhow::Result<()> {
        Ok(self.store.unlink_computer(&id, erase_archive)?)
    }

    pub async fn archive_accounts(
        &self,
        include_partial: bool,
    ) -> anyhow::Result<Vec<LocalArchiveAccount>> {
        match self.store.existing_archive()? {
            Some(archive) => Ok(archive.accounts(include_partial)?),
            None => Ok(vec![]),
        }
    }

    pub async fn open_archive_reader(
        &self,
        account: LocalArchiveAccount,
        device_authenticated: bool,
    ) -> anyhow::Result<LocalArchiveReader> {
        let archive = self
            .store
            .existing_archive()?
            .ok_or(crate::error::BridgeError::Unauthenticated)?;
        let account = archive.check_account(&account, device_authenticated)?;
        Ok(LocalArchiveReader {
            archive,
            account,
            authenticated: device_authenticated,
            closed: false.into(),
        })
    }

    pub async fn clear_retained_archive(
        &self,
        account: LocalArchiveAccount,
        start: i64,
        end: i64,
    ) -> anyhow::Result<HistoryCleanup> {
        let archive = self
            .store
            .existing_archive()?
            .ok_or(crate::error::BridgeError::Unauthenticated)?;
        Ok(archive.clear_account(&account, start, end)?)
    }

    pub async fn retained_question_times(
        &self,
        account: LocalArchiveAccount,
    ) -> anyhow::Result<Vec<i64>> {
        let archive = self
            .store
            .existing_archive()?
            .ok_or(crate::error::BridgeError::Unauthenticated)?;
        Ok(archive.question_times(&account)?)
    }

    pub async fn clear_retained_dates(
        &self,
        account: LocalArchiveAccount,
        ranges: Vec<ArchiveDateRange>,
    ) -> anyhow::Result<HistoryCleanup> {
        let archive = self
            .store
            .existing_archive()?
            .ok_or(crate::error::BridgeError::Unauthenticated)?;
        Ok(archive.clear_ranges(&account.scope, &ranges, Some(&account))?)
    }

    pub async fn suspend_archive(&self, computer: String, status: String) -> anyhow::Result<()> {
        if let Some(archive) = self.store.existing_archive()? {
            archive.set_account_status(&computer, None, &status)?;
        }
        Ok(())
    }

    pub async fn draft(&self, session: SessionRef, account: String) -> anyhow::Result<Draft> {
        Ok(self.store.draft(&Store::scope(&session, &account)?)?)
    }

    pub async fn save_draft(
        &self,
        session: SessionRef,
        account: String,
        draft: Draft,
    ) -> anyhow::Result<()> {
        Ok(self
            .store
            .save_draft(&Store::scope(&session, &account)?, &draft)?)
    }

    pub async fn offline_messages(
        &self,
        session: SessionRef,
        account: String,
    ) -> anyhow::Result<Vec<OfflineMessage>> {
        security::validate_session(&session, &session.computer_id)?;
        Ok(self
            .store
            .offline_entries(&Store::scope(&session, &account)?)?)
    }

    pub async fn enqueue_offline(
        &self,
        session: SessionRef,
        account: String,
        draft: Draft,
        locale: String,
    ) -> anyhow::Result<u32> {
        security::validate_session(&session, &session.computer_id)?;
        Ok(self
            .store
            .offline_enqueue(&Store::scope(&session, &account)?, &draft, &locale)?)
    }

    pub async fn change_offline(
        &self,
        session: SessionRef,
        account: String,
        id: String,
        text: Option<String>,
    ) -> anyhow::Result<()> {
        security::validate_session(&session, &session.computer_id)?;
        Ok(self
            .store
            .offline_change(&Store::scope(&session, &account)?, &id, text.as_deref())?)
    }

    pub async fn pending(
        &self,
        session: SessionRef,
        account: String,
    ) -> anyhow::Result<Vec<PendingOperation>> {
        Ok(self.store.pending(&Store::scope(&session, &account)?)?)
    }

    pub async fn mark_reviewed(
        &self,
        session: SessionRef,
        account: String,
        id: String,
        confirmed: bool,
    ) -> anyhow::Result<()> {
        Ok(self
            .store
            .mark_reviewed(&Store::scope(&session, &account)?, &id, confirmed)?)
    }
}

#[frb(opaque)]
pub struct BridgeClient {
    engine: Arc<Engine>,
}

impl BridgeClient {
    pub async fn open(
        computer: Computer,
        database_path: String,
        platform: String,
        credentials: Option<String>,
    ) -> anyhow::Result<Self> {
        Ok(Self {
            engine: Arc::new(Engine::new(
                computer,
                &database_path,
                &platform,
                credentials.as_deref(),
            )?),
        })
    }

    pub async fn authenticate(&self) -> anyhow::Result<AuthStatus> {
        Ok(self.engine.transport.authenticate().await?)
    }
    pub async fn pending_creations(&self) -> anyhow::Result<Vec<PendingCreation>> {
        if !self.engine.transport.authenticate().await?.authenticated {
            return Err(crate::error::BridgeError::Unauthenticated.into());
        }
        Ok(self
            .engine
            .store
            .pending_creations(&self.engine.computer.id, &self.engine.transport.identity())?)
    }
    pub async fn review_creation(
        &self,
        id: String,
        account: String,
        confirmed: bool,
    ) -> anyhow::Result<()> {
        if !self.engine.transport.authenticate().await?.authenticated {
            return Err(crate::error::BridgeError::Unauthenticated.into());
        }
        if !self
            .engine
            .store
            .pending_creations(&self.engine.computer.id, &self.engine.transport.identity())?
            .iter()
            .any(|row| row.operation.id == id && row.account_identity == account)
        {
            return Err(crate::error::BridgeError::Unauthenticated.into());
        }
        Ok(self
            .engine
            .store
            .review_creation(&self.engine.computer.id, &account, &id, confirmed)?)
    }
    pub async fn login(&self, username: String, password: String) -> anyhow::Result<AuthStatus> {
        Ok(self.engine.transport.login(username, password).await?)
    }
    pub async fn pair(&self, token: String) -> anyhow::Result<AuthStatus> {
        Ok(self.engine.transport.pair(token).await?)
    }
    pub async fn credentials(&self) -> anyhow::Result<Option<String>> {
        Ok(self.engine.transport.export_credentials()?)
    }
    pub async fn relay_pairing_state(
        &self,
        scan: Option<String>,
    ) -> anyhow::Result<RelayPairingState> {
        let relay = self.engine.transport.relay()?;
        Ok(match scan {
            Some(payload) => relay.confirm_pairing_scan(&payload).await?,
            None => relay.pairing_state().await?,
        })
    }
    pub async fn relay_transport_status(&self) -> anyhow::Result<RelayTransportStatus> {
        Ok(self.engine.transport.relay()?.transport_status())
    }
    pub async fn replace_cloud_credentials(&self, credentials: String) -> anyhow::Result<()> {
        self.engine.cancel_offline_delivery();
        Ok(self
            .engine
            .transport
            .relay()?
            .replace_credentials(&credentials)?)
    }
    pub async fn cancel_relay_discovery(&self) {
        if let Ok(relay) = self.engine.transport.relay() {
            relay.cancel_discovery();
        }
    }
    pub async fn watch_connection(&self, sink: StreamSink<String>) -> anyhow::Result<()> {
        let relay = self.engine.transport.relay()?;
        let cancel = relay.connection_observer();
        let mut status = relay.connection_status();
        loop {
            let state = status.borrow_and_update().clone();
            let suspended = if crate::engine::history_archive::archive_access_denied(&state) {
                self.engine.suspend_archive(if state == "access_denied" {
                    "revoked"
                } else {
                    "unknownRejected"
                })
            } else {
                Ok(())
            };
            if sink.add(state.clone()).is_err() {
                return Ok(());
            }
            suspended?;
            if state == "paused" {
                return Ok(());
            }
            if matches!(
                state.as_str(),
                "reconnecting" | "disconnected" | "gateway_offline" | "capacity" | "unavailable"
            ) {
                // Shared Rust handshake/backoff, followed by fresh authentication.
                // Only this idempotent read is retried, never an application write.
                tokio::select! { _ = cancel.cancelled() => return Ok(()), _ = self.engine.transport.authenticate() => {} }
                continue;
            }
            if tokio::select! { _ = cancel.cancelled() => return Ok(()), value = status.changed() => value }.is_err() {
                return Ok(());
            }
        }
    }
    pub async fn cancel_connection_watch(&self) {
        if let Ok(relay) = self.engine.transport.relay() {
            relay.cancel_connection_observer();
        }
    }
    pub async fn preview_credentials(&self) -> anyhow::Result<String> {
        Ok(self.engine.transport.relay()?.preview_credentials()?)
    }
    pub async fn register_cloud_push(
        &self,
        platform: String,
        app_id: String,
        token: String,
        enabled: bool,
        consent: bool,
    ) -> anyhow::Result<()> {
        Ok(self
            .engine
            .transport
            .relay()?
            .endpoint(platform, app_id, token, enabled, consent)
            .await?)
    }
    pub async fn acknowledge_cloud_push(&self, ids: Vec<String>) -> anyhow::Result<()> {
        Ok(self.engine.transport.relay()?.acknowledge(ids).await?)
    }
    pub async fn logout(&self) -> anyhow::Result<()> {
        self.engine.pause();
        let suspended = self.engine.suspend_archive("loggedOut");
        if let Ok(relay) = self.engine.transport.relay() {
            relay.revoke().await;
        }
        let result = self.engine.transport.logout().await;
        suspended?;
        Ok(result?)
    }
    pub async fn clients(&self) -> anyhow::Result<Vec<ClientInfo>> {
        Ok(self.engine.clients().await?)
    }

    pub async fn sessions(
        &self,
        provider: Provider,
        query: String,
        offset: u32,
    ) -> anyhow::Result<SessionPage> {
        Ok(adapters::sessions(
            &self.engine.transport,
            &self.engine.computer.id,
            provider,
            &query,
            offset,
        )
        .await?)
    }
    pub async fn sessions_for_entry(
        &self,
        provider: Provider,
        entry: String,
        query: String,
        offset: u32,
        source: String,
        archived: bool,
        group_by_project: Option<bool>,
    ) -> anyhow::Result<SessionPage> {
        Ok(self
            .engine
            .sessions_for_entry(
                provider,
                &entry,
                &query,
                offset,
                &source,
                archived,
                group_by_project.unwrap_or(false),
            )
            .await?)
    }
    pub async fn projects_for_entry(
        &self,
        provider: Provider,
        entry: String,
        environment: String,
    ) -> anyhow::Result<Vec<ProjectOption>> {
        Ok(self
            .engine
            .projects_for_entry(provider, &entry, &environment)
            .await?)
    }
    pub async fn session_resource(
        &self,
        session: SessionRef,
        resource: SessionResource,
        parameters: String,
    ) -> anyhow::Result<String> {
        Ok(self
            .engine
            .session_resource(&session, resource, &parameters)
            .await?)
    }
    pub async fn session_command(
        &self,
        session: SessionRef,
        account: String,
        token: String,
        id: String,
        command: SessionCommand,
        parameters: String,
    ) -> anyhow::Result<BusinessReply> {
        Ok(self
            .engine
            .session_command(&session, &account, &token, &id, command, &parameters)
            .await?)
    }
    pub async fn gateway_resource(
        &self,
        provider: Provider,
        entry: String,
        resource: GatewayResource,
        parameters: String,
    ) -> anyhow::Result<GatewayState> {
        Ok(self
            .engine
            .gateway_resource(provider, &entry, resource, &parameters)
            .await?)
    }
    pub async fn gateway_command(
        &self,
        provider: Provider,
        entry: String,
        identity: String,
        id: String,
        command: GatewayCommand,
        parameters: String,
    ) -> anyhow::Result<BusinessReply> {
        Ok(self
            .engine
            .gateway_command(provider, &entry, &identity, &id, command, &parameters)
            .await?)
    }
    pub async fn download_chunk(
        &self,
        session: SessionRef,
        account: String,
        path: String,
        archive: bool,
        offset: i64,
        etag: String,
    ) -> anyhow::Result<DownloadChunk> {
        Ok(self
            .engine
            .download_chunk(
                &session,
                &account,
                (&path, false, false),
                archive,
                offset,
                &etag,
            )
            .await?)
    }
    pub async fn download_host_chunk(
        &self,
        session: SessionRef,
        account: String,
        path: String,
        archive: bool,
        offset: i64,
        etag: String,
    ) -> anyhow::Result<DownloadChunk> {
        Ok(self
            .engine
            .download_chunk(
                &session,
                &account,
                (&path, true, false),
                archive,
                offset,
                &etag,
            )
            .await?)
    }
    pub async fn preview_file_chunk(
        &self,
        session: SessionRef,
        account: String,
        path: String,
        host_scope: bool,
        offset: i64,
        etag: String,
    ) -> anyhow::Result<DownloadChunk> {
        Ok(self
            .engine
            .download_chunk(
                &session,
                &account,
                (&path, host_scope, true),
                false,
                offset,
                &etag,
            )
            .await?)
    }
    pub async fn snapshot(&self, session: SessionRef) -> anyhow::Result<SessionSnapshot> {
        Ok(self.engine.view_snapshot(&session).await?)
    }

    pub async fn cached_chat_preview(
        &self,
        session: SessionRef,
        account: String,
    ) -> anyhow::Result<Option<CachedChatPreview>> {
        Ok(self.engine.cached_chat_preview(session, account).await?)
    }
    pub async fn verify_offline_delivery(
        &self,
        session: SessionRef,
        account: String,
    ) -> anyhow::Result<bool> {
        Ok(self
            .engine
            .verify_offline_delivery(&session, &account)
            .await?)
    }
    pub async fn flush_offline_delivery(&self) -> anyhow::Result<bool> {
        Ok(self.engine.flush_offline_delivery().await?)
    }
    pub async fn cancel_offline_delivery(&self) {
        self.engine.cancel_offline_delivery();
    }

    pub async fn history_catalog(&self, cursor: String) -> anyhow::Result<Option<String>> {
        Ok(self.engine.history_catalog(&cursor).await?)
    }

    pub async fn history_transfer_usage(&self) -> anyhow::Result<String> {
        Ok(self.engine.history_transfer_usage().await?)
    }

    pub async fn prepare_history(
        &self,
        ids: Vec<String>,
        priority: Option<String>,
        read_target: Option<ArchiveReadTarget>,
    ) -> anyhow::Result<HistoryTransferProgress> {
        Ok(self
            .engine
            .prepare_history(ids, priority, read_target)
            .await?)
    }

    pub async fn history_progress(&self) -> anyhow::Result<Option<HistoryTransferProgress>> {
        Ok(self.engine.history_progress()?)
    }

    pub async fn control_history(&self, control: HistoryTransferControl) -> anyhow::Result<()> {
        Ok(self.engine.control_history(control)?)
    }

    pub async fn advance_history(
        &self,
        free_bytes: Option<i64>,
    ) -> anyhow::Result<Option<HistoryTransferProgress>> {
        Ok(self.engine.advance_history(free_bytes).await?)
    }

    pub async fn offline_inspections(
        &self,
        session: SessionRef,
        account: String,
    ) -> anyhow::Result<String> {
        security::validate_session(&session, &self.engine.computer.id)?;
        match self.engine.offline_archive()? {
            Some((archive, scope)) => Ok(archive.inspections(
                &scope,
                &session,
                if account.is_empty() {
                    None
                } else {
                    Some(&account)
                },
            )?),
            None => Ok("{}".into()),
        }
    }

    pub async fn offline_chats(&self) -> anyhow::Result<Vec<ArchivedChat>> {
        match self.engine.offline_archive()? {
            Some((archive, scope)) => Ok(archive.chats(&scope)?),
            None => Ok(vec![]),
        }
    }

    pub async fn verify_archive_read(
        &self,
        session: SessionRef,
        account: String,
    ) -> anyhow::Result<Option<ArchiveReadAccess>> {
        Ok(self.engine.verify_archive_read(&session, &account).await?)
    }

    pub async fn archived_history_before(
        &self,
        session: SessionRef,
        access: ArchiveReadAccess,
        key: String,
        version: String,
    ) -> anyhow::Result<Option<HistoryPage>> {
        Ok(self
            .engine
            .archived_history_before(&session, &access, &key, &version)?)
    }

    pub async fn offline_history(
        &self,
        session: SessionRef,
        offset: u32,
    ) -> anyhow::Result<HistoryPage> {
        security::validate_session(&session, &self.engine.computer.id)?;
        let (archive, scope) = self
            .engine
            .offline_archive()?
            .ok_or(crate::error::BridgeError::Unauthenticated)?;
        Ok(archive.history(&scope, &session, offset)?)
    }

    pub async fn offline_attachment(
        &self,
        session: SessionRef,
        version: String,
        offset: i64,
        access: Option<ArchiveReadAccess>,
        record_key: Option<String>,
    ) -> anyhow::Result<DownloadChunk> {
        security::validate_session(&session, &self.engine.computer.id)?;
        let (archive, scope) = self
            .engine
            .offline_archive()?
            .ok_or(crate::error::BridgeError::Unauthenticated)?;
        Ok(archive.attachment(
            &scope,
            &session,
            &version,
            offset,
            access.as_ref(),
            record_key.as_deref(),
        )?)
    }

    pub async fn clear_offline_history(
        &self,
        start: i64,
        end: i64,
    ) -> anyhow::Result<HistoryCleanup> {
        let (archive, scope) = self
            .engine
            .offline_archive()?
            .ok_or(crate::error::BridgeError::Unauthenticated)?;
        Ok(archive.clear(&scope, start, end)?)
    }
    pub async fn upload_workspace(
        &self,
        session: SessionRef,
        account: String,
        id: String,
        path: String,
        bytes: Vec<u8>,
        host_scope: bool,
    ) -> anyhow::Result<BusinessReply> {
        Ok(self
            .engine
            .upload_workspace(&session, &account, &id, (&path, host_scope), bytes)
            .await?)
    }
    pub async fn history(
        &self,
        session: SessionRef,
        before: String,
    ) -> anyhow::Result<HistoryPage> {
        Ok(self.engine.view_history(&session, &before).await?)
    }

    pub async fn send(
        &self,
        session: SessionRef,
        token: String,
        id: String,
        text: String,
        attachments: Vec<String>,
        steer: bool,
    ) -> anyhow::Result<OperationOutcome> {
        Ok(self
            .engine
            .send(&session, &token, &id, text, attachments, steer)
            .await?)
    }
    pub async fn stop(
        &self,
        session: SessionRef,
        token: String,
        id: String,
    ) -> anyhow::Result<OperationOutcome> {
        Ok(self.engine.stop(&session, &token, &id).await?)
    }
    pub async fn resume(
        &self,
        session: SessionRef,
        token: String,
        id: String,
    ) -> anyhow::Result<OperationOutcome> {
        Ok(self.engine.resume(&session, &token, &id).await?)
    }
    pub async fn respond(
        &self,
        session: SessionRef,
        token: String,
        id: String,
        request_id: String,
        accept: bool,
        answers: Vec<QuestionAnswer>,
    ) -> anyhow::Result<OperationOutcome> {
        Ok(self
            .engine
            .respond(&session, &token, &id, &request_id, accept, answers)
            .await?)
    }
    pub async fn models(&self, session: SessionRef) -> anyhow::Result<Vec<ModelOption>> {
        security::validate_session(&session, &self.engine.computer.id)?;
        Ok(adapters::catalog(&self.engine.transport, &session).await?)
    }
    pub async fn settings(
        &self,
        session: SessionRef,
        token: String,
        id: String,
        model: String,
        effort: String,
    ) -> anyhow::Result<OperationOutcome> {
        Ok(self
            .engine
            .settings(&session, &token, &id, model, effort)
            .await?)
    }
    pub async fn projects(
        &self,
        provider: Provider,
        environment: String,
    ) -> anyhow::Result<Vec<ProjectOption>> {
        Ok(adapters::projects(&self.engine.transport, provider, &environment).await?)
    }
    pub async fn create(
        &self,
        project: ProjectOption,
        title: String,
        text: String,
        id: String,
    ) -> anyhow::Result<OperationOutcome> {
        Ok(self.engine.create(project, title, text, &id).await?)
    }
    pub async fn create_with_options(
        &self,
        project: ProjectOption,
        title: String,
        text: String,
        id: String,
        options: String,
    ) -> anyhow::Result<OperationOutcome> {
        Ok(self
            .engine
            .create_with_options(project, title, text, &id, &options)
            .await?)
    }
    pub async fn upload(
        &self,
        session: SessionRef,
        token: String,
        id: String,
        name: String,
        bytes: Vec<u8>,
    ) -> anyhow::Result<Attachment> {
        Ok(self
            .engine
            .upload(&session, &token, &id, name, bytes)
            .await?)
    }
    pub async fn image(
        &self,
        session: SessionRef,
        attachment: Attachment,
        thumbnail: bool,
    ) -> anyhow::Result<AttachmentImageData> {
        Ok(self.engine.image(&session, &attachment, thumbnail).await?)
    }
    pub async fn inbox(&self) -> anyhow::Result<Vec<InboxEntry>> {
        Ok(self.engine.inbox().await?)
    }

    pub async fn notification_events(&self) -> anyhow::Result<NotificationBatch> {
        Ok(self.engine.notification_events().await?)
    }

    pub async fn notification_feed(&self) -> anyhow::Result<NotificationFeed> {
        Ok(self.engine.notification_feed().await?)
    }

    pub async fn watch_session(
        &self,
        session: SessionRef,
        subscription_id: String,
        sink: StreamSink<GatewayEvent>,
    ) -> anyhow::Result<()> {
        Ok(self
            .engine
            .watch(session, subscription_id, move |event| {
                sink.add(event).is_ok()
            })
            .await?)
    }
    pub async fn watch_updates(
        &self,
        spec: String,
        subscription_id: String,
        sink: StreamSink<String>,
    ) -> anyhow::Result<()> {
        Ok(self
            .engine
            .watch_updates(spec, subscription_id, move |event| sink.add(event).is_ok())
            .await?)
    }
    pub async fn cancel_watch(&self, subscription_id: String) {
        self.engine.cancel(&subscription_id);
    }
    pub async fn pause(&self) {
        self.engine.pause();
        if let Ok(relay) = self.engine.transport.relay() {
            relay.cancel_discovery();
            relay.pause().await;
        }
    }
}

#[frb(sync)]
pub fn new_id() -> String {
    uuid::Uuid::new_v4().to_string()
}

pub fn parse_connection(value: String) -> anyhow::Result<ConnectionInput> {
    Ok(security::parse_connection(value)?)
}

#[frb(init)]
pub fn init_app() {
    flutter_rust_bridge::setup_default_user_utils();
}
