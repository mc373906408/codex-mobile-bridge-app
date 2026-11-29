use super::*;
use serde_json::Value;

impl Store {
    pub(crate) fn reconcile_queue_edits(
        &self,
        scope: &str,
        gateway: &str,
        snapshot: &Value,
    ) -> Result<()> {
        if gateway.is_empty() {
            return Ok(());
        }
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let pending: Vec<(String, String, String)> = {
            let mut statement = tx.prepare(
                "SELECT o.id,i.body,o.action FROM operations o
                 JOIN operation_intents i ON i.id=o.id
                 JOIN operation_authority a ON a.id=o.id
                 WHERE o.scope=?1 AND o.action IN ('message-management','send')
                   AND o.status='unknown' AND a.gateway_identity=?2",
            )?;
            statement
                .query_map(params![scope, gateway], |row| {
                    Ok((row.get(0)?, row.get(1)?, row.get(2)?))
                })?
                .collect::<std::result::Result<_, _>>()?
        };
        for (id, raw, action) in pending {
            let body: Value = serde_json::from_str(&raw)?;
            if action == "send" {
                let known = snapshot["receipts"].as_array().is_some_and(|rows| {
                    rows.iter().any(|row| {
                        row["id"] == id
                            && matches!(
                                row["status"].as_str(),
                                Some("accepted" | "queued" | "cancelled" | "ignored")
                            )
                            && (row.get("account").is_none()
                                || row["account"] == snapshot["draftAccountIdentity"])
                            && (row.get("body").is_none() || row["body"] == body)
                    })
                });
                if known {
                    resolve(&tx, &id)?;
                }
                continue;
            }
            if body["action"] != "edit"
                || body["id"].as_str().is_none()
                || body["editId"].as_str().is_none()
                || body["text"].as_str().is_none()
                || body["expectedAccount"].as_str().is_none_or(str::is_empty)
                || snapshot["draftAccountIdentity"] != body["expectedAccount"]
            {
                continue;
            }
            let applied = snapshot["queue"].as_array().is_some_and(|rows| {
                rows.iter().any(|row| {
                    row["id"] == body["id"]
                        && row["editId"] == body["editId"]
                        && row["text"] == body["text"]
                })
            }) || snapshot["receipts"].as_array().is_some_and(|rows| {
                rows.iter().any(|row| {
                    row["id"] == body["id"]
                        && row["edit"]["status"] == "applied"
                        && row["edit"]["id"] == body["editId"]
                        && row["edit"]["text"] == body["text"]
                })
            });
            if !applied {
                continue;
            }
            resolve(&tx, &id)?;
        }
        tx.commit()?;
        Ok(())
    }
}

fn resolve(tx: &rusqlite::Transaction<'_>, id: &str) -> Result<()> {
    let outcome = OperationOutcome {
        id: id.into(),
        kind: OutcomeKind::Accepted,
        message: String::new(),
        created_session: None,
    };
    tx.execute("UPDATE operations SET status='accepted',message='',result=?1 WHERE id=?2 AND status='unknown'",
        params![serde_json::to_string(&outcome)?, id])?;
    tx.execute("DELETE FROM operation_intents WHERE id=?1", [id])?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn queue_edit_receipt_requires_exact_scope_identity_attempt_and_text() {
        let store = Store::open(":memory:").unwrap();
        let id = uuid::Uuid::new_v4().to_string();
        let body = json!({"action":"edit", "id":"source", "editId":"attempt", "text":"kept", "expectedAccount":"account"});
        store
            .begin_authorized(&id, "scope", "message-management", &body, "gateway")
            .unwrap();
        let value = json!({"draftAccountIdentity":"account", "queue":[{"id":"source","editId":"attempt","text":"kept"}]});
        store
            .reconcile_queue_edits("other", "gateway", &value)
            .unwrap();
        store
            .reconcile_queue_edits("scope", "other", &value)
            .unwrap();
        for mismatch in [
            json!({"draftAccountIdentity":"other", "queue":value["queue"]}),
            json!({"draftAccountIdentity":"account", "queue":[{"id":"source","editId":"different","text":"kept"}]}),
            json!({"draftAccountIdentity":"account", "queue":[{"id":"source","editId":"attempt","text":"changed"}]}),
            json!({"draftAccountIdentity":"account", "queue":[]}),
        ] {
            store
                .reconcile_queue_edits("scope", "gateway", &mismatch)
                .unwrap();
        }
        assert_eq!(store.pending("scope").unwrap().len(), 1);
        store
            .reconcile_queue_edits("scope", "gateway", &value)
            .unwrap();
        assert!(store.pending("scope").unwrap().is_empty());
        assert_eq!(
            store
                .begin_authorized(&id, "scope", "message-management", &body, "gateway")
                .unwrap()
                .unwrap()
                .kind,
            OutcomeKind::Accepted
        );
    }

    #[test]
    fn send_receipt_resolves_only_a_positive_same_scope_record() {
        let store = Store::open(":memory:").unwrap();
        let id = uuid::Uuid::new_v4().to_string();
        let body = json!({"id":id,"text":"original send"});
        store
            .begin_authorized(&id, "scope", "send", &body, "gateway")
            .unwrap();
        for status in ["unknown", "notFound", "failed"] {
            store
                .reconcile_queue_edits(
                    "scope",
                    "gateway",
                    &json!({"receipts":[{"id":id,"status":status}]}),
                )
                .unwrap();
            assert_eq!(store.pending("scope").unwrap().len(), 1);
        }
        let proof =
            json!({"draftAccountIdentity":"account","receipts":[{"id":id,"status":"queued"}]});
        store
            .reconcile_queue_edits("other", "gateway", &proof)
            .unwrap();
        store
            .reconcile_queue_edits("scope", "other", &proof)
            .unwrap();
        assert_eq!(store.pending("scope").unwrap().len(), 1);
        store
            .reconcile_queue_edits("scope", "gateway", &proof)
            .unwrap();
        assert!(store.pending("scope").unwrap().is_empty());
        assert_eq!(
            store
                .begin_authorized(&id, "scope", "send", &body, "gateway")
                .unwrap()
                .unwrap()
                .kind,
            OutcomeKind::Accepted
        );
    }

    #[test]
    fn operation_display_and_receipt_survive_reopening_without_using_the_draft() {
        let root = tempfile::tempdir().unwrap();
        let path = root.path().join("state.sqlite");
        let id = uuid::Uuid::new_v4().to_string();
        let body = json!({"action":"edit", "id":"source", "editId":"attempt", "text":"original", "expectedAccount":"account"});
        {
            let store = Store::open(path.to_str().unwrap()).unwrap();
            store
                .begin_authorized(&id, "scope", "message-management", &body, "gateway")
                .unwrap();
        }
        let store = Store::open(path.to_str().unwrap()).unwrap();
        let pending = store.pending("scope").unwrap();
        assert_eq!(
            serde_json::from_str::<Value>(&pending[0].display).unwrap()["text"],
            "original"
        );
        assert!(store.pending("another account").unwrap().is_empty());
        store.reconcile_queue_edits("scope", "gateway", &json!({
            "draftAccountIdentity":"account", "receipts":[{"id":"source","edit":{"id":"attempt","text":"original","status":"applied"}}]
        })).unwrap();
        assert!(store.pending("scope").unwrap().is_empty());
    }
}
