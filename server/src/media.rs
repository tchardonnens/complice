//! Stickers and GIFs in the chat.
//!
//! /media keeps the sealed bytes of a sticker or GIF a phone sends: it's encrypted on the phone with
//! its own key, which travels to the partner inside the Signal message, so the server stores what it
//! can't open. Either phone of the couple can fetch it (a person may have more than one device), the
//! sender can delete it, and everything goes a week after it was sent.
//!
//! /gifs searches GIPHY for GIFs or stickers, and /gifs/file fetches one, so that the phones never
//! talk to GIPHY: it sees the server, not who searched for what. Set GIPHY_API_KEY to turn it on;
//! without it /gifs answers 503 and the app offers GIFs from the phone's own photos.

use super::*;

/// A sticker is a few hundred KB and a GIF at most a few MB; this leaves room.
pub(crate) const MAX_MEDIA: usize = 8 * 1024 * 1024;
/// Media older than this is deleted: by then the message it belonged to has long vanished.
const KEEP_MEDIA: Duration = Duration::from_secs(7 * 24 * 3600);

#[derive(Deserialize)]
pub(crate) struct NewMedia {
    /// The sender picks the id, so it can go in the message before the upload finishes.
    id: String,
}

/// The couple's own folder, named by a hash so the couple id never becomes a path.
pub(crate) fn couple_dir(photos_dir: &str, couple: &str) -> String {
    let hash = Sha256::digest(couple.as_bytes()).iter().take(16).fold(String::new(), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    });
    format!("{photos_dir}/media/{hash}")
}

fn media_path(photos_dir: &str, couple: &str, id: &str) -> Result<String, Error> {
    if !valid_id(id) {
        return Err((StatusCode::BAD_REQUEST, "media id must be 8-64 letters, digits or -"));
    }
    Ok(format!("{}/{id}.enc", couple_dir(photos_dir, couple)))
}

/// Deletes the couple's media older than a week; runs on each upload, so nothing needs a timer.
fn prune(dir: &str) {
    let Ok(entries) = fs::read_dir(dir) else { return };
    for entry in entries.flatten() {
        let old = entry.metadata().and_then(|m| m.modified()).ok().and_then(|t| t.elapsed().ok()).is_some_and(|age| age > KEEP_MEDIA);
        if old {
            let _ = fs::remove_file(entry.path());
        }
    }
}

/// Stores a sealed sticker or GIF. Sending the same id again (a retry) replaces it.
pub(crate) async fn upload(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Query(NewMedia { id }): Query<NewMedia>, body: Bytes) -> Result<StatusCode, Error> {
    if body.is_empty() || body.len() > MAX_MEDIA {
        return Err((StatusCode::BAD_REQUEST, "a sticker or GIF must be under 8 MB"));
    }
    let path = media_path(&app.photos_dir, &member.couple, &id)?;
    let dir = couple_dir(&app.photos_dir, &member.couple);
    fs::create_dir_all(&dir).map_err(|e| {
        eprintln!("media folder failed: {e}");
        (StatusCode::INTERNAL_SERVER_ERROR, "could not save")
    })?;
    prune(&dir);
    write_atomic(&path, &body)?;
    Ok(StatusCode::CREATED)
}

/// The sealed bytes, for either phone of the couple; 404 once deleted or expired.
pub(crate) async fn download(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>) -> Result<impl IntoResponse, Error> {
    let bytes = fs::read(media_path(&app.photos_dir, &member.couple, &id)?).map_err(|_| (StatusCode::NOT_FOUND, "no such sticker or GIF"))?;
    Ok(([(header::CONTENT_TYPE, "application/octet-stream"), (header::CACHE_CONTROL, "no-store")], bytes))
}

/// The sender took the message back.
pub(crate) async fn delete(State(app): State<Arc<App>>, Extension(member): Extension<Member>, Path(id): Path<String>) -> Result<StatusCode, Error> {
    let _ = fs::remove_file(media_path(&app.photos_dir, &member.couple, &id)?);
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
pub(crate) struct Search {
    /// Empty: what's trending.
    #[serde(default)]
    q: String,
    /// "stickers" for GIPHY's transparent stickers, else GIFs.
    #[serde(default)]
    kind: String,
    #[serde(default)]
    offset: u32,
}

/// A page of GIPHY results, each with a small animated preview and the GIF to send, both as GIPHY
/// URLs the app fetches through /gifs/file.
pub(crate) async fn search(State(app): State<Arc<App>>, Extension(_member): Extension<Member>, Query(s): Query<Search>) -> Result<Json<Value>, Error> {
    let Ok(key) = env::var("GIPHY_API_KEY") else {
        return Err((StatusCode::SERVICE_UNAVAILABLE, "GIF search isn't set up on this server"));
    };
    let kind = if s.kind == "stickers" { "stickers" } else { "gifs" };
    let q = s.q.trim();
    let endpoint = if q.is_empty() { "trending" } else { "search" };
    let mut query: Vec<(&str, String)> = vec![("api_key", key), ("limit", "30".into()), ("offset", s.offset.min(4999).to_string()), ("rating", "pg-13".into())]; // Complice is rated 13+: TERMS.md
    if !q.is_empty() {
        query.push(("q", q.chars().take(50).collect()));
    }
    let url = reqwest::Url::parse_with_params(&format!("https://api.giphy.com/v1/{kind}/{endpoint}"), &query).map_err(|_| (StatusCode::BAD_REQUEST, "bad search"))?;
    let reply: Value = app
        .http
        .get(url)
        .send()
        .await
        .and_then(|r| r.error_for_status())
        .map_err(|e| {
            eprintln!("giphy search failed: {e}");
            (StatusCode::BAD_GATEWAY, "GIF search didn't answer")
        })?
        .json()
        .await
        .map_err(|_| (StatusCode::BAD_GATEWAY, "GIF search didn't answer"))?;
    Ok(Json(Value::Array(reply["data"].as_array().map(|items| items.iter().filter_map(result).collect()).unwrap_or_default())))
}

/// One GIPHY result as the app wants it; None if it lacks the sizes we use.
fn result(item: &Value) -> Option<Value> {
    let image = |name: &str| {
        let i = &item["images"][name];
        // GIPHY's tracking parameters go: the file is the same without them, and the URL travels
        // back as a query value.
        let url = i["url"].as_str()?.split('?').next()?;
        let size = |k: &str| i[k].as_str().and_then(|v| v.parse::<u32>().ok());
        Some(json!({ "url": url, "width": size("width")?, "height": size("height")? }))
    };
    Some(json!({
        "id": item["id"].as_str()?,
        "title": item["title"].as_str().unwrap_or(""),
        "preview": image("fixed_width_small").or_else(|| image("fixed_width"))?,
        "full": image("downsized").or_else(|| image("fixed_width"))?,
    }))
}

#[derive(Deserialize)]
pub(crate) struct File {
    url: String,
}

/// Only GIPHY's own media hosts, over HTTPS: the server isn't an open proxy.
fn giphy_media(url: &str) -> bool {
    let Some(rest) = url.strip_prefix("https://") else { return false };
    let host = rest.split('/').next().unwrap_or("");
    !host.contains(['@', ':']) && (host == "giphy.com" || host.ends_with(".giphy.com"))
}

/// A GIF from GIPHY, fetched by the server so the phone stays out of GIPHY's sight.
pub(crate) async fn file(State(app): State<Arc<App>>, Extension(_member): Extension<Member>, Query(File { url }): Query<File>) -> Result<impl IntoResponse, Error> {
    if !giphy_media(&url) {
        return Err((StatusCode::BAD_REQUEST, "not a GIPHY file"));
    }
    let failed = |e: reqwest::Error| {
        eprintln!("giphy file failed: {e}");
        (StatusCode::BAD_GATEWAY, "the GIF didn't download")
    };
    let reply = app.http.get(&url).send().await.and_then(|r| r.error_for_status()).map_err(failed)?;
    if reply.content_length().is_some_and(|n| n as usize > MAX_MEDIA) {
        return Err((StatusCode::PAYLOAD_TOO_LARGE, "that GIF is too large"));
    }
    let content_type = reply.headers().get(header::CONTENT_TYPE).and_then(|v| v.to_str().ok()).unwrap_or("image/gif").to_string();
    let bytes = reply.bytes().await.map_err(failed)?;
    if bytes.len() > MAX_MEDIA {
        return Err((StatusCode::PAYLOAD_TOO_LARGE, "that GIF is too large"));
    }
    Ok(([(header::CONTENT_TYPE, content_type), (header::CACHE_CONTROL, "private, max-age=86400".to_string())], bytes))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_giphy_media_is_proxied() {
        assert!(giphy_media("https://media2.giphy.com/media/abc/giphy.gif"));
        assert!(giphy_media("https://i.giphy.com/abc.gif"));
        for bad in ["http://media.giphy.com/x.gif", "https://evil.com/giphy.com", "https://giphy.com.evil.com/x", "https://x@media.giphy.com/", "https://media.giphy.com:8443/x", "https://notgiphy.com/x"] {
            assert!(!giphy_media(bad), "{bad}");
        }
    }

    #[test]
    fn giphy_results_keep_only_what_the_app_uses() {
        let item = json!({
            "id": "g1", "title": "Hi",
            "images": {
                "fixed_width_small": { "url": "https://media.giphy.com/s.gif?cid=x&rid=s.gif", "width": "100", "height": "80" },
                "downsized": { "url": "https://media.giphy.com/d.gif", "width": "480", "height": "384" },
            },
        });
        assert_eq!(result(&item), Some(json!({
            "id": "g1", "title": "Hi",
            "preview": { "url": "https://media.giphy.com/s.gif", "width": 100, "height": 80 },
            "full": { "url": "https://media.giphy.com/d.gif", "width": 480, "height": 384 },
        })));
        assert_eq!(result(&json!({ "id": "g2", "images": {} })), None);
    }

    #[test]
    fn media_ids_stay_inside_the_couples_folder() {
        assert!(media_path("p", "c", "../../etc/passwd").is_err());
        let path = media_path("p", "c", "1F20F295-E950-440C-A1A8-49E625A9C031").unwrap();
        assert!(path.starts_with("p/media/") && path.ends_with("/1F20F295-E950-440C-A1A8-49E625A9C031.enc"));
        assert_ne!(couple_dir("p", "c"), couple_dir("p", "d"));
    }
}
