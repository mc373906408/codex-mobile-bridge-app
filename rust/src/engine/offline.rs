use crate::persistence::{DeliveryOwner, OfflineDelivery};

use super::*;

type DeliveryRoute = (String, Vec<(&'static str, String)>);

use crate::archive::is_hex;

fn delivery_route(
    session: &SessionRef,
    id: &str,
    account: &str,
    owner: &DeliveryOwner,
) -> DeliveryRoute {
    let (path, mut query) = adapters::route(session, "delivery");
    query.extend([
        ("id", id.into()),
        ("account", account.into()),
        ("gatewayId", owner.gateway.clone()),
    ]);
    (path, query)
}

fn proof_status<'a>(proof: &'a Value, account: &str) -> Option<&'a str> {
    if proof["deliveryVersion"] == 1 && proof["account"] == account {
        proof["status"].as_str()
    } else {
        None
    }
}

impl Engine {
    pub(super) fn offline_current(&self, generation: u64, epoch: u64) -> bool {
        self.offline_generation.load(Ordering::Acquire) == generation
            && self.transport.authentication_epoch() == epoch
            && self.transport.status().authenticated
    }

    pub(super) async fn offline_owner(
        &self,
        generation: u64,
        epoch: u64,
    ) -> Result<Option<DeliveryOwner>> {
        if !self.offline_current(generation, epoch) {
            return Ok(None);
        }
        let auth = self.transport.get("/api/auth", &[]).await?;
        if !self.offline_current(generation, epoch) {
            return Ok(None);
        }
        Ok(Transport::verified_sync_owner(
            &auth,
            &self.transport.identity(),
        ))
    }

    pub(crate) async fn verify_offline_delivery(
        &self,
        session: &SessionRef,
        account: &str,
    ) -> Result<bool> {
        let generation = self.offline_generation.load(Ordering::Acquire);
        let epoch = self.transport.authentication_epoch();
        let snapshot = self.snapshot(session).await?;
        if snapshot.account_identity != account || !snapshot.capabilities.send {
            return Ok(false);
        }
        let metadata: Value = serde_json::from_str(&snapshot.metadata)?;
        let wire_account = metadata["draftAccountIdentity"]
            .as_str()
            .or_else(|| metadata["session"]["draftAccountIdentity"].as_str())
            .unwrap_or_default();
        if !is_hex(&wire_account, 64) {
            return Ok(false);
        }
        let Some(owner) = self.offline_owner(generation, epoch).await? else {
            return Ok(false);
        };
        let id = uuid::Uuid::new_v4().to_string();
        let (path, query) = delivery_route(session, &id, wire_account, &owner);
        let proof = match self.transport.get(&path, &query).await {
            Ok(value) => value,
            Err(BridgeError::Http {
                status: 404 | 409 | 501,
                ..
            }) => return Ok(false),
            Err(error) => return Err(error),
        };
        if !self.offline_current(generation, epoch)
            || proof_status(&proof, wire_account) != Some("notFound")
        {
            return Ok(false);
        }
        self.store
            .remember_delivery(&Store::scope(session, account)?, &owner, wire_account)
    }

    pub(crate) async fn flush_offline_delivery(&self) -> Result<bool> {
        let generation = self.offline_generation.load(Ordering::Acquire);
        let epoch = self.transport.authentication_epoch();
        if !self.store.has_offline_outbox(&self.computer.id)? {
            return Ok(false);
        }
        let Ok(_guard) = self.offline_delivery.try_lock() else {
            return Ok(true);
        };
        let Some(owner) = self.offline_owner(generation, epoch).await? else {
            return Ok(true);
        };
        let mut after = 0;
        loop {
            let batch = self
                .store
                .offline_deliveries(&self.computer.id, &owner, after)?;
            if batch.is_empty() {
                break;
            }
            for (position, item) in batch {
                if !self.offline_current(generation, epoch) {
                    return Ok(true);
                }
                after = position;
                self.flush_offline_message(item, &owner, generation, epoch)
                    .await?;
            }
        }
        self.store.has_offline_outbox(&self.computer.id)
    }

    async fn flush_offline_message(
        &self,
        item: OfflineDelivery,
        owner: &DeliveryOwner,
        generation: u64,
        epoch: u64,
    ) -> Result<()> {
        validate_session(&item.session, &self.computer.id)?;
        let (path, query) = delivery_route(&item.session, &item.id, &item.wire_account, owner);
        let proof = match self.transport.get(&path, &query).await {
            Ok(value) => value,
            Err(BridgeError::Http {
                status: 404 | 409 | 501,
                ..
            }) => return Ok(()),
            Err(error) => return Err(error),
        };
        let Some(status) =
            proof_status(&proof, &item.wire_account).filter(|status| *status != "retry")
        else {
            return Ok(());
        };
        if !self.offline_current(generation, epoch) {
            return Ok(());
        }
        if item.state == "checking" {
            return self.store.offline_result(&item.id, status, None);
        }
        if status != "notFound" {
            if self.store.offline_claim(&item)? {
                self.store.offline_result(&item.id, status, None)?;
            }
            return Ok(());
        }
        let Ok(_guard) = self.writes.try_lock() else {
            return Ok(());
        };
        if proof["ready"] != true
            || self
                .store
                .pending(&item.scope)?
                .iter()
                .any(|operation| operation.action == "send")
            || !self.store.offline_claim(&item)?
        {
            return Ok(());
        }
        if !self.offline_current(generation, epoch) {
            return self.store.offline_result(&item.id, "retry", None);
        }
        let mut body = item.body;
        body["id"] = json!(item.id);
        body["sessionId"] = json!(item.session.id);
        if item.session.provider != Provider::Codex
            && let Some(skills) = body.as_object_mut().unwrap().remove("skills")
        {
            body["plugins"] = skills;
        }
        match self.transport.post(&path, &query, &body).await {
            Ok(value) if value["id"] == item.id => {
                let status = value["status"].as_str().unwrap_or_default();
                if status != "retry" {
                    self.store.offline_result(&item.id, status, None)?;
                }
            }
            Err(BridgeError::Http {
                status: 409,
                code,
                message,
            }) if code == "offline_delivery_wait" || code == "offline_delivery_rejected" => {
                self.store.offline_result(
                    &item.id,
                    if code == "offline_delivery_wait" {
                        "retry"
                    } else {
                        "failed"
                    },
                    Some(&message),
                )?;
            }
            _ => {}
        }
        Ok(())
    }
}
