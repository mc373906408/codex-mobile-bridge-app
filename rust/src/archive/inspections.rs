use super::*;

pub(super) fn schema(db: &Connection) -> Result<()> {
    db.execute_batch("CREATE TABLE IF NOT EXISTS inspection_accounts(scope TEXT NOT NULL REFERENCES authorities(scope) ON DELETE CASCADE,session TEXT NOT NULL,account TEXT NOT NULL,observed INTEGER NOT NULL,PRIMARY KEY(scope,session));
        CREATE TABLE IF NOT EXISTS inspections(scope TEXT NOT NULL,session TEXT NOT NULL,kind TEXT NOT NULL,observed INTEGER NOT NULL,synced INTEGER NOT NULL,data TEXT NOT NULL,PRIMARY KEY(scope,session,kind),FOREIGN KEY(scope,session) REFERENCES inspection_accounts(scope,session) ON DELETE CASCADE);")?;
    Ok(())
}

fn fields(value: &Value, keys: &[&str]) -> Value {
    Value::Object(
        keys.iter()
            .filter_map(|key| value.get(*key).map(|v| ((*key).into(), v.clone())))
            .collect(),
    )
}

fn project(kind: &str, value: &Value) -> Option<(Value, Value)> {
    match kind {
        "usage"
            if value["contextUsage"].is_object()
                || value["lastPromptContextUsage"].is_object()
                || value["contextUsageStatus"] == "unsupported" =>
        {
            let stamp = value["contextUsage"]
                .get("updatedAt")
                .or_else(|| value["lastPromptContextUsage"].get("updatedAt"))
                .cloned()
                .unwrap_or_default();
            Some((
                fields(
                    value,
                    &[
                        "contextUsage",
                        "contextUsageStatus",
                        "lastPromptContextUsage",
                    ],
                ),
                stamp,
            ))
        }
        "models"
            if value["models"].is_array()
                && (value["modelError"].is_null()
                    || value["modelError"] == ""
                    || value["modelError"] == false)
                && value["cache"]["state"] != "legacy" =>
        {
            let rows: Vec<_> = value["models"].as_array()?.iter().filter_map(|row| {
                let id = row["id"].as_str().filter(|id| !id.is_empty())?;
                Some(serde_json::json!({"id":id,"name":row["name"].as_str().filter(|s| !s.is_empty()).unwrap_or(id)}))
            }).collect();
            Some((
                serde_json::json!({"rows":rows}),
                value["cache"]["updatedAt"].clone(),
            ))
        }
        "quota"
            if value["visible"] == true
                && value["error"].as_str().unwrap_or_default().is_empty()
                && value["limits"].is_array() =>
        {
            Some((
                serde_json::json!({"value":{"groups":value["limits"]}}),
                value["updatedAt"].clone(),
            ))
        }
        "quota"
            if value["usageSummary"].is_object() && value["usageSummary"]["status"] != "error" =>
        {
            let summary = &value["usageSummary"];
            Some((
                serde_json::json!({"value":fields(summary, &["groups","items","credits","status","checkedAt"])}),
                summary
                    .get("checkedAt")
                    .unwrap_or(&value["cache"]["updatedAt"])
                    .clone(),
            ))
        }
        "quota"
            if value["quotaWindows"]
                .as_array()
                .is_some_and(|rows| !rows.is_empty())
                && value["quotaStatus"] != "error" =>
        {
            Some((
                serde_json::json!({"value":{"groups":[{"name":value["modelDisplayName"].as_str().or(value["model"].as_str()).unwrap_or_default(),"windows":value["quotaWindows"]}]}}),
                value["quotaUpdatedAt"].clone(),
            ))
        }
        _ => None,
    }
}

impl Archive {
    pub(crate) fn cache_inspection(
        &self,
        snapshot: &SessionSnapshot,
        owner: &DeliveryOwner,
        kind: &str,
        value: &Value,
        revision: i64,
        observed: i64,
        current: impl Fn() -> bool,
    ) -> Result<()> {
        self.flush_access_changes()?;
        let metadata: Value = serde_json::from_str(&snapshot.metadata)?;
        let state = metadata.get("session").unwrap_or(&metadata);
        let native = metadata
            .get("draftAccountIdentity")
            .or_else(|| state.get("draftAccountIdentity"));
        if !snapshot.connected
            || !is_hex(&snapshot.account_identity, 64)
            || !native
                .and_then(Value::as_str)
                .is_some_and(|value| is_hex(value, 64))
            || metadata["temporary"] == true
            || state["temporary"] == true
            || !current()
        {
            return Ok(());
        }
        let mut db = self.db.lock().unwrap();
        let scope = fingerprint(&(&snapshot.session.computer_id, owner));
        let session = serde_json::to_string(&snapshot.session)?;
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        if !current() || !Self::cache_write_allowed(&tx, &scope, revision)? {
            return Ok(());
        }
        Self::bind_owner(&tx, &snapshot.session.computer_id, owner, &scope)?;
        let previous: Option<(String, i64)> = tx
            .query_row(
                "SELECT account,observed FROM inspection_accounts WHERE scope=?1 AND session=?2",
                params![scope, session],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?;
        if previous.as_ref().is_some_and(|(account, time)| {
            account != &snapshot.account_identity && *time >= observed
        }) {
            return Ok(());
        }
        if previous
            .as_ref()
            .is_some_and(|(account, _)| account != &snapshot.account_identity)
        {
            tx.execute(
                "DELETE FROM inspection_accounts WHERE scope=?1 AND session=?2",
                params![scope, session],
            )?;
        }
        tx.execute("INSERT INTO inspection_accounts VALUES(?1,?2,?3,?4) ON CONFLICT(scope,session) DO UPDATE SET observed=MAX(observed,excluded.observed)",params![scope,session,snapshot.account_identity,observed])?;
        if let Some((mut display, stamp)) = project(kind, value) {
            let synced = live::date_ms(&tx, &stamp);
            let synced = if synced > 0 {
                synced
            } else {
                observed / 1_000_000
            };
            display["syncedAt"] = synced.into();
            let encoded = display.to_string();
            if encoded.len() <= 262_144 {
                tx.execute("INSERT INTO inspections VALUES(?1,?2,?3,?4,?5,?6) ON CONFLICT(scope,session,kind) DO UPDATE SET observed=excluded.observed,synced=excluded.synced,data=excluded.data WHERE inspections.observed<=excluded.observed AND inspections.synced<=excluded.synced",params![scope,session,kind,observed,synced,encoded])?;
            }
        }
        if current() {
            tx.commit()?;
        }
        Ok(())
    }

    pub(crate) fn inspections(
        &self,
        scope: &str,
        session: &SessionRef,
        account: Option<&str>,
    ) -> Result<String> {
        self.flush_access_changes()?;
        let db = self.db.lock().unwrap();
        let id = serde_json::to_string(session)?;
        let mut query = db.prepare("SELECT kind,data FROM inspections JOIN inspection_accounts USING(scope,session) WHERE scope=?1 AND session=?2 AND (?3 IS NULL OR account=?3)")?;
        let mut readings = serde_json::Map::new();
        for row in query.query_map(params![scope, id, account], |row| {
            Ok((row.get::<_, String>(0)?, row.get::<_, String>(1)?))
        })? {
            let (kind, data) = row?;
            readings.insert(kind, serde_json::from_str(&data)?);
        }
        Ok(Value::Object(readings).to_string())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn owner() -> DeliveryOwner {
        DeliveryOwner {
            gateway: "a".repeat(32),
            identity: "b".repeat(64),
            namespace: "c".repeat(64),
        }
    }
    fn snapshot(account: &str) -> SessionSnapshot {
        let session = SessionRef {
            computer_id: "computer".into(),
            provider: Provider::Codex,
            environment: "local".into(),
            entry: String::new(),
            id: "11111111-1111-4111-8111-111111111111".into(),
        };
        let mut value = adapters::history_snapshot(
            &session,
            HistoryPage {
                messages: vec![],
                before: None,
                has_more: false,
                epoch: "epoch".into(),
                reset: false,
            },
        );
        value.connected = true;
        value.account_identity = account.repeat(64);
        value.metadata = json!({"draftAccountIdentity":"e".repeat(64)}).to_string();
        value
    }
    fn read(archive: &Archive, scope: &str, target: &SessionSnapshot) -> Value {
        serde_json::from_str(
            &archive
                .inspections(scope, &target.session, Some(&target.account_identity))
                .unwrap(),
        )
        .unwrap()
    }
    fn save(
        archive: &Archive,
        target: &SessionSnapshot,
        kind: &str,
        value: Value,
        revision: i64,
        observed: i64,
    ) {
        archive
            .cache_inspection(target, &owner(), kind, &value, revision, observed, || true)
            .unwrap();
    }

    #[test]
    fn reopen_projects_readings_without_credentials_or_write_capabilities() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("state");
        let archive = Archive::open(path.to_str().unwrap()).unwrap();
        let target = snapshot("d");
        let scope = archive.bind("computer", &owner()).unwrap();
        save(
            &archive,
            &target,
            "models",
            json!({"models":[{"id":"m1","name":"Model One","secret":"private"}],"cache":{"updatedAt":1795564925},"token":"private","capabilities":{"send":true}}),
            0,
            10,
        );
        save(
            &archive,
            &target,
            "usage",
            json!({"contextUsage":{"usedTokens":800,"contextWindow":10000,"updatedAt":1795564926},"approval":"private"}),
            0,
            11,
        );
        save(
            &archive,
            &target,
            "quota",
            json!({"visible":true,"limits":[{"id":"codex","windows":[{"remainingPercent":42}]}],"updatedAt":1795564927,"accountKey":"private"}),
            0,
            12,
        );
        drop(archive);
        let reopened = Archive::open(path.to_str().unwrap()).unwrap();
        let data = read(&reopened, &scope, &target);
        assert_eq!(
            data["models"]["rows"],
            json!([{"id":"m1","name":"Model One"}])
        );
        assert_eq!(data["usage"]["contextUsage"]["usedTokens"], 800);
        assert_eq!(
            data["quota"]["value"]["groups"][0]["windows"][0]["remainingPercent"],
            42
        );
        assert_eq!(data["models"]["syncedAt"], 1795564925000i64);
        assert!(!data.to_string().contains("private"));
        assert!(!data.to_string().contains("capabilities"));
        assert_eq!(read(&reopened, &scope, &snapshot("f")), json!({}));
    }

    #[test]
    fn failures_stale_accounts_cleanup_and_late_reads_cannot_restore_inspections() {
        let archive = Archive::open(":memory:").unwrap();
        let first = snapshot("d");
        let scope = archive.bind("computer", &owner()).unwrap();
        let models = json!({"models":[{"id":"old"}],"cache":{"updatedAt":1795564925}});
        save(&archive, &first, "models", models.clone(), 0, 10);
        save(
            &archive,
            &first,
            "models",
            json!({"models":[],"modelError":"failed"}),
            0,
            11,
        );
        save(
            &archive,
            &first,
            "models",
            json!({"models":[],"cache":{"state":"legacy"}}),
            0,
            12,
        );
        assert_eq!(
            read(&archive, &scope, &first)["models"]["rows"][0]["id"],
            "old"
        );
        let second = snapshot("f");
        save(&archive, &second, "usage", json!({}), 0, 20);
        save(&archive, &first, "models", models.clone(), 0, 19);
        assert_eq!(read(&archive, &scope, &first), json!({}));
        assert_eq!(read(&archive, &scope, &second), json!({}));
        save(&archive, &second, "models", models.clone(), 0, 21);
        archive.clear(&scope, 1795564925000, 1795564925001).unwrap();
        save(&archive, &second, "models", models.clone(), 0, 22);
        assert_eq!(read(&archive, &scope, &second), json!({}));
        save(&archive, &second, "models", models.clone(), 1, 23);
        assert!(
            !read(&archive, &scope, &second)
                .as_object()
                .unwrap()
                .is_empty()
        );
        archive
            .set_account_status("computer", None, "revoked")
            .unwrap();
        save(
            &archive,
            &second,
            "models",
            json!({"models":[{"id":"late"}]}),
            1,
            24,
        );
        assert_eq!(
            read(&archive, &scope, &second)["models"]["rows"][0]["id"],
            "old"
        );
    }

    #[tokio::test]
    async fn local_reader_rechecks_authorization_for_every_inspection() {
        let archive = std::sync::Arc::new(Archive::open(":memory:").unwrap());
        let target = snapshot("d");
        let scope = archive.bind("computer", &owner()).unwrap();
        save(
            &archive,
            &target,
            "usage",
            json!({"contextUsageStatus":"unsupported"}),
            0,
            10,
        );
        let reader = LocalArchiveReader {
            archive: archive.clone(),
            account: archive.account(&scope).unwrap().unwrap(),
            authenticated: false,
            closed: std::sync::atomic::AtomicBool::new(false),
        };
        assert!(
            reader
                .inspections(target.session.clone())
                .await
                .unwrap()
                .contains("unsupported")
        );
        archive
            .set_account_status("computer", None, "revoked")
            .unwrap();
        assert!(reader.inspections(target.session).await.is_err());
    }
}
