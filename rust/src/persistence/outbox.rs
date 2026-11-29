use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

use super::*;

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub(crate) struct DeliveryOwner {
    pub gateway: String,
    pub identity: String,
    pub namespace: String,
}

pub(crate) struct OfflineDelivery {
    pub id: String,
    pub session: SessionRef,
    pub scope: String,
    pub wire_account: String,
    pub state: String,
    pub body: Value,
}

fn conflict() -> BridgeError {
    BridgeError::Invalid("Draft or offline message changed; try again".into())
}

fn valid_message(body: &Value) -> bool {
    const FIELDS: [&str; 7] = [
        "text",
        "attachments",
        "references",
        "skills",
        "mode",
        "workMode",
        "uiLocale",
    ];
    body.as_object()
        .is_some_and(|fields| fields.keys().all(|field| FIELDS.contains(&field.as_str())))
        && body["mode"] == "send"
        && matches!(body["workMode"].as_str(), Some("default" | "plan"))
        && body["text"].as_str().is_some_and(|text| {
            text.chars().count() <= 100_000
                && (!text.trim().is_empty()
                    || ["attachments", "references"].iter().any(|field| {
                        body[field]
                            .as_array()
                            .is_some_and(|items| !items.is_empty())
                    }))
        })
        && ["attachments", "references", "skills"]
            .iter()
            .all(|field| body[field].is_array())
        && (body["attachments"].as_array().unwrap().len()
            + body["references"].as_array().unwrap().len())
            <= 10
        && body["skills"].as_array().unwrap().len() <= 8
        && matches!(body["uiLocale"].as_str(), Some("zh-CN" | "en-US"))
}

impl Store {
    pub(crate) fn remember_delivery(
        &self,
        scope: &str,
        owner: &DeliveryOwner,
        account: &str,
    ) -> Result<bool> {
        let db = self.db.lock().unwrap();
        let owner = serde_json::to_string(owner)?;
        db.execute(
            "INSERT INTO offline_delivery_profiles(scope,owner,account) VALUES(?1,?2,?3)
             ON CONFLICT(scope) DO UPDATE SET owner=excluded.owner, account=excluded.account
             WHERE NOT EXISTS(SELECT 1 FROM offline_outbox WHERE scope=excluded.scope)",
            params![scope, owner, account],
        )?;
        Ok(db.query_row(
            "SELECT EXISTS(SELECT 1 FROM offline_delivery_profiles WHERE scope=?1 AND owner=?2 AND account=?3)",
            params![scope, owner, account], |row| row.get(0),
        )?)
    }

    pub(crate) fn offline_entries(&self, scope: &str) -> Result<Vec<OfflineMessage>> {
        let db = self.db.lock().unwrap();
        let mut statement = db.prepare(
            "SELECT id,json_extract(body,'$.text'),state,created_at,error,
                    json_array_length(body,'$.attachments')+json_array_length(body,'$.references') FROM offline_outbox
             WHERE scope=?1 ORDER BY position",
        )?;
        Ok(statement
            .query_map([scope], |row| {
                Ok(OfflineMessage {
                    id: row.get(0)?,
                    text: row.get(1)?,
                    state: row.get(2)?,
                    created_at: row.get(3)?,
                    error: row.get(4)?,
                    attachment_count: row.get(5)?,
                })
            })?
            .collect::<std::result::Result<_, _>>()?)
    }

    pub(crate) fn offline_enqueue(
        &self,
        scope: &str,
        expected: &Draft,
        locale: &str,
    ) -> Result<u32> {
        let options: Value = serde_json::from_str(&expected.options)?;
        if !options.is_object() || expected.options.len() > 512_000 {
            return Err(BridgeError::Invalid("Invalid offline message".into()));
        }
        let mut paragraphs = options["quotes"]
            .as_array()
            .into_iter()
            .flatten()
            .map(|quote| {
                quote["text"]
                    .as_str()
                    .unwrap_or_default()
                    .split('\n')
                    .map(|line| format!("> {line}"))
                    .collect::<Vec<_>>()
                    .join("\n")
            })
            .collect::<Vec<_>>();
        if !expected.text.is_empty() {
            paragraphs.push(expected.text.clone());
        }
        let body = json!({
            "text": paragraphs.join("\n\n"),
            "attachments": expected.attachments.iter().map(|attachment| &attachment.id).collect::<Vec<_>>(),
            "references": options.get("references").cloned().unwrap_or_else(|| json!([])),
            "skills": options.get("skills").cloned().unwrap_or_else(|| json!([])),
            "mode": "send", "workMode": options.get("workMode").cloned().unwrap_or_else(|| json!("default")),
            "uiLocale": locale,
        });
        if serde_json::to_vec(&body)?.len() > 500_000
            || !valid_message(&body)
            || expected
                .attachments
                .iter()
                .any(|attachment| uuid::Uuid::parse_str(&attachment.id).is_err())
        {
            return Err(BridgeError::Invalid("Invalid offline message".into()));
        }
        let revision = expected.revision.checked_add(1).ok_or_else(conflict)?;
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let authorized: bool = tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM offline_delivery_profiles WHERE scope=?1)
             AND NOT EXISTS(SELECT 1 FROM operations WHERE scope=?1 AND action='send' AND status='unknown')",
            [scope], |row| row.get(0),
        )?;
        if !authorized {
            return Err(BridgeError::Invalid(
                "Connect and verify the current chat before queuing".into(),
            ));
        }
        let size: u32 = tx.query_row(
            "SELECT count(*) FROM offline_outbox WHERE scope=?1",
            [scope],
            |row| row.get(0),
        )?;
        if size >= 100 {
            return Err(BridgeError::Invalid("Offline outbox is full".into()));
        }
        let count = tx.execute(
            "UPDATE drafts SET text='',attachments='[]',options='{}',revision=?1
             WHERE scope=?2 AND text=?3 AND attachments=?4 AND options=?5 AND revision=?6",
            params![
                revision,
                scope,
                expected.text,
                serde_json::to_string(&expected.attachments)?,
                expected.options,
                expected.revision
            ],
        )?;
        if count != 1 {
            return Err(conflict());
        }
        let at = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis() as i64;
        tx.execute("INSERT INTO offline_outbox(id,scope,body,state,created_at) VALUES(?1,?2,?3,'pending',?4)",
            params![uuid::Uuid::new_v4().to_string(), scope, body.to_string(), at])?;
        tx.commit()?;
        Ok(revision)
    }

    pub(crate) fn offline_change(&self, scope: &str, id: &str, text: Option<&str>) -> Result<()> {
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let record: Option<(String, String)> = tx.query_row(
            "SELECT state,body FROM offline_outbox WHERE scope=?1 AND id=?2 AND state IN ('pending','failed')",
            params![scope,id], |row| Ok((row.get(0)?,row.get(1)?)),
        ).optional()?;
        let (state, raw) = record.ok_or_else(conflict)?;
        if let Some(text) = text {
            let mut body: Value = serde_json::from_str(&raw)?;
            body["text"] = json!(text);
            let encoded = body.to_string();
            if encoded.len() > 512_000 || !valid_message(&body) {
                return Err(BridgeError::Invalid("Invalid offline message".into()));
            }
            let new_id = if state == "failed" {
                uuid::Uuid::new_v4().to_string()
            } else {
                id.to_owned()
            };
            tx.execute("UPDATE offline_outbox SET id=?1,body=?2,state='pending',error='' WHERE scope=?3 AND id=?4",
                params![new_id,encoded,scope,id])?;
        } else {
            tx.execute(
                "DELETE FROM offline_outbox WHERE scope=?1 AND id=?2",
                params![scope, id],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    pub(crate) fn has_offline_outbox(&self, computer: &str) -> Result<bool> {
        Ok(self.db.lock().unwrap().query_row(
            "SELECT EXISTS(SELECT 1 FROM offline_outbox WHERE json_extract(scope,'$[0].computer_id')=?1 AND state!='failed')",
            [computer], |row| row.get(0),
        )?)
    }

    pub(crate) fn offline_deliveries(
        &self,
        computer: &str,
        owner: &DeliveryOwner,
        after: i64,
    ) -> Result<Vec<(i64, OfflineDelivery)>> {
        let db = self.db.lock().unwrap();
        let mut statement = db.prepare(
            "SELECT item.position,item.id,item.scope,profile.account,item.state,item.body
             FROM offline_outbox AS item JOIN offline_delivery_profiles AS profile USING(scope)
             WHERE profile.owner=?1 AND json_extract(item.scope,'$[0].computer_id')=?2
               AND item.state!='failed' AND item.position>?3
               AND item.position=(SELECT min(head.position) FROM offline_outbox AS head WHERE head.scope=item.scope)
             ORDER BY item.position LIMIT 8",
        )?;
        statement
            .query_map(
                params![serde_json::to_string(owner)?, computer, after],
                |row| {
                    Ok((
                        row.get::<_, i64>(0)?,
                        row.get::<_, String>(1)?,
                        row.get::<_, String>(2)?,
                        row.get::<_, String>(3)?,
                        row.get::<_, String>(4)?,
                        row.get::<_, String>(5)?,
                    ))
                },
            )?
            .map(|row| {
                let (position, id, scope, wire_account, state, body) = row?;
                let (session, _): (SessionRef, String) = serde_json::from_str(&scope)?;
                Ok((
                    position,
                    OfflineDelivery {
                        id,
                        session,
                        scope,
                        wire_account,
                        state,
                        body: serde_json::from_str(&body)?,
                    },
                ))
            })
            .collect()
    }

    pub(crate) fn offline_claim(&self, item: &OfflineDelivery) -> Result<bool> {
        Ok(self.db.lock().unwrap().execute(
            "UPDATE offline_outbox SET state='checking' WHERE id=?1 AND state='pending' AND body=?2",
            params![item.id,item.body.to_string()],
        )? == 1)
    }

    pub(crate) fn offline_result(
        &self,
        id: &str,
        status: &str,
        message: Option<&str>,
    ) -> Result<()> {
        let db = self.db.lock().unwrap();
        match status {
            "accepted" | "queued" | "ready" | "sent" | "delivered" => {
                db.execute(
                    "DELETE FROM offline_outbox WHERE id=?1 AND state='checking'",
                    [id],
                )?;
            }
            "retry" => {
                db.execute(
                    "UPDATE offline_outbox SET state='pending' WHERE id=?1 AND state='checking'",
                    [id],
                )?;
            }
            "failed" | "rejected" | "cancelled" | "withdrawn" => {
                db.execute("UPDATE offline_outbox SET state='failed', error=?1 WHERE id=?2 AND state='checking'",
                    params![message.unwrap_or_default(), id])?;
            }
            _ => {}
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn session() -> SessionRef {
        SessionRef {
            computer_id: "computer-one".into(),
            provider: Provider::Codex,
            environment: "local".into(),
            entry: String::new(),
            id: uuid::Uuid::new_v4().to_string(),
        }
    }

    fn owner() -> DeliveryOwner {
        DeliveryOwner {
            gateway: "a".repeat(32),
            identity: "b".repeat(64),
            namespace: "c".repeat(64),
        }
    }

    fn draft(text: &str, revision: u32) -> Draft {
        Draft {
            text: text.into(),
            attachments: vec![],
            revision,
            options: "{}".into(),
        }
    }

    #[test]
    fn additive_upgrade_keeps_existing_draft_and_unknown_send() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let session = session();
        let scope = Store::scope(&session, "local-account").unwrap();
        let existing = draft("still editing", 18);
        let unknown_id = uuid::Uuid::new_v4().to_string();
        {
            let store = Store::open(path).unwrap();
            store.save_draft(&scope, &existing).unwrap();
            store
                .begin(&unknown_id, &scope, "send", &json!({"text":"unconfirmed"}))
                .unwrap();
            store
                .db
                .lock()
                .unwrap()
                .execute_batch("DROP TABLE offline_outbox; DROP TABLE offline_delivery_profiles;")
                .unwrap();
        }
        let store = Store::open(path).unwrap();
        assert!(
            store
                .remember_delivery(&scope, &owner(), "wire-account")
                .unwrap()
        );
        assert!(store.offline_enqueue(&scope, &existing, "en-US").is_err());
        assert_eq!(store.draft(&scope).unwrap().text, existing.text);
        assert_eq!(store.pending(&scope).unwrap()[0].id, unknown_id);
        assert!(store.offline_entries(&scope).unwrap().is_empty());
        store.mark_reviewed(&scope, &unknown_id, true).unwrap();
        let newer = draft("newer draft", 19);
        store.save_draft(&scope, &newer).unwrap();
        assert!(store.offline_enqueue(&scope, &existing, "en-US").is_err());
        assert_eq!(store.draft(&scope).unwrap().text, newer.text);
        assert_eq!(store.offline_enqueue(&scope, &newer, "en-US").unwrap(), 20);
        store.save_draft(&scope, &newer).unwrap();
        assert!(store.draft(&scope).unwrap().text.is_empty());
        assert_eq!(store.offline_entries(&scope).unwrap()[0].text, newer.text);
    }

    #[test]
    fn edits_race_with_claim_and_checking_survives_reopen() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let path = file.path().to_str().unwrap();
        let session = session();
        let scope = Store::scope(&session, "local-account").unwrap();
        let creator = Store::open(path).unwrap();
        let checker = Store::open(path).unwrap();
        let first = draft("first", 1);
        let second = draft("second", 3);
        let mut owner = owner();
        creator
            .remember_delivery(&scope, &owner, "verified-wire")
            .unwrap();
        for entry in [first, second] {
            creator.save_draft(&scope, &entry).unwrap();
            creator.offline_enqueue(&scope, &entry, "en-US").unwrap();
        }
        let head = || {
            checker
                .offline_deliveries(&session.computer_id, &owner, 0)
                .unwrap()
                .pop()
                .unwrap()
                .1
        };
        let stale = head();
        creator
            .offline_change(&scope, &stale.id, Some("edited"))
            .unwrap();
        assert!(!checker.offline_claim(&stale).unwrap());
        let current = head();
        assert!(checker.offline_claim(&current).unwrap());
        assert!(!creator.offline_claim(&current).unwrap());
        assert!(creator.offline_change(&scope, &current.id, None).is_err());
        let replacement = DeliveryOwner {
            identity: "d".repeat(64),
            ..owner.clone()
        };
        assert!(
            !creator
                .remember_delivery(&scope, &replacement, "other-wire")
                .unwrap()
        );
        assert!(
            creator
                .offline_deliveries(&session.computer_id, &replacement, 0)
                .unwrap()
                .is_empty()
        );
        drop(creator);
        drop(checker);
        let reopened = Store::open(path).unwrap();
        reopened
            .offline_result(&current.id, "notFound", None)
            .unwrap();
        let values = reopened.offline_entries(&scope).unwrap();
        assert_eq!(values.len(), 2);
        assert_eq!(values[0].state, "checking");
        assert_eq!(values[1].state, "pending");
        assert_eq!(
            reopened
                .offline_deliveries(&session.computer_id, &owner, 0)
                .unwrap()
                .len(),
            1
        );
        owner.namespace = "different gateway namespace".into();
        assert!(
            reopened
                .offline_deliveries(&session.computer_id, &owner, 0)
                .unwrap()
                .is_empty()
        );
        reopened.remove_computer(&session.computer_id).unwrap();
        assert!(reopened.offline_entries(&scope).unwrap().is_empty());
    }
}
