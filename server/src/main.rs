//! Complice: each person posts their current mood ("poke"), the partner's phone reads it.
//! A couple is a shared secret code sent as `Authorization: Bearer <code>`; at most two names per code.
//! The data file is encrypted with OpenBao transit; the key never leaves OpenBao.

use axum::{
    extract::{Query, State},
    http::{header, HeaderMap, StatusCode},
    routing::get,
    Json, Router,
};
use base64::{prelude::BASE64_STANDARD, Engine};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::{
    collections::HashMap,
    env, fs,
    sync::Arc,
    time::{SystemTime, UNIX_EPOCH},
};
use tokio::sync::Mutex;

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Poke {
    from: String,
    mood: String,
    #[serde(default)]
    note: String,
    at: u64,
}

#[derive(Deserialize)]
struct NewPoke {
    from: String,
    mood: String,
    #[serde(default)]
    note: String,
}

#[derive(Deserialize)]
struct Me {
    me: String,
}

/// couple code -> name -> latest poke sent by that name
type Couples = HashMap<String, HashMap<String, Poke>>;

struct App {
    /// Held across the encrypt + write so saves land in order.
    couples: Mutex<Couples>,
    path: String,
    /// None only with DEV_PLAINTEXT=1, for running locally without OpenBao.
    bao: Option<Bao>,
}

type Error = (StatusCode, &'static str);
type BoxError = Box<dyn std::error::Error + Send + Sync>;

#[tokio::main]
async fn main() {
    let addr = env::var("BIND").unwrap_or_else(|_| "0.0.0.0:8080".into());
    let path = env::var("DATA").unwrap_or_else(|_| "complice.json".into());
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

    // A corrupt or undecryptable file panics instead of being silently replaced by an empty store.
    let couples = match fs::read(&path) {
        Ok(bytes) => {
            let plain = match &bao {
                Some(bao) => bao.decrypt(&bytes).await.expect("could not decrypt the data file"),
                None => bytes,
            };
            serde_json::from_slice(&plain).expect("data file is not valid JSON")
        }
        Err(_) => Couples::default(),
    };
    let app = Arc::new(App { couples: Mutex::new(couples), path, bao });

    let router = Router::new()
        .route("/pokes", get(partner_poke).post(send_poke))
        .route("/health", get(|| async { "ok" }))
        .with_state(app);

    let listener = tokio::net::TcpListener::bind(&addr).await.unwrap();
    println!("listening on {addr}");
    axum::serve(listener, router).await.unwrap();
}

async fn send_poke(State(app): State<Arc<App>>, headers: HeaderMap, Json(p): Json<NewPoke>) -> Result<StatusCode, Error> {
    let code = couple_code(&headers)?;
    check_name(&p.from)?;
    if p.mood.is_empty() || p.mood.chars().count() > 16 || p.note.chars().count() > 140 {
        return Err((StatusCode::BAD_REQUEST, "mood must be 1-16 characters, note at most 140"));
    }
    let at = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_secs();
    let poke = Poke { from: p.from.trim().into(), mood: p.mood, note: p.note, at };

    let mut couples = app.couples.lock().await;
    record(&mut couples, code, poke).map_err(|e| (StatusCode::CONFLICT, e))?;
    let plain = serde_json::to_vec(&*couples).unwrap();
    let bytes = match &app.bao {
        Some(bao) => bao.encrypt(&plain).await.map_err(|e| {
            eprintln!("openbao encrypt failed: {e}");
            (StatusCode::SERVICE_UNAVAILABLE, "could not encrypt")
        })?,
        None => plain,
    };
    let tmp = format!("{}.tmp", app.path);
    fs::write(&tmp, bytes).and_then(|_| fs::rename(&tmp, &app.path)).map_err(|e| {
        eprintln!("save failed: {e}");
        (StatusCode::INTERNAL_SERVER_ERROR, "could not save")
    })?;
    Ok(StatusCode::NO_CONTENT)
}

/// The partner's latest poke, or `null` when they haven't poked yet.
async fn partner_poke(State(app): State<Arc<App>>, headers: HeaderMap, Query(Me { me }): Query<Me>) -> Result<Json<Option<Poke>>, Error> {
    let code = couple_code(&headers)?;
    check_name(&me)?;
    Ok(Json(partner(&*app.couples.lock().await, code, me.trim()).cloned()))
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

fn record(couples: &mut Couples, code: &str, poke: Poke) -> Result<(), &'static str> {
    let members = couples.entry(code.to_string()).or_default();
    if members.len() >= 2 && !members.contains_key(&poke.from) {
        return Err("this couple code already has two people");
    }
    members.insert(poke.from.clone(), poke);
    Ok(())
}

fn partner<'a>(couples: &'a Couples, code: &str, me: &str) -> Option<&'a Poke> {
    couples.get(code)?.iter().find(|(name, _)| *name != me).map(|(_, p)| p)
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

    // shortcut: logs in before every call (short-lived token, no renewal); fine at a few writes a day,
    // cache the token until its TTL if write volume grows.
    async fn transit(&self, op: &str, body: Value) -> Result<Value, BoxError> {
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
        let token = login["auth"]["client_token"].as_str().ok_or("login returned no token")?;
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
}

#[cfg(test)]
mod tests {
    use super::*;

    fn poke(from: &str, mood: &str) -> Poke {
        Poke { from: from.into(), mood: mood.into(), note: String::new(), at: 0 }
    }

    #[test]
    fn each_side_sees_the_other_and_a_third_person_is_rejected() {
        let mut c = Couples::default();
        assert_eq!(partner(&c, "code1234", "ana"), None);

        record(&mut c, "code1234", poke("ana", "😊")).unwrap();
        assert_eq!(partner(&c, "code1234", "ana"), None);
        assert_eq!(partner(&c, "code1234", "ben").unwrap().mood, "😊");

        record(&mut c, "code1234", poke("ben", "😴")).unwrap();
        record(&mut c, "code1234", poke("ana", "🥰")).unwrap();
        assert_eq!(partner(&c, "code1234", "ben").unwrap().mood, "🥰");
        assert_eq!(partner(&c, "code1234", "ana").unwrap().mood, "😴");

        assert!(record(&mut c, "code1234", poke("eve", "😈")).is_err());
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
}
