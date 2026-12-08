//! The controller against a stand-in Mac over real TCP: pairing with commit/reveal and number
//! comparison, sign-in with code and token, refusals. The stand-in follows HostController.swift.

use macremote_lib::channel::ChannelEvent;
use macremote_lib::controller::{Controller, Events};
use macremote_lib::lan::Discovered;
use macremote_lib::proto::crypto::{commitment, comparison_code, HostHandshake, Identity, Session};
use macremote_lib::proto::frames;
use macremote_lib::proto::messages::{IceServerConfig, ReasonKey, SignalMessage};
use macremote_lib::store::Store;
use serde_json::Value;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;

#[derive(Default)]
struct Recorder(Mutex<Vec<(String, Value)>>);

impl Events for Recorder {
    fn emit(&self, event: &str, payload: Value) {
        self.0.lock().unwrap().push((event.to_string(), payload));
    }
}

const MAC_ID: &str = "6F1C2B9E-4D3A-4E8B-9C11-2A7F5D0E3B44";

struct FakeMac {
    stream: TcpStream,
    session: Session,
    client_key: [u8; 32],
}

impl FakeMac {
    async fn accept(listener: &TcpListener, identity: Identity) -> Self {
        let (mut stream, _) = listener.accept().await.unwrap();
        let mut handshake = HostHandshake::new(identity, Identity::generate());
        let first = frames::read(&mut stream).await.unwrap();
        frames::write(&mut stream, &handshake.reply(&first).unwrap()).await.unwrap();
        let third = frames::read(&mut stream).await.unwrap();
        let (session, client_key) = handshake.finish(&third).unwrap();
        FakeMac { stream, session, client_key }
    }

    async fn receive(&mut self) -> SignalMessage {
        let frame = frames::read(&mut self.stream).await.unwrap();
        SignalMessage::decode(&self.session.open(&frame).unwrap()).unwrap()
    }

    async fn send(&mut self, message: SignalMessage) {
        let frame = self.session.seal(&message.encode());
        frames::write(&mut self.stream, &frame).await.unwrap();
    }
}

struct Client {
    controller: Arc<tokio::sync::Mutex<Controller>>,
    events: Arc<Recorder>,
    store: Arc<Mutex<Store>>,
    _dir: TempDir,
}

struct TempDir(std::path::PathBuf);

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

impl Client {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("macremote-test-{}", uuid::Uuid::new_v4()));
        let store = Arc::new(Mutex::new(Store::open_in(dir.clone(), false).unwrap()));
        let events = Arc::new(Recorder::default());
        let (tx, mut rx) = mpsc::unbounded_channel::<(u64, ChannelEvent)>();
        let controller = Arc::new(tokio::sync::Mutex::new(Controller::new(events.clone(), store.clone(), tx, "Test PC".into())));
        // Like the app: channel events reach the controller on their own task.
        let pump = controller.clone();
        tokio::spawn(async move {
            while let Some((id, event)) = rx.recv().await {
                pump.lock().await.handle(id, event);
            }
        });
        Client { controller, events, store, _dir: TempDir(dir) }
    }

    /// Waits for a `session` event of `kind` and takes it from the list.
    async fn until(&mut self, kind: &str) -> Value {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(5);
        loop {
            let found = {
                let mut events = self.events.0.lock().unwrap();
                let index = events.iter().position(|(e, p)| e == "session" && p["type"] == kind);
                index.map(|i| events.remove(i).1)
            };
            if let Some(found) = found {
                return found;
            }
            if tokio::time::Instant::now() > deadline {
                panic!("no {kind}; events: {:?}", self.events.0.lock().unwrap());
            }
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    }
}

fn discovered(addr: SocketAddr) -> Discovered {
    Discovered { service: "Test Mac._macremote._tcp.local.".into(), name: "Test Mac".into(), id: Some(MAC_ID.into()), addrs: vec![addr] }
}

/// Pairs like the real Mac: code, commitment, nonce, reveal, both confirm; then the hello.
async fn pair(client: &mut Client, listener: &TcpListener, mac_identity: &Identity) -> FakeMac {
    let addr = listener.local_addr().unwrap();
    client.controller.lock().await.pair_lan(discovered(addr), "287082".into());
    let mut mac = FakeMac::accept(listener, mac_identity.clone()).await;
    let host_nonce = [9u8; 32];

    let mac_task = tokio::spawn(async move {
        let SignalMessage::PairRequest { public_key, code, device_name, .. } = mac.receive().await else { panic!("pairRequest") };
        assert_eq!(public_key, mac.client_key.to_vec(), "key of the handshake");
        assert_eq!(code, "287082");
        assert_eq!(device_name, "Test PC");
        let host_key = mac_identity_public(&mac);
        mac.send(SignalMessage::PairInfo {
            device_id: MAC_ID.into(),
            name: "Test\u{202E} Mac\n".into(),
            public_key: host_key.to_vec(),
            mac_id: "K7QXM4TZ".into(),
            commitment: commitment(&host_key, &mac.client_key, &host_nonce).to_vec(),
        })
        .await;
        let SignalMessage::PairNonce { nonce: client_nonce } = mac.receive().await else { panic!("pairNonce") };
        mac.send(SignalMessage::PairReveal { nonce: host_nonce.to_vec() }).await;
        let number = comparison_code(&host_key, &mac.client_key, &[&client_nonce[..], &host_nonce].concat());
        assert!(matches!(mac.receive().await, SignalMessage::PairConfirmed {}));
        mac.send(SignalMessage::PairConfirmed {}).await;
        (mac, number)
    });

    let comparing = client.until("comparing").await;
    assert_eq!(comparing["confirmHere"], true);
    client.controller.lock().await.confirm_comparison(true);
    let paired = client.until("paired").await;
    assert_eq!(paired["mac"]["name"], "Test Mac", "name sanitized");
    let (mac, number) = mac_task.await.unwrap();
    assert_eq!(comparing["code"], number, "both screens show the same number");
    mac
}

fn mac_identity_public(_mac: &FakeMac) -> [u8; 32] {
    MAC_IDENTITY.with(|k| k.public_key())
}

thread_local! {
    static MAC_IDENTITY: Identity = Identity::from_bytes([42u8; 32]);
}

fn mac_identity() -> Identity {
    Identity::from_bytes([42u8; 32])
}

#[tokio::test]
async fn pairs_then_signs_in_and_forwards_webrtc() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mut client = Client::new();
    let mut mac = pair(&mut client, &listener, &mac_identity()).await;
    assert_eq!(client.store.lock().unwrap().state.macs.len(), 1);

    // Right after pairing, the hello needs no code.
    let SignalMessage::Hello { code, device_id, .. } = mac.receive().await else { panic!("hello") };
    assert_eq!(code, None);
    assert_eq!(device_id, client.store.lock().unwrap().state.device_id);
    mac.send(SignalMessage::Accepted { platform: Some("mac".into()) }).await;
    mac.send(SignalMessage::SessionToken { token: "tok".into() }).await;
    mac.send(SignalMessage::IceConfig {
        servers: vec![IceServerConfig { urls: vec!["turn:evil.example".into(), "turns:turn.cloudflare.com:443".into()], username: None, credential: None }],
        relay_only: false,
    })
    .await;
    mac.send(SignalMessage::Offer { sdp: "v=0".into() }).await;
    client.until("accepted").await;
    let ice = client.until("signal").await;
    assert_eq!(ice["message"]["iceConfig"]["servers"][0]["urls"], serde_json::json!(["turns:turn.cloudflare.com:443"]));
    let offer = client.until("signal").await;
    assert_eq!(offer["message"]["offer"]["sdp"], "v=0");

    // The UI may send an answer, but nothing else.
    client.controller.lock().await.send_from_ui(serde_json::json!({ "answer": { "sdp": "v=0 answer" } })).unwrap();
    assert!(client.controller.lock().await.send_from_ui(serde_json::json!({ "pairConfirmed": {} })).is_err());
    assert!(matches!(mac.receive().await, SignalMessage::Answer { .. }));

    // The Mac ends the session.
    mac.send(SignalMessage::Bye {}).await;
    assert_eq!(client.until("ended").await["reason"], "macEnded");

    // Next time the token goes along; an expired token asks for the code without an error.
    client.controller.lock().await.connect(MAC_ID, None, Some(discovered(listener.local_addr().unwrap())));
    let mut mac = FakeMac::accept(&listener, mac_identity()).await;
    let SignalMessage::Hello { code, .. } = mac.receive().await else { panic!("hello") };
    assert_eq!(code.as_deref(), Some("t:tok"));
    mac.send(SignalMessage::Denied { reason: "Session expired.".into(), key: Some(ReasonKey { id: "sessionExpired".into(), minutes: None, detail: None, name: None }) }).await;
    let needs = client.until("needsCode").await;
    assert!(needs.get("reason").is_none());

    // With a code.
    client.controller.lock().await.connect(MAC_ID, Some("123 456".into()), Some(discovered(listener.local_addr().unwrap())));
    let mut mac = FakeMac::accept(&listener, mac_identity()).await;
    let SignalMessage::Hello { code, .. } = mac.receive().await else { panic!("hello") };
    assert_eq!(code.as_deref(), Some("123456"));
    mac.send(SignalMessage::Denied { reason: "Wrong code.".into(), key: Some(ReasonKey { id: "wrongCode".into(), minutes: None, detail: None, name: None }) }).await;
    assert_eq!(client.until("needsCode").await["key"]["id"], "wrongCode");
}

#[tokio::test]
async fn another_mac_with_the_same_address_is_refused() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mut client = Client::new();
    let _ = pair(&mut client, &listener, &mac_identity()).await;
    client.until("ended").await; // the paired connection drops with the stand-in

    // Same Bonjour ID, different key: the handshake fails before anything is sent.
    client.controller.lock().await.connect(MAC_ID, None, Some(discovered(listener.local_addr().unwrap())));
    let mut imposter = tokio::spawn({
        async move {
            let (mut stream, _) = listener.accept().await.unwrap();
            let mut handshake = HostHandshake::new(Identity::generate(), Identity::generate());
            let first = frames::read(&mut stream).await.unwrap();
            frames::write(&mut stream, &handshake.reply(&first).unwrap()).await.unwrap();
            frames::read(&mut stream).await.is_err()
        }
    });
    assert_eq!(client.until("ended").await["reason"], "wrongHost");
    assert!((&mut imposter).await.unwrap(), "client sent nothing after the wrong key");
}

#[tokio::test]
async fn a_wrong_commitment_aborts_pairing() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mut client = Client::new();
    client.controller.lock().await.pair_lan(discovered(listener.local_addr().unwrap()), "287082".into());
    let mut mac = FakeMac::accept(&listener, mac_identity()).await;
    let host_key = mac_identity().public_key();
    let _ = mac.receive().await;
    mac.send(SignalMessage::PairInfo {
        device_id: MAC_ID.into(),
        name: "Mac".into(),
        public_key: host_key.to_vec(),
        mac_id: "K7QXM4TZ".into(),
        commitment: commitment(&host_key, &mac.client_key, &[1u8; 32]).to_vec(),
    })
    .await;
    let _ = mac.receive().await;
    // Reveals a different nonce than committed: a man in the middle steering the number.
    mac.send(SignalMessage::PairReveal { nonce: vec![2u8; 32] }).await;
    assert_eq!(client.until("ended").await["reason"], "macNotIdentified");
    assert!(client.store.lock().unwrap().state.macs.is_empty());
}

#[tokio::test]
async fn pair_info_with_another_key_aborts() {
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let mut client = Client::new();
    client.controller.lock().await.pair_lan(discovered(listener.local_addr().unwrap()), "287082".into());
    let mut mac = FakeMac::accept(&listener, mac_identity()).await;
    let _ = mac.receive().await;
    mac.send(SignalMessage::PairInfo {
        device_id: MAC_ID.into(),
        name: "Mac".into(),
        public_key: vec![5u8; 32],
        mac_id: "K7QXM4TZ".into(),
        commitment: vec![0u8; 32],
    })
    .await;
    assert_eq!(client.until("ended").await["reason"], "macNotIdentified");
}
