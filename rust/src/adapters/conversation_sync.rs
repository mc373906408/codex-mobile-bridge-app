use std::collections::HashSet;

use serde_json::{Value, json};

use super::{array, codex, desktop, route, text};
use crate::api::types::*;
use crate::error::{BridgeError, Result};
use crate::transport::Transport;

// This names the cursor protocol, not a changing page/source revision. Native
// row identities, account authority and explicit range deletions govern merges.
pub(crate) const EPOCH: &str = "sync-v1";

fn check_body_page(parameters: &Value, page: &Value) -> Result<()> {
    if parameters.get("fileIndex").is_none() && page.get("fileIndex").is_none() {
        return Ok(());
    }
    if parameters["fileIndex"].as_u64().is_none()
        || ["key", "version", "fileIndex", "offset"]
            .iter()
            .any(|field| parameters[*field] != page[*field])
        || !page["available"].is_boolean()
        || !page["text"].is_string()
    {
        return Err(BridgeError::Protocol(
            "File changes updated; reopen the turn".into(),
        ));
    }
    Ok(())
}

pub(crate) async fn read(
    transport: &Transport,
    session: &SessionRef,
    mode: &str,
    parameters: &Value,
) -> Result<Value> {
    let owner = transport.sync_owner().ok_or(BridgeError::Unauthenticated)?;
    let epoch = transport.authentication_epoch();
    let fields: &[&str] = match mode {
        "recent" => &["limit"],
        "older" => &["before", "limit"],
        "process" => &["key", "before", "after", "limit"],
        "body" => &["key", "offset", "version", "fileIndex"],
        "range" => &["start", "end", "limit", "known"],
        "watch" => &["ifVersion", "waitMs"],
        _ => return Err(BridgeError::Invalid("Invalid history read mode".into())),
    };
    let object = parameters
        .as_object()
        .ok_or_else(|| BridgeError::Invalid("Invalid history parameters".into()))?;
    let (path, identity) = route(session, "sync");
    let mut query: Vec<(String, String)> = identity
        .into_iter()
        .map(|(key, value)| (key.into(), value))
        .collect();
    query.push(("mode".into(), mode.into()));
    for (key, value) in object {
        if !fields.contains(&key.as_str()) || (key == "fileIndex" && value.as_u64().is_none()) {
            return Err(BridgeError::Invalid("Invalid history parameters".into()));
        }
        if key == "known" {
            let values = value
                .as_array()
                .filter(|values| values.len() <= 100)
                .ok_or_else(|| BridgeError::Invalid("Invalid history index".into()))?;
            for value in values {
                let value = value
                    .as_str()
                    .filter(|value| value.len() <= 128)
                    .ok_or_else(|| BridgeError::Invalid("Invalid history index".into()))?;
                query.push((key.clone(), value.into()));
            }
        } else if let Some(value) = value.as_str().filter(|value| value.len() <= 128) {
            query.push((key.clone(), value.into()));
        } else if let Some(value) = value.as_u64() {
            query.push((key.clone(), value.to_string()));
        } else {
            return Err(BridgeError::Invalid("Invalid history parameter".into()));
        }
    }
    let mut scan: Option<String> = None;
    let mut resets = 0;
    let mut seen = HashSet::new();
    for _ in 0..256 {
        if transport.authentication_epoch() != epoch
            || transport.sync_owner().as_ref() != Some(&owner)
        {
            return Err(BridgeError::Unauthenticated);
        }
        let mut request = query.clone();
        if let Some(scan) = &scan {
            request.push(("scan".into(), scan.clone()));
        }
        let request: Vec<_> = request
            .iter()
            .map(|(k, v)| (k.as_str(), v.clone()))
            .collect();
        let value = transport.get(&path, &request).await?;
        if transport.authentication_epoch() != epoch
            || transport.sync_owner().as_ref() != Some(&owner)
        {
            return Err(BridgeError::Unauthenticated);
        }
        if value["pending"] != true {
            if mode == "body" {
                check_body_page(parameters, &value)?;
            }
            return Ok(value);
        }
        if value["scanReset"] == true {
            resets += 1;
            if resets > 2 {
                break;
            }
            scan = None;
            seen.clear();
        } else {
            let token = value["scan"]
                .as_str()
                .filter(|token| {
                    token.len() == 32 && token.bytes().all(|byte| byte.is_ascii_hexdigit())
                })
                .ok_or_else(|| BridgeError::Protocol("missing history scan cursor".into()))?;
            if !seen.insert(token.to_owned()) {
                break;
            }
            scan = Some(token.to_owned());
        }
    }
    Err(BridgeError::Protocol(
        "History changed while paging; refresh to continue".into(),
    ))
}

pub(crate) async fn snapshot(
    transport: &Transport,
    session: &SessionRef,
    before: Option<&str>,
) -> Result<Option<SessionSnapshot>> {
    if transport.sync_owner().is_none() {
        return Ok(None);
    }
    let mode = if before.is_some() { "older" } else { "recent" };
    let params = before
        .map(|before| json!({"before":before,"limit":20}))
        .unwrap_or(json!({}));
    let value = match read(transport, session, mode, &params).await {
        Ok(value) => value,
        // Explicitly unavailable gateways retain the existing bounded reader.
        Err(BridgeError::Http {
            status: 404 | 405 | 501,
            ..
        }) => return Ok(None),
        Err(error) => return Err(error),
    };
    parse_snapshot(value, session, &transport.identity()).map(Some)
}

pub(crate) fn parse_snapshot(
    mut value: Value,
    session: &SessionRef,
    identity: &str,
) -> Result<SessionSnapshot> {
    let rows = projected_rows(&value)?;
    let sync = json!({"version":value["version"],"sourceVersion":value["sourceVersion"],
        "range":value["range"],"deleted":value["deleted"]});
    if session.provider == Provider::Codex {
        value["rows"] = rows.into();
        value["epoch"] = EPOCH.into();
        value["meta"]["bridgeSync"] = sync;
        codex::parse_snapshot(&value, session, identity)
    } else {
        value["messages"] = rows.into();
        value["history"] = json!({"epoch":EPOCH,"before":value["before"],"hasMore":value["hasMore"],"reset":value["reset"]});
        value["bridgeSync"] = sync;
        desktop::parse_snapshot(
            &value,
            session,
            identity,
            session.provider == Provider::Claude,
        )
    }
}

pub(crate) fn projected_rows(value: &Value) -> Result<Vec<Value>> {
    let index = value["index"]
        .as_array()
        .ok_or_else(|| BridgeError::Protocol("missing sync index".into()))?;
    let rows = value["rows"]
        .as_array()
        .ok_or_else(|| BridgeError::Protocol("missing sync rows".into()))?;
    let mut keys = HashSet::new();
    index
        .iter()
        .map(|item| {
            let key = item["key"]
                .as_str()
                .filter(|key| !key.is_empty())
                .ok_or_else(|| BridgeError::Protocol("missing sync row key".into()))?;
            if !keys.insert(key) {
                return Err(BridgeError::Protocol("duplicate sync row".into()));
            }
            let mut row = rows
                .iter()
                .find(|row| row["key"] == key && row["version"] == item["version"])
                .cloned()
                .ok_or_else(|| BridgeError::Protocol("missing sync row body".into()))?;
            row["bridgeSync"] = true.into();
            if row["hasDetail"] == true {
                row["truncated"] = true.into();
            }
            if let Some(turn) = array(value, "turns")
                .iter()
                .find(|turn| turn["id"] == row["turnId"])
            {
                for (native, field) in [
                    ("status", "turnStatus"),
                    ("startedAt", "turnStartedAt"),
                    ("completedAt", "turnCompletedAt"),
                    ("error", "turnError"),
                    ("completionKnown", "turnCompletionKnown"),
                ] {
                    if let Some(data) = turn.get(native) {
                        row[field] = data.clone();
                    }
                }
            }
            if row["key"] != text(item, "key") {
                return Err(BridgeError::Protocol("sync row changed".into()));
            }
            Ok(row)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn file_patches_must_match_the_requested_turn_and_never_pass_as_message_bodies() {
        let body = json!({"key":"turn-row","offset":0,"version":"v1"});
        let mut patch = body.clone();
        patch["fileIndex"] = 0.into();
        let mut page = patch.clone();
        page["available"] = true.into();
        page["text"] = "+added".into();
        assert!(check_body_page(&patch, &page).is_ok());
        assert!(check_body_page(&body, &page).is_err());
        assert!(check_body_page(&patch, &body).is_err());
        for field in ["key", "version", "offset", "fileIndex", "available", "text"] {
            let mut changed = page.clone();
            changed[field] = Value::Null;
            assert!(check_body_page(&patch, &changed).is_err());
        }
    }

    #[test]
    fn missing_or_duplicate_native_bodies_are_never_empty_history() {
        let row = json!({"key":"native-row","version":"v1","role":"assistant","text":"answer"});
        assert!(projected_rows(&json!({"index":[row],"rows":[]})).is_err());
        assert!(projected_rows(&json!({"index":[row,row],"rows":[row]})).is_err());
        let long = json!({"key":"long","version":"v1","role":"assistant","hasDetail":true,"detailCursor":"long","text":"Summary"});
        let rows = projected_rows(&json!({"index":[long],"rows":[long]})).unwrap();
        assert!(super::super::messages(&rows)[0].truncated);
    }

    #[test]
    fn sync_snapshots_keep_control_authority_separate_from_changing_source_version() {
        let session = SessionRef {
            computer_id: "computer".into(),
            provider: Provider::Codex,
            entry: String::new(),
            environment: "local".into(),
            id: "11111111-1111-4111-8111-111111111111".into(),
        };
        let row = json!({"key":"native-row","version":"v1","turnId":"turn","role":"assistant","phase":"final_answer","text":"answer"});
        let page = json!({"meta":{"id":session.id,"host":"local","draftAccountIdentity":"a".repeat(64),"connected":true,"access":{"canSend":true}},"rows":[row],"index":[row],"turns":[{"id":"turn","status":"completed","startedAt":123,"completedAt":124}],"version":"b".repeat(24),"sourceVersion":"c".repeat(24)});
        let first = parse_snapshot(page.clone(), &session, "identity").unwrap();
        let mut changed = page;
        changed["sourceVersion"] = "d".repeat(24).into();
        let second = parse_snapshot(changed, &session, "identity").unwrap();
        assert_eq!(first.history.epoch, second.history.epoch);
        assert_eq!(first.account_identity, second.account_identity);
        assert_eq!(first.control_token, second.control_token);
        assert!(first.capabilities.send);
        let metadata: Value = serde_json::from_str(&first.history.messages[0].metadata).unwrap();
        assert_eq!(metadata["turnStatus"], "completed");
        assert_eq!(metadata["turnCompletedAt"], 124);
        assert_eq!(metadata["bridgeSync"], true);
    }
}
