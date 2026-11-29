use std::{sync::Arc, time::Duration};

use serde_json::{Value, json};
use wiremock::{
    Mock, MockServer, ResponseTemplate,
    matchers::{body_partial_json, header, method, path, query_param},
};

use crate::{adapters, api::types::*, engine::Engine, error::BridgeError, transport::Transport};

const SID: &str = "11111111-1111-4111-8111-111111111111";

#[tokio::test]
async fn chat_image_prefers_thumbnails_and_recognizes_fallback_originals() {
    let (server, _directory, engine, session) = setup(Provider::Codex).await;
    let variants = [
        (true, true, "thumb", Some("thumb"), false),
        (true, true, "thumb", Some("fallback-original"), true),
        (true, true, "thumb", None, false),
        (false, true, "original", None, true),
        (true, false, "original", None, true),
    ];
    for (preview, has_thumb, query, served, is_original) in variants {
        let upload = uuid::Uuid::new_v4().to_string();
        let supplied = json!([{
            "role": "user",
            "attachments": [{
                "uploadId": upload,
                "name": "fixture.png",
                "type": "localImage",
                "thumb": has_thumb.then_some("image/png")
            }]
        }]);
        let messages = adapters::messages(supplied.as_array().unwrap());
        let attachment = &messages[0].attachments[0];
        assert_eq!(attachment.has_thumbnail, has_thumb);
        let body = b"\x89PNG\r\n\x1a\n";
        let mut response = ResponseTemplate::new(200).set_body_raw(body, "image/png");
        if let Some(served) = served {
            response = response.insert_header("X-Preview-Variant", served);
        }
        Mock::given(method("GET"))
            .and(path(format!(
                "/api/sessions/{SID}/uploads/{upload}/preview"
            )))
            .and(query_param("variant", query))
            .and(header(
                "Cookie",
                "codex_mobile_session_rotated=synthetic-cookie",
            ))
            .respond_with(response)
            .expect(1)
            .mount(&server)
            .await;
        let data = engine.image(&session, attachment, preview).await.unwrap();
        assert_eq!(data.bytes, body);
        assert_eq!(data.is_original, is_original);
    }
}

#[tokio::test]
async fn activity_uses_passive_host_batch_without_reading_history_or_mutating() {
    use crate::api::workbench::GatewayResource;
    let (server, _directory, engine, _) = setup(Provider::Codex).await;
    let body = json!({"hosts": {"local": [SID], "ssh:lab": [SID]}});
    Mock::given(method("POST"))
        .and(path("/api/activity"))
        .and(header("X-CSRF-Token", "synthetic-csrf"))
        .and(body_partial_json(body.clone()))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"sessions": [
            {"host":"local","id":SID,"connected":true,"status":"active","turnId":"one","turnStatus":"inProgress"},
            {"host":"ssh:lab","id":SID,"connected":true,"status":"idle","turnId":"two","turnStatus":"completed"},
            {"host":"another","id":SID,"connected":true,"status":"active"}
        ]})))
        .expect(1).mount(&server).await;
    let result = engine
        .gateway_resource(
            Provider::Codex,
            "",
            GatewayResource::SessionActivity,
            &body.to_string(),
        )
        .await
        .unwrap();
    let data: Value = serde_json::from_str(&result.data).unwrap();
    assert_eq!(data["sessions"].as_array().unwrap().len(), 2);
    assert_eq!(data["sessions"][0]["status"], "active");
    assert_eq!(data["sessions"][1]["turnStatus"], "completed");
    let requests = server.received_requests().await.unwrap();
    assert!(
        requests
            .iter()
            .all(|r| matches!(r.url.path(), "/api/auth" | "/api/activity"))
    );
    assert!(
        engine
            .gateway_resource(
                Provider::Codex,
                "",
                GatewayResource::SessionActivity,
                r#"{"hosts":{"local":["not-a-session"]}}"#
            )
            .await
            .is_err()
    );
    assert!(
        engine
            .gateway_resource(
                Provider::Codex,
                "",
                GatewayResource::SessionActivity,
                &json!({"hosts":{"local":[SID]},"activate":true}).to_string()
            )
            .await
            .is_err()
    );
}

#[tokio::test]
async fn activity_keeps_desktop_instance_and_native_terminal_evidence() {
    use crate::api::workbench::GatewayResource;
    let (server, _directory, engine, _) = setup(Provider::Claude).await;
    Mock::given(method("GET"))
        .and(path("/api/clients"))
        .respond_with(
            ResponseTemplate::new(200)
                .set_body_json(json!({"clients":[{"id":"claude:work","enabled":true}]})),
        )
        .mount(&server)
        .await;
    Mock::given(method("GET")).and(path("/api/desktop-sessions/claude/list"))
        .and(query_param("entry", "claude:work"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"connected":true,"sessions":[
            {"id":"opaque","host":"local","status":"idle","turnId":"native-turn","turnStatus":"failed","requests":[{"id":"approval"}]}
        ]}))).expect(1).mount(&server).await;
    let result = engine
        .gateway_resource(
            Provider::Claude,
            "claude:work",
            GatewayResource::SessionActivity,
            r#"{"hosts":{"local":["opaque"]}}"#,
        )
        .await
        .unwrap();
    let data: Value = serde_json::from_str(&result.data).unwrap();
    assert_eq!(data["sessions"][0]["turnStatus"], "failed");
    assert_eq!(data["sessions"][0]["awaiting"], true);
    assert_eq!(data["sessions"][0]["connected"], true);
}

#[tokio::test]
async fn direct_transport_preserves_write_methods_bodies_and_csrf() {
    let server = MockServer::start().await;
    auth(&server, "poll").await;
    let transport = Transport::new(&server.uri(), "Android", None).unwrap();
    transport.authenticate().await.unwrap();
    for verb in ["POST", "PUT", "PATCH", "DELETE", "OPTIONS"] {
        Mock::given(method(verb))
            .and(path("/api/a-future-feature"))
            .and(header("X-CSRF-Token", "synthetic-csrf"))
            .and(body_partial_json(json!({"value":"once"})))
            .respond_with(ResponseTemplate::new(204))
            .expect(1)
            .mount(&server)
            .await;
        let response = transport
            .request(
                reqwest::Method::from_bytes(verb.as_bytes()).unwrap(),
                "/api/a-future-feature",
                &[],
                Some(b"{\"value\":\"once\"}".to_vec()),
                "application/json",
            )
            .await
            .unwrap();
        assert_eq!(response.status(), 204);
    }
    Mock::given(method("HEAD"))
        .and(path("/api/a-future-feature"))
        .respond_with(ResponseTemplate::new(200))
        .expect(1)
        .mount(&server)
        .await;
    let response = transport
        .request(
            reqwest::Method::HEAD,
            "/api/a-future-feature",
            &[],
            None,
            "application/json",
        )
        .await
        .unwrap();
    assert!(response.bytes().await.unwrap().is_empty());
    assert!(
        transport
            .request(
                reqwest::Method::HEAD,
                "/api/a-future-feature",
                &[],
                Some(vec![1]),
                "application/json"
            )
            .await
            .is_err()
    );
    let requests = server.received_requests().await.unwrap();
    assert!(
        requests
            .iter()
            .find(|request| request.method == "HEAD")
            .unwrap()
            .body
            .is_empty()
    );
}

fn timeline() -> Value {
    json!({"epoch":"timeline-a","sequence":7,"rows":[{"key":"row-1","role":"assistant","text":"Synthetic answer"}],"before":"cursor-1","hasMore":true,
        "meta":{"id":SID,"host":"local","title":"Synthetic session","cwd":"/synthetic/project","connected":true,"status":"idle","model":"model-a","effort":"high",
        "draftAccountIdentity":"account-a","access":{"canSend":true,"canInterrupt":true,"canApprove":true,"canReconnect":true,"canChangeModel":true},"requests":[]}})
}

fn desktop(provider: Provider) -> Value {
    json!({"connected":true,"capabilities":{"send":true,"stop":true,"steer":true,"models":true,"attachments":true},
        "draftAccountIdentity":"account-a","session":{"id":"opaque/session:not-a-uuid","title":"Synthetic desktop session","cwd":"/synthetic/project","host":"ssh:lab","status":"idle","model":"model-a","requests":[],
        "backend":if provider==Provider::Claude {"cli"} else {"deepseek"},"connectionState":"ready"},
        "messages":[{"id":"message-a","role":"assistant","text":"Synthetic desktop answer"}],"history":{"before":"cursor-d","hasMore":true}})
}

async fn auth(server: &MockServer, transport: &str) {
    Mock::given(method("GET")).and(path("/api/auth"))
        .respond_with(ResponseTemplate::new(200).insert_header("Set-Cookie","codex_mobile_session_rotated=synthetic-cookie; Path=/; HttpOnly; SameSite=Strict")
        .set_body_json(json!({"authenticated":true,"csrf":"synthetic-csrf","cookieName":"codex_mobile_session_rotated","draftIdentity":"gateway-a","transport":transport,"computer":{"name":"Test computer","platform":"Windows"}})))
        .mount(server).await;
}

async fn setup(provider: Provider) -> (MockServer, tempfile::TempDir, Arc<Engine>, SessionRef) {
    let server = MockServer::start().await;
    auth(&server, "poll").await;
    let directory = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        Engine::new(
            Computer {
                id: "pc-a".into(),
                name: "Synthetic".into(),
                base_url: server.uri(),
                connection_type: crate::api::types::ConnectionType::Direct,
                relay: None,
            },
            directory.path().join("state.sqlite").to_str().unwrap(),
            "Android",
            None,
        )
        .unwrap(),
    );
    engine.transport.authenticate().await.unwrap();
    let session = SessionRef {
        entry: String::new(),
        computer_id: "pc-a".into(),
        provider,
        environment: if provider == Provider::Codex {
            "local"
        } else {
            "ssh:lab"
        }
        .into(),
        id: if provider == Provider::Codex {
            SID
        } else {
            "opaque/session:not-a-uuid"
        }
        .into(),
    };
    (server, directory, engine, session)
}

async fn mount_snapshot(server: &MockServer, provider: Provider) {
    let endpoint = if provider == Provider::Codex {
        format!("/api/sessions/{SID}/timeline")
    } else {
        format!("/api/desktop-sessions/{}/detail", provider.slug())
    };
    let value = if provider == Provider::Codex {
        timeline()
    } else {
        desktop(provider)
    };
    Mock::given(method("GET"))
        .and(path(endpoint))
        .respond_with(ResponseTemplate::new(200).set_body_json(value))
        .mount(server)
        .await;
}

#[tokio::test]
async fn authentication_dynamic_cookie_origin_csrf_content_length_and_mobile_ua() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    let current = engine.snapshot(&session).await.unwrap();
    let id = uuid::Uuid::new_v4().to_string();
    Mock::given(method("POST"))
        .and(path(format!("/api/sessions/{SID}/send")))
        .and(header("Origin", server.uri()))
        .and(header("X-CSRF-Token", "synthetic-csrf"))
        .and(header(
            "Cookie",
            "codex_mobile_session_rotated=synthetic-cookie",
        ))
        .and(query_param("host", "local"))
        .and(body_partial_json(
            json!({"id":id,"text":"Hello","mode":"send"}),
        ))
        .respond_with(
            ResponseTemplate::new(200).set_body_json(json!({"status":"accepted","id":id})),
        )
        .expect(1)
        .mount(&server)
        .await;
    let result = engine
        .send(
            &session,
            &current.control_token,
            &id,
            "Hello".into(),
            vec![],
            false,
        )
        .await
        .unwrap();
    assert_eq!(result.kind, OutcomeKind::Accepted);
    let requests = server.received_requests().await.unwrap();
    let request = requests.iter().find(|r| r.method == "POST").unwrap();
    assert_eq!(
        request
            .headers
            .get("content-length")
            .unwrap()
            .to_str()
            .unwrap(),
        request.body.len().to_string()
    );
    assert!(!request.headers.contains_key("transfer-encoding"));
    assert!(
        request
            .headers
            .get("user-agent")
            .unwrap()
            .to_str()
            .unwrap()
            .contains("BridgeMobile/0.1.0-Android")
    );
}

#[tokio::test]
async fn unknown_200_and_repeated_operation_do_not_replay() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    let current = engine.snapshot(&session).await.unwrap();
    Mock::given(method("POST"))
        .and(path(format!("/api/sessions/{SID}/send")))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"status":"unknown"})))
        .expect(1)
        .mount(&server)
        .await;
    let id = uuid::Uuid::new_v4().to_string();
    for _ in 0..2 {
        assert_eq!(
            engine
                .send(
                    &session,
                    &current.control_token,
                    &id,
                    "Synthetic".into(),
                    vec![],
                    false
                )
                .await
                .unwrap()
                .kind,
            OutcomeKind::Unknown
        );
    }
    assert!(
        engine
            .send(
                &session,
                &current.control_token,
                &uuid::Uuid::new_v4().to_string(),
                "Synthetic".into(),
                vec![],
                false
            )
            .await
            .is_err()
    );
}

#[tokio::test]
async fn explicit_not_submitted_is_distinct_from_ambiguous_failure() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    let current = engine.snapshot(&session).await.unwrap();
    Mock::given(method("POST"))
        .and(path(format!("/api/sessions/{SID}/send")))
        .respond_with(
            ResponseTemplate::new(400)
                .set_body_json(json!({"code":"send_not_submitted","error":"Wrong mode"})),
        )
        .expect(2)
        .mount(&server)
        .await;
    for _ in 0..2 {
        let result = engine
            .send(
                &session,
                &current.control_token,
                &uuid::Uuid::new_v4().to_string(),
                "Synthetic".into(),
                vec![],
                false,
            )
            .await
            .unwrap();
        assert_eq!(result.kind, OutcomeKind::NotSubmitted);
    }
}

#[tokio::test]
async fn server_failure_remains_unknown() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    let current = engine.snapshot(&session).await.unwrap();
    Mock::given(method("POST"))
        .and(path(format!("/api/sessions/{SID}/send")))
        .respond_with(
            ResponseTemplate::new(500).set_body_json(json!({"error":"Synthetic failure"})),
        )
        .expect(1)
        .mount(&server)
        .await;
    let outcome = engine
        .send(
            &session,
            &current.control_token,
            &uuid::Uuid::new_v4().to_string(),
            "Synthetic".into(),
            vec![],
            false,
        )
        .await
        .unwrap();
    assert_eq!(outcome.kind, OutcomeKind::Unknown);
}

#[tokio::test]
async fn claude_and_deepseek_preserve_opaque_ids_and_host_scope() {
    for provider in [Provider::Claude, Provider::Deepseek] {
        let (server, _dir, engine, session) = setup(provider).await;
        mount_snapshot(&server, provider).await;
        let current = engine.snapshot(&session).await.unwrap();
        assert!(current.capabilities.send);
        assert_eq!(current.session.environment, "ssh:lab");
        let id = uuid::Uuid::new_v4().to_string();
        Mock::given(method("POST"))
            .and(path(format!(
                "/api/desktop-sessions/{}/send",
                provider.slug()
            )))
            .and(query_param("sessionId", "opaque/session:not-a-uuid"))
            .and(body_partial_json(
                json!({"sessionId":"opaque/session:not-a-uuid","id":id}),
            ))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({"status":"accepted"})))
            .expect(1)
            .mount(&server)
            .await;
        assert_eq!(
            engine
                .send(
                    &session,
                    &current.control_token,
                    &id,
                    "Test".into(),
                    vec![],
                    false
                )
                .await
                .unwrap()
                .kind,
            OutcomeKind::Accepted
        );
        let mut wrong = session.clone();
        wrong.computer_id = "other-pc".into();
        assert!(engine.snapshot(&wrong).await.is_err());
    }
}

#[tokio::test]
async fn historical_metadata_never_becomes_control_state() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    let mut value = timeline();
    value["meta"]["connected"] = json!(false);
    value["meta"]["requests"] = json!([{"id":"stale","method":"item/commandExecution/requestApproval","supported":true,"params":{"command":"historical command"}}]);
    Mock::given(method("GET"))
        .and(path(format!("/api/sessions/{SID}/timeline")))
        .respond_with(ResponseTemplate::new(200).set_body_json(value))
        .mount(&server)
        .await;
    let current = engine.snapshot(&session).await.unwrap();
    assert!(current.approvals.is_empty());
    assert!(!current.capabilities.send);
    assert!(!current.connected);
    let page = adapters::snapshot_page(&engine.transport, &session, "older")
        .await
        .unwrap()
        .history;
    assert_eq!(page.messages.len(), 1);
}

#[tokio::test]
async fn stale_control_token_prevents_any_write() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(&server)
        .await;
    assert!(
        engine
            .send(
                &session,
                "old-token",
                &uuid::Uuid::new_v4().to_string(),
                "Test".into(),
                vec![],
                false
            )
            .await
            .is_err()
    );
    let current = engine.snapshot(&session).await.unwrap();
    assert!(
        engine
            .respond(
                &session,
                &current.control_token,
                &uuid::Uuid::new_v4().to_string(),
                "expired",
                true,
                vec![]
            )
            .await
            .is_err()
    );
}

#[tokio::test]
async fn cross_origin_redirect_is_not_followed_or_given_credentials() {
    let (server, _dir, engine, _session) = setup(Provider::Codex).await;
    let receiver = MockServer::start().await;
    Mock::given(method("GET"))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({})))
        .expect(0)
        .mount(&receiver)
        .await;
    Mock::given(method("GET"))
        .and(path("/api/redirect"))
        .respond_with(
            ResponseTemplate::new(302)
                .insert_header("Location", format!("{}/api/stolen", receiver.uri())),
        )
        .expect(1)
        .mount(&server)
        .await;
    assert!(matches!(
        engine.transport.get("/api/redirect", &[]).await,
        Err(BridgeError::Redirect)
    ));
    let credentials = engine.transport.export_credentials().unwrap().unwrap();
    assert!(Transport::new(&receiver.uri(), "Android", Some(&credentials)).is_err());
}

#[tokio::test]
async fn pairing_expiry_and_revocation_clear_authority() {
    let server = MockServer::start().await;
    let transport = Transport::new(&server.uri(), "iOS", None).unwrap();
    Mock::given(method("POST"))
        .and(path("/api/pair"))
        .respond_with(
            ResponseTemplate::new(403)
                .set_body_json(json!({"error":"Pairing expired or consumed"})),
        )
        .expect(1)
        .mount(&server)
        .await;
    assert!(transport.pair("t".repeat(43)).await.is_err());
    assert!(transport.export_credentials().unwrap().is_none());
    auth(&server, "sse").await;
    transport.authenticate().await.unwrap();
    Mock::given(method("GET"))
        .and(path("/api/revoked"))
        .respond_with(ResponseTemplate::new(401).set_body_json(json!({"code":"unauthenticated"})))
        .mount(&server)
        .await;
    assert!(matches!(
        transport.get("/api/revoked", &[]).await,
        Err(BridgeError::Unauthenticated)
    ));
    assert!(!transport.status().authenticated);
    assert!(transport.export_credentials().unwrap().is_none());
}

#[tokio::test]
async fn background_cancels_reads_without_stopping_the_remote_task() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    Mock::given(method("GET"))
        .and(path(format!("/api/sessions/{SID}/changes")))
        .respond_with(
            ResponseTemplate::new(200)
                .set_delay(Duration::from_secs(10))
                .set_body_json(json!({"state":null})),
        )
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .respond_with(ResponseTemplate::new(500))
        .expect(0)
        .mount(&server)
        .await;
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let other = engine.clone();
    let task = tokio::spawn(async move {
        other
            .watch(session, "subscription-a".into(), move |event| {
                tx.send(event).is_ok()
            })
            .await
    });
    let event = tokio::time::timeout(Duration::from_secs(2), rx.recv())
        .await
        .unwrap()
        .unwrap();
    assert!(event.snapshot.is_some());
    engine.pause();
    tokio::time::timeout(Duration::from_secs(1), task)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn changes_authentication_revocation_stops_the_subscription() {
    let server = MockServer::start().await;
    auth(&server, "sse").await;
    let dir = tempfile::tempdir().unwrap();
    let engine = Arc::new(
        Engine::new(
            Computer {
                id: "pc-a".into(),
                name: "Test".into(),
                base_url: server.uri(),
                connection_type: crate::api::types::ConnectionType::Direct,
                relay: None,
            },
            dir.path().join("db.sqlite").to_str().unwrap(),
            "Android",
            None,
        )
        .unwrap(),
    );
    engine.transport.authenticate().await.unwrap();
    mount_snapshot(&server, Provider::Codex).await;
    Mock::given(method("GET"))
        .and(path(format!("/api/sessions/{SID}/changes")))
        .respond_with(ResponseTemplate::new(401).set_body_json(json!({"code":"unauthenticated"})))
        .expect(1)
        .mount(&server)
        .await;
    let session = SessionRef {
        entry: String::new(),
        computer_id: "pc-a".into(),
        provider: Provider::Codex,
        environment: "local".into(),
        id: SID.into(),
    };
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let other = engine.clone();
    let task = tokio::spawn(async move {
        other
            .watch(session, "sse-a".into(), move |event| tx.send(event).is_ok())
            .await
    });
    let mut logged_out = false;
    while let Some(event) = tokio::time::timeout(Duration::from_secs(2), rx.recv())
        .await
        .unwrap()
    {
        logged_out |= event.authentication_required;
    }
    task.await.unwrap().unwrap();
    assert!(logged_out);
    assert!(engine.transport.export_credentials().unwrap().is_none());
}

#[tokio::test]
async fn large_legacy_state_is_never_downloaded_for_a_paged_watch() {
    for advertised in ["sse", "poll"] {
        let (server, _dir, engine, mut session) = setup(Provider::Codex).await;
        // Pin the exact remote execution host throughout both read routes.
        session.environment = "remote-ssh-discovered:10.17.24.100".into();
        Mock::given(method("GET"))
            .and(path("/api/auth"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "authenticated":true,"csrf":"synthetic-csrf","draftIdentity":"gateway-a","transport":advertised
            })))
            .with_priority(1)
            .mount(&server).await;
        engine.transport.authenticate().await.unwrap();
        let mut page = timeline();
        page["meta"]["host"] = json!(session.environment);
        Mock::given(method("GET"))
            .and(path(format!("/api/sessions/{SID}/timeline")))
            .and(query_param("host", session.environment.clone()))
            .and(query_param("limit", "40"))
            .respond_with(ResponseTemplate::new(200).set_body_json(page))
            .expect(2)
            .mount(&server)
            .await;
        for action in ["events", "poll"] {
            Mock::given(method("GET"))
                .and(path(format!("/api/sessions/{SID}/{action}")))
                .respond_with(
                    ResponseTemplate::new(200)
                        .set_body_raw("x".repeat(9 * 1024 * 1024), "text/event-stream"),
                )
                .expect(0)
                .mount(&server)
                .await;
        }
        Mock::given(method("GET"))
            .and(path(format!("/api/sessions/{SID}/changes")))
            .and(query_param("host", session.environment.clone()))
            .and(query_param("after", "7"))
            .and(query_param("epoch", "timeline-a"))
            .and(query_param("start", "cursor-1"))
            .respond_with(ResponseTemplate::new(200).set_body_json(json!({
                "epoch":"new-epoch","sequence":8,"reset":true,"rows":[],
                "meta":{"host":"wrong-host","draftAccountIdentity":"untrusted-delta"}
            })))
            .expect(1)
            .mount(&server)
            .await;
        Mock::given(method("POST"))
            .respond_with(ResponseTemplate::new(500))
            .expect(0)
            .mount(&server)
            .await;
        let mut snapshots = Vec::new();
        tokio::time::timeout(
            Duration::from_secs(3),
            engine.watch(session.clone(), "bounded-watch".into(), |event| {
                assert!(event.message.is_empty(), "{}", event.message);
                let snapshot = event.snapshot.unwrap();
                assert_eq!(snapshot.session, session);
                assert_eq!(snapshot.history.messages[0].text, "Synthetic answer");
                snapshots.push(snapshot);
                snapshots.len() < 2
            }),
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(snapshots.len(), 2);
        assert_eq!(snapshots[0].account_identity, snapshots[1].account_identity);
    }
}

#[tokio::test]
async fn missing_changes_endpoint_uses_timed_pages_without_legacy_polling() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    Mock::given(method("GET"))
        .and(path(format!("/api/sessions/{SID}/changes")))
        .respond_with(ResponseTemplate::new(404).set_body_json(json!({"error":"missing"})))
        .expect(1)
        .mount(&server)
        .await;
    let mut count = 0;
    tokio::time::timeout(
        Duration::from_secs(8),
        engine.watch(session, "old-gateway".into(), |event| {
            assert!(event.message.is_empty(), "{}", event.message);
            assert!(event.snapshot.is_some());
            count += 1;
            count < 3
        }),
    )
    .await
    .unwrap()
    .unwrap();
    let requests = server.received_requests().await.unwrap();
    assert!(requests.iter().all(|r| !r.url.path().ends_with("/events")
        && !r.url.path().ends_with("/poll")
        && r.method.as_str() == "GET"));
}

#[tokio::test]
async fn json_responses_above_eight_mib_are_decoded() {
    let server = MockServer::start().await;
    let transport = Transport::new(&server.uri(), "Android", None).unwrap();
    let expected = json!({"data": "x".repeat(9 * 1024 * 1024)});
    Mock::given(method("GET"))
        .and(path("/api/large"))
        .respond_with(ResponseTemplate::new(200).set_body_json(&expected))
        .expect(1)
        .mount(&server)
        .await;
    assert_eq!(transport.get("/api/large", &[]).await.unwrap(), expected);
}

#[tokio::test]
async fn chunked_json_above_eight_mib_is_decoded_without_content_length() {
    let expected = json!({"data": "内容".repeat(1_500_000)});
    let body = serde_json::to_vec(&expected).unwrap();
    assert!(body.len() > 8 * 1024 * 1024);
    let chunks: Vec<_> = body
        .chunks(64 * 1024)
        .map(|chunk| Ok::<_, std::io::Error>(chunk.to_vec()))
        .collect();
    let response: reqwest::Response = http::Response::builder()
        .status(200)
        .body(reqwest::Body::wrap_stream(futures_util::stream::iter(
            chunks,
        )))
        .unwrap()
        .into();
    assert_eq!(response.content_length(), None);
    assert_eq!(Transport::decode(response).await.unwrap(), expected);
}

#[tokio::test]
async fn large_invalid_json_still_reports_a_protocol_error() {
    let response: reqwest::Response = http::Response::builder()
        .status(200)
        .body(reqwest::Body::from("x".repeat(9 * 1024 * 1024)))
        .unwrap()
        .into();
    assert!(matches!(
        Transport::decode(response).await,
        Err(BridgeError::Protocol(_))
    ));
}

#[test]
fn account_changes_invalidate_control_fingerprints() {
    let session = SessionRef {
        entry: String::new(),
        computer_id: "pc-a".into(),
        provider: Provider::Codex,
        environment: "local".into(),
        id: SID.into(),
    };
    let first = adapters::codex::parse_snapshot(&timeline(), &session, "gateway-a").unwrap();
    let mut value = timeline();
    value["meta"]["draftAccountIdentity"] = json!("account-b");
    let second = adapters::codex::parse_snapshot(&value, &session, "gateway-a").unwrap();
    assert_ne!(first.control_token, second.control_token);
    assert_ne!(first.account_identity, second.account_identity);
}

#[test]
fn new_turns_invalidate_control_fingerprints() {
    let session = SessionRef {
        entry: String::new(),
        computer_id: "pc-a".into(),
        provider: Provider::Codex,
        environment: "local".into(),
        id: SID.into(),
    };
    let original = adapters::codex::parse_snapshot(&timeline(), &session, "gateway-a").unwrap();
    let mut value = timeline();
    value["rows"][0]["key"] = json!("next-turn-row");
    let next = adapters::codex::parse_snapshot(&value, &session, "gateway-a").unwrap();
    assert_ne!(original.control_token, next.control_token);
}

#[test]
fn missing_coding_identity_preserves_authenticated_chat_capabilities() {
    let session = SessionRef {
        entry: String::new(),
        computer_id: "pc-a".into(),
        provider: Provider::Codex,
        environment: "local".into(),
        id: SID.into(),
    };
    let mut value = timeline();
    value["meta"]["draftAccountIdentity"] = json!("");
    let current = adapters::codex::parse_snapshot(&value, &session, "gateway-a").unwrap();
    assert!(!current.account_identity.is_empty());
    assert!(current.capabilities.send);
    assert!(current.capabilities.approve);
    assert!(current.notice.is_empty());
    assert!(!current.history.messages.is_empty());

    value["meta"]
        .as_object_mut()
        .unwrap()
        .remove("draftAccountIdentity");
    let absent = adapters::codex::parse_snapshot(&value, &session, "gateway-a").unwrap();
    assert_eq!(current.account_identity, absent.account_identity);
    assert_eq!(current.control_token, absent.control_token);

    let other_gateway = adapters::codex::parse_snapshot(&value, &session, "gateway-b").unwrap();
    assert_ne!(current.account_identity, other_gateway.account_identity);
    assert_ne!(current.control_token, other_gateway.control_token);
    let known = adapters::codex::parse_snapshot(&timeline(), &session, "gateway-a").unwrap();
    assert_ne!(current.account_identity, known.account_identity);
    assert_ne!(current.control_token, known.control_token);

    let unauthenticated = adapters::codex::parse_snapshot(&value, &session, "").unwrap();
    assert!(unauthenticated.account_identity.is_empty());
    assert_eq!(unauthenticated.capabilities, CapabilitySet::default());
}

#[tokio::test]
async fn authenticated_chats_without_coding_identity_can_send_once() {
    for provider in [
        Provider::Codex,
        Provider::Claude,
        Provider::Deepseek,
        Provider::Zcode,
    ] {
        let (server, _dir, engine, session) = setup(provider).await;
        let (endpoint, mut value) = if provider == Provider::Codex {
            (format!("/api/sessions/{SID}/timeline"), timeline())
        } else {
            (
                format!("/api/desktop-sessions/{}/detail", provider.slug()),
                desktop(provider),
            )
        };
        let meta = if provider == Provider::Codex {
            &mut value["meta"]
        } else {
            &mut value
        };
        meta.as_object_mut().unwrap().remove("draftAccountIdentity");
        Mock::given(method("GET"))
            .and(path(endpoint))
            .respond_with(ResponseTemplate::new(200).set_body_json(value))
            .mount(&server)
            .await;

        let current = engine.snapshot(&session).await.unwrap();
        assert!(current.capabilities.send, "{provider:?}");
        assert!(current.notice.is_empty(), "{provider:?}");
        let scope = crate::persistence::Store::scope(&session, &current.account_identity).unwrap();
        assert!(engine.store.draft(&scope).unwrap().text.is_empty());

        let id = uuid::Uuid::new_v4().to_string();
        let (endpoint, _) = adapters::route(&session, "send");
        Mock::given(method("POST"))
            .and(path(endpoint))
            .and(header("Origin", server.uri()))
            .and(header("X-CSRF-Token", "synthetic-csrf"))
            .and(header(
                "Cookie",
                "codex_mobile_session_rotated=synthetic-cookie",
            ))
            .and(body_partial_json(
                json!({"id":id,"text":"Hello","mode":"send"}),
            ))
            .respond_with(
                ResponseTemplate::new(200).set_body_json(json!({"status":"accepted","id":id})),
            )
            .expect(1)
            .mount(&server)
            .await;
        for _ in 0..2 {
            let outcome = engine
                .send(
                    &session,
                    &current.control_token,
                    &id,
                    "Hello".into(),
                    vec![],
                    false,
                )
                .await
                .unwrap();
            assert_eq!(outcome.kind, OutcomeKind::Accepted, "{provider:?}");
        }
    }
}

#[test]
fn desktop_question_inputs_and_unsupported_requests_are_not_guessed() {
    let requests = adapters::approvals(
        &[
            json!({"id":"ask-a","tool":"AskUserQuestion","needsInput":true,"input":{"questions":[
                {"question":"Which option?","options":[{"label":"A","description":"First"}],"multiSelect":false}
            ]}}),
            json!({"id":"unknown","unrecognizedKind":true}),
            json!({"id":"large","tool":"Shell","input":{"command":"x".repeat(40_000)}}),
        ],
        Provider::Claude,
    );
    assert_eq!(requests[0].kind, ApprovalKind::Questions);
    assert_eq!(requests[0].questions[0].id, "Which option?");
    assert!(requests[0].can_accept);
    assert!(!requests[1].supported);
    assert!(requests[2].supported);
    assert!(requests[2].detail.contains(&"x".repeat(40_000)));
    let raw: Value = serde_json::from_str(&requests[2].metadata).unwrap();
    assert_eq!(raw["input"]["command"], "x".repeat(40_000));
}

#[tokio::test]
async fn desktop_baseline_methods_follow_the_known_backend_contract() {
    let (server, _dir, engine, session) = setup(Provider::Claude).await;
    let mut value = desktop(Provider::Claude);
    value["session"]["backend"] = json!("cowork");
    value["session"]["status"] = json!("active");
    value["capabilities"]
        .as_object_mut()
        .unwrap()
        .remove("send");
    value["capabilities"]
        .as_object_mut()
        .unwrap()
        .remove("stop");
    Mock::given(method("GET"))
        .and(path("/api/desktop-sessions/claude/detail"))
        .respond_with(ResponseTemplate::new(200).set_body_json(value))
        .mount(&server)
        .await;
    let snapshot = engine.snapshot(&session).await.unwrap();
    assert!(snapshot.capabilities.send);
    assert!(snapshot.capabilities.stop);
    assert!(snapshot.capabilities.approve);
}

#[tokio::test]
async fn approval_answers_preserve_numeric_ids_and_native_payloads() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    let mut value = timeline();
    value["meta"]["requests"] = json!([{"id":42,"method":"item/tool/requestUserInput",
        "params":{"questions":[{"id":"q1","question":"Choose","options":[{"label":"A"}]}]}}]);
    Mock::given(method("GET"))
        .and(path(format!("/api/sessions/{SID}/timeline")))
        .respond_with(ResponseTemplate::new(200).set_body_json(value))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path(format!("/api/sessions/{SID}/respond")))
        .and(body_partial_json(
            json!({"requestId":42,"response":{"answers":{"q1":["A"]}}}),
        ))
        .respond_with(ResponseTemplate::new(200).set_body_json(json!({"ok":true})))
        .expect(1)
        .mount(&server)
        .await;
    let current = engine.snapshot(&session).await.unwrap();
    let result = engine
        .respond(
            &session,
            &current.control_token,
            &uuid::Uuid::new_v4().to_string(),
            "42",
            true,
            vec![QuestionAnswer {
                question_id: "q1".into(),
                values: vec!["A".into()],
            }],
        )
        .await
        .unwrap();
    assert_eq!(result.kind, OutcomeKind::Accepted);
}

#[tokio::test]
async fn reused_subscription_id_can_still_be_cancelled_after_old_cleanup() {
    let (server, _dir, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    Mock::given(method("GET"))
        .and(path(format!("/api/sessions/{SID}/poll")))
        .respond_with(
            ResponseTemplate::new(200)
                .set_delay(Duration::from_secs(20))
                .set_body_json(json!({"state":null})),
        )
        .mount(&server)
        .await;
    let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
    let first_engine = engine.clone();
    let first_session = session.clone();
    let first_tx = tx.clone();
    let first = tokio::spawn(async move {
        first_engine
            .watch(first_session, "reused".into(), move |event| {
                first_tx.send(event).is_ok()
            })
            .await
    });
    tokio::time::timeout(Duration::from_secs(2), rx.recv())
        .await
        .unwrap()
        .unwrap();
    let second_engine = engine.clone();
    let second = tokio::spawn(async move {
        second_engine
            .watch(session, "reused".into(), move |event| {
                tx.send(event).is_ok()
            })
            .await
    });
    tokio::time::timeout(Duration::from_secs(2), rx.recv())
        .await
        .unwrap()
        .unwrap();
    first.await.unwrap().unwrap();
    engine.cancel("reused");
    tokio::time::timeout(Duration::from_secs(1), second)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
}

#[tokio::test]
async fn interrupted_write_leaves_a_durable_unknown_without_replay() {
    let (server, directory, engine, session) = setup(Provider::Codex).await;
    mount_snapshot(&server, Provider::Codex).await;
    Mock::given(method("POST"))
        .and(path(format!("/api/sessions/{SID}/send")))
        .respond_with(
            ResponseTemplate::new(200)
                .set_delay(Duration::from_secs(20))
                .set_body_json(json!({"status":"accepted"})),
        )
        .expect(1)
        .mount(&server)
        .await;
    let current = engine.snapshot(&session).await.unwrap();
    let id = uuid::Uuid::new_v4().to_string();
    let (other, target, token, operation) = (
        engine.clone(),
        session.clone(),
        current.control_token.clone(),
        id.clone(),
    );
    let task = tokio::spawn(async move {
        other
            .send(&target, &token, &operation, "Test".into(), vec![], false)
            .await
    });
    tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if server
                .received_requests()
                .await
                .unwrap()
                .iter()
                .any(|r| r.method == "POST")
            {
                break;
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .unwrap();
    task.abort();
    assert!(task.await.unwrap_err().is_cancelled());
    let reopened = Engine::new(
        engine.computer.clone(),
        directory.path().join("state.sqlite").to_str().unwrap(),
        "Android",
        None,
    )
    .unwrap();
    reopened.transport.authenticate().await.unwrap();
    let result = reopened
        .send(
            &session,
            &current.control_token,
            &id,
            "Test".into(),
            vec![],
            false,
        )
        .await
        .unwrap();
    assert_eq!(result.kind, OutcomeKind::Unknown);
    assert_eq!(
        reopened
            .store
            .pending(
                &crate::persistence::Store::scope(&session, &current.account_identity).unwrap()
            )
            .unwrap()
            .len(),
        1
    );
}

#[tokio::test]
async fn stale_unauthorized_read_does_not_revoke_a_newer_login() {
    let server = MockServer::start().await;
    auth(&server, "poll").await;
    let transport = Arc::new(Transport::new(&server.uri(), "Android", None).unwrap());
    transport.authenticate().await.unwrap();
    Mock::given(method("GET"))
        .and(path("/api/stale"))
        .respond_with(ResponseTemplate::new(401).set_delay(Duration::from_millis(250)))
        .mount(&server)
        .await;
    let other = transport.clone();
    let read = tokio::spawn(async move { other.get("/api/stale", &[]).await });
    tokio::time::timeout(Duration::from_secs(2), async {
        while !server
            .received_requests()
            .await
            .unwrap()
            .iter()
            .any(|r| r.url.path() == "/api/stale")
        {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    })
    .await
    .unwrap();
    transport.authenticate().await.unwrap();
    assert!(matches!(
        read.await.unwrap(),
        Err(BridgeError::Unauthenticated)
    ));
    assert!(transport.status().authenticated);
    assert!(transport.export_credentials().unwrap().is_some());
}

#[tokio::test]
async fn untrusted_tls_certificate_is_rejected_before_http() {
    crate::crypto_provider();
    use tokio_rustls::{TlsAcceptor, rustls};
    let certificate = rcgen::generate_simple_self_signed(vec!["localhost".into()]).unwrap();
    let key = rustls::pki_types::PrivatePkcs8KeyDer::from(certificate.signing_key.serialize_der());
    let config = rustls::ServerConfig::builder()
        .with_no_client_auth()
        .with_single_cert(vec![certificate.cert.der().clone()], key.into())
        .unwrap();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let server = tokio::spawn(async move {
        let (stream, _) = listener.accept().await.unwrap();
        TlsAcceptor::from(Arc::new(config))
            .accept(stream)
            .await
            .is_err()
    });
    let transport = Transport::new(&format!("https://localhost:{port}"), "Android", None).unwrap();
    assert!(transport.authenticate().await.is_err());
    assert!(
        tokio::time::timeout(Duration::from_secs(5), server)
            .await
            .unwrap()
            .unwrap()
    );
    assert!(!transport.status().authenticated);
}

#[tokio::test]
async fn ambiguous_creation_is_visible_and_review_is_scoped_to_its_computer() {
    let (server, _dir, engine, _) = setup(Provider::Codex).await;
    Mock::given(method("GET"))
        .and(path("/api/projects"))
        .respond_with(ResponseTemplate::new(200).set_body_json(
            json!({"projects":[{"key":"project-a","name":"Project","host":"local"}]}),
        ))
        .mount(&server)
        .await;
    Mock::given(method("POST"))
        .and(path("/api/sessions"))
        .respond_with(ResponseTemplate::new(500).set_body_json(json!({"error":"Unknown"})))
        .expect(1)
        .mount(&server)
        .await;
    let project = ProjectOption {
        entry: String::new(),
        key: "project-a".into(),
        name: "Project".into(),
        cwd: "/test".into(),
        environment: "local".into(),
        requires_message: false,
        provider: Provider::Codex,
    };
    let id = uuid::Uuid::new_v4().to_string();
    let result = engine
        .create(project.clone(), "A new chat".into(), "".into(), &id)
        .await
        .unwrap();
    assert_eq!(result.kind, OutcomeKind::Unknown);
    assert_eq!(
        engine
            .store
            .pending_creations("pc-a", &engine.transport.identity())
            .unwrap()[0]
            .project_key,
        "project-a"
    );
    engine
        .store
        .review_creation("another-pc", &engine.transport.identity(), &id, true)
        .unwrap();
    assert_eq!(
        engine
            .store
            .pending_creations("pc-a", &engine.transport.identity())
            .unwrap()
            .len(),
        1
    );
    engine
        .store
        .review_creation("pc-a", &engine.transport.identity(), &id, true)
        .unwrap();
    assert!(
        engine
            .store
            .pending_creations("pc-a", &engine.transport.identity())
            .unwrap()
            .is_empty()
    );
    assert_eq!(
        engine
            .create(project, "A new chat".into(), "".into(), &id)
            .await
            .unwrap()
            .kind,
        OutcomeKind::Unknown
    );
}
