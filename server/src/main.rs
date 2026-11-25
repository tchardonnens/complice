//! Complice: each person posts their current mood and view-once photos for their partner.
//! A couple is a shared secret code sent as `Authorization: Bearer <code>`; at most two names per code.
//! The data file and every photo are encrypted with OpenBao transit; the key never leaves OpenBao.
//! A new photo pushes the partner, an opened one pushes the sender; the APNs key is read from OpenBao KV.
//! While an app is open it holds a WebSocket on /events and refreshes whenever its couple changes.

use axum::{
    body::Bytes,
    extract::{
        ws::{Message, WebSocket, WebSocketUpgrade},
        DefaultBodyLimit, Path, Query, State,
    },
    http::{header, HeaderMap, StatusCode},
    response::IntoResponse,
    routing::{get, post},
    Json, Router,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    env, fs,
    sync::Arc,
    time::{Duration, Instant, SystemTime, UNIX_EPOCH},
};
use tokio::sync::{broadcast, Mutex};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Mood {
    from: String,
    mood: String,
    #[serde(default)]
    note: String,
    at: u64,
}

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

#[derive(Deserialize)]
struct Answer {
    me: String,
    allow: bool,
}

/// Opened photo records kept per couple for the sender's Sent/Opened list.
const KEEP_OPENED: usize = 20;

#[derive(Deserialize)]
struct NewMood {
    from: String,
    mood: String,
    #[serde(default)]
    note: String,
}

/// Where to push a person's notifications. `sandbox` is true for Xcode (debug) installs.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Device {
    token: String,
    sandbox: bool,
}

#[derive(Deserialize)]
struct NewDevice {
    name: String,
    token: String,
    sandbox: bool,
}

#[derive(Deserialize)]
struct Me {
    me: String,
}

#[derive(Deserialize)]
struct Sender {
    from: String,
}

/// couple code -> name -> latest mood sent by that name
type Couples = HashMap<String, HashMap<String, Mood>>;

/// Everything persisted, encrypted as one blob. Fields are required on purpose: a file in the
/// older format (a bare `Couples` map) must fail to parse as `Store` rather than load as empty.
#[derive(Debug, Default, PartialEq, Serialize, Deserialize)]
struct Store {
    couples: Couples,
    /// couple code -> photos not yet opened
    photos: HashMap<String, Vec<Photo>>,
    /// couple code -> name -> push device. Defaulted: files from before push notifications lack it.
    #[serde(default)]
    devices: HashMap<String, HashMap<String, Device>>,
    /// couple code -> Play Mood; absent means off.
    #[serde(default)]
    play: HashMap<String, Play>,
}

fn parse_store(plain: &[u8]) -> Store {
    serde_json::from_slice(plain).unwrap_or_else(|_| Store {
        couples: serde_json::from_slice(plain).expect("data file is not valid JSON"),
        ..Store::default()
    })
}

struct App {
    /// Held across encrypt + write so saves land in order.
    store: Mutex<Store>,
    path: String,
    photos_dir: String,
    /// None only with DEV_PLAINTEXT=1, for running locally without OpenBao.
    bao: Option<Bao>,
    /// APNs provider token and when it was made; Apple rejects refreshing it more than every 20 min.
    apns_jwt: Mutex<Option<(String, Instant)>>,
    apns_topic: String,
    /// Carries the couple code of every change; each /events socket forwards only its own couple's.
    events: broadcast::Sender<String>,
}

type Error = (StatusCode, &'static str);
type BoxError = Box<dyn std::error::Error + Send + Sync>;

#[tokio::main]
async fn main() {
    let addr = env::var("BIND").unwrap_or_else(|_| "0.0.0.0:8080".into());
    let path = env::var("DATA").unwrap_or_else(|_| "complice.json".into());
    let photos_dir = env::var("PHOTOS").unwrap_or_else(|_| "photos".into());
    fs::create_dir_all(&photos_dir).expect("could not create the photos directory");
    // Fail closed: without OpenBao the server refuses to start unless plaintext is asked for explicitly.
    let bao = match env::var("BAO_ADDR") {
        Ok(addr) => Some(Bao {
            addr,
            role: env::var("BAO_ROLE").unwrap_or_else(|_| "complice".into()),
            key: env::var("BAO_TRANSIT_KEY").unwrap_or_else(|_| "complice".into()),
            http: reqwest::Client::new(),
        }),
        Err(_) if env::var("DEV_PLAINTEXT").as_deref() == Ok("1") => None,
        Err(_) => panic!("set BAO_ADDR (or DEV_PLAINTEXT=1 for local development)"),
    };
    let apns_topic = env::var("APNS_TOPIC").unwrap_or_else(|_| "com.tchardonnens.complice".into());
    let app = Arc::new(App { store: Mutex::new(Store::default()), path, photos_dir, bao, apns_jwt: Mutex::new(None), apns_topic, events: broadcast::channel(64).0 });

    // A corrupt or undecryptable file panics instead of being silently replaced by an empty store.
    if let Ok(bytes) = fs::read(&app.path) {
        let mut tries = 0;
        let plain = loop {
            match app.unseal(bytes.clone()).await {
                Ok(plain) => break plain,
                // A new pod's network policy takes a few seconds to let it reach OpenBao.
                Err(_) if tries < 15 => tries += 1,
                Err(e) => panic!("could not decrypt the data file: {e:?}"),
            }
            tokio::time::sleep(std::time::Duration::from_secs(2)).await;
        };
        *app.store.lock().await = parse_store(&plain);
    }

    let router = Router::new()
        .route("/moods", get(partner_mood).post(send_mood))
        .route("/photos", get(pending_photos).post(send_photo))
        .route("/photos/sent", get(sent_photos))
        .route("/devices", post(register_device))
        .route("/events", get(events))
        .route("/play", get(get_play))
        .route("/play/start", post(start_play))
        .route("/play/stop", post(stop_play))
        .route("/photos/thread", get(photo_thread))
        .route("/photos/{id}/save-request", post(request_save))
        .route("/photos/{id}/save-answer", post(answer_save))
        .route("/photos/{id}/open", post(open_photo))
        .route("/health", get(|| async { "ok" }))
        // The app sends JPEGs of at most 2048 px, well under this.
        .layer(DefaultBodyLimit::max(10 * 1024 * 1024))
        .with_state(app);

    let listener = tokio::net::TcpListener::bind(&addr).await.unwrap();
    println!("listening on {addr}");
    axum::serve(listener, router).await.unwrap();
}

async fn send_mood(State(app): State<Arc<App>>, headers: HeaderMap, Json(p): Json<NewMood>) -> Result<StatusCode, Error> {
    let code = couple_code(&headers)?;
    check_name(&p.from)?;
    if p.mood.is_empty() || p.mood.chars().count() > 16 || p.note.chars().count() > 140 {
        return Err((StatusCode::BAD_REQUEST, "mood must be 1-16 characters, note at most 140"));
    }
    let entry = Mood { from: p.from.trim().into(), mood: p.mood, note: p.note, at: now() };

    let mut store = app.store.lock().await;
    record(&mut store.couples, code, entry).map_err(|e| (StatusCode::CONFLICT, e))?;
    app.save(&store).await?;
    app.changed(code);
    Ok(StatusCode::NO_CONTENT)
}

/// The partner's latest mood, or `null` when they haven't shared one yet.
async fn partner_mood(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Option<Mood>>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    Ok(Json(partner(&app.store.lock().await.couples, code, me.trim()).cloned()))
}

/// Body: the JPEG bytes.
async fn send_photo(State(app): State<Arc<App>>, headers: HeaderMap, Query(Sender { from }): Query<Sender>, body: Bytes) -> Result<StatusCode, Error> {
    let code = couple_code(&headers)?;
    check_name(&from)?;
    let from = from.trim().to_string();
    if body.is_empty() {
        return Err((StatusCode::BAD_REQUEST, "empty photo"));
    }
    if is_full(&app.store.lock().await.couples, code, &from) {
        return Err((StatusCode::CONFLICT, FULL));
    }
    // Encrypting a photo takes a while; do it before taking the lock.
    let sealed = app.seal(body.to_vec()).await?;

    let mut store = app.store.lock().await;
    let id = format!("{:x}", SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos());
    write_atomic(&app.photo_path(&id), sealed)?;
    let play = matches!(store.play.get(code), Some(Play::On { .. }));
    store.photos.entry(code.into()).or_default().push(Photo { id, from: from.clone(), at: now(), play, ..Photo::default() });
    app.save(&store).await?;
    app.changed(code);
    let partners: Vec<Device> = store.devices.get(code).map_or(vec![], |d| d.iter().filter(|(n, _)| **n != from).map(|(_, d)| d.clone()).collect());
    app.notify(code, partners, format!("📸 {from} sent you a photo"));
    Ok(StatusCode::CREATED)
}

/// The app calls this on every launch; it's a no-op unless the token or environment changed.
async fn register_device(State(app): State<Arc<App>>, headers: HeaderMap, Json(d): Json<NewDevice>) -> Result<StatusCode, Error> {
    let code = couple_code(&headers)?;
    check_name(&d.name)?;
    if !(32..=200).contains(&d.token.len()) || !d.token.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err((StatusCode::BAD_REQUEST, "invalid device token"));
    }
    let name = d.name.trim().to_string();
    let device = Device { token: d.token, sandbox: d.sandbox };
    let mut store = app.store.lock().await;
    if is_full(&store.couples, code, &name) {
        return Err((StatusCode::CONFLICT, FULL));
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
async fn pending_photos(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Vec<Photo>>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    let store = app.store.lock().await;
    Ok(Json(waiting_for(&store, code, me.trim())))
}

/// Photos I sent, newest first, with when each was opened (null while it's waiting).
async fn sent_photos(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Vec<Photo>>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    let store = app.store.lock().await;
    let mut sent: Vec<Photo> = store.photos.get(code).map_or(vec![], |l| l.iter().filter(|p| p.from == me.trim()).cloned().collect());
    sent.reverse();
    Ok(Json(sent))
}

/// Returns the photo once and deletes its bytes: a second open is a 404.
async fn open_photo(State(app): State<Arc<App>>, headers: HeaderMap, Path(id): Path<String>, Query(Me { me }): Query<Me>) -> Result<impl IntoResponse, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    let mut store = app.store.lock().await;
    let play_on = matches!(store.play.get(code), Some(Play::On { .. }));
    let gone = (StatusCode::NOT_FOUND, "no such photo, or it was already opened");
    let list = store.photos.get_mut(code).ok_or(gone)?;
    // Only ids from this couple's list reach the filesystem, so `id` can't name another path.
    let i = list.iter().position(|p| p.id == id && can_open(p, me.trim(), play_on)).ok_or(gone)?;
    let path = app.photo_path(&id);
    let sealed = fs::read(&path).map_err(|e| {
        eprintln!("photo read failed: {e}");
        (StatusCode::INTERNAL_SERVER_ERROR, "could not read photo")
    })?;
    let jpeg = app.unseal(sealed).await?;
    let sender = list[i].from.clone();
    let replayable = list[i].play && play_on;
    if list[i].opened_at.is_none() {
        mark_opened(list, i, now());
        app.save(&store).await?;
        app.changed(code);
        let sender_device = store.devices.get(code).and_then(|d| d.get(&sender)).cloned();
        app.notify(code, sender_device.into_iter().collect(), format!("👀 {} opened your photo", me.trim()));
    }
    if !replayable {
        let _ = fs::remove_file(&path);
    }
    Ok(([(header::CONTENT_TYPE, "image/jpeg"), (header::CACHE_CONTROL, "no-store")], jpeg))
}

/// Every photo of the couple, both directions, oldest first: the app shows them as a conversation.
async fn photo_thread(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Vec<Photo>>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    Ok(Json(app.store.lock().await.photos.get(code).cloned().unwrap_or_default()))
}

async fn get_play(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Play>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    Ok(Json(app.store.lock().await.play.get(code).cloned().unwrap_or_default()))
}

/// "I want Play Mood": invites the partner, or starts it if the partner already invited me.
async fn start_play(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Play>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    let me = me.trim().to_string();
    let mut store = app.store.lock().await;
    if is_full(&store.couples, code, &me) {
        return Err((StatusCode::CONFLICT, FULL));
    }
    let play = store.play.entry(code.into()).or_default();
    let change = want_play(play, &me, now());
    let state = play.clone();
    let body = match change {
        PlayChange::Invited => format!("🎲 {me} invites you to Play Mood"),
        PlayChange::Started => format!("🎲 {me} joined. Play Mood is on!"),
        PlayChange::Unchanged => return Ok(Json(state)),
    };
    app.save(&store).await?;
    app.changed(code);
    app.notify(code, others(&store, code, &me), body);
    Ok(Json(state))
}

/// Ends Play Mood, or cancels or declines an invitation. Either partner can, alone.
async fn stop_play(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Play>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    let me = me.trim().to_string();
    let mut store = app.store.lock().await;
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
    app.changed(code);
    if let Some(body) = body {
        app.notify(code, others(&store, code, &me), body);
    }
    Ok(Json(Play::Off))
}

/// The receiver asks the sender to keep a Play Mood photo.
async fn request_save(State(app): State<Arc<App>>, headers: HeaderMap, Path(id): Path<String>, Query(Me { me }): Query<Me>) -> Result<StatusCode, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    let me = me.trim().to_string();
    let mut store = app.store.lock().await;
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
    app.changed(code);
    let sender_device = store.devices.get(code).and_then(|d| d.get(&sender)).cloned();
    app.notify(code, sender_device.into_iter().collect(), format!("💾 {me} asks to save your photo"));
    Ok(StatusCode::NO_CONTENT)
}

/// The sender allows or declines a save request.
async fn answer_save(State(app): State<Arc<App>>, headers: HeaderMap, Path(id): Path<String>, Query(Answer { me, allow }): Query<Answer>) -> Result<StatusCode, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    let me = me.trim().to_string();
    let mut store = app.store.lock().await;
    let photo = store.photos.get_mut(code).and_then(|l| l.iter_mut().find(|p| p.id == id && p.from == me)).ok_or((StatusCode::NOT_FOUND, "no such photo"))?;
    if photo.save != Save::Requested {
        return Err((StatusCode::CONFLICT, "there's no save request to answer"));
    }
    photo.save = if allow { Save::Approved } else { Save::Denied };
    app.save(&store).await?;
    app.changed(code);
    let body = if allow { format!("💾 {me} lets you save the photo") } else { format!("{me} would rather you didn't save the photo") };
    app.notify(code, others(&store, code, &me), body);
    Ok(StatusCode::NO_CONTENT)
}

/// While the app is open: a text frame "changed" whenever this couple's moods or photos change, so
/// the app refreshes. Frames carry no content; the app fetches it through the normal endpoints.
async fn events(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>, ws: WebSocketUpgrade) -> Result<impl IntoResponse, Error> {
    let code = couple_code(&headers)?.to_string();
    check_name(&me)?;
    let rx = app.events.subscribe();
    Ok(ws.on_upgrade(move |socket| forward_changes(socket, rx, code)))
}

async fn forward_changes(mut socket: WebSocket, mut rx: broadcast::Receiver<String>, code: String) {
    // Pings keep idle proxies (Tailscale) from dropping the connection and reveal dead clients.
    let mut ping = tokio::time::interval(Duration::from_secs(25));
    loop {
        tokio::select! {
            event = rx.recv() => match event {
                Ok(changed) if changed != code => {}
                // Lagged: some events were dropped, but one "changed" covers them all.
                Ok(_) | Err(broadcast::error::RecvError::Lagged(_)) => {
                    if socket.send(Message::Text("changed".into())).await.is_err() { break }
                }
                Err(broadcast::error::RecvError::Closed) => break,
            },
            _ = ping.tick() => {
                if socket.send(Message::Ping(Bytes::new())).await.is_err() { break }
            }
            incoming = socket.recv() => match incoming {
                Some(Ok(Message::Close(_))) | Some(Err(_)) | None => break,
                Some(Ok(_)) => {}
            },
        }
    }
}

impl App {
    fn changed(&self, code: &str) {
        let _ = self.events.send(code.to_string()); // Err only means no app is open right now
    }

    /// Pushes in the background so the request answers right away; a failed push only gets logged.
    fn notify(self: &Arc<Self>, code: &str, devices: Vec<Device>, body: String) {
        if devices.is_empty() {
            // The usual reason a notification "doesn't arrive": the recipient never allowed them.
            println!("push skipped, recipient has no registered device: {body}");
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

    async fn seal(&self, plain: Vec<u8>) -> Result<Vec<u8>, Error> {
        match &self.bao {
            Some(bao) => bao.encrypt(&plain).await.map_err(|e| {
                eprintln!("openbao encrypt failed: {e}");
                (StatusCode::SERVICE_UNAVAILABLE, "could not encrypt")
            }),
            None => Ok(plain),
        }
    }

    async fn unseal(&self, sealed: Vec<u8>) -> Result<Vec<u8>, Error> {
        match &self.bao {
            Some(bao) => bao.decrypt(&sealed).await.map_err(|e| {
                eprintln!("openbao decrypt failed: {e}");
                (StatusCode::SERVICE_UNAVAILABLE, "could not decrypt")
            }),
            None => Ok(sealed),
        }
    }

    /// Logs every failure; a device APNs says is gone (app deleted) is unregistered.
    async fn push(&self, code: &str, device: &Device, body: &str) {
        match self.send_push(device, body).await {
            Ok(true) => println!("push sent ({}): {body}", if device.sandbox { "sandbox" } else { "production" }),
            Ok(false) => {
                let mut store = self.store.lock().await;
                if let Some(devices) = store.devices.get_mut(code) {
                    devices.retain(|_, d| d.token != device.token);
                    let _ = self.save(&store).await;
                }
            }
            Err(e) => eprintln!("push failed: {e}"),
        }
    }

    /// Ok(false) when APNs answers 410: the token is no longer valid.
    async fn send_push(&self, device: &Device, body: &str) -> Result<bool, BoxError> {
        let bao = self.bao.as_ref().ok_or("push needs OpenBao for the APNs key")?;
        let host = if device.sandbox { "api.sandbox.push.apple.com" } else { "api.push.apple.com" };
        let res = bao
            .http
            .post(format!("https://{host}/3/device/{}", device.token))
            .header("authorization", format!("bearer {}", self.apns_jwt(bao).await?))
            .header("apns-topic", &self.apns_topic)
            .header("apns-push-type", "alert")
            .header("apns-priority", "10")
            .json(&json!({ "aps": { "alert": { "title": "Complice", "body": body }, "sound": "default" } }))
            .send()
            .await?;
        match res.status().as_u16() {
            200 => Ok(true),
            410 => Ok(false),
            status => Err(format!("APNs {status}: {}", res.text().await.unwrap_or_default()).into()),
        }
    }

    /// Reads the key from OpenBao (secret/apps/complice-apns: APNS_KEY_ID, APNS_TEAM_ID, APNS_KEY as PEM)
    /// when the cached token is older than 50 minutes; Apple accepts a token for an hour.
    async fn apns_jwt(&self, bao: &Bao) -> Result<String, BoxError> {
        let mut cached = self.apns_jwt.lock().await;
        if let Some((jwt, made)) = &*cached
            && made.elapsed() < Duration::from_secs(50 * 60)
        {
            return Ok(jwt.clone());
        }
        let secret = bao.read("secret/data/apps/complice-apns").await?;
        let field = |k: &str| secret["data"][k].as_str().map(str::to_owned).ok_or(format!("complice-apns has no {k}"));
        let mut header = jsonwebtoken::Header::new(jsonwebtoken::Algorithm::ES256);
        header.kid = Some(field("APNS_KEY_ID")?);
        let key = jsonwebtoken::EncodingKey::from_ec_pem(field("APNS_KEY")?.as_bytes())?;
        let jwt = jsonwebtoken::encode(&header, &json!({ "iss": field("APNS_TEAM_ID")?, "iat": now() }), &key)?;
        *cached = Some((jwt.clone(), Instant::now()));
        Ok(jwt)
    }

    async fn save(&self, store: &Store) -> Result<(), Error> {
        write_atomic(&self.path, self.seal(serde_json::to_vec(store).unwrap()).await?)
    }
}

fn write_atomic(path: &str, bytes: Vec<u8>) -> Result<(), Error> {
    let tmp = format!("{path}.tmp");
    fs::write(&tmp, bytes).and_then(|_| fs::rename(&tmp, path)).map_err(|e| {
        eprintln!("save failed: {e}");
        (StatusCode::INTERNAL_SERVER_ERROR, "could not save")
    })
}

fn now() -> u64 {
    SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs()
}

fn couple_code(headers: &HeaderMap) -> Result<&str, Error> {
    let code = headers
        .get(header::AUTHORIZATION)
        .and_then(|v| v.to_str().ok())
        .and_then(|v| v.strip_prefix("Bearer "))
        .unwrap_or("");
    let ok = (16..=64).contains(&code.len()) && code.chars().all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_');
    if !ok {
        return Err((StatusCode::UNAUTHORIZED, "couple code must be 16-64 letters, digits, - or _"));
    }
    Ok(code)
}

fn check_name(name: &str) -> Result<(), Error> {
    if name.trim().is_empty() || name.chars().count() > 32 {
        return Err((StatusCode::BAD_REQUEST, "name must be 1-32 characters"));
    }
    Ok(())
}

const FULL: &str = "this couple code already has two people";

fn is_full(couples: &Couples, code: &str, name: &str) -> bool {
    couples.get(code).is_some_and(|m| m.len() >= 2 && !m.contains_key(name))
}

fn record(couples: &mut Couples, code: &str, entry: Mood) -> Result<(), &'static str> {
    if is_full(couples, code, &entry.from) {
        return Err(FULL);
    }
    couples.entry(code.to_string()).or_default().insert(entry.from.clone(), entry);
    Ok(())
}

fn partner<'a>(couples: &'a Couples, code: &str, me: &str) -> Option<&'a Mood> {
    couples.get(code)?.iter().find(|(name, _)| *name != me).map(|(_, p)| p)
}

fn waiting_for(store: &Store, code: &str, me: &str) -> Vec<Photo> {
    store.photos.get(code).map_or(vec![], |l| l.iter().filter(|p| p.from != me && p.opened_at.is_none()).cloned().collect())
}

/// Marks photo `i` opened and drops all but the newest KEEP_OPENED opened records.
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

/// Push devices of everyone in the couple except `me`.
fn others(store: &Store, code: &str, me: &str) -> Vec<Device> {
    store.devices.get(code).map_or(vec![], |d| d.iter().filter(|(n, _)| *n != me).map(|(_, d)| d.clone()).collect())
}

/// OpenBao transit client, authenticated with the pod's Kubernetes ServiceAccount.
struct Bao {
    addr: String,
    role: String,
    key: String,
    http: reqwest::Client,
}

impl Bao {
    async fn encrypt(&self, plain: &[u8]) -> Result<Vec<u8>, BoxError> {
        let data = self.transit("encrypt", json!({ "plaintext": BASE64_STANDARD.encode(plain) })).await?;
        Ok(data["ciphertext"].as_str().ok_or("no ciphertext")?.as_bytes().to_vec())
    }

    async fn decrypt(&self, ciphertext: &[u8]) -> Result<Vec<u8>, BoxError> {
        let data = self.transit("decrypt", json!({ "ciphertext": std::str::from_utf8(ciphertext)?.trim() })).await?;
        Ok(BASE64_STANDARD.decode(data["plaintext"].as_str().ok_or("no plaintext")?)?)
    }

    async fn transit(&self, op: &str, body: Value) -> Result<Value, BoxError> {
        let token = self.login().await?;
        let res: Value = self
            .http
            .post(format!("{}/v1/transit/{op}/{}", self.addr, self.key))
            .header("X-Vault-Token", token)
            .json(&body)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        Ok(res["data"].clone())
    }

    /// A KV v2 read: `path` like "secret/data/apps/x"; returns its `data` (with the keys under "data").
    async fn read(&self, path: &str) -> Result<Value, BoxError> {
        let token = self.login().await?;
        let res: Value = self
            .http
            .get(format!("{}/v1/{path}", self.addr))
            .header("X-Vault-Token", token)
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        Ok(res["data"].clone())
    }

    // shortcut: logs in before every call (short-lived token, no renewal); fine at a few writes a day,
    // cache the token until its TTL if write volume grows.
    async fn login(&self) -> Result<String, BoxError> {
        let jwt = fs::read_to_string("/var/run/secrets/kubernetes.io/serviceaccount/token")?;
        let login: Value = self
            .http
            .post(format!("{}/v1/auth/kubernetes/login", self.addr))
            .json(&json!({ "role": self.role, "jwt": jwt }))
            .send()
            .await?
            .error_for_status()?
            .json()
            .await?;
        Ok(login["auth"]["client_token"].as_str().ok_or("login returned no token")?.to_owned())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn entry(from: &str, mood: &str) -> Mood {
        Mood { from: from.into(), mood: mood.into(), note: String::new(), at: 0 }
    }

    #[test]
    fn each_side_sees_the_other_and_a_third_person_is_rejected() {
        let mut c = Couples::default();
        assert_eq!(partner(&c, "code1234", "ana"), None);

        record(&mut c, "code1234", entry("ana", "😊")).unwrap();
        assert_eq!(partner(&c, "code1234", "ana"), None);
        assert_eq!(partner(&c, "code1234", "ben").unwrap().mood, "😊");

        record(&mut c, "code1234", entry("ben", "😴")).unwrap();
        record(&mut c, "code1234", entry("ana", "🥰")).unwrap();
        assert_eq!(partner(&c, "code1234", "ben").unwrap().mood, "🥰");
        assert_eq!(partner(&c, "code1234", "ana").unwrap().mood, "😴");

        assert!(record(&mut c, "code1234", entry("eve", "😈")).is_err());
    }

    #[test]
    fn couple_code_comes_from_a_long_enough_bearer_header() {
        let mut h = HeaderMap::new();
        assert!(couple_code(&h).is_err());
        h.insert(header::AUTHORIZATION, "Bearer short".parse().unwrap());
        assert!(couple_code(&h).is_err());
        h.insert(header::AUTHORIZATION, "Bearer abcdefgh-12345678".parse().unwrap());
        assert_eq!(couple_code(&h).unwrap(), "abcdefgh-12345678");
    }

    #[test]
    fn old_data_files_keep_their_moods_and_new_ones_round_trip() {
        let mut couples = Couples::default();
        record(&mut couples, "code1234", entry("ana", "😊")).unwrap();
        let old = serde_json::to_vec(&couples).unwrap();
        assert_eq!(parse_store(&old).couples, couples);

        let mut store = Store { couples, ..Store::default() };
        store.photos.insert("code1234".into(), vec![Photo { id: "1".into(), from: "ana".into(), ..Photo::default() }]);
        assert_eq!(parse_store(&serde_json::to_vec(&store).unwrap()), store);
        assert_eq!(waiting_for(&store, "code1234", "ana"), vec![]);
        assert_eq!(waiting_for(&store, "code1234", "ben").len(), 1);

        // Files from before devices existed still load as a Store, not through the bare-Couples fallback.
        let no_devices = br#"{"couples":{"c":{"ana":{"from":"ana","mood":"x","at":0}}},"photos":{}}"#;
        assert_eq!(parse_store(no_devices).couples["c"]["ana"].mood, "x");

        // Records written before opened_at existed load as unopened.
        let old_photo = br#"{"couples":{},"photos":{"c":[{"id":"1","from":"ana","at":0}]}}"#;
        assert_eq!(parse_store(old_photo).photos["c"][0].opened_at, None);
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
}
