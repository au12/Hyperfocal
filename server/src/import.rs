//! What Hyperfocal Import (the Mac app in `mac-import/`) asks of the server while it
//! files a card's photos: the checksum of a copy it has just written into the library.
//!
//! The app copies each photo under a hidden temporary name, and the copy gets its real
//! name only once it is proven to be what came off the card. The app can prove that by
//! reading the copy back over the network. This server sits next to the files, so it
//! can hash the copy where it lies and send the checksum back instead: the photo then
//! crosses the network once, not twice. The app compares the checksum with its own, and
//! reads the copy back itself whenever this server can't say or says something else.
//!
//! Rules, enforced here:
//! * Only the app's copies in progress: a hidden file named `.….<8 hex digits>.hfpart`
//!   inside the library. Nothing else can be asked about.
//! * No way out of the library: no `..`, no absolute path, no symbolic link on the way,
//!   and the file itself is opened without following one.
//! * Reading only. Nothing is written, renamed or indexed (the scanner skips hidden
//!   files, so a copy in progress never shows up as a photo).

use crate::api::{ApiError, ApiResult, St, bad};
use crate::state::AppState;
use axum::extract::State;
use axum::http::StatusCode;
use axum::routing::post;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::fs::File;
use std::io::{self, Read};
use std::os::unix::fs::OpenOptionsExt;
use std::path::Path;
use std::sync::Arc;

/// What `/api/status` lists under `features` when this server can do it.
pub const FEATURE: &str = "import-checksum";

/// Copies hashed at once. The app sends a few at a time; more than this wait their turn.
static HASHING: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(4);

pub fn routes() -> Router<Arc<AppState>> {
    Router::new().route("/import/checksum", post(checksum))
}

/// `.IMG_0001.CR3.1a2b3c4d.hfpart`: hidden, and ending in eight hex digits and `.hfpart`,
/// as the app names a copy until it is verified.
fn is_partial_name(name: &str) -> bool {
    let Some(rest) = name.strip_suffix(".hfpart") else { return false };
    let Some((stem, hex)) = rest.rsplit_once('.') else { return false };
    name.starts_with('.') && stem.len() > 1 && hex.len() == 8 && hex.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

/// The steps of a path inside the library to a copy in progress, or what is wrong with it.
fn partial_steps(path: &str) -> Result<Vec<&str>, &'static str> {
    if path.is_empty() || path.len() > 4096 || path.contains('\0') {
        return Err("no usable path");
    }
    if path.starts_with('/') || path.contains('\\') {
        return Err("the path must be inside the library, with / between its folders");
    }
    let steps: Vec<&str> = path.split('/').collect();
    if steps.iter().any(|s| s.is_empty() || *s == "." || *s == "..") {
        return Err("the path must be inside the library");
    }
    if !steps.last().is_some_and(|name| is_partial_name(name)) {
        return Err("only a copy in progress (a hidden .hfpart file) can be asked about");
    }
    Ok(steps)
}

fn not_there() -> io::Error {
    io::Error::new(io::ErrorKind::NotFound, "no such copy in the library")
}

/// Opens the copy, refusing anything that isn't a plain file reached through plain
/// folders: a symbolic link anywhere below the library's root could lead out of it.
fn open_partial(root: &Path, steps: &[String]) -> io::Result<(File, u64)> {
    let mut at = root.to_path_buf();
    for (i, step) in steps.iter().enumerate() {
        at.push(step);
        let meta = std::fs::symlink_metadata(&at)?;
        let last = i + 1 == steps.len();
        if meta.file_type().is_symlink() || (last && !meta.is_file()) || (!last && !meta.is_dir()) {
            return Err(not_there());
        }
    }
    let file = std::fs::OpenOptions::new().read(true).custom_flags(libc::O_NOFOLLOW).open(&at)?;
    let meta = file.metadata()?;
    if !meta.is_file() {
        return Err(not_there());
    }
    Ok((file, meta.len()))
}

/// SHA-256 of everything in the file, and how much that was.
fn sha256_of(mut file: File) -> io::Result<(String, u64)> {
    let mut hash = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    let mut total = 0u64;
    loop {
        let n = match file.read(&mut buf) {
            Ok(0) => break,
            Ok(n) => n,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        };
        hash.update(&buf[..n]);
        total += n as u64;
    }
    Ok((format!("{:x}", hash.finalize()), total))
}

#[derive(Deserialize)]
struct ChecksumBody {
    /// Where the copy is, inside the library: `2026/1205/.IMG_0001.CR3.1a2b3c4d.hfpart`.
    path: String,
    /// How large the app's copy is. When the file here has another size it is not
    /// hashed at all: it can't be the same.
    size: Option<u64>,
}

enum Hashed {
    Done(String, u64),
    OtherSize(u64),
}

/// `POST /api/import/checksum` `{path, size?}` → `{sha256, size}`. 404 when there is no
/// such copy here, 409 when it has another size than the app's, 400 for a path that
/// isn't a copy in progress inside the library.
async fn checksum(State(state): St, Json(b): Json<ChecksumBody>) -> ApiResult<Json<Value>> {
    let steps: Vec<String> = partial_steps(&b.path).map_err(bad)?.into_iter().map(str::to_string).collect();
    let root = state.cfg.photos_root.clone();
    let want = b.size;
    let turn = HASHING.acquire().await.map_err(|e| anyhow::anyhow!("{e}"))?;
    let hashed = tokio::task::spawn_blocking(move || -> io::Result<Hashed> {
        // (Held until the hashing is over, also when the app has stopped waiting for it.)
        let _turn = turn;
        let (file, len) = open_partial(&root, &steps)?;
        if want.is_some_and(|w| w != len) {
            return Ok(Hashed::OtherSize(len));
        }
        let (sha256, size) = sha256_of(file)?;
        Ok(Hashed::Done(sha256, size))
    })
    .await
    .map_err(|e| anyhow::anyhow!("{e}"))?;
    match hashed {
        Ok(Hashed::Done(sha256, size)) => Ok(Json(json!({ "sha256": sha256, "size": size }))),
        Ok(Hashed::OtherSize(len)) => Err(ApiError(StatusCode::CONFLICT, format!("the copy here is {len} bytes"))),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Err(ApiError(StatusCode::NOT_FOUND, "no such copy in the library".into())),
        // (ELOOP: the last step turned into a symbolic link between the look and the open.)
        Err(e) if e.raw_os_error() == Some(libc::ELOOP) => Err(ApiError(StatusCode::NOT_FOUND, "no such copy in the library".into())),
        Err(e) => Err(ApiError(StatusCode::INTERNAL_SERVER_ERROR, format!("the copy couldn't be read: {e}"))),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;
    use axum::body::Body;
    use axum::http::{Request, header};

    #[test]
    fn only_copies_in_progress_inside_the_library() {
        assert_eq!(partial_steps("2026/1205/.IMG_0001.CR3.1a2b3c4d.hfpart").unwrap(), ["2026", "1205", ".IMG_0001.CR3.1a2b3c4d.hfpart"]);
        assert_eq!(partial_steps(".IMG_0001.CR3.00000000.hfpart").unwrap().len(), 1, "in the library's root");
        assert!(partial_steps("2026/GRIII/12/.hf_MG_0001.DNG.deadbeef.hfpart").is_ok(), "a name that began with an underscore");
        assert!(partial_steps("2026/Été à Paris/.IMG 1 (2).CR3.0a1b2c3d.hfpart").is_ok(), "spaces and accents in names");
        for bad in [
            "",
            "/photos/2026/.IMG_1.CR3.1a2b3c4d.hfpart",
            "../.IMG_1.CR3.1a2b3c4d.hfpart",
            "2026/../../.IMG_1.CR3.1a2b3c4d.hfpart",
            "2026/./.IMG_1.CR3.1a2b3c4d.hfpart",
            "2026//.IMG_1.CR3.1a2b3c4d.hfpart",
            "2026/.IMG_1.CR3.1a2b3c4d.hfpart/",
            "2026\\.IMG_1.CR3.1a2b3c4d.hfpart",
            "2026/.IMG_1.CR3.1a2b3c4d.hfpart\0",
            // Not a copy in progress:
            "2026/1205/IMG_0001.CR3",
            "2026/1205/IMG_0001.xmp",
            "2026/1205/.hidden",
            "2026/1205/IMG_1.CR3.1a2b3c4d.hfpart",
            "2026/1205/.IMG_1.CR3.1A2B3C4D.hfpart",
            "2026/1205/.IMG_1.CR3.1a2b3c4.hfpart",
            "2026/1205/.IMG_1.CR3.1a2b3c4d5.hfpart",
            "2026/1205/.IMG_1.CR3.1a2b3c4g.hfpart",
            "2026/1205/..1a2b3c4d.hfpart",
            "2026/1205/.IMG_1.CR3.1a2b3c4d.hfpart.xmp",
            "2026/1205/.hfpart",
        ] {
            assert!(partial_steps(bad).is_err(), "{bad:?} must be refused");
        }
        assert!(partial_steps(&format!("{}/.a.1a2b3c4d.hfpart", "x".repeat(5000))).is_err(), "an endless path");
    }

    async fn call(app: &Router, uri: &str, body: Value, cookie: Option<&str>) -> (StatusCode, Value) {
        use tower::ServiceExt;
        let mut req = Request::builder().method(if body.is_null() { "GET" } else { "POST" }).uri(uri).header("content-type", "application/json");
        if let Some(c) = cookie {
            req = req.header(header::COOKIE, c);
        }
        let body = if body.is_null() { Body::empty() } else { Body::from(body.to_string()) };
        let resp = app.clone().oneshot(req.body(body).unwrap()).await.unwrap();
        let status = resp.status();
        let bytes = axum::body::to_bytes(resp.into_body(), usize::MAX).await.unwrap();
        (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
    }

    fn bytes(len: usize, seed: u8) -> Vec<u8> {
        (0..len).map(|i| (i as u8).wrapping_mul(31).wrapping_add(seed)).collect()
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn a_copy_is_hashed_where_it_lies() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = tmp.path().join("photos");
        std::fs::create_dir_all(lib.join("2026/1205")).unwrap();
        // More than one read's worth, and not a whole number of reads.
        let data = bytes(2_500_123, 7);
        std::fs::write(lib.join("2026/1205/.IMG_0001.CR3.1a2b3c4d.hfpart"), &data).unwrap();
        std::fs::write(lib.join("2026/1205/.empty.CR3.00000000.hfpart"), b"").unwrap();
        std::fs::write(lib.join("2026/1205/IMG_0002.CR3"), bytes(1000, 9)).unwrap();
        let state = crate::build_state(Config::for_tests(tmp.path())).await.unwrap();
        let app = crate::api::router(state.clone());
        let copy = "2026/1205/.IMG_0001.CR3.1a2b3c4d.hfpart";
        let want = format!("{:x}", Sha256::digest(&data));

        let (st, v) = call(&app, "/api/import/checksum", json!({ "path": copy }), None).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        assert_eq!((v["sha256"].as_str(), v["size"].as_u64()), (Some(want.as_str()), Some(2_500_123)));
        let (st, v) = call(&app, "/api/import/checksum", json!({ "path": copy, "size": 2_500_123 }), None).await;
        assert_eq!((st, v["sha256"].as_str()), (StatusCode::OK, Some(want.as_str())), "with the size the app has");
        let (st, v) = call(&app, "/api/import/checksum", json!({ "path": "2026/1205/.empty.CR3.00000000.hfpart", "size": 0 }), None).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        assert_eq!(v["sha256"], "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "an empty copy");

        // Another size than the app's: not the same file, and not hashed.
        let (st, v) = call(&app, "/api/import/checksum", json!({ "path": copy, "size": 2_500_122 }), None).await;
        assert_eq!(st, StatusCode::CONFLICT, "{v}");
        assert!(v["sha256"].is_null() && v["error"].as_str().unwrap().contains("2500123"), "{v}");

        // Not there.
        let (st, _) = call(&app, "/api/import/checksum", json!({ "path": "2026/1205/.IMG_0009.CR3.1a2b3c4d.hfpart" }), None).await;
        assert_eq!(st, StatusCode::NOT_FOUND);
        let (st, _) = call(&app, "/api/import/checksum", json!({ "path": "2027/0101/.IMG_0001.CR3.1a2b3c4d.hfpart" }), None).await;
        assert_eq!(st, StatusCode::NOT_FOUND, "a folder that isn't there");

        // A photo, a sidecar, a way out: refused before anything is looked at.
        for path in ["2026/1205/IMG_0002.CR3", "../config/hyperfocal.db", "/etc/passwd", "2026/1205/../1205/.IMG_0001.CR3.1a2b3c4d.hfpart"] {
            let (st, v) = call(&app, "/api/import/checksum", json!({ "path": path }), None).await;
            assert_eq!(st, StatusCode::BAD_REQUEST, "{path}: {v}");
        }
        let (st, _) = call(&app, "/api/import/checksum", json!({}), None).await;
        assert!(st.is_client_error(), "no path at all: {st}");

        // The server says that it can.
        let (st, v) = call(&app, "/api/status", Value::Null, None).await;
        assert_eq!(st, StatusCode::OK);
        assert!(v["features"].as_array().unwrap().iter().any(|f| f == FEATURE), "{}", v["features"]);

        // Nothing was written, renamed or indexed.
        let mut names: Vec<String> = std::fs::read_dir(lib.join("2026/1205")).unwrap().map(|e| e.unwrap().file_name().to_string_lossy().into_owned()).collect();
        names.sort();
        assert_eq!(names, [".IMG_0001.CR3.1a2b3c4d.hfpart", ".empty.CR3.00000000.hfpart", "IMG_0002.CR3"]);
        assert_eq!(std::fs::read(lib.join(copy)).unwrap(), data);
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn links_and_folders_are_not_followed() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = tmp.path().join("photos");
        std::fs::create_dir_all(lib.join("2026/1205")).unwrap();
        // Outside the library: a file, and a folder holding what looks like a copy.
        let outside = tmp.path().join("outside");
        std::fs::create_dir_all(&outside).unwrap();
        std::fs::write(outside.join("secret"), b"not a photo").unwrap();
        std::fs::write(outside.join(".IMG_0001.CR3.1a2b3c4d.hfpart"), b"elsewhere").unwrap();
        std::os::unix::fs::symlink(outside.join("secret"), lib.join("2026/1205/.link.CR3.1a2b3c4d.hfpart")).unwrap();
        std::os::unix::fs::symlink(&outside, lib.join("2026/away")).unwrap();
        std::fs::create_dir_all(lib.join("2026/1205/.folder.CR3.1a2b3c4d.hfpart")).unwrap();
        let state = crate::build_state(Config::for_tests(tmp.path())).await.unwrap();
        let app = crate::api::router(state.clone());
        for path in ["2026/1205/.link.CR3.1a2b3c4d.hfpart", "2026/away/.IMG_0001.CR3.1a2b3c4d.hfpart", "2026/1205/.folder.CR3.1a2b3c4d.hfpart"] {
            let (st, v) = call(&app, "/api/import/checksum", json!({ "path": path }), None).await;
            assert_eq!(st, StatusCode::NOT_FOUND, "{path}: {v}");
            assert!(v["sha256"].is_null(), "{path}: {v}");
        }
    }

    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn behind_the_login_like_the_rest() {
        let tmp = tempfile::tempdir().unwrap();
        let lib = tmp.path().join("photos");
        std::fs::create_dir_all(lib.join("2026/1205")).unwrap();
        std::fs::write(lib.join("2026/1205/.IMG_0001.CR3.1a2b3c4d.hfpart"), b"abc").unwrap();
        let mut cfg = Config::for_tests(tmp.path());
        cfg.password = Some("hunter2".into());
        let state = crate::build_state(cfg).await.unwrap();
        let app = crate::api::router(state.clone());
        let body = json!({ "path": "2026/1205/.IMG_0001.CR3.1a2b3c4d.hfpart" });
        let (st, v) = call(&app, "/api/import/checksum", body.clone(), None).await;
        assert_eq!(st, StatusCode::UNAUTHORIZED, "{v}");
        // Before the login the status says nothing about what the server can do.
        let (_, v) = call(&app, "/api/status", Value::Null, None).await;
        assert!(v["features"].is_null() && v["logged_in"] == false, "{v}");

        use tower::ServiceExt;
        let login = Request::builder().method("POST").uri("/api/login").header("content-type", "application/json");
        let resp = app.clone().oneshot(login.body(Body::from(json!({ "password": "hunter2" }).to_string())).unwrap()).await.unwrap();
        let cookie = resp.headers()[header::SET_COOKIE].to_str().unwrap().split(';').next().unwrap().to_string();
        let (st, v) = call(&app, "/api/import/checksum", body, Some(&cookie)).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        assert_eq!(v["sha256"], "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
        let (_, v) = call(&app, "/api/status", Value::Null, Some(&cookie)).await;
        assert!(v["features"].as_array().unwrap().iter().any(|f| f == FEATURE), "{v}");
    }
}
