//! One VNT session; actual routes and counters come from the shared core.
use super::*;
use std::sync::{
    Mutex, Weak,
    atomic::{AtomicU64, Ordering},
};
#[derive(Default)]
pub(super) struct Links {
    session: Mutex<Option<Weak<session::Session>>>,
    runtime: Mutex<Option<bridge_vnt::Runtime>>,
    epoch: AtomicU64,
}
impl Links {
    pub fn connected(&self) -> bool {
        self.session
            .lock()
            .unwrap()
            .as_ref()
            .and_then(Weak::upgrade)
            .is_some_and(|s| !s.closed.is_cancelled() && !s.quiesce.is_cancelled())
    }
    pub fn register(&self, s: &Arc<session::Session>, runtime: bridge_vnt::Runtime) {
        self.epoch.fetch_add(1, Ordering::AcqRel);
        *self.session.lock().unwrap() = Some(Arc::downgrade(s));
        *self.runtime.lock().unwrap() = Some(runtime);
    }
    pub fn pause(&self, revoke: bool) {
        self.epoch.fetch_add(1, Ordering::AcqRel);
        if let Some(s) = self
            .session
            .lock()
            .unwrap()
            .as_ref()
            .and_then(Weak::upgrade)
        {
            if revoke {
                s.closed.cancel()
            } else {
                s.quiesce.cancel()
            }
        }
        if revoke {
            if let Some(r) = self.runtime.lock().unwrap().take() {
                r.close()
            }
        }
    }
    pub fn snapshot(&self) -> RelayTransportStatus {
        let s = self
            .runtime
            .lock()
            .unwrap()
            .as_ref()
            .map(|r| r.status())
            .unwrap_or_default();
        RelayTransportStatus {
            path: s.path,
            connected: self.connected() && s.connected,
            relay_sent: s.relay_sent,
            relay_received: s.relay_received,
            p2p_sent: s.direct_sent,
            p2p_received: s.direct_received,
        }
    }
}
pub(super) fn check_signal(
    links: Arc<Links>,
    authority: Arc<RwLock<BindingSecrets>>,
    signal: Value,
    status: tokio::sync::watch::Sender<String>,
) {
    let secret = authority.read().unwrap().clone();
    if signal["kind"] != "access_changed"
        || signal["origin"] != secret.connection.origin
        || signal["account_id"] != secret.connection.account_id
        || signal["device_id"] != secret.installation_id
        || (signal["binding_id"] != "" && signal["binding_id"] != secret.connection.binding_id)
    {
        return;
    }
    let epoch = links.epoch.load(Ordering::Acquire);
    tokio::spawn(async move {
        // Only server TLS messages reach this path. A fresh result also prevents
        // a delayed expiry notice from undoing a renewal or local reauthorization.
        let result = api(
            &secret.connection.origin,
            "/v1/mobile/bindings",
            Method::GET,
            None,
            &secret.device_token,
        )
        .await;
        if links.epoch.load(Ordering::Acquire) != epoch
            || authority.read().unwrap().device_token != secret.device_token
        {
            return;
        }
        let denied = match result {
            Ok(value) => {
                value["access"]["version"] == 1
                    && value["access"]["origin"] == secret.connection.origin
                    && value["access"]["account_id"] == secret.connection.account_id
                    && value["access"]["device_id"] == secret.installation_id
                    && value["bindings"].as_array().is_some_and(|rows| {
                        !rows.iter().any(|row| {
                            row["id"] == secret.connection.binding_id
                                && row["access_allowed"] == true
                        })
                    })
            }
            Err(BridgeError::Relay(code)) => matches!(
                code.as_str(),
                "access_denied"
                    | "authentication_required"
                    | "entitlement_required"
                    | "login_required"
            ),
            Err(BridgeError::Http {
                status: 401..=403, ..
            }) => true,
            _ => false,
        };
        if denied {
            links.pause(true);
            if let Some(relay) = links
                .session
                .lock()
                .unwrap()
                .as_ref()
                .and_then(Weak::upgrade)
            {
                relay.closed.cancel();
            }
            status.send_replace("access_denied".into());
        }
    });
}

pub(super) fn watch(
    links: Arc<Links>,
    authority: Arc<RwLock<BindingSecrets>>,
    runtime: bridge_vnt::Runtime,
    status: tokio::sync::watch::Sender<String>,
) {
    let epoch = links.epoch.load(Ordering::Acquire);
    tokio::spawn(async move {
        let stopped = runtime.closed();
        loop {
            if stopped.is_cancelled() || links.epoch.load(Ordering::Acquire) != epoch {
                return;
            }
            let secret = authority.read().unwrap().clone();
            let task = async {
                let mut request = websocket_url(&secret.connection.origin)?
                    .into_client_request()
                    .map_err(|_| invalid())?;
                request.headers_mut().insert(
                    "Authorization",
                    format!("Bearer {}", secret.device_token)
                        .parse()
                        .map_err(|_| invalid())?,
                );
                request.headers_mut().insert(
                    "X-Bridge-Binding",
                    secret
                        .connection
                        .binding_id
                        .parse()
                        .map_err(|_| invalid())?,
                );
                request.headers_mut().insert(
                    "Sec-WebSocket-Protocol",
                    "bridge-control-v1".parse().unwrap(),
                );
                let (mut socket, response) = tls::connect(
                    request,
                    WebSocketConfig::default().max_message_size(Some(4096)),
                )
                .await?;
                if response
                    .headers()
                    .get("Sec-WebSocket-Protocol")
                    .and_then(|v| v.to_str().ok())
                    != Some("bridge-control-v1")
                {
                    return Err(invalid());
                }
                // A successful reconnect triggers the same authoritative check as an event.
                check_signal(
                    links.clone(),
                    authority.clone(),
                    json!({"kind":"access_changed","origin":secret.connection.origin,"account_id":secret.connection.account_id,"device_id":secret.installation_id,"binding_id":secret.connection.binding_id}),
                    status.clone(),
                );
                while let Some(message) = socket.next().await {
                    match message.map_err(|_| BridgeError::Network)? {
                        Message::Text(value) => check_signal(
                            links.clone(),
                            authority.clone(),
                            serde_json::from_str(&value)?,
                            status.clone(),
                        ),
                        Message::Ping(value) => socket
                            .send(Message::Pong(value))
                            .await
                            .map_err(|_| BridgeError::Network)?,
                        Message::Pong(_) => {}
                        _ => return Err(BridgeError::Network),
                    }
                }
                Ok::<_, BridgeError>(())
            };
            let result = tokio::select! {_=stopped.cancelled()=>return,result=task=>result};
            if matches!(result,Err(BridgeError::Relay(ref code)) if matches!(code.as_str(),"access_denied"|"login_required"|"entitlement_required"))
                && links.epoch.load(Ordering::Acquire) == epoch
                && authority.read().unwrap().device_token == secret.device_token
            {
                links.pause(true);
                status.send_replace("access_denied".into());
                return;
            }
            tokio::select! {_=stopped.cancelled()=>return,_=tokio::time::sleep(Duration::from_secs(3))=>{}}
        }
    });
}
