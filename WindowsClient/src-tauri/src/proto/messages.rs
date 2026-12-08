//! Signaling messages in the JSON form of Swift's `Codable` (docs/PROTOCOL.md §4):
//! `{"case":{"label":value}}`, unlabeled values as `_0`, bytes as Base64, no stable key order.
//! Control and file messages are built in the UI (ui/protocol.js), as the data channels live there.

use serde::{Deserialize, Serialize};

mod b64 {
    use base64::engine::general_purpose::STANDARD;
    use base64::Engine;
    use serde::{Deserialize, Deserializer, Serializer};

    pub fn serialize<S: Serializer>(bytes: &Vec<u8>, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&STANDARD.encode(bytes))
    }

    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Vec<u8>, D::Error> {
        let text = String::deserialize(d)?;
        STANDARD.decode(text).map_err(serde::de::Error::custom)
    }
}

/// Why the Mac refused (`{"id":"lockedOut","minutes":4}`); unknown ids fall back to the text.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct ReasonKey {
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub minutes: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub detail: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct IceServerConfig {
    pub urls: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub username: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub credential: Option<String>,
}

impl IceServerConfig {
    /// Only STUN/TURN at Cloudflare (D27): a malicious Mac must not make us open connections
    /// to arbitrary hosts. At most 4 servers with 8 URLs each.
    pub fn trusted(servers: &[IceServerConfig]) -> Vec<IceServerConfig> {
        servers
            .iter()
            .take(4)
            .filter_map(|server| {
                let urls: Vec<String> = server
                    .urls
                    .iter()
                    .take(8)
                    .filter(|url| {
                        let Some((scheme, rest)) = url.split_once(':') else { return false };
                        if !["stun", "turn", "turns"].contains(&scheme.to_lowercase().as_str()) {
                            return false;
                        }
                        let host = rest.split('?').next().unwrap_or("").split(':').next().unwrap_or("").to_lowercase();
                        !host.is_empty() && (host == "cloudflare.com" || host.ends_with(".cloudflare.com"))
                    })
                    .cloned()
                    .collect();
                (!urls.is_empty()).then(|| IceServerConfig {
                    urls,
                    username: server.username.clone(),
                    credential: server.credential.clone(),
                })
            })
            .collect()
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub enum SignalMessage {
    #[serde(rename = "hello")]
    Hello {
        #[serde(rename = "deviceName")]
        device_name: String,
        #[serde(rename = "deviceID")]
        device_id: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        code: Option<String>,
    },
    /// `platform` is "mac" or "windows" (D32); older hosts leave it out (then it is a Mac).
    #[serde(rename = "accepted")]
    Accepted {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        platform: Option<String>,
    },
    #[serde(rename = "rejected")]
    Rejected {},
    #[serde(rename = "codeRequired")]
    CodeRequired {},
    #[serde(rename = "denied")]
    Denied {
        reason: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        key: Option<ReasonKey>,
    },
    #[serde(rename = "sessionToken")]
    SessionToken {
        #[serde(rename = "_0")]
        token: String,
    },
    #[serde(rename = "offer")]
    Offer { sdp: String },
    #[serde(rename = "answer")]
    Answer { sdp: String },
    #[serde(rename = "candidate")]
    Candidate {
        sdp: String,
        #[serde(rename = "sdpMLineIndex")]
        sdp_mline_index: i32,
        #[serde(rename = "sdpMid", default, skip_serializing_if = "Option::is_none")]
        sdp_mid: Option<String>,
    },
    #[serde(rename = "bye")]
    Bye {},
    #[serde(rename = "pairRequest")]
    PairRequest {
        #[serde(rename = "deviceName")]
        device_name: String,
        #[serde(rename = "deviceID")]
        device_id: String,
        #[serde(rename = "publicKey", with = "b64")]
        public_key: Vec<u8>,
        code: String,
    },
    #[serde(rename = "pairInfo")]
    PairInfo {
        #[serde(rename = "deviceID")]
        device_id: String,
        name: String,
        #[serde(rename = "publicKey", with = "b64")]
        public_key: Vec<u8>,
        #[serde(rename = "macID")]
        mac_id: String,
        #[serde(with = "b64")]
        commitment: Vec<u8>,
    },
    #[serde(rename = "pairNonce")]
    PairNonce {
        #[serde(rename = "_0", with = "b64")]
        nonce: Vec<u8>,
    },
    #[serde(rename = "pairReveal")]
    PairReveal {
        #[serde(rename = "_0", with = "b64")]
        nonce: Vec<u8>,
    },
    #[serde(rename = "pairConfirmed")]
    PairConfirmed {},
    #[serde(rename = "iceConfig")]
    IceConfig {
        servers: Vec<IceServerConfig>,
        #[serde(rename = "relayOnly")]
        relay_only: bool,
    },
}

impl SignalMessage {
    pub fn encode(&self) -> Vec<u8> {
        serde_json::to_vec(self).expect("signal messages always encode")
    }

    pub fn decode(data: &[u8]) -> Result<Self, serde_json::Error> {
        serde_json::from_slice(data)
    }
}

/// Seconds between 1970-01-01 and 2001-01-01, Swift's reference date for `Date` in JSON.
pub const REFERENCE_DATE_OFFSET: f64 = 978_307_200.0;

/// Content of an `m-<stream>-<n>` relay record.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Envelope {
    pub session: String,
    pub message: SignalMessage,
    /// Seconds since 2001-01-01.
    pub sent: f64,
    /// The Mac's real name, sealed in its pairing replies after the code check; the public
    /// `host-` record only carries a placeholder. Older Macs leave it out.
    #[serde(rename = "hostName", default, skip_serializing_if = "Option::is_none")]
    pub host_name: Option<String>,
}

/// Content of a `pairreq-<MacID>-<n>` relay record.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PairPayload {
    #[serde(rename = "deviceID")]
    pub device_id: String,
    #[serde(rename = "deviceName")]
    pub device_name: String,
    pub code: String,
}

pub fn now_since_reference() -> f64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_secs_f64())
        .unwrap_or(0.0)
        - REFERENCE_DATE_OFFSET
}
