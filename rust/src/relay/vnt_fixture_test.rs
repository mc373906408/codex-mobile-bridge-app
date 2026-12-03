//! Opt-in real Go/Python/VNTS/Rust fixture; never uses the user's accounts.
use super::*;
use sha2::{Digest, Sha256};
use std::sync::OnceLock;
use tokio_tungstenite::{Connector, tungstenite::http::Uri};

struct FixtureTrust {
    origin: String,
    authority: String,
    client: reqwest::Client,
    connector: Connector,
    pin: String,
}

static TRUST: OnceLock<FixtureTrust> = OnceLock::new();

pub(super) fn fixture_http(origin: &str) -> Option<reqwest::Client> {
    TRUST
        .get()
        .filter(|trust| trust.origin == origin)
        .map(|trust| trust.client.clone())
}

pub(super) fn fixture_tls(uri: &Uri) -> Option<Connector> {
    TRUST
        .get()
        .filter(|trust| {
            uri.authority()
                .is_some_and(|authority| authority.as_str() == trust.authority)
        })
        .map(|trust| trust.connector.clone())
}

pub(super) async fn fixture_runtime(
    settings: bridge_vnt::Settings,
) -> anyhow::Result<bridge_vnt::Runtime> {
    if let Some(trust) = TRUST.get().filter(|trust| {
        settings.server == format!("wss://{}/v1/transport/connect", trust.authority)
    }) {
        return bridge_vnt::Runtime::start_fixture(settings, &trust.pin).await;
    }
    bridge_vnt::Runtime::start(settings).await
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
#[ignore = "requires the isolated cross-language VNT fixture"]
async fn real_vnt_fixture_survives_cloud_loss_and_obeys_revocation() {
    let path = std::env::var("BRIDGE_VNT_FIXTURE").expect("fixture path required");
    let fixture: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    let direct = std::env::var("BRIDGE_VNT_TEST_DIRECT_PORT").is_ok();
    let origin = fixture["origin"].as_str().unwrap();
    assert!(origin.starts_with("https://127.0.0.1:"));
    let pem = std::fs::read(fixture["certificate"].as_str().unwrap()).unwrap();
    let der = |pem: &[u8]| {
        STANDARD
            .decode(
                std::str::from_utf8(pem)
                    .unwrap()
                    .lines()
                    .filter(|line| !line.starts_with("-----"))
                    .collect::<String>(),
            )
            .unwrap()
    };
    let cert = der(&pem);
    let ca = std::fs::read(fixture["ca"].as_str().unwrap()).unwrap();
    let mut roots = rustls::RootCertStore::empty();
    roots.add(der(&ca).into()).unwrap();
    crate::crypto_provider();
    let connector = Connector::Rustls(Arc::new(
        rustls::ClientConfig::builder()
            .with_root_certificates(roots)
            .with_no_client_auth(),
    ));
    let client = reqwest::Client::builder()
        .no_proxy()
        .tls_certs_only([reqwest::Certificate::from_pem(&ca).unwrap()])
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(15))
        .build()
        .unwrap();
    assert!(
        client
            .get(format!("{origin}/v1/capabilities"))
            .send()
            .await
            .expect("fixture TLS connection failed")
            .status()
            .is_success()
    );
    assert!(
        TRUST
            .set(FixtureTrust {
                origin: origin.into(),
                authority: origin.trim_start_matches("https://").into(),
                connector,
                client: client.clone(),
                pin: Sha256::digest(&cert)
                    .iter()
                    .map(|byte| format!("{byte:02x}"))
                    .collect()
            })
            .is_ok()
    );
    let account = login(
        origin.into(),
        "relogin-user".into(),
        "synthetic-relogin-password-123".into(),
        None,
    )
    .await
    .unwrap();
    let discovered = request_pairing(
        &account.credentials,
        CloudGateway {
            origin: origin.into(),
            id: fixture["gateway"]["id"].as_str().unwrap().into(),
            control_public_key: fixture["gateway"]["control_public_key"]
                .as_str()
                .unwrap()
                .into(),
            name: "Synthetic Desktop".into(),
            online: true,
        },
        &account.account_id,
        None,
    )
    .await
    .unwrap();
    let enrollment = prepare_discovery(
        discovered.clone(),
        &account.credentials,
        "VNT fixture".into(),
    )
    .unwrap();
    let relay = Relay::new(
        enrollment.computer.relay.as_ref().unwrap(),
        &enrollment.binding_credentials,
    )
    .unwrap();
    let proof = relay.pairing_state().await.unwrap();
    assert_eq!(proof.status, "pending");
    let control = fixture["control"].as_str().unwrap();
    assert!(control.starts_with("http://127.0.0.1:"));
    let qr: Value = reqwest::Client::new()
        .post(format!("{control}/challenge"))
        .json(&json!({"binding":discovered.binding_id,"code":proof.safety_code}))
        .send()
        .await
        .unwrap()
        .error_for_status()
        .unwrap()
        .json()
        .await
        .unwrap();
    relay
        .confirm_pairing_scan(qr["payload"].as_str().unwrap())
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(20), async {
        loop {
            if let Ok(state) = relay.pairing_state().await {
                if state.status == "active" {
                    break;
                }
            }
            tokio::time::sleep(Duration::from_millis(250)).await;
        }
    })
    .await
    .expect("desktop did not confirm pair proof");
    for _ in 0..80 {
        relay
            .request(Method::GET, "/api/clients", None, "")
            .await
            .unwrap()
            .bytes()
            .await
            .unwrap();
        if relay.transport_status().path == if direct { "p2p" } else { "relay" } {
            break;
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    assert_eq!(
        relay.transport_status().path,
        if direct { "p2p" } else { "relay" },
        "requested VNT path was not available"
    );
    let before = relay.transport_status();
    for _ in 0..20 {
        relay
            .request(Method::GET, "/api/clients", None, "")
            .await
            .unwrap()
            .bytes()
            .await
            .unwrap();
    }
    let after = relay.transport_status();
    if direct {
        assert!(after.p2p_received > before.p2p_received && after.p2p_sent > before.p2p_sent);
        assert_eq!(after.relay_received, before.relay_received);
    } else {
        assert!(
            after.relay_received > before.relay_received && after.relay_sent > before.relay_sent
        );
        assert_eq!(after.p2p_received, 0);
    }
    let thread = "11111111-1111-4111-8111-111111111111";
    let file =
        format!("/api/sessions/{thread}/uploads/22222222-2222-4222-8222-222222222222/preview");
    let (download, parallel) = tokio::join!(
        relay.request(Method::GET, &file, None, ""),
        relay.request(Method::GET, "/api/clients", None, "")
    );
    assert!(parallel.unwrap().status().is_success());
    let bytes = download.unwrap().bytes().await.unwrap();
    assert_eq!(bytes.len(), 20 * 1024 * 1024);
    assert!(bytes.iter().all(|byte| *byte == b'P'));
    let write = format!("/api/sessions/{thread}/send");
    assert!(
        relay
            .request(
                Method::POST,
                &write,
                Some(b"{}".to_vec()),
                "application/json"
            )
            .await
            .is_err()
    );
    relay
        .request(Method::GET, "/api/clients", None, "")
        .await
        .unwrap()
        .bytes()
        .await
        .unwrap();
    let desktop: Value = reqwest::Client::new()
        .get(format!("{}/status", fixture["control"].as_str().unwrap()))
        .send()
        .await
        .unwrap()
        .json()
        .await
        .unwrap();
    assert_eq!(
        desktop["http_reads"][format!("POST {write}")],
        1,
        "unknown write was replayed"
    );
    if direct {
        client
            .post(format!("{origin}/.test/network"))
            .json(&json!({"offline":true}))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
        tokio::time::sleep(Duration::from_secs(3)).await;
        assert_eq!(relay.transport_status().path, "p2p");
        relay
            .request(Method::GET, "/api/clients", None, "")
            .await
            .unwrap()
            .bytes()
            .await
            .unwrap();
        client
            .post(format!("{origin}/.test/network"))
            .json(&json!({"offline":false}))
            .send()
            .await
            .unwrap()
            .error_for_status()
            .unwrap();
    }
    client
        .post(format!("{origin}/.test/revoke"))
        .json(&json!({"binding":discovered.binding_id}))
        .send()
        .await
        .unwrap();
    for _ in 0..60 {
        if !relay.transport_status().connected {
            break;
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
    assert!(
        !relay.transport_status().connected,
        "revocation did not close the direct path"
    );
    assert!(
        relay
            .request(Method::GET, "/api/clients", None, "")
            .await
            .is_err()
    );
    println!(
        "VNT fixture: path={}, direct bytes={}, VNTS bytes={}, revocation passed",
        after.path, after.p2p_received, after.relay_received
    );
    relay.revoke().await;
}
