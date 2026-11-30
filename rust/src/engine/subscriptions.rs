use super::*;

const MAX_BACKOFF_SHIFT: u32 = 5;
const BACKOFF_BASE_MILLISECONDS: u64 = 500;

struct Subscription<'a> {
    session: &'a SessionRef,
    id: &'a str,
}

impl Engine {
    pub async fn watch(
        self: &Arc<Self>,
        session: SessionRef,
        id: String,
        mut emit: impl FnMut(GatewayEvent) -> bool + Send,
    ) -> Result<()> {
        validate_session(&session, &self.computer.id)?;
        let token = self.register_subscription(&id);
        let subscription = Subscription {
            session: &session,
            id: &id,
        };
        tokio::select! {
            _ = token.cancelled() => {},
            _ = self.watch_loop(&subscription, &mut emit) => {},
        }
        self.unregister_subscription(&id, &token);
        Ok(())
    }

    pub(super) fn register_subscription(&self, id: &str) -> Arc<CancellationToken> {
        let token = Arc::new(CancellationToken::new());
        let previous = self
            .subscriptions
            .lock()
            .unwrap()
            .insert(id.into(), token.clone());
        if let Some(previous) = previous {
            previous.cancel();
        }
        token
    }

    pub(super) fn unregister_subscription(&self, id: &str, token: &Arc<CancellationToken>) {
        let mut subscriptions = self.subscriptions.lock().unwrap();
        // Cancelling an old stream must not remove its replacement with the same ID.
        if subscriptions
            .get(id)
            .is_some_and(|active| Arc::ptr_eq(active, token))
        {
            subscriptions.remove(id);
        }
    }

    async fn watch_loop(
        self: &Arc<Self>,
        subscription: &Subscription<'_>,
        emit: &mut (impl FnMut(GatewayEvent) -> bool + Send),
    ) {
        let mut failures = 0u32;
        loop {
            let error = match self.read_watch_step(subscription, emit).await {
                Ok(()) => {
                    failures = 0;
                    continue;
                }
                Err(error) => error,
            };
            if matches!(error, BridgeError::Cancelled) {
                break;
            }
            let offline = self.watch_unreachable(&error).await;
            if !report_watch_error(subscription, &error, offline, emit)
                || matches!(
                    error,
                    BridgeError::Protocol(_)
                        | BridgeError::Http {
                            status: 400 | 403 | 404 | 405 | 426 | 501,
                            ..
                        }
                )
            {
                break;
            }
            failures = failures.saturating_add(1);
            let delay = BACKOFF_BASE_MILLISECONDS * (1u64 << failures.min(MAX_BACKOFF_SHIFT));
            tokio::time::sleep(Duration::from_millis(delay)).await;
        }
    }

    async fn watch_unreachable(&self, error: &BridgeError) -> bool {
        match error {
            BridgeError::Network => true,
            BridgeError::Relay(code) => matches!(
                code.as_str(),
                "gateway_offline" | "unavailable" | "reconnecting" | "capacity"
            ),
            BridgeError::Http {
                status: 502 | 503 | 504 | 522 | 523 | 524 | 530,
                ..
            } => {
                match tokio::time::timeout(
                    Duration::from_secs(3),
                    self.transport.get("/api/auth", &[]),
                )
                .await
                {
                    Ok(Ok(value)) => value["online"] == false,
                    Ok(Err(
                        BridgeError::Unauthenticated
                        | BridgeError::Tls
                        | BridgeError::Redirect
                        | BridgeError::Http {
                            status: 401 | 403, ..
                        },
                    )) => false,
                    _ => true,
                }
            }
            _ => false,
        }
    }

    async fn read_watch_step(
        self: &Arc<Self>,
        step: &Subscription<'_>,
        emit: &mut (impl FnMut(GatewayEvent) -> bool + Send),
    ) -> Result<()> {
        if self.computer.connection_type == ConnectionType::Relay {
            let spec = json!({"kind":"session", "provider":step.session.provider.slug(),
                "entry":step.session.entry, "host":step.session.environment, "id":step.session.id})
            .to_string();
            // Subscribe before the first snapshot so changes during the read are retained.
            let mut updates = self.open_updates(&spec).await?;
            loop {
                updates.next(&self.transport).await?;
                let snapshot = self.view_snapshot(step.session).await?;
                if !emit(GatewayEvent {
                    subscription_id: step.id.into(),
                    snapshot: Some(snapshot),
                    authentication_required: false,
                    message: String::new(),
                    offline: false,
                }) {
                    return Err(BridgeError::Cancelled);
                }
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
        }
        let current = self.view_snapshot(step.session).await?;
        let epoch = current.history.epoch.clone();
        let running = current.running;
        let sync_version = serde_json::from_str::<Value>(&current.metadata)
            .ok()
            .and_then(|meta| {
                meta["bridgeSync"]["sourceVersion"]
                    .as_str()
                    .map(str::to_owned)
            });
        if !emit(GatewayEvent {
            subscription_id: step.id.into(),
            snapshot: Some(current),
            authentication_required: false,
            message: String::new(),
            offline: false,
        }) {
            return Err(BridgeError::Cancelled);
        }
        if epoch != adapters::conversation_sync::EPOCH {
            return Err(BridgeError::Protocol(
                "The current conversation sync protocol is required".into(),
            ));
        }
        let version = sync_version
            .ok_or_else(|| BridgeError::Protocol("Missing conversation version".into()))?;
        loop {
            let started = tokio::time::Instant::now();
            let params = if running {
                json!({"ifVersion":version})
            } else {
                json!({"ifVersion":version,"waitMs":8000})
            };
            let changed =
                adapters::conversation_sync::read(&self.transport, step.session, "watch", &params)
                    .await?;
            let minimum = Duration::from_millis(if running {
                500
            } else if changed["waitSupported"] == true {
                250
            } else {
                2400
            });
            tokio::time::sleep(minimum.saturating_sub(started.elapsed())).await;
            if changed["notModified"] != true || changed["version"] != version {
                break;
            }
        }
        Ok(())
    }
}

fn report_watch_error(
    subscription: &Subscription<'_>,
    error: &BridgeError,
    offline: bool,
    emit: &mut (impl FnMut(GatewayEvent) -> bool + Send),
) -> bool {
    let authentication_required = matches!(error, BridgeError::Unauthenticated);
    emit(GatewayEvent {
        subscription_id: subscription.id.into(),
        snapshot: None,
        authentication_required,
        message: error.to_string(),
        offline,
    }) && !authentication_required
}
