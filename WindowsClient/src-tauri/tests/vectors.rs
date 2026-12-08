//! The Windows client against the protocol test vectors of the Swift kit (docs/PROTOCOL.md).

use macremote_lib::proto::crypto::*;
use macremote_lib::proto::frames;
use macremote_lib::proto::messages::*;
use serde_json::Value;
use sha2::{Digest, Sha256};

fn vectors() -> Value {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../Packages/MacRemoteKit/TestVectors/protocol-v1.json");
    serde_json::from_str(&std::fs::read_to_string(path).expect("vector file")).expect("vector JSON")
}

fn h(value: &Value) -> Vec<u8> {
    hex::decode(value.as_str().expect("hex string")).expect("hex")
}

fn label(name: &str) -> [u8; 32] {
    Sha256::digest(format!("macremote-vector:{name}").as_bytes()).into()
}

fn key(name: &str) -> Identity {
    Identity::from_bytes(label(name))
}

#[test]
fn keys_match() {
    let v = vectors();
    for (name, entry) in v["keys"].as_object().unwrap() {
        assert_eq!(hex::encode(key(name).public_key()), entry["publicKey"].as_str().unwrap(), "{name}");
        assert_eq!(hex::encode(key(name).to_bytes()), entry["privateKey"].as_str().unwrap(), "{name}");
    }
}

#[test]
fn lan_handshake_and_frames() {
    let v = vectors();
    let lan = &v["lanHandshake"];
    let host_public = key("host-identity").public_key();
    let client = ClientHandshake::with_ephemeral(key("client-identity"), Some(host_public), key("client-ephemeral"));
    assert_eq!(client.first_message().to_vec(), h(&lan["message1"]));
    assert_eq!(frames::encode(&client.first_message()), h(&lan["message1Wire"]));

    let result = client.finish(&h(&lan["message2"])).unwrap();
    assert_eq!(result.message, h(&lan["message3"]));
    assert_eq!(result.host_key, host_public);
    let mut session = result.session;
    assert_eq!(session.send_key().to_vec(), h(&lan["clientSendKey"]));
    assert_eq!(session.receive_key().to_vec(), h(&lan["clientReceiveKey"]));

    for frame in lan["frames"].as_array().unwrap() {
        let plaintext = h(&frame["plaintext"]);
        if frame["from"] == "client" {
            let sealed = session.seal(&plaintext);
            assert_eq!(sealed, h(&frame["frame"]));
            assert_eq!(frames::encode(&sealed), h(&frame["wire"]));
        } else {
            assert_eq!(session.open(&h(&frame["frame"])).unwrap(), plaintext);
        }
    }

    // The stand-in host used by the integration tests agrees as well.
    let mut host = HostHandshake::new(key("host-identity"), key("host-ephemeral"));
    assert_eq!(host.reply(&h(&lan["message1"])).unwrap(), h(&lan["message2"]));
    let (_, client_key) = host.finish(&h(&lan["message3"])).unwrap();
    assert_eq!(client_key, key("client-identity").public_key());
}

#[test]
fn wrong_host_is_refused() {
    let v = vectors();
    let client = ClientHandshake::with_ephemeral(key("client-identity"), Some([7u8; 32]), key("client-ephemeral"));
    assert_eq!(client.finish(&h(&v["lanHandshake"]["message2"])).err(), Some(CryptoError::WrongHost));
}

#[test]
fn tampered_frame_fails() {
    let v = vectors();
    let lan = &v["lanHandshake"];
    let client = ClientHandshake::with_ephemeral(key("client-identity"), None, key("client-ephemeral"));
    let mut session = client.finish(&h(&lan["message2"])).unwrap().session;
    let mut frame = h(&lan["frames"][2]["frame"]);
    frame[0] ^= 1;
    assert!(session.open(&frame).is_err());
}

#[test]
fn relay() {
    let v = vectors();
    let r = &v["relay"];
    let shared = relay_shared_key(&key("client-identity"), &key("host-identity").public_key()).unwrap();
    assert_eq!(shared.to_vec(), h(&r["sharedKey"]));
    assert_eq!(relay_shared_key(&key("host-identity"), &key("client-identity").public_key()).unwrap(), shared);
    assert_eq!(stream_id(&shared, r["clientDeviceID"].as_str().unwrap()), r["clientStreamID"].as_str().unwrap());
    assert_eq!(stream_id(&shared, r["hostDeviceID"].as_str().unwrap()), r["hostStreamID"].as_str().unwrap());

    for (boxed, plain, name) in [
        ("messageBox", "envelopePlaintext", "messageRecordName"),
        ("pairRequestBox", "pairRequestPlaintext", "pairRequestRecordName"),
    ] {
        let sealed = h(&r[boxed]);
        let record = r[name].as_str().unwrap();
        assert_eq!(relay_open(&sealed, &shared, record).unwrap(), h(&r[plain]));
        let nonce: [u8; 12] = sealed[..12].try_into().unwrap();
        assert_eq!(relay_seal_with_nonce(&h(&r[plain]), &shared, record, nonce), sealed);
        assert!(relay_open(&sealed, &shared, "m-other-0").is_err(), "record name is authenticated");
    }

    let envelope: Envelope = serde_json::from_slice(&h(&r["envelopePlaintext"])).unwrap();
    assert_eq!(envelope.sent, 786_024_000.0);
    assert!(matches!(envelope.message, SignalMessage::Hello { ref code, .. } if code.as_deref() == Some("287082")));
    let payload: PairPayload = serde_json::from_slice(&h(&r["pairRequestPlaintext"])).unwrap();
    assert_eq!(payload.device_id, r["clientDeviceID"].as_str().unwrap());
}

#[test]
fn pairing() {
    let v = vectors();
    let p = &v["pairing"];
    let (host, client) = (key("host-identity").public_key(), key("client-identity").public_key());
    let (host_nonce, client_nonce) = (h(&p["hostNonce"]), h(&p["clientNonce"]));
    assert_eq!(commitment(&host, &client, &host_nonce).to_vec(), h(&p["commitment"]));
    let lan_nonces = [client_nonce.clone(), host_nonce.clone()].concat();
    assert_eq!(comparison_code(&host, &client, &lan_nonces), p["lanComparisonCode"].as_str().unwrap());
    assert_eq!(comparison_code(&host, &client, &host_nonce), p["relayComparisonCode"].as_str().unwrap());
}

#[test]
fn mac_ids() {
    let v = vectors();
    for case in v["pairingCodes"].as_array().unwrap() {
        assert_eq!(normalize_mac_id(case["input"].as_str().unwrap()).as_deref(), case["normalized"].as_str());
    }
}

#[test]
fn signal_messages() {
    let v = vectors();
    let mut seen = 0;
    for message in v["messages"].as_array().unwrap() {
        if message["channel"] != "signaling" {
            continue;
        }
        seen += 1;
        let json = message["json"].as_str().unwrap();
        let decoded = SignalMessage::decode(json.as_bytes())
            .unwrap_or_else(|e| panic!("{}: {e}", message["name"]));
        // Our encoding is the same JSON value (key order does not matter).
        let ours: Value = serde_json::from_slice(&decoded.encode()).unwrap();
        let theirs: Value = serde_json::from_str(json).unwrap();
        assert_eq!(ours, theirs, "{}", message["name"]);
    }
    assert_eq!(seen, 22);
}

#[test]
fn unknown_messages_and_fields() {
    assert!(SignalMessage::decode(br#"{"somethingNew":{}}"#).is_err());
    let msg = SignalMessage::decode(br#"{"accepted":{"extra":1}}"#).unwrap();
    assert_eq!(msg, SignalMessage::Accepted { platform: None });
    let msg = SignalMessage::decode(br#"{"denied":{"key":{"id":"futureReason","x":1},"reason":"Text"}}"#).unwrap();
    assert!(matches!(msg, SignalMessage::Denied { key: Some(ReasonKey { ref id, .. }), .. } if id == "futureReason"));
    let msg = SignalMessage::decode(br#"{"hello":{"deviceID":"A","deviceName":"B","code":null}}"#).unwrap();
    assert!(matches!(msg, SignalMessage::Hello { code: None, .. }));
}

#[test]
fn ice_servers_are_filtered() {
    let servers = vec![
        IceServerConfig { urls: vec!["turns:turn.cloudflare.com:443?transport=tcp".into(), "turn:evil.example:3478".into()], username: Some("u".into()), credential: Some("c".into()) },
        IceServerConfig { urls: vec!["stun:192.168.1.1:3478".into()], username: None, credential: None },
        IceServerConfig { urls: vec!["turn:fakecloudflare.com".into(), "turn:".into(), ":".into()], username: None, credential: None },
    ];
    let trusted = IceServerConfig::trusted(&servers);
    assert_eq!(trusted.len(), 1);
    assert_eq!(trusted[0].urls, vec!["turns:turn.cloudflare.com:443?transport=tcp".to_string()]);
}
