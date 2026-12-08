//! Internet route: the iCloud relay of the iPad (`RelayMailbox.swift`), spoken over CloudKit Web
//! Services (docs/PROTOCOL.md §6, D28). Records are addressed by name only; the user signs in once
//! with any Apple ID (the public database belongs to nobody). The API token belongs to the app,
//! created once by the developer in the CloudKit Console.

use crate::channel::{Channel, ChannelEvent, EventSender, Outgoing, Route};
use crate::controller::Events;
use crate::proto::crypto::{relay_open, relay_seal, relay_shared_key, stream_id, Identity};
use crate::proto::messages::{now_since_reference, Envelope, PairPayload, SignalMessage};
use crate::store::{PairedMac, Store};
use base64::engine::general_purpose::STANDARD;
use base64::Engine;
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

pub const CONTAINER: &str = "iCloud.com.felixbaumann.macremote";
const API_BASE: &str = "https://api.apple-cloudkit.com/database/1";
const LOOKAHEAD: i64 = 5;
const GAP_TIMEOUT: Duration = Duration::from_secs(10);
const HEAD_INTERVAL: Duration = Duration::from_secs(30);
const DELETE_AFTER: Duration = Duration::from_secs(300);
const PAIRING_TIMEOUT: Duration = Duration::from_secs(180);
const HOST_REFRESH: Duration = Duration::from_secs(15);
const IDLE_POLL: Duration = Duration::from_secs(10);
/// A relay session whose Mac sent nothing back in this time ends with `relayTimedOut`
/// (the Mac polls every few seconds while it is online).
const CONNECT_TIMEOUT: Duration = Duration::from_secs(60);
/// Numbers tried per message when the name is taken.
const SEND_ATTEMPTS: usize = 3;

// MARK: Configuration

#[derive(Debug, Clone)]
pub struct RelayConfig {
    pub environment: String,
    pub api_token: String,
}

impl RelayConfig {
    /// Built into the app (`MACREMOTE_CK_API_TOKEN`, `MACREMOTE_CK_ENVIRONMENT` at build time).
    /// Debug builds only: `cloudkit.json` in the data folder overrides it for tests against a
    /// Debug Mac (`{"apiToken": "…", "environment": "development"}`). Release builds never read
    /// that file, so a file on a USB stick can't send the client to another container token.
    pub fn load(dir: &std::path::Path) -> Option<Self> {
        #[cfg(debug_assertions)]
        if let Some(config) = Self::from_file(dir) {
            return Some(config);
        }
        #[cfg(not(debug_assertions))]
        let _ = dir;
        Self::new(option_env!("MACREMOTE_CK_API_TOKEN")?, option_env!("MACREMOTE_CK_ENVIRONMENT").unwrap_or("production"))
    }

    /// `None` without a token or with an environment other than exactly `development` or
    /// `production` (it becomes part of the URL path).
    pub fn new(api_token: &str, environment: &str) -> Option<Self> {
        if api_token.is_empty() {
            return None;
        }
        if !matches!(environment, "development" | "production") {
            log::error!("relay: unknown CloudKit environment, internet access off");
            return None;
        }
        Some(RelayConfig { api_token: api_token.to_string(), environment: environment.to_string() })
    }

    #[cfg(debug_assertions)]
    fn from_file(dir: &std::path::Path) -> Option<Self> {
        let text = std::fs::read_to_string(dir.join("cloudkit.json")).ok()?;
        let value = serde_json::from_str::<Value>(&text).ok()?;
        Self::new(value["apiToken"].as_str()?, value["environment"].as_str().unwrap_or("production"))
    }
}

// MARK: CloudKit Web Services

#[derive(Debug)]
pub enum CkError {
    /// Sign-in needed; `url` opens Apple's sign-in page. `token` is the web auth token the
    /// failing request used: only that token is cleared, not a newer one.
    AuthRequired { url: Option<String>, token: Option<String> },
    Failed(String),
}

impl std::fmt::Display for CkError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            CkError::AuthRequired { .. } => write!(f, "sign-in required"),
            CkError::Failed(text) => write!(f, "{text}"),
        }
    }
}

#[derive(Debug, Clone)]
pub struct CkRecord {
    pub name: String,
    pub fields: serde_json::Map<String, Value>,
    /// Milliseconds since 1970.
    pub created: Option<i64>,
}

impl CkRecord {
    fn bytes(&self, field: &str) -> Option<Vec<u8>> {
        STANDARD.decode(self.fields.get(field)?["value"].as_str()?).ok()
    }

    fn string(&self, field: &str) -> Option<String> {
        Some(self.fields.get(field)?["value"].as_str()?.to_string())
    }

    fn int(&self, field: &str) -> Option<i64> {
        let value = &self.fields.get(field)?["value"];
        value.as_i64().or_else(|| value.as_f64().map(|v| v as i64))
    }
}

#[derive(Debug, PartialEq)]
enum CreateResult {
    Created,
    /// The name is taken (another device, or an earlier save went through unnoticed).
    Taken,
}

/// Keeps a rotated web auth token where the original one is stored.
type TokenSink = Box<dyn Fn(&str) + Send + Sync>;

pub struct CloudKit {
    config: RelayConfig,
    base: String,
    http: reqwest::Client,
    web_auth_token: Mutex<Option<String>>,
    on_rotate: Option<TokenSink>,
}

impl CloudKit {
    fn new(config: RelayConfig, base: &str, token: Option<String>, on_rotate: Option<TokenSink>) -> Self {
        CloudKit {
            config,
            base: base.to_string(),
            http: reqwest::Client::builder().timeout(Duration::from_secs(20)).build().expect("HTTP client"),
            web_auth_token: Mutex::new(token),
            on_rotate,
        }
    }

    fn url(&self, path: &str, token: Option<&str>) -> String {
        let mut url = format!(
            "{}/{CONTAINER}/{}/public/{path}?ckAPIToken={}",
            self.base,
            self.config.environment,
            urlencoding::encode(&self.config.api_token)
        );
        if let Some(token) = token {
            url.push_str("&ckWebAuthToken=");
            url.push_str(&urlencoding::encode(token));
        }
        url
    }

    /// The response and the web auth token the request was sent with.
    async fn request_with_token(&self, path: &str, body: Option<Value>) -> Result<(Value, Option<String>), CkError> {
        let used = self.token();
        let url = self.url(path, used.as_deref());
        let request = match body {
            Some(body) => self.http.post(url).json(&body),
            None => self.http.get(url),
        };
        let response = request.send().await.map_err(request_error)?;
        let status = response.status().as_u16();
        let value: Value = response.json().await.unwrap_or(Value::Null);
        // A newer token may come back with any response. It replaces the one this request used,
        // never one that a sign-in or another request put in meanwhile.
        if let Some(token) = value["ckWebAuthToken"].as_str().filter(|t| !t.is_empty()) {
            let rotated = {
                let mut current = self.web_auth_token.lock().unwrap();
                let rotated = *current == used && current.as_deref() != Some(token);
                if rotated {
                    *current = Some(token.to_string());
                }
                rotated
            };
            if rotated {
                if let Some(sink) = &self.on_rotate {
                    sink(token);
                }
            }
        }
        match status {
            200 => Ok((value, used)),
            401 | 421 => Err(CkError::AuthRequired { url: value["redirectURL"].as_str().map(str::to_string), token: used }),
            _ => Err(CkError::Failed(format!(
                "CloudKit {status}: {}",
                value["serverErrorCode"].as_str().or(value["reason"].as_str()).unwrap_or("error")
            ))),
        }
    }

    async fn request(&self, path: &str, body: Option<Value>) -> Result<Value, CkError> {
        self.request_with_token(path, body).await.map(|(value, _)| value)
    }

    /// `Ok(None)` when signed in, else the URL of Apple's sign-in page.
    pub async fn sign_in_url(&self) -> Result<Option<String>, CkError> {
        match self.request("users/caller", None).await {
            Ok(_) => Ok(None),
            Err(CkError::AuthRequired { url: Some(url), .. }) => Ok(Some(url)),
            Err(CkError::AuthRequired { url: None, .. }) => Err(CkError::Failed("no sign-in URL".into())),
            Err(e) => Err(e),
        }
    }

    pub fn token(&self) -> Option<String> {
        self.web_auth_token.lock().unwrap().clone()
    }

    pub fn set_token(&self, token: Option<String>) {
        *self.web_auth_token.lock().unwrap() = token;
    }

    /// Clears the token only if it is still `used`; `true` when the current token is gone.
    fn clear_token_if(&self, used: Option<&str>) -> bool {
        let mut current = self.web_auth_token.lock().unwrap();
        if current.as_deref() == used {
            *current = None;
            true
        } else {
            false
        }
    }

    pub async fn lookup(&self, names: &[String]) -> Result<HashMap<String, CkRecord>, CkError> {
        let mut found = HashMap::new();
        for chunk in names.chunks(200) {
            let records: Vec<Value> = chunk.iter().map(|n| json!({ "recordName": n })).collect();
            let value = self.request("records/lookup", Some(json!({ "records": records }))).await?;
            for record in value["records"].as_array().into_iter().flatten() {
                if record.get("serverErrorCode").is_some() {
                    continue; // NOT_FOUND
                }
                let Some(name) = record["recordName"].as_str() else { continue };
                found.insert(
                    name.to_string(),
                    CkRecord {
                        name: name.to_string(),
                        fields: record["fields"].as_object().cloned().unwrap_or_default(),
                        created: record["created"]["timestamp"].as_i64(),
                    },
                );
            }
        }
        Ok(found)
    }

    async fn modify(&self, operations: Vec<Value>) -> Result<(Value, Option<String>), CkError> {
        self.request_with_token("records/modify", Some(json!({ "operations": operations, "atomic": false }))).await
    }

    async fn create(&self, record_type: &str, name: &str, fields: Value) -> Result<CreateResult, CkError> {
        let (value, used) = self
            .modify(vec![json!({
                "operationType": "create",
                "record": { "recordType": record_type, "recordName": name, "fields": fields }
            })])
            .await?;
        create_result(&value, name, used)
    }

    async fn replace(&self, record_type: &str, name: &str, fields: Value) -> Result<(), CkError> {
        self.modify(vec![json!({
            "operationType": "forceReplace",
            "record": { "recordType": record_type, "recordName": name, "fields": fields }
        })])
        .await
        .map(|_| ())
    }

    async fn delete(&self, names: &[String]) -> Result<(), CkError> {
        let operations = names
            .iter()
            .map(|n| json!({ "operationType": "forceDelete", "record": { "recordName": n } }))
            .collect();
        self.modify(operations).await.map(|_| ())
    }
}

/// The outcome of one `create` in a `records/modify` answer. Only a record that names itself
/// counts as written; a missing or malformed entry is an error, never `Created`.
fn create_result(value: &Value, name: &str, used: Option<String>) -> Result<CreateResult, CkError> {
    let Some(record) = value["records"].get(0).and_then(Value::as_object) else {
        return Err(CkError::Failed("CloudKit: no record in the answer".into()));
    };
    match record.get("serverErrorCode").map(|c| c.as_str()) {
        None if record.get("recordName").and_then(Value::as_str) == Some(name) => Ok(CreateResult::Created),
        None => Err(CkError::Failed("CloudKit: malformed record in the answer".into())),
        Some(Some("CONFLICT" | "EXISTS")) => Ok(CreateResult::Taken),
        Some(Some("AUTHENTICATION_REQUIRED" | "AUTHENTICATION_FAILED")) => Err(CkError::AuthRequired { url: None, token: used }),
        Some(Some(code)) => Err(CkError::Failed(format!("CloudKit: {code}"))),
        Some(None) => Err(CkError::Failed("CloudKit: malformed error in the answer".into())),
    }
}

fn bytes_field(data: &[u8]) -> Value {
    json!({ "value": STANDARD.encode(data), "type": "BYTES" })
}

fn now_ms() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_millis() as i64).unwrap_or(0)
}

// MARK: Reading a numbered stream

/// Read position in one stream, same rules as `StreamCursor.swift`.
#[derive(Debug, Clone, PartialEq)]
pub struct StreamCursor {
    pub next: i64,
    gap: Option<(i64, Instant)>,
}

impl StreamCursor {
    pub const MAX_SEQUENCE: i64 = 1 << 40;
    const MAX_HEAD_JUMP: i64 = 1 << 20;

    pub fn new(next: i64) -> Self {
        StreamCursor { next: next.clamp(0, Self::MAX_SEQUENCE), gap: None }
    }

    /// The numbers to read now, in order, from those present in `next .. next + lookahead`.
    pub fn advance(&mut self, present: &HashSet<i64>, head: Option<i64>, lookahead: i64, gap_timeout: Duration, now: Instant) -> Vec<i64> {
        let head = head.filter(|h| *h >= 0 && *h <= Self::MAX_SEQUENCE && *h - self.next <= Self::MAX_HEAD_JUMP);
        let window_end = self.next + lookahead;
        let mut read = Vec::new();
        while self.next < window_end {
            if present.contains(&self.next) {
                read.push(self.next);
                self.next += 1;
                self.gap = None;
                continue;
            }
            let later = (self.next + 1..window_end).find(|n| present.contains(n));
            if let Some(head) = head.filter(|h| *h > self.next) {
                self.next = head.min(later.unwrap_or(window_end));
                self.gap = None;
                continue;
            }
            let Some(later) = later else { break };
            if self.gap.map(|(seq, _)| seq) != Some(self.next) {
                self.gap = Some((self.next, now));
            }
            let Some((_, since)) = self.gap else { break };
            if now.duration_since(since) <= gap_timeout {
                break;
            }
            self.next = later;
            self.gap = None;
        }
        if read.is_empty() {
            if let Some(head) = head.filter(|h| *h > window_end) {
                self.next = self.next.max(head - lookahead);
                self.gap = None;
            }
        }
        read
    }
}

/// reqwest's error text contains the URL, and the URL carries both tokens: never pass it on.
fn request_error(error: reqwest::Error) -> CkError {
    CkError::Failed(error.without_url().to_string())
}

/// Messages older than this are not delivered (`RelayMailbox.staleAge` in the kit).
pub const STALE_AGE: f64 = 120.0;

/// `sent` and `now` in seconds since 2001 (Swift's reference date).
pub fn is_fresh(sent: f64, now: f64) -> bool {
    now - sent < STALE_AGE
}

// MARK: Mailbox

#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HostAnnouncement {
    pub mac_id: String,
    pub device_id: String,
    pub name: String,
    #[serde(skip)]
    pub public_key: [u8; 32],
    /// Milliseconds since 1970.
    pub last_seen: i64,
    #[serde(skip)]
    pub next_pair_request: i64,
}

impl HostAnnouncement {
    fn from_record(record: &CkRecord, mac_id: &str) -> Option<Self> {
        Some(HostAnnouncement {
            mac_id: mac_id.to_string(),
            device_id: record.string("deviceID")?,
            name: record.string("name")?,
            public_key: record.bytes("publicKey")?.try_into().ok()?,
            last_seen: record.int("lastSeen")?,
            next_pair_request: record.int("nextPairRequest").unwrap_or(0).clamp(0, StreamCursor::MAX_SEQUENCE),
        })
    }

    /// Macs refresh their record every minute.
    pub fn is_online(&self) -> bool {
        now_ms() - self.last_seen < 150_000
    }
}

#[derive(Clone)]
struct Link {
    mac_id: String,
    key: [u8; 32],
    out_stream: String,
    in_stream: String,
}

#[derive(Debug, Clone, PartialEq, serde::Serialize)]
#[serde(tag = "status", rename_all = "camelCase")]
pub enum Status {
    /// No API token built in.
    Unconfigured,
    SignedOut,
    Ready,
    Error { message: String },
}

struct Inner {
    status: Status,
    fast_until: Instant,
    last_poll: Instant,
    last_host_refresh: Instant,
    hosts: HashMap<String, HostAnnouncement>,
    /// Relay session ID → (channel ID, Mac device ID).
    sessions: HashMap<String, (u64, String)>,
    /// Sessions the Mac has answered (any message); the others time out.
    answered: HashSet<String>,
    connect_timeout: Duration,
    /// A relay pairing waiting for the Mac: channel ID and its link.
    pairing: Option<(u64, Link)>,
    cursors: HashMap<String, StreamCursor>,
    pending_deletes: Vec<(String, Instant)>,
    last_head_write: HashMap<String, Instant>,
}

pub struct Relay {
    ck: Option<CloudKit>,
    store: Arc<Mutex<Store>>,
    events: EventSender,
    ui: Arc<dyn Events>,
    inner: Mutex<Inner>,
    send_lock: tokio::sync::Mutex<()>,
}

impl Relay {
    pub fn new(config: Option<RelayConfig>, store: Arc<Mutex<Store>>, events: EventSender, ui: Arc<dyn Events>) -> Arc<Self> {
        Self::with_base(config, API_BASE, store, events, ui)
    }

    /// `base` is the CloudKit Web Services URL; tests point it at a local stand-in.
    fn with_base(config: Option<RelayConfig>, base: &str, store: Arc<Mutex<Store>>, events: EventSender, ui: Arc<dyn Events>) -> Arc<Self> {
        let token = store.lock().unwrap().state.relay.web_auth_token.clone();
        // A rotated token is kept like the one from the sign-in, so it survives a restart.
        let keep = store.clone();
        let on_rotate: TokenSink = Box::new(move |token: &str| {
            let mut store = keep.lock().unwrap();
            store.state.relay.web_auth_token = Some(token.to_string());
            store.save();
        });
        let status = match (&config, &token) {
            (None, _) => Status::Unconfigured,
            (Some(_), None) => Status::SignedOut,
            (Some(_), Some(_)) => Status::Ready,
        };
        let long_ago = Instant::now() - Duration::from_secs(3600);
        Arc::new(Relay {
            ck: config.map(|c| CloudKit::new(c, base, token, Some(on_rotate))),
            store,
            events,
            ui,
            inner: Mutex::new(Inner {
                status,
                fast_until: long_ago,
                last_poll: long_ago,
                last_host_refresh: long_ago,
                hosts: HashMap::new(),
                sessions: HashMap::new(),
                answered: HashSet::new(),
                connect_timeout: CONNECT_TIMEOUT,
                pairing: None,
                cursors: HashMap::new(),
                pending_deletes: Vec::new(),
                last_head_write: HashMap::new(),
            }),
            send_lock: tokio::sync::Mutex::new(()),
        })
    }

    pub fn status(&self) -> Status {
        self.inner.lock().unwrap().status.clone()
    }

    pub fn is_ready(&self) -> bool {
        self.status() == Status::Ready
    }

    fn set_status(&self, status: Status) {
        let changed = {
            let mut inner = self.inner.lock().unwrap();
            let changed = inner.status != status;
            inner.status = status.clone();
            changed
        };
        if changed {
            self.ui.emit("relay", serde_json::to_value(&status).unwrap_or(Value::Null));
        }
    }

    pub fn hosts(&self) -> HashMap<String, HostAnnouncement> {
        self.inner.lock().unwrap().hosts.clone()
    }

    fn identity(&self) -> Identity {
        self.store.lock().unwrap().identity()
    }

    fn device_id(&self) -> String {
        self.store.lock().unwrap().state.device_id.clone()
    }

    fn link_for(&self, mac_id: &str, public_key: &[u8; 32]) -> Option<Link> {
        let key = relay_shared_key(&self.identity(), public_key).ok()?;
        Some(Link {
            mac_id: mac_id.to_string(),
            key,
            out_stream: stream_id(&key, &self.device_id()),
            in_stream: stream_id(&key, mac_id),
        })
    }

    fn poll_fast(&self, duration: Duration) {
        let mut inner = self.inner.lock().unwrap();
        inner.fast_until = inner.fast_until.max(Instant::now() + duration);
    }

    fn handle_error(&self, error: &CkError) {
        match error {
            CkError::AuthRequired { token, .. } => {
                // An answer to an older request must not sign out a token that came later.
                if let Some(ck) = &self.ck {
                    if !ck.clear_token_if(token.as_deref()) {
                        log::info!("relay: sign-in error for an older token, ignored");
                        return;
                    }
                }
                {
                    let mut store = self.store.lock().unwrap();
                    if store.state.relay.web_auth_token.as_deref() == token.as_deref() {
                        store.state.relay.web_auth_token = None;
                        store.save();
                    }
                }
                self.set_status(Status::SignedOut);
            }
            CkError::Failed(text) => log::warn!("relay: {text}"),
        }
    }

    // MARK: Sign-in

    pub async fn sign_in_url(&self) -> Result<Option<String>, String> {
        let ck = self.ck.as_ref().ok_or("unconfigured")?;
        match ck.sign_in_url().await {
            Ok(None) => {
                self.set_status(Status::Ready);
                Ok(None)
            }
            Ok(Some(url)) => Ok(Some(url)),
            Err(e) => Err(e.to_string()),
        }
    }

    pub fn finish_sign_in(&self, token: String) {
        let Some(ck) = &self.ck else { return };
        ck.set_token(Some(token.clone()));
        {
            let mut store = self.store.lock().unwrap();
            store.state.relay.web_auth_token = Some(token);
            store.save();
        }
        self.set_status(Status::Ready);
        self.poll_fast(Duration::from_secs(5));
    }

    pub fn sign_out(&self) {
        if let Some(ck) = &self.ck {
            ck.set_token(None);
        }
        let mut store = self.store.lock().unwrap();
        store.state.relay.web_auth_token = None;
        store.save();
        drop(store);
        if self.ck.is_some() {
            self.set_status(Status::SignedOut);
        }
    }

    // MARK: Hosts and pairing

    pub async fn fetch_host(&self, mac_id: &str) -> Result<Option<HostAnnouncement>, String> {
        let ck = self.ck.as_ref().ok_or("unconfigured")?;
        let name = format!("host-{mac_id}");
        match ck.lookup(&[name.clone()]).await {
            Ok(records) => Ok(records.get(&name).and_then(|r| HostAnnouncement::from_record(r, mac_id))),
            Err(e) => {
                self.handle_error(&e);
                Err(e.to_string())
            }
        }
    }

    /// Writes `pairreq-<MacID>-<n>`; the Mac's answer then arrives on the pair's stream (§6).
    pub async fn send_pair_request(self: &Arc<Self>, channel_id: u64, host: &HostAnnouncement, code: &str, device_name: &str) -> Result<(), String> {
        let ck = self.ck.as_ref().ok_or("unconfigured")?;
        let link = self.link_for(&host.device_id, &host.public_key).ok_or("macNotIdentified")?;
        let payload = serde_json::to_vec(&PairPayload {
            device_id: self.device_id(),
            device_name: device_name.to_string(),
            code: code.to_string(),
        })
        .map_err(|e| e.to_string())?;
        let our_key = self.identity().public_key();
        let mut slot = host.next_pair_request;
        let mut written = None;
        for _ in 0..30 {
            let name = format!("pairreq-{}-{slot}", host.mac_id);
            let fields = json!({
                "clientKey": bytes_field(&our_key),
                "box": bytes_field(&relay_seal(&payload, &link.key, &name)),
            });
            match ck.create("PairRequest", &name, fields).await {
                Ok(CreateResult::Created) => {
                    written = Some(name);
                    break;
                }
                Ok(CreateResult::Taken) => slot += 1,
                Err(e) => {
                    self.handle_error(&e);
                    return Err(e.to_string());
                }
            }
        }
        let name = written.ok_or("pairingTimedOut")?;
        {
            let mut inner = self.inner.lock().unwrap();
            inner.pending_deletes.push((name, Instant::now() + DELETE_AFTER));
            // Replies of an earlier pairing with this Mac may still be there: read from the head.
            inner.cursors.remove(&link.in_stream);
            inner.pairing = Some((channel_id, link));
        }
        self.poll_fast(PAIRING_TIMEOUT);
        let relay = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(PAIRING_TIMEOUT).await;
            let expired = {
                let mut inner = relay.inner.lock().unwrap();
                let expired = inner.pairing.as_ref().map(|(id, _)| *id) == Some(channel_id);
                if expired {
                    inner.pairing = None;
                }
                expired
            };
            if expired {
                let _ = relay.events.send((channel_id, ChannelEvent::Closed { failure: Some("pairingTimedOut") }));
            }
        });
        Ok(())
    }

    /// The pairing finished or was given up: stop listening for its replies, and stop polling
    /// fast unless a session needs it.
    pub fn end_pairing(&self, channel_id: u64) {
        let mut inner = self.inner.lock().unwrap();
        if inner.pairing.as_ref().map(|(id, _)| *id) == Some(channel_id) {
            inner.pairing = None;
            if inner.sessions.is_empty() {
                inner.fast_until = Instant::now();
            }
        }
    }

    // MARK: Sessions

    pub fn open_session(self: &Arc<Self>, channel_id: u64, mac: &PairedMac) -> Channel {
        let (channel, mut outgoing) = Channel::new(channel_id, Route::Relay);
        let session = uuid::Uuid::new_v4().to_string().to_uppercase();
        let link = mac.key().and_then(|key| self.link_for(&mac.id, &key));
        let Some(link) = link else {
            let _ = self.events.send((channel_id, ChannelEvent::Closed { failure: Some("notPaired") }));
            return channel;
        };
        let timeout = {
            let mut inner = self.inner.lock().unwrap();
            inner.sessions.insert(session.clone(), (channel_id, mac.id.clone()));
            inner.connect_timeout
        };
        self.poll_fast(Duration::from_secs(45));
        let _ = self.events.send((channel_id, ChannelEvent::Open { remote_key: None }));
        let relay = self.clone();
        let id = session.clone();
        tokio::spawn(async move {
            while let Some(out) = outgoing.recv().await {
                match out {
                    Outgoing::Message(message) => {
                        if let Err(failure) = relay.send(&link, &id, message).await {
                            // The Mac would never see this message: end instead of waiting.
                            let _ = relay.events.send((channel_id, ChannelEvent::Closed { failure: Some(failure) }));
                            break;
                        }
                    }
                    Outgoing::Close => break,
                }
            }
            let mut inner = relay.inner.lock().unwrap();
            inner.sessions.remove(&id);
            inner.answered.remove(&id);
        });
        // No answer from the Mac in time (offline, not polling, a message lost): say so instead
        // of "Connecting…" forever. The controller ignores this once the channel is gone.
        let relay = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep(timeout).await;
            let silent = {
                let inner = relay.inner.lock().unwrap();
                inner.sessions.contains_key(&session) && !inner.answered.contains(&session)
            };
            if silent {
                log::warn!("relay: no answer from the Mac within {}s", timeout.as_secs());
                let _ = relay.events.send((channel_id, ChannelEvent::Closed { failure: Some("relayTimedOut") }));
            }
        });
        channel
    }

    /// Writes one message to the Mac. The error is the reason the session ends with.
    async fn send(&self, link: &Link, session: &str, message: SignalMessage) -> Result<(), &'static str> {
        let Some(ck) = &self.ck else { return Err("relayNotReady") };
        self.poll_fast(Duration::from_secs(45));
        let envelope = Envelope { session: session.to_string(), message, sent: now_since_reference(), host_name: None };
        let plaintext = serde_json::to_vec(&envelope).map_err(|_| "relaySendFailed")?;
        // One after another: sequence numbers must be gapless and in order.
        let _guard = self.send_lock.lock().await;
        for _ in 0..SEND_ATTEMPTS {
            let seq = *self.store.lock().unwrap().state.relay.out_seq.get(&link.out_stream).unwrap_or(&0);
            let name = format!("m-{}-{seq}", link.out_stream);
            let fields = json!({ "box": bytes_field(&relay_seal(&plaintext, &link.key, &name)) });
            match ck.create("Message", &name, fields).await {
                Ok(created) => {
                    {
                        let mut store = self.store.lock().unwrap();
                        store.state.relay.out_seq.insert(link.out_stream.clone(), seq + 1);
                        store.save();
                    }
                    if created == CreateResult::Taken {
                        continue; // the number is taken: use the next one
                    }
                    let write_head = {
                        let mut inner = self.inner.lock().unwrap();
                        inner.pending_deletes.push((name, Instant::now() + DELETE_AFTER));
                        let due = inner.last_head_write.get(&link.out_stream).map_or(true, |t| t.elapsed() > HEAD_INTERVAL);
                        if due {
                            inner.last_head_write.insert(link.out_stream.clone(), Instant::now());
                        }
                        due
                    };
                    if write_head {
                        let head = format!("h-{}", link.out_stream);
                        let _ = ck.replace("Head", &head, json!({ "next": { "value": seq + 1, "type": "INT64" } })).await;
                    }
                    return Ok(());
                }
                Err(e) => {
                    log::warn!("relay send failed: {e}");
                    self.handle_error(&e);
                    return Err(if matches!(e, CkError::AuthRequired { .. }) { "relayNotReady" } else { "relaySendFailed" });
                }
            }
        }
        log::warn!("relay send failed: {SEND_ATTEMPTS} numbers in a row were taken");
        Err("relaySendFailed")
    }

    // MARK: Polling

    /// Runs for the life of the app.
    pub async fn run(self: Arc<Self>) {
        let mut ticker = tokio::time::interval(Duration::from_secs(1));
        loop {
            ticker.tick().await;
            if !self.is_ready() {
                continue;
            }
            let due = {
                let inner = self.inner.lock().unwrap();
                Instant::now() < inner.fast_until || inner.last_poll.elapsed() > IDLE_POLL
            };
            if due {
                self.poll().await;
            }
            self.flush_deletes().await;
        }
    }

    fn links(&self) -> Vec<Link> {
        let macs = self.store.lock().unwrap().state.macs.clone();
        let mut links: Vec<Link> = macs.iter().filter_map(|m| self.link_for(&m.id, &m.key()?)).collect();
        if let Some((_, link)) = &self.inner.lock().unwrap().pairing {
            if !links.iter().any(|l| l.in_stream == link.in_stream) {
                links.push(link.clone());
            }
        }
        links
    }

    async fn poll(&self) {
        let Some(ck) = &self.ck else { return };
        let links = self.links();
        let refresh_hosts = {
            let mut inner = self.inner.lock().unwrap();
            inner.last_poll = Instant::now();
            let due = inner.last_host_refresh.elapsed() > HOST_REFRESH;
            if due {
                inner.last_host_refresh = Instant::now();
            }
            due
        };
        let mut names = Vec::new();
        for link in &links {
            let next = self.cursor(&link.in_stream).next;
            names.extend((next..next + LOOKAHEAD).map(|n| format!("m-{}-{n}", link.in_stream)));
            names.push(format!("h-{}", link.in_stream));
        }
        let macs = self.store.lock().unwrap().state.macs.clone();
        if refresh_hosts {
            names.extend(macs.iter().map(|m| format!("host-{}", m.mac_id)));
        }
        if names.is_empty() {
            return;
        }
        let records = match ck.lookup(&names).await {
            Ok(records) => records,
            Err(e) => return self.handle_error(&e),
        };

        if refresh_hosts {
            let mut hosts = HashMap::new();
            for mac in &macs {
                if let Some(host) = records.get(&format!("host-{}", mac.mac_id)).and_then(|r| HostAnnouncement::from_record(r, &mac.mac_id)) {
                    // Only the paired Mac's own key counts.
                    if host.device_id == mac.id && mac.key() == Some(host.public_key) {
                        hosts.insert(mac.id.clone(), host);
                    }
                }
            }
            self.inner.lock().unwrap().hosts = hosts;
            self.ui.emit("macs-changed", json!({}));
        }

        for link in &links {
            let mut cursor = self.cursor(&link.in_stream);
            let start = cursor.next;
            let present: HashSet<i64> = (start..start + LOOKAHEAD)
                .filter(|n| records.contains_key(&format!("m-{}-{n}", link.in_stream)))
                .collect();
            let head = records.get(&format!("h-{}", link.in_stream)).and_then(|r| r.int("next"));
            let read = cursor.advance(&present, head, LOOKAHEAD, GAP_TIMEOUT, Instant::now());
            for seq in read {
                let name = format!("m-{}-{seq}", link.in_stream);
                let Some(record) = records.get(&name) else { continue };
                let envelope = record
                    .bytes("box")
                    .and_then(|b| relay_open(&b, &link.key, &name).ok())
                    .and_then(|plain| serde_json::from_slice::<Envelope>(&plain).ok());
                // Like the Swift mailbox: old messages (a reply to an earlier pairing that is
                // still within its retention) are read past, never delivered.
                if let Some(envelope) = envelope.filter(|e| is_fresh(e.sent, now_since_reference())) {
                    self.deliver(envelope, link);
                }
            }
            let next = cursor.next;
            self.inner.lock().unwrap().cursors.insert(link.in_stream.clone(), cursor);
            if next != start {
                let mut store = self.store.lock().unwrap();
                store.state.relay.in_next.insert(link.in_stream.clone(), next);
                store.save();
            }
        }
    }

    fn cursor(&self, stream: &str) -> StreamCursor {
        if let Some(cursor) = self.inner.lock().unwrap().cursors.get(stream) {
            return cursor.clone();
        }
        let stored = *self.store.lock().unwrap().state.relay.in_next.get(stream).unwrap_or(&0);
        StreamCursor::new(stored)
    }

    fn deliver(&self, envelope: Envelope, link: &Link) {
        let mut inner = self.inner.lock().unwrap();
        let target = if envelope.session == "pairing" {
            inner.pairing.as_ref().filter(|(_, l)| l.in_stream == link.in_stream).map(|(id, _)| *id)
        } else {
            // A session belongs to one Mac: another paired Mac cannot inject into it.
            inner.sessions.get(&envelope.session).filter(|(_, mac)| *mac == link.mac_id).map(|(id, _)| *id)
        };
        if target.is_some() && envelope.session != "pairing" {
            inner.answered.insert(envelope.session.clone());
        }
        drop(inner);
        if let Some(id) = target {
            if let (true, Some(name)) = (envelope.session == "pairing", envelope.host_name) {
                let _ = self.events.send((id, ChannelEvent::HostName(name)));
            }
            let _ = self.events.send((id, ChannelEvent::Message(envelope.message)));
        }
    }

    async fn flush_deletes(&self) {
        let Some(ck) = &self.ck else { return };
        let due: Vec<String> = {
            let mut inner = self.inner.lock().unwrap();
            let now = Instant::now();
            let (due, keep): (Vec<_>, Vec<_>) = inner.pending_deletes.drain(..).partition(|(_, at)| *at <= now);
            inner.pending_deletes = keep;
            due.into_iter().map(|(name, _)| name).collect()
        };
        if !due.is_empty() {
            let _ = ck.delete(&due).await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The Mac's name reaches the client only sealed in a pairing reply (not in `host-`).
    #[test]
    fn envelope_host_name_is_optional() {
        let old: Envelope = serde_json::from_str(r#"{"session":"pairing","message":{"accepted":{}},"sent":0}"#).unwrap();
        assert_eq!(old.host_name, None);
        assert!(!serde_json::to_string(&old).unwrap().contains("hostName"));
        let new: Envelope =
            serde_json::from_str(r#"{"session":"pairing","message":{"accepted":{}},"sent":0,"hostName":"Büro-Mac"}"#).unwrap();
        assert_eq!(new.host_name.as_deref(), Some("Büro-Mac"));
    }

    fn set(numbers: &[i64]) -> HashSet<i64> {
        numbers.iter().copied().collect()
    }

    #[test]
    fn cursor_reads_in_order_and_waits_for_gaps() {
        let start = Instant::now();
        let mut cursor = StreamCursor::new(0);
        assert_eq!(cursor.advance(&set(&[0, 1]), None, 5, GAP_TIMEOUT, start), vec![0, 1]);
        // 2 missing, 3 there: wait first …
        assert!(cursor.advance(&set(&[3]), None, 5, GAP_TIMEOUT, start).is_empty());
        // … then skip it after the timeout.
        assert_eq!(cursor.advance(&set(&[3]), None, 5, GAP_TIMEOUT, start + Duration::from_secs(11)), vec![3]);
    }

    #[test]
    fn cursor_trusts_the_head() {
        let mut cursor = StreamCursor::new(0);
        assert_eq!(cursor.advance(&set(&[2]), Some(3), 5, GAP_TIMEOUT, Instant::now()), vec![2]);
        let mut far = StreamCursor::new(0);
        far.advance(&set(&[]), Some(100), 5, GAP_TIMEOUT, Instant::now());
        assert_eq!(far.next, 95);
        let mut absurd = StreamCursor::new(0);
        absurd.advance(&set(&[]), Some(1 << 30), 5, GAP_TIMEOUT, Instant::now());
        assert_eq!(absurd.next, 0);
    }
}

#[cfg(test)]
mod hardening_tests {
    use super::*;

    #[test]
    fn stale_messages_are_dropped() {
        assert!(is_fresh(1000.0, 1000.0));
        assert!(is_fresh(1000.0, 1119.0));
        assert!(!is_fresh(1000.0, 1120.0));
        assert!(!is_fresh(1000.0, 1000.0 + 300.0));
    }

    #[tokio::test]
    async fn errors_never_contain_tokens() {
        let error = reqwest::Client::new()
            .get("http://127.0.0.1:9/records?ckAPIToken=API-SECRET&ckWebAuthToken=WEB-SECRET")
            .send()
            .await
            .unwrap_err();
        assert!(error.to_string().contains("SECRET"), "reqwest puts the URL into its text");
        let CkError::Failed(text) = request_error(error) else { panic!() };
        assert!(!text.contains("SECRET"), "{text}");
    }
}

#[cfg(test)]
mod review_tests {
    use super::*;
    use tokio::io::{AsyncReadExt, AsyncWriteExt};
    use tokio::sync::mpsc;

    struct NoUi;
    impl Events for NoUi {
        fn emit(&self, _event: &str, _payload: Value) {}
    }

    fn temp_store(token: Option<&str>) -> Arc<Mutex<Store>> {
        let dir = std::env::temp_dir().join(format!("macremote-relay-{}", uuid::Uuid::new_v4()));
        let mut store = Store::open_in(dir, true).unwrap();
        store.state.relay.web_auth_token = token.map(str::to_string);
        store.save();
        Arc::new(Mutex::new(store))
    }

    fn config() -> Option<RelayConfig> {
        RelayConfig::new("API", "development")
    }

    type Rx = mpsc::UnboundedReceiver<(u64, ChannelEvent)>;

    fn relay(base: &str, token: Option<&str>) -> (Arc<Relay>, Rx, Arc<Mutex<Store>>) {
        let store = temp_store(token);
        let (tx, rx) = mpsc::unbounded_channel();
        (Relay::with_base(config(), base, store.clone(), tx, Arc::new(NoUi)), rx, store)
    }

    fn mac() -> PairedMac {
        PairedMac {
            id: "6F1C2B9E-4D3A-4E8B-9C11-2A7F5D0E3B44".into(),
            name: "Mac".into(),
            public_key: STANDARD.encode(Identity::generate().public_key()),
            mac_id: "ABCD-EFGH".into(),
        }
    }

    /// Answers every HTTP request with `body` (status 200).
    async fn fake_cloudkit(body: &'static str) -> String {
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move {
            loop {
                let Ok((mut stream, _)) = listener.accept().await else { return };
                tokio::spawn(async move {
                    let mut data = Vec::new();
                    let mut buf = [0u8; 4096];
                    loop {
                        let Ok(n) = stream.read(&mut buf).await else { return };
                        if n == 0 { return; }
                        data.extend_from_slice(&buf[..n]);
                        let text = String::from_utf8_lossy(&data).to_string();
                        if let Some(end) = text.find("\r\n\r\n") {
                            let length = text[..end]
                                .lines()
                                .find_map(|l| l.to_ascii_lowercase().strip_prefix("content-length:").map(|v| v.trim().parse::<usize>().unwrap_or(0)))
                                .unwrap_or(0);
                            if data.len() >= end + 4 + length { break; }
                        }
                    }
                    let reply = format!(
                        "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}",
                        body.len()
                    );
                    let _ = stream.write_all(reply.as_bytes()).await;
                });
            }
        });
        format!("http://{addr}")
    }

    async fn closed_failure(rx: &mut Rx) -> Option<&'static str> {
        loop {
            match tokio::time::timeout(Duration::from_secs(10), rx.recv()).await.expect("an event in time") {
                Some((_, ChannelEvent::Closed { failure })) => return failure,
                Some(_) => continue,
                None => panic!("channel gone"),
            }
        }
    }

    #[test]
    fn missing_or_malformed_create_answers_are_errors() {
        let name = "m-x-0";
        assert!(create_result(&Value::Null, name, None).is_err());
        assert!(create_result(&json!({}), name, None).is_err());
        assert!(create_result(&json!({ "records": [] }), name, None).is_err());
        assert!(create_result(&json!({ "records": [null] }), name, None).is_err());
        assert!(create_result(&json!({ "records": [{}] }), name, None).is_err());
        assert!(create_result(&json!({ "records": [{ "recordName": "other" }] }), name, None).is_err());
        assert!(matches!(create_result(&json!({ "records": [{ "recordName": name }] }), name, None), Ok(CreateResult::Created)));
        assert!(matches!(create_result(&json!({ "records": [{ "serverErrorCode": "CONFLICT" }] }), name, None), Ok(CreateResult::Taken)));
    }

    #[test]
    fn access_denied_is_an_error_not_a_taken_name() {
        let answer = json!({ "records": [{ "recordName": "m-x-0", "serverErrorCode": "ACCESS_DENIED" }] });
        assert!(matches!(create_result(&answer, "m-x-0", None), Err(CkError::Failed(_))));
        let auth = json!({ "records": [{ "serverErrorCode": "AUTHENTICATION_REQUIRED" }] });
        assert!(matches!(create_result(&auth, "m-x-0", Some("T".into())), Err(CkError::AuthRequired { token: Some(t), .. }) if t == "T"));
    }

    #[test]
    fn environment_must_be_exactly_development_or_production() {
        assert_eq!(RelayConfig::new("t", "production").unwrap().environment, "production");
        assert_eq!(RelayConfig::new("t", "development").unwrap().environment, "development");
        for bad in ["../../x", "Production", "production/../development", "", "development?x=1"] {
            assert!(RelayConfig::new("t", bad).is_none(), "{bad}");
        }
        assert!(RelayConfig::new("", "production").is_none());
    }

    /// Debug builds (tests) read `cloudkit.json`, but only with a valid environment.
    #[test]
    fn cloudkit_json_is_validated() {
        let dir = std::env::temp_dir().join(format!("macremote-ckjson-{}", uuid::Uuid::new_v4()));
        std::fs::create_dir_all(&dir).unwrap();
        std::fs::write(dir.join("cloudkit.json"), r#"{"apiToken":"FILE","environment":"../evil"}"#).unwrap();
        assert_ne!(RelayConfig::load(&dir).map(|c| c.api_token), Some("FILE".to_string()));
        std::fs::write(dir.join("cloudkit.json"), r#"{"apiToken":"FILE","environment":"development"}"#).unwrap();
        assert_eq!(RelayConfig::load(&dir).map(|c| c.api_token), Some("FILE".to_string()));
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_401_for_an_older_token_keeps_the_current_one() {
        let (relay, _rx, store) = relay(API_BASE, Some("NEW"));
        relay.handle_error(&CkError::AuthRequired { url: None, token: Some("OLD".into()) });
        assert_eq!(relay.ck.as_ref().unwrap().token().as_deref(), Some("NEW"));
        assert_eq!(store.lock().unwrap().state.relay.web_auth_token.as_deref(), Some("NEW"));
        assert_eq!(relay.status(), Status::Ready);

        relay.handle_error(&CkError::AuthRequired { url: None, token: Some("NEW".into()) });
        assert_eq!(relay.ck.as_ref().unwrap().token(), None);
        assert_eq!(store.lock().unwrap().state.relay.web_auth_token, None);
        assert_eq!(relay.status(), Status::SignedOut);
    }

    #[tokio::test]
    async fn a_rotated_token_is_stored() {
        let base = fake_cloudkit(r#"{"ckWebAuthToken":"ROTATED"}"#).await;
        let (relay, _rx, store) = relay(&base, Some("FIRST"));
        relay.ck.as_ref().unwrap().request("users/caller", None).await.unwrap();
        assert_eq!(relay.ck.as_ref().unwrap().token().as_deref(), Some("ROTATED"));
        assert_eq!(store.lock().unwrap().state.relay.web_auth_token.as_deref(), Some("ROTATED"));
    }

    #[tokio::test]
    async fn a_silent_mac_ends_the_session_with_a_timeout() {
        let (relay, mut rx, _store) = relay("http://127.0.0.1:1", Some("T"));
        relay.inner.lock().unwrap().connect_timeout = Duration::from_millis(50);
        let _channel = relay.open_session(7, &mac());
        assert_eq!(closed_failure(&mut rx).await, Some("relayTimedOut"));
    }

    #[tokio::test]
    async fn a_failed_send_ends_the_session() {
        let (relay, mut rx, _store) = relay("http://127.0.0.1:1", Some("T"));
        let channel = relay.open_session(8, &mac());
        channel.send(SignalMessage::Bye {});
        assert_eq!(closed_failure(&mut rx).await, Some("relaySendFailed"));
    }

    #[tokio::test]
    async fn three_taken_numbers_end_the_session() {
        let base = fake_cloudkit(r#"{"records":[{"recordName":"x","serverErrorCode":"CONFLICT"}]}"#).await;
        let (relay, mut rx, store) = relay(&base, Some("T"));
        let channel = relay.open_session(9, &mac());
        channel.send(SignalMessage::Bye {});
        assert_eq!(closed_failure(&mut rx).await, Some("relaySendFailed"));
        let seq: i64 = store.lock().unwrap().state.relay.out_seq.values().copied().sum();
        assert_eq!(seq, SEND_ATTEMPTS as i64);
    }
}
