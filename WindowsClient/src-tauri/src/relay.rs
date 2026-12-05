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

// MARK: Configuration

#[derive(Debug, Clone)]
pub struct RelayConfig {
    pub environment: String,
    pub api_token: String,
}

impl RelayConfig {
    /// Built into the app (`MACREMOTE_CK_API_TOKEN`, `MACREMOTE_CK_ENVIRONMENT` at build time),
    /// or from `cloudkit.json` in the data folder for tests against a Debug Mac
    /// (`{"apiToken": "…", "environment": "development"}`).
    pub fn load(dir: &std::path::Path) -> Option<Self> {
        if let Ok(text) = std::fs::read_to_string(dir.join("cloudkit.json")) {
            if let Ok(value) = serde_json::from_str::<Value>(&text) {
                if let Some(token) = value["apiToken"].as_str().filter(|t| !t.is_empty()) {
                    return Some(RelayConfig {
                        api_token: token.to_string(),
                        environment: value["environment"].as_str().unwrap_or("production").to_string(),
                    });
                }
            }
        }
        let token = option_env!("MACREMOTE_CK_API_TOKEN").filter(|t| !t.is_empty())?;
        Some(RelayConfig {
            api_token: token.to_string(),
            environment: option_env!("MACREMOTE_CK_ENVIRONMENT").unwrap_or("production").to_string(),
        })
    }
}

// MARK: CloudKit Web Services

#[derive(Debug)]
pub enum CkError {
    /// Sign-in needed; the URL opens Apple's sign-in page.
    AuthRequired(Option<String>),
    Failed(String),
}

impl std::fmt::Display for CkError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            CkError::AuthRequired(_) => write!(f, "sign-in required"),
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

pub struct CloudKit {
    config: RelayConfig,
    http: reqwest::Client,
    web_auth_token: Mutex<Option<String>>,
}

impl CloudKit {
    fn new(config: RelayConfig, token: Option<String>) -> Self {
        CloudKit {
            config,
            http: reqwest::Client::builder().timeout(Duration::from_secs(20)).build().expect("HTTP client"),
            web_auth_token: Mutex::new(token),
        }
    }

    fn url(&self, path: &str) -> String {
        let mut url = format!(
            "{API_BASE}/{CONTAINER}/{}/public/{path}?ckAPIToken={}",
            self.config.environment,
            urlencoding::encode(&self.config.api_token)
        );
        if let Some(token) = self.web_auth_token.lock().unwrap().as_ref() {
            url.push_str("&ckWebAuthToken=");
            url.push_str(&urlencoding::encode(token));
        }
        url
    }

    async fn request(&self, path: &str, body: Option<Value>) -> Result<Value, CkError> {
        let request = match body {
            Some(body) => self.http.post(self.url(path)).json(&body),
            None => self.http.get(self.url(path)),
        };
        let response = request.send().await.map_err(request_error)?;
        let status = response.status().as_u16();
        let value: Value = response.json().await.unwrap_or(Value::Null);
        // A newer token may come back with any response.
        if let Some(token) = value["ckWebAuthToken"].as_str() {
            *self.web_auth_token.lock().unwrap() = Some(token.to_string());
        }
        match status {
            200 => Ok(value),
            401 | 421 => Err(CkError::AuthRequired(value["redirectURL"].as_str().map(str::to_string))),
            _ => Err(CkError::Failed(format!(
                "CloudKit {status}: {}",
                value["serverErrorCode"].as_str().or(value["reason"].as_str()).unwrap_or("error")
            ))),
        }
    }

    /// `Ok(None)` when signed in, else the URL of Apple's sign-in page.
    pub async fn sign_in_url(&self) -> Result<Option<String>, CkError> {
        match self.request("users/caller", None).await {
            Ok(_) => Ok(None),
            Err(CkError::AuthRequired(Some(url))) => Ok(Some(url)),
            Err(CkError::AuthRequired(None)) => Err(CkError::Failed("no sign-in URL".into())),
            Err(e) => Err(e),
        }
    }

    pub fn token(&self) -> Option<String> {
        self.web_auth_token.lock().unwrap().clone()
    }

    pub fn set_token(&self, token: Option<String>) {
        *self.web_auth_token.lock().unwrap() = token;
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

    async fn modify(&self, operations: Vec<Value>) -> Result<Value, CkError> {
        self.request("records/modify", Some(json!({ "operations": operations, "atomic": false }))).await
    }

    async fn create(&self, record_type: &str, name: &str, fields: Value) -> Result<CreateResult, CkError> {
        let value = self
            .modify(vec![json!({
                "operationType": "create",
                "record": { "recordType": record_type, "recordName": name, "fields": fields }
            })])
            .await?;
        let record = &value["records"][0];
        match record["serverErrorCode"].as_str() {
            None => Ok(CreateResult::Created),
            Some("CONFLICT" | "EXISTS" | "ACCESS_DENIED") => Ok(CreateResult::Taken),
            Some("AUTHENTICATION_REQUIRED" | "AUTHENTICATION_FAILED") => Err(CkError::AuthRequired(None)),
            Some(code) => Err(CkError::Failed(format!("CloudKit: {code}"))),
        }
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
        let token = store.lock().unwrap().state.relay.web_auth_token.clone();
        let status = match (&config, &token) {
            (None, _) => Status::Unconfigured,
            (Some(_), None) => Status::SignedOut,
            (Some(_), Some(_)) => Status::Ready,
        };
        let long_ago = Instant::now() - Duration::from_secs(3600);
        Arc::new(Relay {
            ck: config.map(|c| CloudKit::new(c, token)),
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
            CkError::AuthRequired(_) => {
                if let Some(ck) = &self.ck {
                    ck.set_token(None);
                }
                self.store.lock().unwrap().state.relay.web_auth_token = None;
                self.store.lock().unwrap().save();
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
        self.inner.lock().unwrap().sessions.insert(session.clone(), (channel_id, mac.id.clone()));
        self.poll_fast(Duration::from_secs(45));
        let _ = self.events.send((channel_id, ChannelEvent::Open { remote_key: None }));
        let relay = self.clone();
        tokio::spawn(async move {
            while let Some(out) = outgoing.recv().await {
                match out {
                    Outgoing::Message(message) => relay.send(&link, &session, message).await,
                    Outgoing::Close => break,
                }
            }
            relay.inner.lock().unwrap().sessions.remove(&session);
        });
        channel
    }

    async fn send(&self, link: &Link, session: &str, message: SignalMessage) {
        let Some(ck) = &self.ck else { return };
        self.poll_fast(Duration::from_secs(45));
        let envelope = Envelope { session: session.to_string(), message, sent: now_since_reference() };
        let Ok(plaintext) = serde_json::to_vec(&envelope) else { return };
        // One after another: sequence numbers must be gapless and in order.
        let _guard = self.send_lock.lock().await;
        for _ in 0..3 {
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
                    return;
                }
                Err(e) => {
                    log::warn!("relay send failed: {e}");
                    self.handle_error(&e);
                    return;
                }
            }
        }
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
        let inner = self.inner.lock().unwrap();
        let target = if envelope.session == "pairing" {
            inner.pairing.as_ref().filter(|(_, l)| l.in_stream == link.in_stream).map(|(id, _)| *id)
        } else {
            // A session belongs to one Mac: another paired Mac cannot inject into it.
            inner.sessions.get(&envelope.session).filter(|(_, mac)| *mac == link.mac_id).map(|(id, _)| *id)
        };
        drop(inner);
        if let Some(id) = target {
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
