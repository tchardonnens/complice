//! Complice relay for couples: two phones each. A phone joins with a code (/pair) and registers its
//! own Ed25519 key; every later request is signed with that key, which tells the server who is
//! asking. Codes are single-purpose: the setup code stops working once both phones have joined,
//! and an invite (/invite) replaces a partner's lost phone once.
//!
//! Everything the two people say to each other is end-to-end encrypted on the phones (Signal
//! Protocol, libsignal): the server is a key directory (/keys), a queue of ciphertext messages
//! (/inbox) carrying moods, chat messages and photo keys, and a store of photos sealed on the
//! phone (/photos). It never has a key that opens any of it.
//!
//! A new photo or message pushes the partner, an opened photo pushes the sender. While an app is
//! open it holds a WebSocket on /events and refreshes whenever its couple changes.
//!
//! A person can link more devices to their phone, such as a Mac (/link, then /link/join). The phone is
//! device 1; each linked device has its own signing key, Signal prekeys, inbox and push token, and
//! shares the phone's identity key, so the safety number doesn't change. An app that knows about
//! devices sends one envelope per device (/inbox with `to` and `device`); an older one reaches only
//! the partner's phone.
//!
//! The server is public, so with SIGNUPS=closed a code it doesn't know starts nothing: nobody can
//! make up a couple to store files here. Set SIGNUPS=open while a new couple sets up.

mod media;

use axum::{
    body::Bytes,
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        DefaultBodyLimit, MatchedPath, Path, Query, Request, State,
    },
    http::{header, HeaderMap, StatusCode},
    middleware::{self, Next},
    response::{IntoResponse, Response},
    routing::{get, post},
    Extension, Json, Router,
};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use base64::{prelude::BASE64_STANDARD, Engine};
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    env,
    fmt::Write as _,
    fs,
    sync::{
        atomic::{AtomicI64, Ordering},
        Arc,
    },
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tokio::sync::{broadcast, Mutex, MutexGuard};

/// A view-once photo. Until it's opened its encrypted bytes are in `<photos>/<id>.enc`; after,
/// only this record stays (so the sender sees "Opened"), and the oldest opened ones are pruned.
/// A Play Mood photo (`play`) keeps its bytes and can be reopened until Play Mood ends.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
struct Photo {
    id: String,
    from: String,
    at: u64,
    #[serde(default)]
    opened_at: Option<u64>,
    #[serde(default)]
    play: bool,
    #[serde(default)]
    save: Save,
    // shortcut: always true; app builds before 2611270045 decrypt only photos marked `e2e`. Remove once both phones run a newer build.
    #[serde(default)]
    e2e: bool,
}

/// The receiver's request to keep a Play Mood photo, answered by the sender.
#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Save {
    #[default]
    None,
    Requested,
    Approved,
    Denied,
}

/// Play Mood for a couple: it starts only when both want it, and either can end it.
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(tag = "state", rename_all = "snake_case")]
enum Play {
    #[default]
    Off,
    Requested { by: String },
    On { since: u64 },
}

#[derive(Debug, PartialEq)]
enum PlayChange {
    Invited,
    Started,
    Unchanged,
}

/// A phone's public Signal keys. All key material is base64 the server only stores and hands out.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct KeyBundle {
    registration_id: u32,
    identity_key: String,
    signed_prekey: SignedKey,
    /// Post-quantum (Kyber) last-resort prekey.
    kyber_prekey: SignedKey,
    /// One-time EC prekeys; each bundle handed out consumes one.
    #[serde(default)]
    prekeys: Vec<OneTimeKey>,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct SignedKey {
    id: u32,
    key: String,
    signature: String,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct OneTimeKey {
    id: u32,
    key: String,
}

/// The bundle as one partner fetches it: at most one one-time prekey.
#[derive(Serialize)]
struct PartnerKeys {
    name: String,
    #[serde(flatten)]
    bundle: KeyBundle,
}

/// One Signal Protocol ciphertext for one recipient, queued until they acknowledge it.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Envelope {
    id: String,
    from: String,
    at: u64,
    /// libsignal's CiphertextMessage type (2 = whisper, 3 = prekey).
    kind: u8,
    body: String,
    /// The sender's device (1 = their phone). Absent from envelopes queued before devices existed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    device: Option<u32>,
    /// What only its newest copy matters for, such as a live location's position: a newer envelope
    /// with the same key takes the waiting one's place (see `NewEnvelope::replaces`).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    replaces: Option<String>,
    /// Its recipient has asked for it since the server started: it can't be taken back any more.
    /// Never saved nor sent.
    #[serde(skip)]
    fetched: bool,
}

#[derive(Deserialize)]
struct NewEnvelope {
    kind: u8,
    body: String,
    /// A chat message: the partner gets a content-free push saying one arrived.
    #[serde(default)]
    message: bool,
    /// The sender's own id, so it can take the envelope back while it waits (DELETE /inbox/{id}).
    #[serde(default)]
    id: Option<String>,
    /// Who it's for: the partner (left out, as older apps do) or the sender's own other device.
    #[serde(default)]
    to: Option<String>,
    /// Which of their devices; left out means their phone (device 1).
    #[serde(default)]
    device: Option<u32>,
    /// Only the newest envelope with this key matters (a live location's position): one from the same
    /// sender still waiting with it is dropped. Left out (older apps), every envelope is kept.
    #[serde(default)]
    replaces: Option<String>,
}

/// A device linked to a person's phone (device 1, which lives in the older maps of `Store`).
#[derive(Clone, Debug, Default, PartialEq, Serialize, Deserialize)]
struct Linked {
    /// Its own Ed25519 public key (base64), which signs its requests.
    key: String,
    /// What the person sees in the list of linked devices, such as "Thomas's MacBook Air".
    #[serde(default)]
    label: String,
    #[serde(default)]
    bundle: Option<KeyBundle>,
    #[serde(default)]
    inbox: Vec<Envelope>,
    #[serde(default)]
    push: Option<Device>,
}

/// A person has their phone and at most this many linked devices.
const MAX_LINKED: usize = 3;
/// How long a link code or a provisioning message waits.
const LINK_TTL: u64 = 10 * 60;

#[derive(Deserialize)]
struct LinkJoin {
    /// The new device's Ed25519 public key, base64.
    key: String,
    #[serde(default)]
    label: String,
}

/// GET /keys/device?name=…&device=…: a name in the query, where any character is safe.
#[derive(Deserialize)]
struct DeviceQuery {
    name: String,
    device: u32,
}

#[derive(Deserialize)]
struct UnsendQuery {
    /// How many of the partner's devices the sender sent it to: it's taken back only while all of
    /// those copies still wait. Older apps leave it out (one copy).
    copies: Option<usize>,
}

#[derive(Deserialize)]
struct Ack {
    ids: Vec<String>,
}

const MAX_PREKEYS: usize = 100;
const MAX_QUEUE: usize = 1000;
/// The app sends JPEGs of at most 2048 px, well under this.
const MAX_BODY: usize = 10 * 1024 * 1024;

#[derive(Deserialize)]
struct Answer {
    allow: bool,
}

/// Opened photo records kept per couple, so the sender still sees "Opened".
const KEEP_OPENED: usize = 20;

/// Where to push a person's notifications. `sandbox` is true for Xcode (debug) installs.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Device {
    token: String,
    sandbox: bool,
}

#[derive(Deserialize)]
struct NewDevice {
    token: String,
    sandbox: bool,
}

#[derive(Deserialize)]
struct OpenQuery {
    /// The phone already has the bytes (from GET /photos/{id}): only mark it opened.
    #[serde(default)]
    mark_only: bool,
}

#[derive(Deserialize)]
struct Upload {
    /// The sender picks the id, so the photo's key can reach the partner before the photo does.
    id: Option<String>,
}

/// Everything persisted, as one JSON file, keyed by couple id. Phones prove who they are with keys
/// that never leave them, so nothing here works as a login. The fields without a default are
/// required, so a file that isn't a Complice store fails to load instead of starting empty.
#[derive(Debug, Default, PartialEq, Serialize, Deserialize)]
struct Store {
    /// couple -> name -> that phone's Ed25519 public key (base64)
    #[serde(default)]
    members: HashMap<String, HashMap<String, String>>,
    /// SHA-256 of a code -> the couple it joins
    #[serde(default)]
    invites: HashMap<String, Invite>,
    /// couple -> photos, oldest first; opened ones stay as records
    photos: HashMap<String, Vec<Photo>>,
    /// couple -> name -> push device
    devices: HashMap<String, HashMap<String, Device>>,
    /// couple -> Play Mood; absent means off
    play: HashMap<String, Play>,
    /// couple -> name -> that phone's public Signal keys
    keys: HashMap<String, HashMap<String, KeyBundle>>,
    /// couple -> recipient -> ciphertexts waiting for them, oldest first
    inbox: HashMap<String, HashMap<String, Vec<Envelope>>>,
    /// couple -> name -> device id (2 and up) -> a device linked to that person's phone
    #[serde(default)]
    linked: HashMap<String, HashMap<String, BTreeMap<u32, Linked>>>,
    /// couple -> name -> the number their last linked device got. A number isn't given again after
    /// an unlink: the partner's phone still has its Signal session with the old device under it,
    /// and would encrypt for that one.
    #[serde(default)]
    last_device: HashMap<String, HashMap<String, u32>>,
}

struct App {
    /// Held across the write so saves land in order.
    store: Mutex<Store>,
    path: String,
    photos_dir: String,
    http: reqwest::Client,
    /// None when the APNS_* variables aren't set (local runs): no push notifications.
    apns: Option<Apns>,
    /// APNs provider token and when it was made; Apple rejects refreshing it more than every 20 min.
    apns_jwt: Mutex<Option<(String, Instant)>>,
    apns_topic: String,
    /// (couple, who made it) for every change; each /events socket forwards only its own couple's,
    /// and not its own phone's: that app already knows what it just did.
    events: broadcast::Sender<(String, String, u32, Event)>,
    /// Provisioning id -> (sealed message from the phone to the device being linked, expiry).
    /// In memory only: it lives for minutes, and a restart just means scanning the QR code again.
    provisions: Mutex<HashMap<String, (String, u64)>>,
    /// False with SIGNUPS=closed: only couple codes already in the store are served.
    signups_open: bool,
    metrics: Metrics,
}

/// Counters for GET /metrics on METRICS_BIND; the gauges are read from the store at scrape time.
#[derive(Default)]
struct Metrics {
    started: u64,
    /// (method, route, status) -> count
    requests: std::sync::Mutex<BTreeMap<(String, String, u16), u64>>,
    /// result -> count: sent, gone (app deleted), failed, skipped (no device registered)
    pushes: std::sync::Mutex<BTreeMap<&'static str, u64>>,
    sockets: AtomicI64,
    /// (method, route) -> latency histogram
    durations: std::sync::Mutex<BTreeMap<(String, String), Histogram>>,
}

/// Upper bounds of the latency buckets, in seconds.
const BUCKETS: [f64; 11] = [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0, 10.0];

#[derive(Default)]
struct Histogram {
    /// Not cumulative: buckets[i] counts requests in (BUCKETS[i-1], BUCKETS[i]]; slower ones only reach count.
    buckets: [u64; BUCKETS.len()],
    sum: f64,
    count: u64,
}

impl Histogram {
    fn observe(&mut self, seconds: f64) {
        if let Some(i) = BUCKETS.iter().position(|b| seconds <= *b) {
            self.buckets[i] += 1;
        }
        self.sum += seconds;
        self.count += 1;
    }
}

impl Metrics {
    fn push(&self, result: &'static str) {
        *self.pushes.lock().unwrap().entry(result).or_default() += 1;
    }
}

type Error = (StatusCode, &'static str);
type BoxError = Box<dyn std::error::Error + Send + Sync>;

#[tokio::main]
async fn main() {
    let addr = env::var("BIND").unwrap_or_else(|_| "0.0.0.0:8080".into());
    let metrics_addr = env::var("METRICS_BIND").unwrap_or_else(|_| "0.0.0.0:9100".into());
    let path = env::var("DATA").unwrap_or_else(|_| "complice.json".into());
    let photos_dir = env::var("PHOTOS").unwrap_or_else(|_| "photos".into());
    fs::create_dir_all(&photos_dir).expect("could not create the photos directory");
    let apns = Apns::from_env();
    if apns.is_none() {
        println!("push notifications off: set APNS_KEY_ID, APNS_TEAM_ID and APNS_KEY");
    }
    let apns_topic = env::var("APNS_TOPIC").unwrap_or_else(|_| "com.tchardonnens.complice".into());
    // A corrupt file stops the server instead of being silently replaced by an empty store.
    let store = match fs::read(&path) {
        Ok(bytes) => {
            let mut store: Store = serde_json::from_slice(&bytes).expect("the data file is not a Complice store");
            // shortcut: couples from before pairing are keyed by their code's SHA-256, so that code pairs their
            // two known names once. Delete once every couple has two paired phones.
            for couple in store.keys.keys().filter(|c| store.members.get(*c).is_none_or(|m| m.len() < 2)) {
                store.invites.entry(couple.clone()).or_insert(Invite { couple: couple.clone(), by: None, expires: None, link: None });
            }
            store
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Store::default(),
        Err(e) => panic!("could not read the data file: {e}"),
    };
    let app = Arc::new(App {
        store: Mutex::new(store),
        path,
        photos_dir,
        http: reqwest::Client::new(),
        apns,
        apns_jwt: Mutex::new(None),
        apns_topic,
        events: broadcast::channel(64).0,
        provisions: Mutex::new(HashMap::new()),
        signups_open: env::var("SIGNUPS").as_deref() != Ok("closed"),
        metrics: Metrics { started: now(), ..Default::default() },
    });
    println!("signups {}", if app.signups_open { "open" } else { "closed" });

    let router = Router::new()
        .route("/photos", get(pending_photos).post(send_photo))
        .route("/devices", post(register_device))
        .route("/events", get(events))
        .route("/keys", axum::routing::put(publish_keys))
        .route("/keys/prekeys", post(add_prekeys))
        .route("/keys/partner", get(partner_keys))
        .route("/keys/count", get(key_count))
        .route("/inbox", get(read_inbox).post(send_envelope))
        .route("/inbox/ack", post(ack_inbox))
        .route("/inbox/{id}", axum::routing::delete(unsend_envelope))
        .route("/play", get(get_play))
        .route("/play/start", post(start_play))
        .route("/play/stop", post(stop_play))
        .route("/photos/thread", get(photo_thread))
        .route("/sync", get(sync))
        .route("/photos/{id}/save-request", post(request_save))
        .route("/photos/{id}/save-answer", post(answer_save))
        .route("/photos/{id}", get(download_photo).delete(unsend_photo))
        .route("/photos/{id}/open", post(open_photo))
        .route("/pair", post(pair_phone))
        .route("/link", post(link))
        .route("/link/join", post(link_join))
        .route("/linked", get(linked_devices))
        .route("/linked/{device}", axum::routing::delete(unlink))
        .route("/keys/device", get(device_keys))
        .route("/provision/{id}", get(take_provision).put(put_provision))
        .route("/invite", post(invite))
        .route("/me", axum::routing::delete(leave))
        // Stickers and GIFs: media.rs.
        .route("/media", post(media::upload))
        .route("/media/{id}", get(media::download).delete(media::delete))
        .route("/gifs", get(media::search))
        .route("/gifs/file", get(media::file))
        .route("/health", get(|| async { "ok" }))
        .layer(DefaultBodyLimit::max(MAX_BODY))
        .layer(middleware::from_fn_with_state(app.clone(), authenticate))
        .layer(middleware::from_fn_with_state(app.clone(), count_request))
        .with_state(app.clone());

    // A port of its own, outside the Service and IngressRoute, so only Prometheus in the cluster reads it.
    let metrics_router = Router::new().route("/metrics", get(metrics)).with_state(app);
    let metrics_listener = tokio::net::TcpListener::bind(&metrics_addr).await.unwrap();
    tokio::spawn(async move { axum::serve(metrics_listener, metrics_router).await.unwrap() });

    let listener = tokio::net::TcpListener::bind(&addr).await.unwrap();
    println!("listening on {addr}, metrics on {metrics_addr}");
    axum::serve(listener, router).await.unwrap();
}

async fn count_request(State(app): State<Arc<App>>, request: Request, next: Next) -> Response {
    let method = request.method().to_string();
    let route = request.extensions().get::<MatchedPath>().map_or("unmatched", |p| p.as_str()).to_string();
    let start = std::time::Instant::now();
    let response = next.run(request).await;
    app.metrics.durations.lock().unwrap().entry((method.clone(), route.clone())).or_default().observe(start.elapsed().as_secs_f64());
    *app.metrics.requests.lock().unwrap().entry((method, route, response.status().as_u16())).or_default() += 1;
    response
}

async fn metrics(State(app): State<Arc<App>>) -> impl IntoResponse {
    let store = app.store.lock().await;
    let file_bytes = |path: &str| fs::metadata(path).map_or(0, |m| m.len());
    let photo_bytes: u64 = fs::read_dir(&app.photos_dir).map_or(0, |dir| dir.flatten().filter_map(|e| e.metadata().ok()).map(|m| m.len()).sum());
    let text = render_metrics(&store, &app.metrics, file_bytes(&app.path), photo_bytes, app.apns.is_some(), app.signups_open);
    ([(header::CONTENT_TYPE, "text/plain; version=0.0.4")], text)
}

/// Prometheus text format. Only counts: nothing that names a couple or a person.
fn render_metrics(store: &Store, m: &Metrics, data_bytes: u64, photo_bytes: u64, push_on: bool, signups_open: bool) -> String {
    let mut out = String::new();
    let mut gauge = |name: &str, help: &str, samples: &[(&str, u64)]| {
        let _ = writeln!(out, "# HELP {name} {help}\n# TYPE {name} gauge");
        for (labels, value) in samples {
            let _ = writeln!(out, "{name}{labels} {value}");
        }
    };
    let couples = store.members.values().filter(|m| !m.is_empty()).count() as u64;
    let complete = store.members.values().filter(|m| m.len() == 2).count() as u64;
    let phones = store.members.values().map(|m| m.len() as u64).sum();
    let photos = store.photos.values().flatten();
    let unopened = photos.clone().filter(|p| p.opened_at.is_none()).count() as u64;
    let opened = photos.count() as u64 - unopened;
    let play_on = store.play.values().filter(|p| matches!(p, Play::On { .. })).count() as u64;
    let play_requested = store.play.values().filter(|p| matches!(p, Play::Requested { .. })).count() as u64;
    // Onboarding funnel: each state is a subset of the one before.
    let both = |code: &str, m: &HashMap<String, String>, of: &dyn Fn(&str, &str) -> bool| m.len() == 2 && m.keys().all(|n| of(code, n));
    let has_keys = |c: &str, n: &str| store.keys.get(c).is_some_and(|k| k.contains_key(n));
    let has_push = |c: &str, n: &str| has_keys(c, n) && store.devices.get(c).is_some_and(|d| d.contains_key(n));
    let secured = store.members.iter().filter(|(c, m)| both(c, m, &has_keys)).count() as u64;
    let push = store.members.iter().filter(|(c, m)| both(c, m, &has_push)).count() as u64;
    gauge("complice_couples", "Couples by onboarding step: one phone paired, both, both with Signal keys, both also with push.", &[("{state=\"any\"}", couples), ("{state=\"complete\"}", complete), ("{state=\"secured\"}", secured), ("{state=\"push\"}", push)]);
    gauge("complice_phones_paired", "Phones paired to a couple.", &[("", phones)]);
    gauge("complice_invites_open", "Couple codes and invites not used yet.", &[("", store.invites.len() as u64)]);
    gauge("complice_devices_registered", "Phones that allowed push notifications.", &[("", store.devices.values().map(|d| d.len() as u64).sum())]);
    gauge("complice_photos", "Photo records on the server.", &[("{state=\"unopened\"}", unopened), ("{state=\"opened\"}", opened)]);
    gauge("complice_inbox_fullest", "Longest queue for one device; sends to it fail at MAX_QUEUE.", &[("", store.inbox.values().flat_map(|i| i.values()).map(|v| v.len() as u64).max().unwrap_or(0))]);
    gauge("complice_inbox_waiting", "Encrypted envelopes (messages, moods, photo keys) not yet fetched.", &[("", store.inbox.values().flat_map(|i| i.values()).map(|v| v.len() as u64).sum())]);
    gauge("complice_play_mood", "Couples in Play Mood, or invited to it.", &[("{state=\"on\"}", play_on), ("{state=\"requested\"}", play_requested)]);
    gauge("complice_storage_bytes", "Bytes on the data volume.", &[("{kind=\"store\"}", data_bytes), ("{kind=\"photos\"}", photo_bytes)]);
    gauge("complice_sockets_open", "Open /events WebSockets: apps in the foreground.", &[("", m.sockets.load(Ordering::Relaxed).max(0) as u64)]);
    gauge("complice_push_enabled", "1 when the APNs key is configured.", &[("", push_on as u64)]);
    gauge("complice_signups_open", "1 when unknown codes may start a new couple.", &[("", signups_open as u64)]);
    gauge("process_start_time_seconds", "Start time of the server, in unix seconds.", &[("", m.started)]);
    let _ = writeln!(out, "# HELP complice_requests_total HTTP requests by route and status.\n# TYPE complice_requests_total counter");
    for ((method, route, status), n) in m.requests.lock().unwrap().iter() {
        let _ = writeln!(out, "complice_requests_total{{method=\"{method}\",route=\"{route}\",status=\"{status}\"}} {n}");
    }
    let _ = writeln!(out, "# HELP complice_request_duration_seconds Time to answer an HTTP request, by route.\n# TYPE complice_request_duration_seconds histogram");
    for ((method, route), h) in m.durations.lock().unwrap().iter() {
        let labels = format!("method=\"{method}\",route=\"{route}\"");
        let mut seen = 0;
        for (bound, n) in BUCKETS.iter().zip(h.buckets) {
            seen += n;
            let _ = writeln!(out, "complice_request_duration_seconds_bucket{{{labels},le=\"{bound}\"}} {seen}");
        }
        let _ = writeln!(out, "complice_request_duration_seconds_bucket{{{labels},le=\"+Inf\"}} {}", h.count);
        let _ = writeln!(out, "complice_request_duration_seconds_sum{{{labels}}} {}\ncomplice_request_duration_seconds_count{{{labels}}} {}", h.sum, h.count);
    }
    let _ = writeln!(out, "# HELP complice_pushes_total Push notifications by result.\n# TYPE complice_pushes_total counter");
    for (result, n) in m.pushes.lock().unwrap().iter() {
        let _ = writeln!(out, "complice_pushes_total{{result=\"{result}\"}} {n}");
    }
    out
}

/// Body: the photo, already encrypted on the sender's phone; its key travels through /inbox.
/// Answers the new photo's id.
async fn send_photo(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Query(Upload { id: chosen }): Query<Upload>, body: Bytes) -> Result<(StatusCode, Json<Value>), Error> {
    let (code, from) = (member.couple.as_str(), member.name.clone());
    if body.is_empty() {
        return Err((StatusCode::BAD_REQUEST, "empty photo"));
    }
    let mut store = app.lock(&member).await?;
    let id = match chosen {
        // It becomes a file name: only letters, digits and dashes.
        Some(id) if valid_id(&id) => id,
        Some(_) => return Err((StatusCode::BAD_REQUEST, "photo id must be 8-64 letters, digits or -")),
        None => format!("{:x}", SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()),
    };
    if store.photos.get(code).is_some_and(|l| l.iter().any(|p| p.id == id)) {
        return Err((StatusCode::CONFLICT, "a photo with this id already exists"));
    }
    write_atomic(&app.photo_path(&id), &body)?;
    let play = matches!(store.play.get(code), Some(Play::On { .. }));
    store.photos.entry(code.into()).or_default().push(Photo { id: id.clone(), from: from.clone(), at: now(), play, e2e: true, ..Photo::default() });
    app.save(&store).await?;
    app.changed(code, &member.name, member.device);
    app.notify(code, others(&store, code, &from), format!("📸 {from} sent you a photo"));
    Ok((StatusCode::CREATED, Json(json!({ "id": id }))))
}

/// The app calls this on every launch; it's a no-op unless the token or environment changed.
async fn register_device(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Json(d): Json<NewDevice>) -> Result<StatusCode, Error> {
    let code = member.couple.as_str();
    if !(32..=200).contains(&d.token.len()) || !d.token.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err((StatusCode::BAD_REQUEST, "invalid device token"));
    }
    let name = member.name.clone();
    let device = Device { token: d.token, sandbox: d.sandbox };
    let mut store = app.lock(&member).await?;
    if member.device != 1 {
        let linked = linked_mut(&mut store, code, &name, member.device).ok_or((StatusCode::NOT_FOUND, "this device was unlinked"))?;
        if linked.push.as_ref() == Some(&device) {
            return Ok(StatusCode::NO_CONTENT);
        }
        linked.push = Some(device);
        app.save(&store).await?;
        return Ok(StatusCode::NO_CONTENT);
    }
    let devices = store.devices.entry(code.into()).or_default();
    if devices.get(&name) == Some(&device) {
        return Ok(StatusCode::NO_CONTENT);
    }
    // A phone renamed in Settings keeps its token: it must not stay registered under the old name too.
    devices.retain(|_, d| d.token != device.token);
    devices.insert(name, device);
    app.save(&store).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Photos the partner sent that I haven't opened yet, oldest first.
async fn pending_photos(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Vec<Photo>>, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let store = app.lock(&member).await?;
    Ok(Json(waiting_for(&store, code, me)))
}

/// The sealed bytes of a photo I can open, without opening it, so the phone can have them ready
/// before the tap. Still sealed: the key is only on the phones. Opening is POST /photos/{id}/open.
async fn download_photo(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>) -> Result<impl IntoResponse, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let store = app.lock(&member).await?;
    let play_on = matches!(store.play.get(code), Some(Play::On { .. }));
    let gone = (StatusCode::NOT_FOUND, "no such photo, or it was already opened");
    let list = store.photos.get(code).ok_or(gone)?;
    // Only ids from this couple's list reach the filesystem, so `id` can't name another path.
    list.iter().find(|p| p.id == id && can_open(p, me, play_on)).ok_or(gone)?;
    let photo = fs::read(app.photo_path(&id)).map_err(|e| {
        eprintln!("photo read failed: {e}");
        (StatusCode::INTERNAL_SERVER_ERROR, "could not read photo")
    })?;
    Ok(([(header::CONTENT_TYPE, "application/octet-stream"), (header::CACHE_CONTROL, "no-store")], photo))
}

/// Marks the photo opened (telling the sender) and deletes its bytes: a second open is a 404.
/// Returns the bytes too, unless `mark_only` (the phone downloaded them ahead of the tap).
async fn open_photo(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>, Query(OpenQuery { mark_only }): Query<OpenQuery>) -> Result<Response, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    let play_on = matches!(store.play.get(code), Some(Play::On { .. }));
    let gone = (StatusCode::NOT_FOUND, "no such photo, or it was already opened");
    let list = store.photos.get_mut(code).ok_or(gone)?;
    // Only ids from this couple's list reach the filesystem, so `id` can't name another path.
    let i = list.iter().position(|p| p.id == id && can_open(p, me, play_on)).ok_or(gone)?;
    let path = app.photo_path(&id);
    let photo = if mark_only {
        vec![]
    } else {
        fs::read(&path).map_err(|e| {
            eprintln!("photo read failed: {e}");
            (StatusCode::INTERNAL_SERVER_ERROR, "could not read photo")
        })?
    };
    let sender = list[i].from.clone();
    let replayable = list[i].play && play_on;
    if list[i].opened_at.is_none() {
        mark_opened(list, i, now());
        app.save(&store).await?;
        app.changed(code, &member.name, member.device);
        app.notify(code, pushes(&store, code, &sender), format!("👀 {} opened your photo", me));
    }
    if !replayable {
        let _ = fs::remove_file(&path);
    }
    if mark_only {
        return Ok(StatusCode::NO_CONTENT.into_response());
    }
    Ok(([(header::CONTENT_TYPE, "application/octet-stream"), (header::CACHE_CONTROL, "no-store")], photo).into_response())
}

/// Publishes (or replaces, after a reinstall) my phone's public keys. A replaced identity key makes
/// my partner's app stop and ask them to verify the new safety number.
async fn publish_keys(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Json(bundle): Json<KeyBundle>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    check_bundle(&bundle)?;
    let me = me.to_string();
    let mut store = app.lock(&member).await?;
    if member.device != 1 {
        // A linked device speaks as its person: same identity, so the partner's safety number holds.
        let phone = store.keys.get(code).and_then(|k| k.get(&me)).map(|b| b.identity_key.clone());
        if phone.is_some_and(|k| k != bundle.identity_key) {
            return Err((StatusCode::CONFLICT, "a linked device must use its phone's identity key"));
        }
        linked_mut(&mut store, code, &me, member.device).ok_or((StatusCode::NOT_FOUND, "this device was unlinked"))?.bundle = Some(bundle);
        app.save(&store).await?;
        app.changed(code, &member.name, member.device);
        return Ok(StatusCode::NO_CONTENT);
    }
    store.keys.entry(code.into()).or_default().insert(me, bundle);
    app.save(&store).await?;
    app.changed(code, &member.name, member.device);
    Ok(StatusCode::NO_CONTENT)
}

async fn add_prekeys(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Json(more): Json<Vec<OneTimeKey>>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    let bundle = bundle_mut(&mut store, code, me, member.device).ok_or((StatusCode::NOT_FOUND, "publish your keys first"))?;
    bundle.prekeys.extend(more);
    let excess = bundle.prekeys.len().saturating_sub(MAX_PREKEYS);
    bundle.prekeys.drain(..excess);
    check_bundle(bundle)?;
    app.save(&store).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn partner_keys(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<PartnerKeys>, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    let none = (StatusCode::NOT_FOUND, "your partner hasn't set up encryption yet");
    let name = partner_name(&store, code, me).ok_or(none)?;
    let bundle = store.keys.get_mut(code).and_then(|k| k.get_mut(&name)).ok_or(none)?;
    let handed = take_bundle(bundle);
    app.save(&store).await?;
    Ok(Json(PartnerKeys { name, bundle: handed }))
}

/// Whether my keys are published and how many one-time prekeys remain (the app tops them up).
async fn key_count(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Value>, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let store = app.lock(&member).await?;
    let mine = bundle_of(&store, code, me, member.device);
    Ok(Json(json!({ "published": mine.is_some(), "prekeys": mine.map_or(0, |b| b.prekeys.len()) })))
}

/// Queues a ciphertext for my partner. The server can't read it; order is kept per recipient.
async fn send_envelope(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Json(e): Json<NewEnvelope>) -> Result<StatusCode, Error> {
    let (code, from) = (member.couple.as_str(), member.name.clone());
    if !matches!(e.kind, 2 | 3) || e.body.is_empty() || e.body.len() > 64 * 1024 {
        return Err((StatusCode::BAD_REQUEST, "malformed message"));
    }
    let mut store = app.lock(&member).await?;
    let to = match e.to {
        Some(to) if to == from || partner_name(&store, code, &from).as_ref() == Some(&to) => to,
        Some(_) => return Err((StatusCode::NOT_FOUND, "no such person in this couple")),
        None => partner_name(&store, code, &from).ok_or((StatusCode::CONFLICT, "your partner hasn't joined yet"))?,
    };
    let device = e.device.unwrap_or(1);
    if to == from && device == member.device {
        return Err((StatusCode::BAD_REQUEST, "a device doesn't send to itself"));
    }
    let queue = inbox_mut(&mut store, code, &to, device).ok_or((StatusCode::NOT_FOUND, "no such device: it was unlinked"))?;
    let replaces = e.replaces.filter(|key| valid_id(key));
    if let Some(key) = &replaces {
        drop_replaced(queue, &from, key);
    }
    if queue.len() >= MAX_QUEUE {
        return Err((StatusCode::INSUFFICIENT_STORAGE, "your partner's inbox is full"));
    }
    // An id that isn't valid only means the envelope can't be taken back: it's still delivered.
    let id = e.id.filter(|id| valid_id(id)).unwrap_or_else(|| format!("{:x}", SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos()));
    queue.push(Envelope { id, from: from.clone(), at: now(), kind: e.kind, body: e.body, device: Some(member.device), replaces, fetched: false });
    app.save(&store).await?;
    app.changed(code, &member.name, member.device);
    // Only the device it's for: an app that sends to every device would otherwise push each one N times.
    if e.message && to != from {
        app.notify(code, device_push(&store, code, &to, device).into_iter().collect(), format!("💬 {from} sent you a message"));
    }
    Ok(StatusCode::CREATED)
}

/// Takes back my envelope while it still waits in my partner's inbox. 404 once their phone has
/// fetched it.
async fn unsend_envelope(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>, Query(UnsendQuery { copies }): Query<UnsendQuery>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    let to = partner_name(&store, code, me).ok_or((StatusCode::NOT_FOUND, "no partner"))?;
    // One of their devices already has it: it can't be taken back any more.
    if !can_take_back(&store, code, &to, &id, me, copies.unwrap_or(1)) {
        return Err((StatusCode::NOT_FOUND, "already delivered"));
    }
    // Every waiting copy goes: the partner's, and the one for my own other devices.
    for name in [to, me.to_string()] {
        for device in device_ids(&store, code, &name) {
            if let Some(queue) = inbox_mut(&mut store, code, &name, device) {
                take_back(queue, &id, me);
            }
        }
    }
    app.save(&store).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Deletes my photo while it's unopened: its record and its bytes. 404 once it was opened.
async fn unsend_photo(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    let list = store.photos.get_mut(code).ok_or((StatusCode::NOT_FOUND, "already opened"))?;
    let before = list.len();
    list.retain(|p| !(p.id == id && p.from == me && p.opened_at.is_none()));
    if list.len() == before {
        return Err((StatusCode::NOT_FOUND, "already opened"));
    }
    // Saved first: if the server stops in between, no photo is listed that can't be opened.
    app.save(&store).await?;
    // Only ids from this couple's list reach the filesystem, so `id` can't name another path.
    let _ = fs::remove_file(app.photo_path(&id));
    app.changed(code, me, member.device);
    Ok(StatusCode::NO_CONTENT)
}

/// Whether at least `copies` of `to`'s devices still wait for envelope `id`, and none has fetched it.
fn can_take_back(store: &Store, code: &str, to: &str, id: &str, me: &str, copies: usize) -> bool {
    let mut waiting = 0;
    for device in device_ids(store, code, to) {
        let mut found = inbox_of(store, code, to, device).into_iter().flatten().filter(|e| is_copy(e, id, me)).peekable();
        waiting += found.peek().is_some() as usize;
        if found.any(|e| e.fetched) {
            return false;
        }
    }
    waiting >= copies.max(1)
}

/// Whether `e` is what `me` sent under `id`, or sent again: a resend's id is `<id>-r<digits>` (older
/// apps reuse the id itself).
fn is_copy(e: &Envelope, id: &str, me: &str) -> bool {
    let again = |rest: &str| rest.strip_prefix("-r").is_some_and(|n| !n.is_empty() && n.chars().all(|c| c.is_ascii_digit()));
    e.from == me && e.id.strip_prefix(id).is_some_and(|rest| rest.is_empty() || again(rest))
}

/// Removes every copy of envelope `id` that `me` sent; whether any was there.
fn take_back(queue: &mut Vec<Envelope>, id: &str, me: &str) -> bool {
    let before = queue.len();
    queue.retain(|e| !is_copy(e, id, me));
    queue.len() < before
}

/// A client-chosen id becomes a file name or a URL path segment: only letters, digits and dashes.
/// A newer envelope with `key` is on its way: the one from `from` still waiting with it goes.
fn drop_replaced(queue: &mut Vec<Envelope>, from: &str, key: &str) {
    queue.retain(|waiting| waiting.from != from || waiting.replaces.as_deref() != Some(key));
}

fn valid_id(id: &str) -> bool {
    (8..=64).contains(&id.len()) && id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
}

/// Ciphertexts waiting for me, oldest first. They stay until I acknowledge them.
async fn read_inbox(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Vec<Envelope>>, Error> {
    let mut store = app.lock(&member).await?;
    Ok(Json(hand_over(&mut store, &member)))
}

/// The device's queue as it's sent to it. From here its messages can't be taken back: they may
/// already be on its screen, even though it hasn't acknowledged them yet.
fn hand_over(store: &mut Store, member: &Member) -> Vec<Envelope> {
    // Looked up first: a device with no queue yet doesn't get an empty one saved for it.
    if inbox_of(store, &member.couple, &member.name, member.device).is_none() {
        return vec![];
    }
    let Some(queue) = inbox_mut(store, &member.couple, &member.name, member.device) else { return vec![] };
    queue.iter_mut().for_each(|e| e.fetched = true);
    queue.clone()
}

/// Deletes the ciphertexts I've processed. Acknowledging an id twice is harmless.
async fn ack_inbox(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Json(Ack { ids }): Json<Ack>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    if let Some(queue) = inbox_mut(&mut store, code, me, member.device) {
        queue.retain(|e| !ids.contains(&e.id));
        app.save(&store).await?;
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Every photo of the couple, both directions, oldest first: the app shows them as a conversation.
/// Everything a refresh needs, in one request: my inbox, the photo thread, Play Mood, and how many
/// of my one-time prekeys are left (the phone tops them up below a threshold).
async fn sync(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Value>, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    let inbox = hand_over(&mut store, &member);
    Ok(Json(json!({
        "inbox": inbox,
        "thread": store.photos.get(code).cloned().unwrap_or_default(),
        "play": store.play.get(code).cloned().unwrap_or_default(),
        "prekeys": bundle_of(&store, code, me, member.device).map_or(0, |b| b.prekeys.len()),
        // Which device this is, and every device in the couple, for an app that sends to each; older apps ignore them.
        "device": member.device,
        "devices": all_devices(&store, code),
    })))
}

async fn photo_thread(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Vec<Photo>>, Error> {
    let code = member.couple.as_str();
    Ok(Json(app.lock(&member).await?.photos.get(code).cloned().unwrap_or_default()))
}

async fn get_play(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Play>, Error> {
    let code = member.couple.as_str();
    Ok(Json(app.lock(&member).await?.play.get(code).cloned().unwrap_or_default()))
}

/// "I want Play Mood": invites the partner, or starts it if the partner already invited me.
async fn start_play(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Play>, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let me = me.to_string();
    let mut store = app.lock(&member).await?;
    let play = store.play.entry(code.into()).or_default();
    let change = want_play(play, &me, now());
    let state = play.clone();
    let body = match change {
        PlayChange::Invited => format!("🎲 {me} invites you to Play Mood"),
        PlayChange::Started => format!("🎲 {me} joined. Play Mood is on!"),
        PlayChange::Unchanged => return Ok(Json(state)),
    };
    app.save(&store).await?;
    app.changed(code, &member.name, member.device);
    app.notify(code, others(&store, code, &me), body);
    Ok(Json(state))
}

/// Ends Play Mood, or cancels or declines an invitation. Either partner can, alone.
async fn stop_play(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Play>, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let me = me.to_string();
    let mut store = app.lock(&member).await?;
    let Some(mut play) = store.play.remove(code) else { return Ok(Json(Play::Off)) };
    let body = match &play {
        Play::Off => None,
        Play::On { .. } => Some(format!("🎲 {me} ended Play Mood")),
        Play::Requested { by } if *by != me => Some(format!("{me} declined Play Mood")),
        Play::Requested { .. } => None, // cancelling my own invitation
    };
    let gone = end_play(&mut play, store.photos.get_mut(code).map(Vec::as_mut_slice).unwrap_or_default());
    app.save(&store).await?;
    for id in gone {
        let _ = fs::remove_file(app.photo_path(&id));
    }
    app.changed(code, &member.name, member.device);
    if let Some(body) = body {
        app.notify(code, others(&store, code, &me), body);
    }
    Ok(Json(Play::Off))
}

/// The receiver asks the sender to keep a Play Mood photo.
async fn request_save(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let me = me.to_string();
    let mut store = app.lock(&member).await?;
    let play_on = matches!(store.play.get(code), Some(Play::On { .. }));
    let photo = store.photos.get_mut(code).and_then(|l| l.iter_mut().find(|p| p.id == id && p.from != me)).ok_or((StatusCode::NOT_FOUND, "no such photo"))?;
    if !(play_on && photo.play) {
        return Err((StatusCode::CONFLICT, "only Play Mood photos can be saved, while Play Mood is on"));
    }
    if photo.save != Save::None {
        return Ok(StatusCode::NO_CONTENT); // already asked or answered
    }
    photo.save = Save::Requested;
    let sender = photo.from.clone();
    app.save(&store).await?;
    app.changed(code, &member.name, member.device);
    app.notify(code, pushes(&store, code, &sender), format!("💾 {me} asks to save your photo"));
    Ok(StatusCode::NO_CONTENT)
}

/// The sender allows or declines a save request.
async fn answer_save(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>, Query(Answer { allow }): Query<Answer>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let me = me.to_string();
    let mut store = app.lock(&member).await?;
    let photo = store.photos.get_mut(code).and_then(|l| l.iter_mut().find(|p| p.id == id && p.from == me)).ok_or((StatusCode::NOT_FOUND, "no such photo"))?;
    if photo.save != Save::Requested {
        return Err((StatusCode::CONFLICT, "there's no save request to answer"));
    }
    photo.save = if allow { Save::Approved } else { Save::Denied };
    app.save(&store).await?;
    app.changed(code, &member.name, member.device);
    let body = if allow { format!("💾 {me} lets you save the photo") } else { format!("{me} would rather you didn't save the photo") };
    app.notify(code, others(&store, code, &me), body);
    Ok(StatusCode::NO_CONTENT)
}

/// While the app is open: a text frame "changed" whenever this couple's moods or photos change, so
/// the app refreshes. Frames carry no content; the app fetches it through the normal endpoints.
async fn events(State(app): State<Arc<App>>, Extension(member): Extension<Member>, ws: WebSocketUpgrade) -> Result<impl IntoResponse, Error> {
    let rx = app.events.subscribe();
    Ok(ws.on_upgrade(move |socket| async move {
        app.metrics.sockets.fetch_add(1, Ordering::Relaxed);
        forward_changes(socket, rx, &app, member).await;
        app.metrics.sockets.fetch_sub(1, Ordering::Relaxed);
    }))
}

/// What an /events socket passes on to the partner's open app.
#[derive(Clone, Copy, Debug, PartialEq)]
enum Event {
    /// Moods, photos or the inbox changed: the app fetches. Sent as "changed".
    Changed,
    /// The sender started or stopped typing, sent as "typing" or "stopped". Never stored and never
    /// pushed: only an open app hears it, and it says nothing about what is typed.
    Typing(bool),
}

/// The text frame a socket sends for `event`.
fn frame(event: Event) -> &'static str {
    match event {
        Event::Changed => "changed",
        Event::Typing(true) => "typing",
        Event::Typing(false) => "stopped",
    }
}

/// What a text frame from the app means: only typing can be said over the socket.
fn typing_frame(text: &str) -> Option<bool> {
    match text {
        "typing" => Some(true),
        "stopped" => Some(false),
        _ => None,
    }
}

async fn forward_changes(mut socket: WebSocket, mut rx: broadcast::Receiver<(String, String, u32, Event)>, app: &App, member: Member) {
    let Member { couple: code, name: me, device, .. } = member.clone();
    // The app fetches as it opens the socket, maybe before the server listens for it: what changed
    // in between would go unheard until the next change. One "changed" now covers it.
    if socket.send(Message::Text(frame(Event::Changed).into())).await.is_err() {
        return;
    }
    // Pings keep idle proxies (Cloudflare cuts WebSockets silent for 100 s) from dropping the connection and reveal dead clients.
    let mut ping = tokio::time::interval(Duration::from_secs(25));
    let mut typing = false;
    loop {
        tokio::select! {
            event = rx.recv() => match event {
                Ok((couple, by, from, event)) if couple != code || !forwards(&by, from, event, &me, device) => {}
                // Unlinked, replaced or gone since it connected: it hears nothing more.
                Ok(_) if app.lock(&member).await.is_err() => break,
                Ok((_, _, _, event)) => {
                    if socket.send(Message::Text(frame(event).into())).await.is_err() { break }
                }
                // Lagged: some events were dropped, but one "changed" covers them all.
                Err(broadcast::error::RecvError::Lagged(_)) => {
                    if socket.send(Message::Text(frame(Event::Changed).into())).await.is_err() { break }
                }
                Err(broadcast::error::RecvError::Closed) => break,
            },
            _ = ping.tick() => {
                if socket.send(Message::Ping(Bytes::new())).await.is_err() { break }
            }
            incoming = socket.recv() => match incoming {
                Some(Ok(Message::Text(text))) => {
                    if app.lock(&member).await.is_err() { break }
                    if let Some(on) = typing_frame(text.as_str()) {
                        typing = on;
                        app.typing(&code, &me, device, on);
                    }
                }
                Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break,
                Some(Ok(_)) => {}
            },
        }
    }
    // The app closed mid-sentence: the partner's indicator goes now instead of timing out.
    if typing { app.typing(&code, &me, device, false) }
}

/// Whether a socket of `me` on `device` passes on what `by` did on `from`. A change reaches every
/// other device, my own too (my Mac refreshes when my phone sent something); typing reaches only
/// the partner.
fn forwards(by: &str, from: u32, event: Event, me: &str, device: u32) -> bool {
    match event {
        Event::Changed => !(by == me && from == device),
        Event::Typing(_) => by != me,
    }
}

impl App {
    /// The store, for a request `member` signed. They're looked up again: between the signature check
    /// and here, a request that came just before may have removed or replaced them, and what they'd
    /// save would bring them back.
    async fn lock(&self, member: &Member) -> Result<MutexGuard<'_, Store>, Error> {
        let store = self.store.lock().await;
        if find_member(&store, &member.key).as_ref() != Some(member) {
            return Err((StatusCode::UNAUTHORIZED, UNPAIRED));
        }
        Ok(store)
    }

    fn changed(&self, code: &str, by: &str, device: u32) {
        let _ = self.events.send((code.to_string(), by.to_string(), device, Event::Changed)); // Err only means no app is open right now
    }

    fn typing(&self, code: &str, by: &str, device: u32, on: bool) {
        let _ = self.events.send((code.to_string(), by.to_string(), device, Event::Typing(on)));
    }

    /// Pushes in the background so the request answers right away; a failed push only gets logged.
    fn notify(self: &Arc<Self>, code: &str, devices: Vec<Device>, body: String) {
        if devices.is_empty() {
            // The usual reason a notification "doesn't arrive": the recipient never allowed them.
            println!("push skipped, recipient has no registered device: {body}");
            self.metrics.push("skipped");
            return;
        }
        let (app, code) = (self.clone(), code.to_string());
        tokio::spawn(async move {
            for device in devices {
                app.push(&code, &device, &body).await;
            }
        });
    }

    fn photo_path(&self, id: &str) -> String {
        format!("{}/{id}.enc", self.photos_dir)
    }

    /// Logs every failure; a device APNs says is gone (app deleted) is unregistered.
    async fn push(&self, code: &str, device: &Device, body: &str) {
        match self.send_push(device, body).await {
            Ok(true) => {
                self.metrics.push("sent");
                println!("push sent ({}): {body}", if device.sandbox { "sandbox" } else { "production" })
            }
            Ok(false) => {
                self.metrics.push("gone");
                let mut store = self.store.lock().await;
                if let Some(devices) = store.devices.get_mut(code) {
                    devices.retain(|_, d| d.token != device.token);
                }
                for linked in store.linked.get_mut(code).into_iter().flat_map(|m| m.values_mut()).flat_map(|d| d.values_mut()) {
                    if linked.push.as_ref().is_some_and(|d| d.token == device.token) {
                        linked.push = None;
                    }
                }
                let _ = self.save(&store).await;
            }
            Err(e) => {
                self.metrics.push("failed");
                eprintln!("push failed: {e}")
            }
        }
    }

    /// Ok(false) when APNs answers 410: the token is no longer valid.
    async fn send_push(&self, device: &Device, body: &str) -> Result<bool, BoxError> {
        let apns = self.apns.as_ref().ok_or("push notifications are off")?;
        let host = if device.sandbox { "api.sandbox.push.apple.com" } else { "api.push.apple.com" };
        let res = self
            .http
            .post(format!("https://{host}/3/device/{}", device.token))
            .header("authorization", format!("bearer {}", self.apns_jwt(apns).await?))
            .header("apns-topic", &self.apns_topic)
            .header("apns-push-type", "alert")
            .header("apns-priority", "10")
            // mutable-content wakes the app's notification extension, which fetches and confirms delivery.
            .json(&json!({ "aps": { "alert": { "title": "Complice", "body": body }, "sound": "default", "mutable-content": 1 } }))
            .send()
            .await?;
        match res.status().as_u16() {
            200 => Ok(true),
            410 => Ok(false),
            status => Err(format!("APNs {status}: {}", res.text().await.unwrap_or_default()).into()),
        }
    }

    /// A fresh provider token when the cached one is older than 50 minutes; Apple accepts one for an hour.
    async fn apns_jwt(&self, apns: &Apns) -> Result<String, BoxError> {
        let mut cached = self.apns_jwt.lock().await;
        if let Some((jwt, made)) = &*cached
            && made.elapsed() < Duration::from_secs(50 * 60)
        {
            return Ok(jwt.clone());
        }
        let mut header = jsonwebtoken::Header::new(jsonwebtoken::Algorithm::ES256);
        header.kid = Some(apns.key_id.clone());
        let jwt = jsonwebtoken::encode(&header, &json!({ "iss": apns.team_id, "iat": now() }), &apns.key)?;
        *cached = Some((jwt.clone(), Instant::now()));
        Ok(jwt)
    }

    async fn save(&self, store: &Store) -> Result<(), Error> {
        write_atomic(&self.path, &serde_json::to_vec(store).unwrap())
    }
}

fn write_atomic(path: &str, bytes: &[u8]) -> Result<(), Error> {
    let tmp = format!("{path}.tmp");
    fs::write(&tmp, bytes).and_then(|_| fs::rename(&tmp, path)).map_err(|e| {
        eprintln!("save failed: {e}");
        (StatusCode::INTERNAL_SERVER_ERROR, "could not save")
    })
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()
}

/// Who's asking, proven by the request's signature. Handlers take it as `Extension<Member>`.
#[derive(Clone, Debug, PartialEq)]
struct Member {
    couple: String,
    name: String,
    /// 1 for the person's phone, 2 and up for a linked device.
    device: u32,
    /// The Ed25519 key that signed the request.
    key: String,
}

const UNPAIRED: &str = "this phone isn't paired: open Complice to pair it";
const OUTDATED: &str = "This version of Complice is out of date. Update it from TestFlight.";

/// Every request except /health and /pair is signed by the phone's own Ed25519 key: the
/// signature covers the method, path and query, a timestamp, and a hash of the body.
async fn authenticate(State(app): State<Arc<App>>, request: Request, next: Next) -> Response {
    let open = matches!(request.uri().path(), "/health" | "/pair" | "/link/join")
        || (request.method() == axum::http::Method::GET && request.uri().path().starts_with("/provision/"));
    if open {
        return next.run(request).await;
    }
    let (parts, body) = request.into_parts();
    let Ok(body) = axum::body::to_bytes(body, MAX_BODY).await else {
        return (StatusCode::PAYLOAD_TOO_LARGE, "request too large").into_response();
    };
    let path = parts.uri.path_and_query().map_or("", |p| p.as_str());
    let header = |name: &str| parts.headers.get(name).and_then(|v| v.to_str().ok());
    let signed = (header("x-complice-key"), header("x-complice-time"), header("x-complice-signature"));
    let (Some(key), Some(time), Some(signature)) = signed else {
        return (StatusCode::UNAUTHORIZED, OUTDATED).into_response();
    };
    let member = match verify(&*app.store.lock().await, parts.method.as_str(), path, body.as_ref(), key, time, signature, now()) {
        Ok(member) => member,
        Err(e) => return e.into_response(),
    };
    let mut request = Request::from_parts(parts, body.into());
    request.extensions_mut().insert(member);
    next.run(request).await
}

/// What the phone signs. Within the 5 minutes a timestamp is accepted, a captured request could
/// be replayed; TLS (and Cloudflare, which terminates it) stand between the phone and anyone trying.
fn signed_message(method: &str, path: &str, time: &str, body: &[u8]) -> String {
    format!("{method}\n{path}\n{time}\n{}", hex(&Sha256::digest(body)))
}

#[allow(clippy::too_many_arguments)]
fn verify(store: &Store, method: &str, path: &str, body: &[u8], key: &str, time: &str, signature: &str, now: u64) -> Result<Member, Error> {
    let at: u64 = time.parse().map_err(|_| (StatusCode::UNAUTHORIZED, "bad timestamp"))?;
    if now.abs_diff(at) > 300 {
        return Err((StatusCode::UNAUTHORIZED, "this phone's clock is more than 5 minutes off"));
    }
    let member = find_member(store, key).ok_or((StatusCode::UNAUTHORIZED, UNPAIRED))?;
    let bad = (StatusCode::UNAUTHORIZED, "bad signature");
    let public: [u8; 32] = BASE64_STANDARD.decode(key).ok().and_then(|k| k.try_into().ok()).ok_or(bad)?;
    let signature: [u8; 64] = BASE64_STANDARD.decode(signature).ok().and_then(|s| s.try_into().ok()).ok_or(bad)?;
    let public = ed25519_dalek::VerifyingKey::from_bytes(&public).map_err(|_| bad)?;
    public
        .verify_strict(signed_message(method, path, time, body).as_bytes(), &ed25519_dalek::Signature::from_bytes(&signature))
        .map_err(|_| bad)?;
    Ok(member)
}

// shortcut: scans every couple per request; fine for a handful of couples, index by key if that grows.
fn find_member(store: &Store, key: &str) -> Option<Member> {
    store.members.iter().find_map(|(couple, names)| {
        names.iter().find(|(_, k)| *k == key).map(|(name, _)| Member { couple: couple.clone(), name: name.clone(), device: 1, key: key.into() })
    })
    .or_else(|| {
        store.linked.iter().find_map(|(couple, names)| {
            names.iter().find_map(|(name, devices)| {
                devices.iter().find(|(_, d)| d.key == key).map(|(id, _)| Member { couple: couple.clone(), name: name.clone(), device: *id, key: key.into() })
            })
        })
    })
}

#[derive(Deserialize)]
struct Pairing {
    name: String,
    /// The phone's Ed25519 public key, base64; every later request is signed with it.
    key: String,
    /// True when the person chose to join with a partner's code: an unknown code is then refused
    /// instead of starting a new couple, so a typo can't split a couple in two. Older apps leave it out.
    #[serde(default)]
    join: bool,
}

/// Joins a phone to a couple with a code: `Authorization: Bearer <code>`. The code that starts a
/// couple works until the partner has joined; an invite (see /invite) works once, for a day.
/// Pairing the same key again is harmless.
async fn pair_phone(State(app): State<Arc<App>>, headers: HeaderMap, Json(p): Json<Pairing>) -> Result<StatusCode, Error> {
    let code = headers.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("Bearer ")).unwrap_or("");
    if !(16..=64).contains(&code.len()) {
        return Err((StatusCode::UNAUTHORIZED, "the code must be 16-64 characters"));
    }
    check_name(&p.name)?;
    if BASE64_STANDARD.decode(&p.key).map_or(true, |k| k.len() != 32) {
        return Err((StatusCode::BAD_REQUEST, "malformed key"));
    }
    let mut store = app.store.lock().await;
    let couple = pair(&mut store, &hex(&Sha256::digest(code)), p.name.trim(), &p.key, app.signups_open && !p.join, now())?;
    app.save(&store).await?;
    app.changed(&couple, p.name.trim(), 1);
    Ok(StatusCode::NO_CONTENT)
}

/// A one-time code for the partner's new phone (a reinstall loses the old phone's key). Whoever
/// joins with it replaces the partner; the inviter stays. `?code=` chooses the code (16-64
/// characters) instead of a random one: the App Review demo partner keeps one known code open.
async fn invite(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Query(InviteQuery { code }): Query<InviteQuery>) -> Result<Json<Value>, Error> {
    let code = code.unwrap_or_else(|| hex(&random::<16>()));
    if !(16..=64).contains(&code.len()) {
        return Err((StatusCode::BAD_REQUEST, "the code must be 16-64 characters"));
    }
    let mut store = app.lock(&member).await?;
    add_invite(&mut store, &hex(&Sha256::digest(&code)), member.couple, member.name, now())?;
    app.save(&store).await?;
    Ok(Json(json!({ "code": code })))
}

#[derive(Deserialize)]
struct InviteQuery {
    code: Option<String>,
}

/// A chosen code can't take over a code that already opens another couple.
fn add_invite(store: &mut Store, hashed: &str, couple: String, by: String, now: u64) -> Result<(), Error> {
    if store.invites.get(hashed).is_some_and(|i| i.couple != couple) {
        return Err((StatusCode::CONFLICT, "this code is taken"));
    }
    store.invites.insert(hashed.into(), Invite { couple, by: Some(by), expires: Some(now + 24 * 3600), link: None });
    Ok(())
}

/// Leave Couple: deletes what the server keeps about this device. For a phone that is its key,
/// Signal keys, push token, queue and linked devices; once nobody is left, the whole couple goes,
/// its photos included. A linked device removes only itself.
async fn leave(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<StatusCode, Error> {
    let mut store = app.lock(&member).await?;
    let photos = remove_member(&mut store, &member);
    app.save(&store).await?; // before the files go, so no photo is listed without its bytes
    for id in photos {
        let _ = fs::remove_file(app.photo_path(&id));
    }
    if members(&store, &member.couple).is_empty() {
        let _ = fs::remove_dir_all(media::couple_dir(&app.photos_dir, &member.couple));
    }
    app.changed(&member.couple, &member.name, member.device);
    Ok(StatusCode::NO_CONTENT)
}

/// Returns the photo ids whose files should go: all of the couple's once it is empty.
fn remove_member(store: &mut Store, member: &Member) -> Vec<String> {
    let (couple, me) = (member.couple.as_str(), member.name.as_str());
    if member.device != 1 {
        store.linked.get_mut(couple).and_then(|m| m.get_mut(me)).map(|d| d.remove(&member.device));
        return vec![];
    }
    store.members.get_mut(couple).map(|m| m.remove(me));
    store.keys.get_mut(couple).map(|m| m.remove(me));
    store.devices.get_mut(couple).map(|m| m.remove(me));
    store.inbox.get_mut(couple).map(|m| m.remove(me));
    store.linked.get_mut(couple).map(|m| m.remove(me));
    store.invites.retain(|_, i| !(i.couple == couple && (i.by.as_deref() == Some(me) || i.link.as_deref() == Some(me))));
    if !members(store, couple).is_empty() {
        return vec![];
    }
    store.members.remove(couple);
    store.keys.remove(couple);
    store.devices.remove(couple);
    store.inbox.remove(couple);
    store.linked.remove(couple);
    store.last_device.remove(couple);
    store.play.remove(couple);
    store.invites.retain(|_, i| i.couple != couple);
    store.photos.remove(couple).unwrap_or_default().into_iter().map(|p| p.id).collect()
}

/// A one-time code, good for 10 minutes, that links a new device (a Mac) to my phone. Only the
/// phone makes one: it holds what the new device needs, and sends it over /provision.
async fn link(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Value>, Error> {
    if member.device != 1 {
        return Err((StatusCode::FORBIDDEN, "link a device from your phone"));
    }
    let code = hex(&random::<16>());
    let mut store = app.lock(&member).await?;
    if device_ids(&store, &member.couple, &member.name).len() > MAX_LINKED {
        return Err((StatusCode::CONFLICT, "you've linked as many devices as Complice allows: unlink one first"));
    }
    let invite = Invite { couple: member.couple, by: None, expires: Some(now() + LINK_TTL), link: Some(member.name) };
    store.invites.insert(hex(&Sha256::digest(&code)), invite);
    app.save(&store).await?;
    Ok(Json(json!({ "code": code })))
}

/// The new device joins with the code from /link (`Authorization: Bearer <code>`) and its own key,
/// and learns who it belongs to and its device number. The code works once.
async fn link_join(State(app): State<Arc<App>>, headers: HeaderMap, Json(j): Json<LinkJoin>) -> Result<Json<Value>, Error> {
    let code = headers.get(header::AUTHORIZATION).and_then(|v| v.to_str().ok()).and_then(|v| v.strip_prefix("Bearer ")).unwrap_or("");
    if BASE64_STANDARD.decode(&j.key).map_or(true, |k| k.len() != 32) {
        return Err((StatusCode::BAD_REQUEST, "malformed key"));
    }
    let mut store = app.store.lock().await;
    let (couple, name, device) = join_link(&mut store, &hex(&Sha256::digest(code)), &j.key, j.label.chars().take(64).collect(), now())?;
    app.save(&store).await?;
    app.changed(&couple, &name, device);
    Ok(Json(json!({ "name": name, "device": device })))
}

/// The linking rules; returns (couple, name, device) of the newly linked device.
fn join_link(store: &mut Store, code: &str, key: &str, label: String, now: u64) -> Result<(String, String, u32), Error> {
    if let Some(m) = find_member(store, key) {
        if m.device != 1 {
            return Ok((m.couple, m.name, m.device)); // linking again is harmless
        }
        return Err((StatusCode::CONFLICT, "this key already belongs to a phone"));
    }
    store.invites.retain(|_, i| i.expires.is_none_or(|at| at > now));
    let Some(Invite { couple, link: Some(name), .. }) = store.invites.get(code).cloned() else {
        return Err((StatusCode::FORBIDDEN, "this link code doesn't work (any more): show a new one on your phone"));
    };
    store.invites.remove(code);
    let devices = store.linked.entry(couple.clone()).or_default().entry(name.clone()).or_default();
    if devices.len() >= MAX_LINKED {
        return Err((StatusCode::CONFLICT, "you've linked as many devices as Complice allows: unlink one first"));
    }
    let last = store.last_device.entry(couple.clone()).or_default().entry(name.clone()).or_insert(1);
    let device = next_device(devices, *last);
    *last = device;
    devices.insert(device, Linked { key: key.into(), label, ..Linked::default() });
    Ok((couple, name, device))
}

/// The number after the newest one given, skipping those in use. Signal's go up to 127; after that
/// they start over.
fn next_device(devices: &BTreeMap<u32, Linked>, last: u32) -> u32 {
    let mut device = devices.keys().last().map_or(last, |d| last.max(*d));
    loop {
        device = if device >= 127 { 2 } else { device + 1 };
        if !devices.contains_key(&device) {
            return device;
        }
    }
}

/// Every device in the couple, phones included: an app sends each message to each of them.
async fn linked_devices(State(app): State<Arc<App>>, Extension(member): Extension<Member>) -> Result<Json<Value>, Error> {
    let code = member.couple.as_str();
    let store = app.lock(&member).await?;
    Ok(Json(json!({ "you": member.device, "devices": all_devices(&store, code) })))
}

fn all_devices(store: &Store, code: &str) -> Vec<Value> {
    let mut out = vec![];
    for name in members(store, code) {
        for device in device_ids(store, code, name) {
            let linked = linked_of(store, code, name, device);
            // A device without published keys can't be written to yet; it shows up once it has them.
            let ready = bundle_of(store, code, name, device).is_some();
            out.push(json!({ "name": name, "device": device, "label": linked.map_or("", |l| l.label.as_str()), "ready": ready }));
        }
    }
    out
}

/// Unlinks one of my linked devices (from any of my devices, the unlinked one included).
async fn unlink(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(device): Path<u32>) -> Result<StatusCode, Error> {
    let (code, me) = (member.couple.as_str(), member.name.as_str());
    let mut store = app.lock(&member).await?;
    let removed = store.linked.get_mut(code).and_then(|m| m.get_mut(me)).and_then(|d| d.remove(&device));
    if removed.is_none() {
        return Err((StatusCode::NOT_FOUND, "no such linked device"));
    }
    app.save(&store).await?;
    app.changed(code, me, member.device);
    Ok(StatusCode::NO_CONTENT)
}

/// The Signal keys of one device in the couple (the partner's or one of my own), with one one-time
/// prekey, which the server removes for the asker.
async fn device_keys(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Query(DeviceQuery { name, device }): Query<DeviceQuery>) -> Result<Json<PartnerKeys>, Error> {
    let code = member.couple.as_str();
    if name == member.name && device == member.device {
        return Err((StatusCode::BAD_REQUEST, "that's this device"));
    }
    let mut store = app.lock(&member).await?;
    if !members(&store, code).contains(name.as_str()) {
        return Err((StatusCode::NOT_FOUND, "no such person in this couple"));
    }
    let bundle = bundle_mut(&mut store, code, &name, device).ok_or((StatusCode::NOT_FOUND, "that device hasn't set up encryption yet"))?;
    let handed = take_bundle(bundle);
    app.save(&store).await?;
    Ok(Json(PartnerKeys { name, bundle: handed }))
}

/// My phone leaves a sealed message for the device being linked, which shows the provisioning id
/// and its public key in a QR code. The server can't read it.
async fn put_provision(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>, body: String) -> Result<StatusCode, Error> {
    if member.device != 1 {
        return Err((StatusCode::FORBIDDEN, "link a device from your phone"));
    }
    if !valid_id(&id) || id.len() < 32 || body.is_empty() || body.len() > 64 * 1024 {
        return Err((StatusCode::BAD_REQUEST, "malformed provisioning message"));
    }
    let mut provisions = app.provisions.lock().await;
    let at = now();
    provisions.retain(|_, (_, expires)| *expires > at);
    provisions.insert(id, (body, at + LINK_TTL));
    Ok(StatusCode::NO_CONTENT)
}

/// The device being linked asks for its message, without signing (it has no key the server knows
/// yet): 404 until the phone has left it, then once. The random id is the only way to ask for it.
async fn take_provision(State(app): State<Arc<App>>, Path(id): Path<String>) -> Result<String, Error> {
    let mut provisions = app.provisions.lock().await;
    let at = now();
    provisions.retain(|_, (_, expires)| *expires > at);
    provisions.remove(&id).map(|(body, _)| body).ok_or((StatusCode::NOT_FOUND, "nothing yet"))
}

/// A code that lets a phone join a couple, stored as the SHA-256 of the code.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Invite {
    couple: String,
    /// Who made it, for an invite that replaces their partner's phone; None for a new couple's code.
    by: Option<String>,
    expires: Option<u64>,
    /// A code that links a device to this person's phone (POST /link). An older server reads it as a
    /// new couple's code, which refuses the name: harmless.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    link: Option<String>,
}

const INVALID_CODE: &str = "this code doesn't work (any more): ask your partner for a new invite in Settings";

/// The pairing rules; returns the couple the phone is now in.
fn pair(store: &mut Store, code: &str, name: &str, key: &str, signups_open: bool, now: u64) -> Result<String, Error> {
    if let Some(member) = find_member(store, key) {
        return Ok(member.couple);
    }
    store.invites.retain(|_, i| i.expires.is_none_or(|at| at > now));
    let couple = match store.invites.get(code).cloned() {
        // A code for linking a device doesn't join a couple.
        Some(Invite { link: Some(_), .. }) => return Err((StatusCode::FORBIDDEN, INVALID_CODE)),
        None if signups_open => {
            let couple = hex(&random::<16>());
            store.invites.insert(code.into(), Invite { couple: couple.clone(), by: None, expires: None, link: None });
            couple
        }
        None => return Err((StatusCode::FORBIDDEN, INVALID_CODE)),
        Some(Invite { couple, by: Some(by), .. }) => {
            if by == name {
                return Err((StatusCode::CONFLICT, "choose a different name from your partner's"));
            }
            // The partner's old phone is gone: its key, Signal keys, push token and queue go with it.
            for gone in members(store, &couple).into_iter().filter(|n| *n != by).map(str::to_owned).collect::<Vec<_>>() {
                store.members.get_mut(&couple).map(|m| m.remove(&gone));
                store.keys.get_mut(&couple).map(|m| m.remove(&gone));
                store.devices.get_mut(&couple).map(|m| m.remove(&gone));
                store.inbox.get_mut(&couple).map(|m| m.remove(&gone));
                store.linked.get_mut(&couple).map(|m| m.remove(&gone));
            }
            couple
        }
        Some(Invite { couple, by: None, .. }) => {
            let names = members(store, &couple);
            if names.len() >= 2 && !names.contains(name) {
                return Err((StatusCode::CONFLICT, "this couple already has two people"));
            }
            if store.members.get(&couple).is_some_and(|m| m.contains_key(name)) {
                return Err((StatusCode::CONFLICT, INVALID_CODE));
            }
            couple
        }
    };
    let joined = store.members.entry(couple.clone()).or_default();
    joined.insert(name.into(), key.into());
    // Both phones are in: no code opens this couple any more.
    if joined.len() >= 2 {
        store.invites.retain(|_, i| i.couple != couple);
    }
    Ok(couple)
}

fn check_name(name: &str) -> Result<(), Error> {
    if name.trim().is_empty() || name.chars().count() > 32 {
        return Err((StatusCode::BAD_REQUEST, "name must be 1-32 characters"));
    }
    Ok(())
}

/// Everyone in the couple: paired phones, and whoever published Signal keys before pairing existed.
fn members<'a>(store: &'a Store, couple: &str) -> BTreeSet<&'a str> {
    let paired = store.members.get(couple).into_iter().flat_map(|m| m.keys());
    let by_keys = store.keys.get(couple).into_iter().flat_map(|m| m.keys());
    paired.chain(by_keys).map(String::as_str).collect()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn random<const N: usize>() -> [u8; N] {
    let mut bytes = [0; N];
    getrandom::fill(&mut bytes).expect("no system randomness");
    bytes
}

fn partner_name(store: &Store, code: &str, me: &str) -> Option<String> {
    members(store, code).into_iter().find(|n| *n != me).map(str::to_owned)
}

/// Bounds on what a phone may store here: base64 keys of sane size, a capped prekey batch.
fn check_bundle(b: &KeyBundle) -> Result<(), Error> {
    let short = |k: &str| !k.is_empty() && k.len() <= 4096;
    let ok = short(&b.identity_key)
        && [&b.signed_prekey, &b.kyber_prekey].iter().all(|k| short(&k.key) && short(&k.signature))
        && b.prekeys.len() <= MAX_PREKEYS
        && b.prekeys.iter().all(|k| short(&k.key));
    if ok { Ok(()) } else { Err((StatusCode::BAD_REQUEST, "malformed key bundle")) }
}

/// Hands out the bundle with one one-time prekey, removing it so no one else gets it.
fn take_bundle(bundle: &mut KeyBundle) -> KeyBundle {
    let one_time = bundle.prekeys.pop();
    KeyBundle { prekeys: one_time.into_iter().collect(), ..bundle.clone() }
}

fn waiting_for(store: &Store, code: &str, me: &str) -> Vec<Photo> {
    store.photos.get(code).map_or(vec![], |l| l.iter().filter(|p| p.from != me && p.opened_at.is_none()).cloned().collect())
}

/// Marks photo `i` opened and drops all but the newest KEEP_OPENED opened records. Play Mood
/// photos still have their bytes, so they're never pruned while it's on.
fn mark_opened(list: &mut Vec<Photo>, i: usize, at: u64) {
    list[i].opened_at = Some(at);
    let prunable = |p: &Photo| p.opened_at.is_some() && !p.play;
    let mut drop = list.iter().filter(|p| prunable(p)).count().saturating_sub(KEEP_OPENED);
    // The list is oldest first, so this drops the oldest opened records.
    list.retain(|p| {
        let gone = drop > 0 && prunable(p);
        drop -= gone as usize;
        !gone
    });
}

/// Unopened photos open once; a Play Mood photo reopens as long as Play Mood is on. Never your own.
fn can_open(p: &Photo, me: &str, play_on: bool) -> bool {
    p.from != me && (p.opened_at.is_none() || (p.play && play_on))
}

/// Play Mood needs both: the first call invites, the partner's call starts it.
fn want_play(play: &mut Play, me: &str, at: u64) -> PlayChange {
    match play {
        Play::Off => {
            *play = Play::Requested { by: me.into() };
            PlayChange::Invited
        }
        Play::Requested { by } if by != me => {
            *play = Play::On { since: at };
            PlayChange::Started
        }
        _ => PlayChange::Unchanged,
    }
}

/// Turns Play Mood off. Its photos become ordinary: unopened ones still open once, opened ones are
/// gone. Returns the ids whose bytes must be deleted.
fn end_play(play: &mut Play, photos: &mut [Photo]) -> Vec<String> {
    let was_on = matches!(play, Play::On { .. });
    *play = Play::Off;
    if !was_on {
        return vec![];
    }
    let mut gone = vec![];
    for p in photos.iter_mut().filter(|p| p.play) {
        p.play = false;
        if p.opened_at.is_some() {
            gone.push(p.id.clone());
        }
    }
    gone
}

/// Push devices of everyone in the couple except `me`: their phone and linked devices.
fn others(store: &Store, code: &str, me: &str) -> Vec<Device> {
    members(store, code).into_iter().filter(|n| *n != me).flat_map(|n| pushes(store, code, n)).collect()
}

/// Where to push `name`: their phone and every linked device that allowed notifications.
fn pushes(store: &Store, code: &str, name: &str) -> Vec<Device> {
    device_ids(store, code, name).into_iter().filter_map(|d| device_push(store, code, name, d)).collect()
}

fn device_push(store: &Store, code: &str, name: &str, device: u32) -> Option<Device> {
    if device == 1 {
        store.devices.get(code).and_then(|d| d.get(name)).cloned()
    } else {
        linked_of(store, code, name, device).and_then(|l| l.push.clone())
    }
}

/// `name`'s devices: 1 (their phone), then any linked ones.
fn device_ids(store: &Store, code: &str, name: &str) -> Vec<u32> {
    let linked = store.linked.get(code).and_then(|m| m.get(name)).into_iter().flat_map(|d| d.keys().copied());
    std::iter::once(1).chain(linked).collect()
}

fn linked_of<'a>(store: &'a Store, code: &str, name: &str, device: u32) -> Option<&'a Linked> {
    store.linked.get(code)?.get(name)?.get(&device)
}

fn linked_mut<'a>(store: &'a mut Store, code: &str, name: &str, device: u32) -> Option<&'a mut Linked> {
    store.linked.get_mut(code)?.get_mut(name)?.get_mut(&device)
}

fn bundle_of<'a>(store: &'a Store, code: &str, name: &str, device: u32) -> Option<&'a KeyBundle> {
    if device == 1 { store.keys.get(code)?.get(name) } else { linked_of(store, code, name, device)?.bundle.as_ref() }
}

fn bundle_mut<'a>(store: &'a mut Store, code: &str, name: &str, device: u32) -> Option<&'a mut KeyBundle> {
    if device == 1 { store.keys.get_mut(code)?.get_mut(name) } else { linked_mut(store, code, name, device)?.bundle.as_mut() }
}

fn inbox_of<'a>(store: &'a Store, code: &str, name: &str, device: u32) -> Option<&'a Vec<Envelope>> {
    if device == 1 { store.inbox.get(code)?.get(name) } else { Some(&linked_of(store, code, name, device)?.inbox) }
}

/// The queue for one device; the phone's is made on first use, a linked device's exists while it's linked.
fn inbox_mut<'a>(store: &'a mut Store, code: &str, name: &str, device: u32) -> Option<&'a mut Vec<Envelope>> {
    if device == 1 {
        Some(store.inbox.entry(code.into()).or_default().entry(name.into()).or_default())
    } else {
        Some(&mut linked_mut(store, code, name, device)?.inbox)
    }
}

/// The APNs signing key (APNS_KEY: the .p8 PEM), its key id and the team id, from the environment.
struct Apns {
    key_id: String,
    team_id: String,
    key: jsonwebtoken::EncodingKey,
}

impl Apns {
    fn from_env() -> Option<Apns> {
        let (key_id, team_id, pem) = (env::var("APNS_KEY_ID").ok()?, env::var("APNS_TEAM_ID").ok()?, env::var("APNS_KEY").ok()?);
        let key = jsonwebtoken::EncodingKey::from_ec_pem(pem.as_bytes()).expect("APNS_KEY is not an EC private key in PEM");
        Some(Apns { key_id, team_id, key })
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn typing_travels_as_its_own_frames() {
        assert_eq!(super::typing_frame("typing"), Some(true));
        assert_eq!(super::typing_frame("stopped"), Some(false));
        assert_eq!(super::typing_frame("changed"), None, "an app can't make the partner refetch");
        assert_eq!(super::frame(super::Event::Typing(true)), "typing");
        assert_eq!(super::frame(super::Event::Typing(false)), "stopped");
        assert_eq!(super::frame(super::Event::Changed), "changed");
    }

    use super::*;

    #[test]
    fn only_my_waiting_envelope_is_taken_back() {
        let e = |id: &str, from: &str| Envelope { id: id.into(), from: from.into(), at: 0, kind: 2, body: "b".into(), device: None, replaces: None, fetched: false };
        let mut queue = vec![e("m1", "Tom"), e("m1", "Tom"), e("m2", "Tom"), e("m1", "Bella")];
        assert!(take_back(&mut queue, "m1", "Tom"));
        assert_eq!(queue.iter().map(|e| (e.id.as_str(), e.from.as_str())).collect::<Vec<_>>(), [("m2", "Tom"), ("m1", "Bella")]);
        assert!(!take_back(&mut queue, "m1", "Tom")); // delivered: nothing to take back
        assert!(!valid_id("../x") && !valid_id("short") && valid_id("1F20F295-E950-440C-A1A8-49E625A9C031"));
    }

    #[test]
    fn metrics_count_without_naming_anyone() {
        let mut store = Store::default();
        store.members.insert("c".into(), HashMap::from([("Tom".into(), "k1".into()), ("Bella".into(), "k2".into())]));
        store.members.insert("d".into(), HashMap::from([("Ana".into(), "k3".into()), ("Leo".into(), "k4".into())]));
        store.keys.insert("c".into(), HashMap::from([("Tom".into(), bundle(1)), ("Bella".into(), bundle(1))]));
        store.keys.insert("d".into(), HashMap::from([("Ana".into(), bundle(1))]));
        store.devices.insert("c".into(), HashMap::from([("Tom".into(), Device { token: "t".into(), sandbox: false })]));
        store.photos.insert("c".into(), vec![Photo { id: "p".into(), from: "Tom".into(), ..Default::default() }]);
        store.play.insert("c".into(), Play::On { since: 1 });
        let m = Metrics::default();
        m.push("sent");
        m.requests.lock().unwrap().insert(("POST".into(), "/inbox".into(), 204), 3);
        for seconds in [0.003, 0.2, 30.0] {
            m.durations.lock().unwrap().entry(("POST".into(), "/inbox".into())).or_default().observe(seconds);
        }
        let text = render_metrics(&store, &m, 10, 20, true, false);
        for line in [
            "complice_couples{state=\"complete\"} 2",
            "complice_couples{state=\"secured\"} 1",
            "complice_couples{state=\"push\"} 0",
            "complice_phones_paired 4",
            "complice_photos{state=\"unopened\"} 1",
            "complice_play_mood{state=\"on\"} 1",
            "complice_storage_bytes{kind=\"photos\"} 20",
            "complice_pushes_total{result=\"sent\"} 1",
            "complice_requests_total{method=\"POST\",route=\"/inbox\",status=\"204\"} 3",
            "complice_request_duration_seconds_bucket{method=\"POST\",route=\"/inbox\",le=\"0.005\"} 1",
            "complice_request_duration_seconds_bucket{method=\"POST\",route=\"/inbox\",le=\"0.25\"} 2",
            "complice_request_duration_seconds_bucket{method=\"POST\",route=\"/inbox\",le=\"10\"} 2",
            "complice_request_duration_seconds_bucket{method=\"POST\",route=\"/inbox\",le=\"+Inf\"} 3",
            "complice_request_duration_seconds_count{method=\"POST\",route=\"/inbox\"} 3",
        ] {
            assert!(text.lines().any(|l| l == line), "missing {line} in\n{text}");
        }
        assert!(!text.contains("Tom") && !text.contains("Bella"));
    }

    fn bundle(prekeys: u32) -> KeyBundle {
        let k = |id| SignedKey { id, key: "a2V5".into(), signature: "c2ln".into() };
        KeyBundle { registration_id: 7, identity_key: "aWQ=".into(), signed_prekey: k(1), kyber_prekey: k(2), prekeys: (0..prekeys).map(|id| OneTimeKey { id, key: "b3Rr".into() }).collect() }
    }

    fn names(store: &Store, couple: &str) -> Vec<String> {
        members(store, couple).into_iter().map(str::to_owned).collect()
    }

    #[test]
    fn a_code_pairs_two_phones_then_stops_working() {
        let mut s = Store::default();
        assert_eq!(pair(&mut s, "code", "tom", "k-tom", false, 0), Err((StatusCode::FORBIDDEN, INVALID_CODE)), "signups closed: no new couples");
        let couple = pair(&mut s, "code", "tom", "k-tom", true, 0).unwrap();
        assert_eq!(pair(&mut s, "code", "tom", "k-tom", false, 0), Ok(couple.clone()), "pairing again is harmless");
        assert_eq!(pair(&mut s, "code", "tom", "k-other", false, 0).unwrap_err().0, StatusCode::CONFLICT, "nobody else can take Tom's name");
        assert_eq!(pair(&mut s, "code", "bella", "k-bella", false, 0), Ok(couple.clone()));
        assert!(s.invites.is_empty(), "both phones are in: the code is forgotten");
        assert_eq!(pair(&mut s, "code", "eve", "k-eve", false, 0), Err((StatusCode::FORBIDDEN, INVALID_CODE)));
        assert_eq!(find_member(&s, "k-bella"), Some(Member { couple, name: "bella".into(), device: 1, key: "k-bella".into() }));
    }

    #[test]
    fn an_invite_replaces_the_partners_lost_phone_once_within_a_day() {
        let mut s = Store::default();
        let couple = pair(&mut s, "code", "tom", "k-tom", true, 0).unwrap();
        pair(&mut s, "code", "bella", "k-bella", true, 0).unwrap();
        s.keys.entry(couple.clone()).or_default().insert("bella".into(), bundle(1));
        s.invites.insert("invite".into(), Invite { couple: couple.clone(), by: Some("tom".into()), expires: Some(100), link: None });
        assert_eq!(pair(&mut s, "invite", "tom", "k-new", false, 50).unwrap_err().0, StatusCode::CONFLICT, "not under the inviter's name");
        assert_eq!(pair(&mut s, "invite", "bella", "k-bella-new", false, 50), Ok(couple.clone()));
        assert_eq!(find_member(&s, "k-bella"), None, "the old phone is out");
        assert!(s.keys[&couple].get("bella").is_none(), "its Signal keys went with it");
        assert_eq!(names(&s, &couple), ["bella", "tom"]);
        assert_eq!(pair(&mut s, "invite", "eve", "k-eve", false, 60), Err((StatusCode::FORBIDDEN, INVALID_CODE)), "used up");

        s.invites.insert("late".into(), Invite { couple, by: Some("tom".into()), expires: Some(100), link: None });
        assert_eq!(pair(&mut s, "late", "bella", "k-3", false, 101), Err((StatusCode::FORBIDDEN, INVALID_CODE)), "expired");
    }

    #[test]
    fn leaving_deletes_my_phone_and_the_last_one_out_deletes_the_couple() {
        let mut s = Store::default();
        let couple = pair(&mut s, "code", "tom", "k-tom", true, 0).unwrap();
        pair(&mut s, "code", "bella", "k-bella", true, 0).unwrap();
        for name in ["tom", "bella"] {
            s.keys.entry(couple.clone()).or_default().insert(name.into(), bundle(1));
            s.inbox.entry(couple.clone()).or_default().insert(name.into(), vec![]);
        }
        s.linked.entry(couple.clone()).or_default().entry("tom".into()).or_default().insert(2, Linked { key: "k-mac".into(), label: "Mac".into(), bundle: None, inbox: vec![], push: None });
        s.photos.insert(couple.clone(), vec![Photo { id: "p1".into(), from: "tom".into(), ..Default::default() }]);
        add_invite(&mut s, "tom-invite", couple.clone(), "tom".into(), 0).unwrap();
        let me = |name: &str, device| Member { couple: couple.clone(), name: name.into(), device, key: String::new() };

        assert!(remove_member(&mut s, &me("tom", 2)).is_empty());
        assert!(s.linked[&couple]["tom"].is_empty(), "a Mac leaving removes only itself");
        assert_eq!(names(&s, &couple), ["bella", "tom"]);

        assert!(remove_member(&mut s, &me("tom", 1)).is_empty(), "Bella's photos stay while she is there");
        assert_eq!(find_member(&s, "k-tom"), None);
        assert_eq!(names(&s, &couple), ["bella"]);
        assert!(!s.invites.contains_key("tom-invite"), "my invites go with me");
        assert_eq!(s.photos[&couple].len(), 1);

        assert_eq!(remove_member(&mut s, &me("bella", 1)), ["p1"]);
        assert_eq!(s, Store::default(), "nothing of the couple is left");
    }

    #[test]
    fn a_chosen_invite_code_opens_only_its_own_couple() {
        let mut s = Store::default();
        let ours = pair(&mut s, "code", "tom", "k-tom", true, 0).unwrap();
        let theirs = pair(&mut s, "other", "eve", "k-eve", true, 0).unwrap();
        assert_eq!(add_invite(&mut s, "other", ours.clone(), "tom".into(), 0).unwrap_err().0, StatusCode::CONFLICT);
        add_invite(&mut s, "demo", ours.clone(), "tom".into(), 0).unwrap();
        add_invite(&mut s, "demo", ours.clone(), "tom".into(), 10).unwrap();
        assert_eq!(pair(&mut s, "demo", "reviewer", "k-r1", false, 20), Ok(ours.clone()));
        add_invite(&mut s, "demo", ours.clone(), "tom".into(), 30).unwrap();
        assert_eq!(pair(&mut s, "demo", "reviewer", "k-r2", false, 40), Ok(ours.clone()), "a reinstalled phone takes the old one's place");
        assert_eq!(find_member(&s, "k-r1"), None);
        assert_ne!(ours, theirs);
    }

    #[test]
    fn a_couple_from_before_pairing_lets_only_its_two_names_in() {
        let mut s = Store::default();
        let legacy = hex(&Sha256::digest("old-code"));
        s.keys.entry(legacy.clone()).or_default().insert("tom".into(), bundle(0));
        s.keys.get_mut(&legacy).unwrap().insert("bella".into(), bundle(0));
        s.invites.insert(legacy.clone(), Invite { couple: legacy.clone(), by: None, expires: None, link: None });
        assert_eq!(pair(&mut s, &legacy, "eve", "k-eve", false, 0).unwrap_err().0, StatusCode::CONFLICT);
        assert_eq!(pair(&mut s, &legacy, "tom", "k-tom", false, 0), Ok(legacy.clone()));
        assert_eq!(pair(&mut s, &legacy, "bella", "k-bella", false, 0), Ok(legacy.clone()));
        assert!(s.invites.is_empty());
    }

    #[test]
    fn only_a_fresh_request_signed_by_a_paired_key_gets_through() {
        let secret = ed25519_dalek::SigningKey::from_bytes(&[7; 32]);
        let key = BASE64_STANDARD.encode(secret.verifying_key().to_bytes());
        let mut s = Store::default();
        s.members.entry("c".into()).or_default().insert("tom".into(), key.clone());
        let sign = |method: &str, path: &str, time: &str, body: &[u8]| {
            use ed25519_dalek::Signer;
            BASE64_STANDARD.encode(secret.sign(signed_message(method, path, time, body).as_bytes()).to_bytes())
        };
        let sig = sign("POST", "/inbox", "1000", b"{}");
        assert_eq!(verify(&s, "POST", "/inbox", b"{}", &key, "1000", &sig, 1010), Ok(Member { couple: "c".into(), name: "tom".into(), device: 1, key: key.clone() }));
        assert!(verify(&s, "POST", "/inbox", b"{\"x\":1}", &key, "1000", &sig, 1010).is_err(), "a changed body");
        assert!(verify(&s, "POST", "/inbox/ack", b"{}", &key, "1000", &sig, 1010).is_err(), "a different path");
        assert!(verify(&s, "POST", "/inbox", b"{}", &key, "1000", &sig, 1400).is_err(), "too old");
        let stranger = BASE64_STANDARD.encode(ed25519_dalek::SigningKey::from_bytes(&[8; 32]).verifying_key().to_bytes());
        assert!(verify(&s, "POST", "/inbox", b"{}", &stranger, "1000", &sig, 1010).is_err(), "an unpaired key");
    }

    #[test]
    fn each_handed_out_bundle_consumes_one_one_time_prekey() {
        let mut b = bundle(2);
        assert_eq!(take_bundle(&mut b).prekeys.len(), 1);
        assert_eq!(take_bundle(&mut b).prekeys.len(), 1);
        assert_eq!(take_bundle(&mut b).prekeys.len(), 0); // then only the signed and Kyber prekeys
        assert!(b.prekeys.is_empty());
        assert!(check_bundle(&bundle(MAX_PREKEYS as u32 + 1)).is_err());
    }

    #[test]
    fn the_store_round_trips_and_refuses_files_that_are_not_a_store() {
        let mut store = Store::default();
        store.photos.insert("c".into(), vec![Photo { id: "1".into(), from: "ana".into(), ..Photo::default() }]);
        let parsed: Store = serde_json::from_slice(&serde_json::to_vec(&store).unwrap()).unwrap();
        assert_eq!(parsed, store);
        assert_eq!(waiting_for(&store, "c", "ana"), vec![]);
        assert_eq!(waiting_for(&store, "c", "ben").len(), 1);
        assert!(serde_json::from_slice::<Store>(br#"{"some":"other file"}"#).is_err());
    }

    #[test]
    fn opened_photos_leave_the_inbox_and_only_the_newest_records_are_kept() {
        let photo = |id: usize| Photo { id: id.to_string(), from: "ana".into(), ..Photo::default() };
        let mut list: Vec<Photo> = (0..KEEP_OPENED + 2).map(photo).collect();
        for i in 0..KEEP_OPENED + 1 {
            let at = list.iter().position(|p| p.id == i.to_string()).unwrap();
            mark_opened(&mut list, at, 5);
        }
        assert_eq!(list.len(), KEEP_OPENED + 1); // the oldest opened record was dropped
        assert_eq!(list[0].id, "1");
        assert_eq!(list.iter().filter(|p| p.opened_at.is_none()).count(), 1); // the unopened one stays
        let store = Store { photos: HashMap::from([("c".into(), list)]), ..Store::default() };
        assert_eq!(waiting_for(&store, "c", "ben").len(), 1);
    }

    #[test]
    fn play_mood_starts_only_when_both_want_it() {
        let mut play = Play::Off;
        assert_eq!(want_play(&mut play, "ana", 1), PlayChange::Invited);
        assert_eq!(want_play(&mut play, "ana", 2), PlayChange::Unchanged); // asking twice isn't consent
        assert_eq!(play, Play::Requested { by: "ana".into() });
        assert_eq!(want_play(&mut play, "ben", 3), PlayChange::Started);
        assert_eq!(play, Play::On { since: 3 });
    }

    #[test]
    fn play_photos_reopen_until_play_mood_ends_then_opened_ones_are_gone() {
        let p = |id: &str, play: bool, opened: Option<u64>| Photo { id: id.into(), from: "ana".into(), play, opened_at: opened, ..Photo::default() };
        let mut photos = vec![p("opened-play", true, Some(1)), p("unopened-play", true, None), p("opened-normal", false, Some(1))];
        assert!(can_open(&photos[0], "ben", true));
        assert!(!can_open(&photos[0], "ana", true)); // never your own
        assert!(!can_open(&photos[2], "ben", true)); // ordinary photos open once
        assert!(!can_open(&photos[0], "ben", false));

        let mut play = Play::On { since: 0 };
        assert_eq!(end_play(&mut play, &mut photos), vec!["opened-play".to_string()]);
        assert_eq!(play, Play::Off);
        assert!(!can_open(&photos[0], "ben", false));
        assert!(can_open(&photos[1], "ben", false)); // unopened still opens once

        let mut invited = Play::Requested { by: "ana".into() };
        assert!(end_play(&mut invited, &mut photos).is_empty()); // declining deletes nothing
    }

    #[test]
    fn opened_play_photos_are_not_pruned() {
        let mut list: Vec<Photo> = (0..KEEP_OPENED + 3)
            .map(|i| Photo { id: i.to_string(), from: "ana".into(), play: i == 0, ..Photo::default() })
            .collect();
        for i in 0..KEEP_OPENED + 2 {
            let at = list.iter().position(|p| p.id == i.to_string()).unwrap();
            mark_opened(&mut list, at, 1);
        }
        assert!(list.iter().any(|p| p.id == "0")); // the play photo's record (and file) survive
        assert_eq!(list.iter().filter(|p| p.opened_at.is_some() && !p.play).count(), KEEP_OPENED);
    }

    #[test]
    fn a_link_code_adds_one_device_to_its_person_once_within_ten_minutes() {
        let mut s = Store::default();
        let couple = pair(&mut s, "code", "tom", "k-tom", true, 0).unwrap();
        pair(&mut s, "code", "bella", "k-bella", false, 0).unwrap();
        let link = |s: &mut Store, code: &str| {
            s.invites.insert(code.into(), Invite { couple: couple.clone(), by: None, expires: Some(600), link: Some("tom".into()) });
        };
        link(&mut s, "l1");
        assert_eq!(pair(&mut s, "l1", "eve", "k-eve", true, 0), Err((StatusCode::FORBIDDEN, INVALID_CODE)), "a link code joins no couple");
        assert_eq!(join_link(&mut s, "l1", "k-mac", "Mac".into(), 10), Ok((couple.clone(), "tom".into(), 2)));
        assert_eq!(join_link(&mut s, "l1", "k-mac", "Mac".into(), 10), Ok((couple.clone(), "tom".into(), 2)), "again is harmless");
        assert!(join_link(&mut s, "l1", "k-other", "".into(), 10).is_err(), "the code works once");
        assert_eq!(join_link(&mut s, "l1", "k-tom", "".into(), 10).unwrap_err().0, StatusCode::CONFLICT, "a phone's key");
        link(&mut s, "l2");
        assert!(join_link(&mut s, "l2", "k-late", "".into(), 601).is_err(), "expired");
        assert_eq!(find_member(&s, "k-mac"), Some(Member { couple: couple.clone(), name: "tom".into(), device: 2, key: "k-mac".into() }));
        assert_eq!(device_ids(&s, &couple, "tom"), [1, 2]);
        assert_eq!(names(&s, &couple), ["bella", "tom"], "a linked device isn't a third person");
        for (i, code) in ["l3", "l4", "l5"].into_iter().enumerate() {
            link(&mut s, code);
            let joined = join_link(&mut s, code, &format!("k-{code}"), "".into(), 10);
            assert_eq!(joined.is_ok(), i < 2, "at most {MAX_LINKED} linked devices");
        }
    }

    #[test]
    fn each_device_has_its_own_inbox_keys_and_push() {
        let mut s = Store::default();
        let couple = pair(&mut s, "code", "tom", "k-tom", true, 0).unwrap();
        pair(&mut s, "code", "bella", "k-bella", false, 0).unwrap();
        s.invites.insert("l".into(), Invite { couple: couple.clone(), by: None, expires: Some(600), link: Some("tom".into()) });
        join_link(&mut s, "l", "k-mac", "".into(), 0).unwrap();
        let e = |id: &str| Envelope { id: id.into(), from: "bella".into(), at: 0, kind: 2, body: "b".into(), device: Some(1), replaces: None, fetched: false };
        inbox_mut(&mut s, &couple, "tom", 1).unwrap().push(e("to-phone"));
        inbox_mut(&mut s, &couple, "tom", 2).unwrap().push(e("to-mac"));
        assert!(inbox_mut(&mut s, &couple, "tom", 3).is_none(), "no such device");
        assert_eq!(inbox_of(&s, &couple, "tom", 1).unwrap()[0].id, "to-phone");
        assert_eq!(inbox_of(&s, &couple, "tom", 2).unwrap()[0].id, "to-mac");
        assert!(bundle_of(&s, &couple, "tom", 2).is_none());
        linked_mut(&mut s, &couple, "tom", 2).unwrap().bundle = Some(bundle(1));
        assert_eq!(bundle_of(&s, &couple, "tom", 2).map(|b| b.prekeys.len()), Some(1));
        s.devices.entry(couple.clone()).or_default().insert("tom".into(), Device { token: "phone".into(), sandbox: false });
        linked_mut(&mut s, &couple, "tom", 2).unwrap().push = Some(Device { token: "mac".into(), sandbox: false });
        assert_eq!(others(&s, &couple, "bella").into_iter().map(|d| d.token).collect::<Vec<_>>(), ["phone", "mac"]);
        assert!(others(&s, &couple, "tom").is_empty(), "nobody pushes themselves");
        let listed = all_devices(&s, &couple);
        assert_eq!(listed.len(), 3);
        // Bella replaces her phone with Tom's invite: nothing of Tom's goes. Tom does the same: his Mac goes too.
        s.invites.insert("inv".into(), Invite { couple: couple.clone(), by: Some("bella".into()), expires: Some(100), link: None });
        pair(&mut s, "inv", "tom", "k-tom2", false, 0).unwrap();
        assert_eq!(device_ids(&s, &couple, "tom"), [1], "a new phone starts without the old one's linked devices");
    }

    #[test]
    fn changes_reach_my_other_devices_but_typing_only_my_partner() {
        assert!(forwards("tom", 1, Event::Changed, "tom", 2), "my Mac refreshes when my phone sends");
        assert!(!forwards("tom", 1, Event::Changed, "tom", 1), "not the device that did it");
        assert!(forwards("tom", 1, Event::Changed, "bella", 1));
        assert!(!forwards("tom", 1, Event::Typing(true), "tom", 2), "I don't see my own typing");
        assert!(forwards("tom", 2, Event::Typing(true), "bella", 1));
    }

    #[test]
    fn a_newer_live_location_takes_the_waiting_ones_place() {
        let e = |id: &str, from: &str, replaces: Option<&str>| Envelope { id: id.into(), from: from.into(), at: 0, kind: 2, body: "b".into(), device: Some(1), replaces: replaces.map(Into::into), fetched: false };
        let mut queue = vec![e("m1", "tom", None), e("l1", "tom", Some("location-a")), e("l2", "tom", Some("location-b")), e("x", "bella", Some("location-a"))];
        drop_replaced(&mut queue, "tom", "location-a");
        assert_eq!(queue.iter().map(|e| e.id.as_str()).collect::<Vec<_>>(), ["m1", "l2", "x"], "only Tom's waiting copy of that location goes");
        let json = serde_json::to_string(&e("m", "tom", None)).unwrap();
        assert!(!json.contains("replaces"), "an envelope without a key looks as it did");
    }

    #[test]
    fn a_store_from_before_devices_loads_and_old_envelopes_round_trip() {
        let old = br#"{"photos":{},"devices":{},"play":{},"keys":{},"inbox":{"c":{"tom":[{"id":"x","from":"bella","at":1,"kind":2,"body":"b"}]}}}"#;
        let store: Store = serde_json::from_slice(old).unwrap();
        assert!(store.linked.is_empty());
        assert_eq!(store.inbox["c"]["tom"][0].device, None);
        let json = serde_json::to_string(&store.inbox["c"]["tom"][0]).unwrap();
        assert!(!json.contains("device"), "an envelope without a device looks as it did");
    }

    // What the TLA+ models in /tla found.

    fn couple(s: &mut Store) -> String {
        let couple = pair(s, "code", "tom", "k-tom", true, 0).unwrap();
        pair(s, "code", "bella", "k-bella", false, 0).unwrap();
        couple
    }

    fn link_mac(s: &mut Store, couple: &str, key: &str) -> u32 {
        s.invites.insert(key.into(), Invite { couple: couple.into(), by: None, expires: Some(600), link: Some("tom".into()) });
        join_link(s, key, key, "Mac".into(), 0).unwrap().2
    }

    #[test]
    fn a_relinked_mac_never_takes_the_number_of_an_unlinked_one() {
        let mut s = Store::default();
        let couple = couple(&mut s);
        assert_eq!(link_mac(&mut s, &couple, "mac-a"), 2);
        s.linked.get_mut(&couple).unwrap().get_mut("tom").unwrap().remove(&2);
        assert_eq!(link_mac(&mut s, &couple, "mac-b"), 3, "2 still has the old Mac's session on Bella's phone");
        s.last_device.clear(); // a store from before numbers were remembered
        assert_eq!(link_mac(&mut s, &couple, "mac-c"), 4);
        s.last_device.get_mut(&couple).unwrap().insert("tom".into(), 127);
        assert_eq!(link_mac(&mut s, &couple, "mac-d"), 2, "Signal's numbers stop at 127");
    }

    #[test]
    fn a_link_code_goes_with_the_phone_that_made_it() {
        let mut s = Store::default();
        let couple = couple(&mut s);
        s.invites.insert("l".into(), Invite { couple: couple.clone(), by: None, expires: Some(600), link: Some("tom".into()) });
        let tom = find_member(&s, "k-tom").unwrap();
        remove_member(&mut s, &tom);
        assert!(join_link(&mut s, "l", "k-mac", "".into(), 0).is_err(), "no Mac for someone who left");
    }

    #[test]
    fn only_what_nobody_fetched_is_taken_back_and_a_resend_goes_too() {
        let mut s = Store::default();
        let couple = couple(&mut s);
        let id = "1F20F295-E950-440C-A1A8-49E625A9C031";
        let put = |s: &mut Store, id: String| {
            inbox_mut(s, &couple, "bella", 1).unwrap().push(Envelope { id, from: "tom".into(), at: 0, kind: 2, body: "b".into(), device: Some(1), replaces: None, fetched: false })
        };
        assert!(!can_take_back(&s, &couple, "bella", id, "tom", 1), "nothing there");
        put(&mut s, id.into());
        put(&mut s, format!("{id}-r1798508400"));
        put(&mut s, format!("{id}-other"));
        assert!(can_take_back(&s, &couple, "bella", id, "tom", 1));
        assert!(!can_take_back(&s, &couple, "bella", id, "tom", 2), "one of her devices already has it");
        let bella = find_member(&s, "k-bella").unwrap();
        assert_eq!(hand_over(&mut s, &bella).len(), 3);
        assert!(!can_take_back(&s, &couple, "bella", id, "tom", 1), "her phone has asked for it: it may be on her screen");
        assert!(take_back(inbox_mut(&mut s, &couple, "bella", 1).unwrap(), id, "tom"));
        assert_eq!(s.inbox[&couple]["bella"].len(), 1, "both copies go, another id stays");
        let json = serde_json::to_string(&s.inbox[&couple]["bella"][0]).unwrap();
        assert!(!json.contains("fetched"), "phones and the data file never see it");
    }

    fn app(store: Store) -> App {
        let dir = env::temp_dir().join(format!("complice-test-{}", hex(&random::<8>())));
        fs::create_dir_all(&dir).unwrap();
        App {
            store: Mutex::new(store),
            path: dir.join("store.json").display().to_string(),
            photos_dir: dir.display().to_string(),
            http: reqwest::Client::new(),
            apns: None,
            apns_jwt: Mutex::new(None),
            apns_topic: String::new(),
            events: broadcast::channel(8).0,
            provisions: Mutex::new(HashMap::new()),
            signups_open: true,
            metrics: Metrics::default(),
        }
    }

    #[tokio::test]
    async fn a_request_signed_just_before_its_phone_was_replaced_changes_nothing() {
        let mut s = Store::default();
        let couple = couple(&mut s);
        let old = find_member(&s, "k-bella").unwrap(); // her old phone's request has passed the signature check
        add_invite(&mut s, "invite", couple.clone(), "tom".into(), 0).unwrap();
        pair(&mut s, "invite", "bella", "k-new", false, 0).unwrap();
        let new = find_member(&s, "k-new").unwrap();
        let app = Arc::new(app(s));
        let late = publish_keys(State(app.clone()), Extension(old), Json(bundle(1))).await;
        assert_eq!(late, Err((StatusCode::UNAUTHORIZED, UNPAIRED)));
        assert!(app.store.lock().await.keys.is_empty(), "the old phone's keys don't stand in for the new one's");
        assert_eq!(publish_keys(State(app.clone()), Extension(new), Json(bundle(1))).await, Ok(StatusCode::NO_CONTENT));
        let _ = fs::remove_dir_all(&app.photos_dir);
    }
}
