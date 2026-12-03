//! Debug: the sidecar check. Proves, for the whole library, that what Hyperfocal shows
//! and what it saved is really on disk, in the XMP sidecars:
//!
//! - every folder can be listed and written (new sidecars, and ExifTool's temp file and
//!   rename when it replaces one), and so can AppData (a sidecar is backed up there
//!   before each write);
//! - every sidecar the index knows exists, can be read and written, and is an XMP packet;
//! - the index (what the app shows: rating, pick, label, title, caption, creator,
//!   copyright, keywords, location and place names, rotation) is what the photo's files
//!   say, read fresh the way the scanner reads them;
//! - every value Hyperfocal saved (the journal) is still there, or was changed later by
//!   something else (Excire, Lightroom) rather than lost;
//! - every confirmed, named face and pet is in its photo's sidecar (the same test the
//!   people writer uses to decide there is nothing left to write).
//!
//! Read only: nothing here writes a file. Photos flagged for something a running edit
//! could explain are checked a second time a few seconds later, and only what is still
//! wrong is reported.
//!
//! ```text
//! GET  /api/debug/sidecars          the state of the check, counts and examples
//! POST /api/debug/sidecars/start    starts it over the whole library
//! POST /api/debug/sidecars/stop     stops it
//! GET  /api/debug/sidecars/report   every problem found, as CSV
//! ```

use crate::api::{ApiError, ApiResult};
use crate::meta::{self, FileMeta, xmp::Xmp};
use crate::model::{Kind, PhotoRec};
use crate::repo::{self, Located};
use crate::sets::Plan;
use crate::state::AppState;
use anyhow::Result;
use axum::extract::State;
use axum::http::{StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use parking_lot::Mutex;
use rayon::prelude::*;
use serde_json::{Value, json};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

/// What can be wrong, worst first. `error`: work that is not (or may not stay) saved;
/// `warn`: worth a look, not a loss; `info`: counted only.
pub const KINDS: &[(&str, &str, &str)] = &[
    (
        "folder_unreadable",
        "error",
        "Folders that could not be listed",
    ),
    (
        "folder_not_writable",
        "error",
        "Folders Hyperfocal cannot write sidecars in",
    ),
    (
        "appdata_not_writable",
        "error",
        "AppData cannot be written (sidecar backups go there before every write)",
    ),
    (
        "exiftool",
        "error",
        "ExifTool does not answer (every sidecar write goes through it)",
    ),
    (
        "sidecar_missing",
        "error",
        "Sidecars in the index that are not on disk",
    ),
    (
        "sidecar_unreadable",
        "error",
        "Sidecars that cannot be read",
    ),
    (
        "sidecar_not_writable",
        "error",
        "Sidecars Hyperfocal cannot write",
    ),
    ("sidecar_invalid", "error", "Sidecars that are not XMP"),
    (
        "no_sidecar_after_write",
        "error",
        "Photos Hyperfocal saved changes for that have no sidecar now",
    ),
    (
        "write_lost",
        "error",
        "Saved values missing, with a sidecar older than the save",
    ),
    (
        "people_unsaved",
        "error",
        "Named faces and pets not in the sidecar",
    ),
    (
        "index_differs",
        "error",
        "Photos whose files don't say what the app shows",
    ),
    (
        "changed_elsewhere",
        "warn",
        "Saved values changed later by another app",
    ),
    (
        "not_rescanned",
        "warn",
        "Photos changed on disk since they were indexed",
    ),
    (
        "photo_unreadable",
        "warn",
        "Photo files that cannot be read now",
    ),
    (
        "people_pending",
        "info",
        "Photos with names waiting to be written",
    ),
    (
        "people_off",
        "info",
        "Photos with names not written (HYPERFOCAL_PEOPLE_XMP is off)",
    ),
];

/// Kinds a change landing while the check ran could explain: checked again at the end.
const RECHECK: &[&str] = &[
    "sidecar_missing",
    "no_sidecar_after_write",
    "write_lost",
    "people_unsaved",
    "index_differs",
    "changed_elsewhere",
    "not_rescanned",
];

/// Fields Hyperfocal manages, as `ops::snapshot` names them.
const FIELDS: &[&str] = &[
    "rating",
    "pick",
    "label",
    "title",
    "description",
    "creator",
    "rights",
    "keywords",
    "hkeywords",
    "gps",
    "city",
    "state",
    "country",
    "country_code",
    "sublocation",
    "orientation",
];

/// Examples kept per kind for the panel; the CSV has every issue (up to `MAX_ISSUES`).
const EXAMPLES: usize = 40;
const MAX_ISSUES: usize = 200_000;

#[derive(Clone, Debug, serde::Serialize)]
pub struct Issue {
    pub kind: &'static str,
    /// Library-relative path of the photo (or folder).
    pub path: String,
    pub photo: Option<i64>,
    pub detail: String,
}

/// Values found on disk, by field, for the verdict ("1,234 ratings checked").
#[derive(Default, Clone, Debug, serde::Serialize)]
pub struct Verified {
    pub photos: u64,
    pub sidecars: u64,
    pub folders: u64,
    pub rated: u64,
    pub picked: u64,
    pub rejected_flag: u64,
    pub labelled: u64,
    pub keywords: u64,
    pub located: u64,
    pub places: u64,
    pub texts: u64,
    pub people_photos: u64,
    pub people_names: u64,
    pub saved_values: u64,
}

impl Verified {
    fn add(&mut self, o: &Verified) {
        self.photos += o.photos;
        self.sidecars += o.sidecars;
        self.folders += o.folders;
        self.rated += o.rated;
        self.picked += o.picked;
        self.rejected_flag += o.rejected_flag;
        self.labelled += o.labelled;
        self.keywords += o.keywords;
        self.located += o.located;
        self.places += o.places;
        self.texts += o.texts;
        self.people_photos += o.people_photos;
        self.people_names += o.people_names;
        self.saved_values += o.saved_values;
    }
}

#[derive(Default, Debug)]
pub struct Report {
    pub issues: Vec<Issue>,
    pub verified: Verified,
    pub notes: Vec<String>,
    /// Issues beyond `MAX_ISSUES`, counted but not kept.
    pub dropped: u64,
    pub cancelled: bool,
}

impl Report {
    pub fn count(&self, kind: &str) -> usize {
        self.issues.iter().filter(|i| i.kind == kind).count()
    }

    pub fn errors(&self) -> usize {
        self.issues
            .iter()
            .filter(|i| severity(i.kind) == "error")
            .count()
    }
}

fn severity(kind: &str) -> &'static str {
    KINDS
        .iter()
        .find(|k| k.0 == kind)
        .map(|k| k.1)
        .unwrap_or("warn")
}

/// Progress, shared with the status endpoint.
#[derive(Default)]
pub struct Progress {
    pub folders_total: AtomicU64,
    pub folders_done: AtomicU64,
    pub photos_total: AtomicU64,
    pub photos_done: AtomicU64,
    pub cancel: AtomicBool,
    pub phase: Mutex<&'static str>,
}

// ---------------------------------------------------------------- what Hyperfocal saved

/// The last value Hyperfocal saved of each field of a photo, from the journal.
#[derive(Default)]
struct Saved {
    fields: HashMap<&'static str, (Value, i64)>,
    last: i64,
}

/// Every photo's saved values. Undone writes are left out (their undo is a write of its
/// own, journaled after them).
fn load_saved(state: &AppState) -> Result<HashMap<i64, Saved>> {
    let c = state.db.get()?;
    let mut st = c.prepare("SELECT photo_id, ts, data FROM journal WHERE kind = 'meta' AND undone = 0 AND photo_id IS NOT NULL ORDER BY id")?;
    let mut out: HashMap<i64, Saved> = HashMap::new();
    let mut rows = st.query([])?;
    while let Some(r) = rows.next()? {
        let (id, ts, data): (i64, i64, String) = (r.get(0)?, r.get(1)?, r.get(2)?);
        let Ok(v) = serde_json::from_str::<Value>(&data) else {
            continue;
        };
        let (before, after) = (&v["before"], &v["after"]);
        let s = out.entry(id).or_default();
        s.last = s.last.max(ts);
        for &k in FIELDS {
            if norm(k, &before[k]) != norm(k, &after[k]) {
                s.fields.insert(k, (after[k].clone(), ts));
            }
        }
    }
    Ok(out)
}

// ---------------------------------------------------------------- comparing values

/// A field's value made comparable: text trimmed (empty = none), keyword lists as
/// case-insensitive sets, positions to about a metre (altitude left out: ExifTool stores
/// it as a fraction).
fn norm(key: &str, v: &Value) -> Value {
    match (key, v) {
        (_, Value::String(s)) => {
            let t = s.trim();
            if t.is_empty() {
                Value::Null
            } else {
                Value::String(t.to_string())
            }
        }
        ("gps", Value::Object(o)) => {
            let r = |k: &str| {
                o.get(k)
                    .and_then(Value::as_f64)
                    .map(|x| (x * 1e5).round() as i64)
            };
            match (r("lat"), r("lon")) {
                (Some(a), Some(b)) => json!([a, b]),
                _ => Value::Null,
            }
        }
        (_, Value::Array(a)) => {
            let mut l: Vec<String> = a
                .iter()
                .filter_map(Value::as_str)
                .map(|s| s.trim().to_lowercase())
                .filter(|s| !s.is_empty())
                .collect();
            l.sort();
            l.dedup();
            if l.is_empty() { Value::Null } else { json!(l) }
        }
        (_, Value::Number(n)) if key == "orientation" && n.as_i64() == Some(1) => Value::Null,
        (_, Value::Number(n)) if n.as_i64() == Some(0) && matches!(key, "rating" | "pick") => {
            Value::Null
        }
        _ => v.clone(),
    }
}

fn show(v: &Value) -> String {
    let s = match v {
        Value::Null => "none".to_string(),
        Value::Array(a) if a.is_empty() => "none".to_string(),
        Value::String(s) => format!("\"{s}\""),
        Value::Array(a) => a
            .iter()
            .map(|x| {
                x.as_str()
                    .map(str::to_string)
                    .unwrap_or_else(|| x.to_string())
            })
            .collect::<Vec<_>>()
            .join(", "),
        Value::Object(o) if o.contains_key("lat") => format!(
            "{:.5}, {:.5}",
            o["lat"].as_f64().unwrap_or(0.0),
            o["lon"].as_f64().unwrap_or(0.0)
        ),
        _ => v.to_string(),
    };
    if s.chars().count() > 80 {
        format!("{}…", s.chars().take(80).collect::<String>())
    } else {
        s
    }
}

fn label(key: &str) -> &str {
    match key {
        "hkeywords" => "keyword paths",
        "description" => "caption",
        "rights" => "copyright",
        "gps" => "location",
        "country_code" => "country code",
        "orientation" => "rotation",
        k => k,
    }
}

// ---------------------------------------------------------------- permissions

fn euid() -> u32 {
    // SAFETY: geteuid has no preconditions and cannot fail.
    unsafe { libc::geteuid() }
}

fn egid() -> u32 {
    // SAFETY: as above.
    unsafe { libc::getegid() }
}

/// `access(2)` with the effective ids (as the writes will run): Err with the reason.
fn access(path: &Path, mode: libc::c_int) -> std::result::Result<(), String> {
    use std::os::unix::ffi::OsStrExt;
    let Ok(c) = std::ffi::CString::new(path.as_os_str().as_bytes()) else {
        return Err("path has a NUL byte".into());
    };
    // SAFETY: `c` is a valid NUL-terminated string that outlives the call.
    let r = unsafe { libc::faccessat(libc::AT_FDCWD, c.as_ptr(), mode, libc::AT_EACCESS) };
    if r == 0 {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error().to_string())
    }
}

/// "owner 99:100, rw-r--r--" for a file's metadata.
fn owner(md: &std::fs::Metadata) -> String {
    let m = md.mode();
    let bits: String = [
        (0o400, 'r'),
        (0o200, 'w'),
        (0o100, 'x'),
        (0o040, 'r'),
        (0o020, 'w'),
        (0o010, 'x'),
        (0o004, 'r'),
        (0o002, 'w'),
        (0o001, 'x'),
    ]
    .iter()
    .map(|&(b, c)| if m & b != 0 { c } else { '-' })
    .collect();
    format!("owner {}:{}, {bits}", md.uid(), md.gid())
}

fn owner_of(p: &Path) -> String {
    std::fs::metadata(p)
        .map(|m| owner(&m))
        .unwrap_or_else(|e| e.to_string())
}

fn when(ms: i64) -> String {
    let t = time::OffsetDateTime::from_unix_timestamp(ms / 1000)
        .unwrap_or(time::OffsetDateTime::UNIX_EPOCH);
    let fmt = time::macros::format_description!("[year]-[month]-[day] [hour]:[minute] UTC");
    t.format(&fmt).unwrap_or_default()
}

// ---------------------------------------------------------------- one folder

struct FolderRow {
    id: i64,
    path: String,
    is_reject: bool,
    parent: Option<i64>,
}

fn rel(folder: &str, name: &str) -> String {
    if folder.is_empty() {
        name.to_string()
    } else {
        format!("{folder}/{name}")
    }
}

/// What one photo's check found.
struct PhotoOut {
    issues: Vec<Issue>,
    verified: Verified,
    /// The record as the files have it, for the people check (None: not read).
    disk: Option<PhotoRec>,
    /// Can Hyperfocal write this photo's sidecar (false for a JPEG paired with its RAW)?
    writable: bool,
}

struct Ctx<'a> {
    state: &'a AppState,
    saved: &'a HashMap<i64, Saved>,
}

fn check_photo(ctx: &Ctx, folder: &FolderRow, plan: &Plan, rec: &PhotoRec) -> PhotoOut {
    let state = ctx.state;
    let dir = crate::scan::abs_dir(state, &folder.path);
    let path = dir.join(&rec.name);
    let here = rel(&folder.path, &rec.name);
    let mut out = PhotoOut {
        issues: Vec::new(),
        verified: Verified {
            photos: 1,
            ..Default::default()
        },
        disk: None,
        writable: plan.write_sidecar(&rec.name).is_ok(),
    };
    let issue = |kind: &'static str, detail: String| Issue {
        kind,
        path: here.clone(),
        photo: Some(rec.id),
        detail,
    };
    let mut issues = Vec::new();

    // Which sidecar the photo reads now (as the scanner would pick it), and the index's.
    let on_disk = plan.read_sidecar(&rec.name);
    if let Some(s) = &rec.sidecar
        && on_disk.as_deref() != Some(s.as_str())
        && !dir.join(s).exists()
    {
        issues.push(issue(
            "sidecar_missing",
            format!("the index reads {s}, which is not in the folder"),
        ));
    }

    // The sidecar itself: there, readable, XMP, writable.
    let mut sc: Option<Xmp> = None;
    let mut sc_mtime: Option<i64> = None;
    let mut sc_ok = true;
    if let Some(name) = &on_disk {
        let p = dir.join(name);
        match std::fs::metadata(&p) {
            Err(e) => {
                sc_ok = false;
                issues.push(issue("sidecar_unreadable", format!("{name}: {e}")));
            }
            Ok(md) => {
                out.verified.sidecars = 1;
                sc_mtime = Some(crate::scan::mtime_ms(&md));
                match std::fs::read(&p) {
                    Err(e) => {
                        sc_ok = false;
                        issues.push(issue(
                            "sidecar_unreadable",
                            format!(
                                "{name}: {e} ({}; Hyperfocal runs as {}:{})",
                                owner(&md),
                                euid(),
                                egid()
                            ),
                        ));
                    }
                    Ok(data) => {
                        let has = |w: &[u8]| data.windows(w.len()).any(|x| x == w);
                        if !has(b"xmpmeta") && !has(b"RDF") {
                            sc_ok = false;
                            issues.push(issue(
                                "sidecar_invalid",
                                format!("{name}: {} bytes, no XMP packet in it", data.len()),
                            ));
                        } else {
                            sc = Some(Xmp::parse(&data));
                        }
                    }
                }
                if let Err(e) = access(&p, libc::W_OK) {
                    issues.push(issue(
                        "sidecar_not_writable",
                        format!(
                            "{name}: {e} ({}; Hyperfocal runs as {}:{})",
                            owner(&md),
                            euid(),
                            egid()
                        ),
                    ));
                }
            }
        }
    }

    // The photo's own metadata, the way the scanner reads it (a photo the index could not
    // read is compared the way it was indexed: from its sidecar only).
    let fm = if rec.meta_err.is_some() {
        Some(FileMeta {
            orientation: 1,
            ..Default::default()
        })
    } else {
        match crate::images::raw::catch(|| meta::read_file_meta(&path, Kind::from_i32(rec.kind))) {
            Ok(fm) => Some(fm),
            Err(e) => {
                let why = std::fs::File::open(&path)
                    .err()
                    .map(|o| {
                        format!(
                            "{o} ({}; Hyperfocal runs as {}:{})",
                            owner_of(&path),
                            euid(),
                            egid()
                        )
                    })
                    .unwrap_or(e);
                issues.push(issue("photo_unreadable", why));
                None
            }
        }
    };

    if let (Some(fm), true) = (fm, sc_ok) {
        let mut disk = rec.clone();
        meta::merge_into(&mut disk, &fm, sc.as_ref());
        let a = crate::ops::snapshot(rec);
        let b = crate::ops::snapshot(&disk);

        // 1. The index against the files.
        let diffs: Vec<String> = FIELDS
            .iter()
            .filter(|k| norm(k, &a[**k]) != norm(k, &b[**k]))
            .map(|k| {
                format!(
                    "{}: app shows {}, files say {}",
                    label(k),
                    show(&a[*k]),
                    show(&b[*k])
                )
            })
            .collect();
        if !diffs.is_empty() {
            let unchanged = std::fs::metadata(&path).is_ok_and(|m| {
                m.len() as i64 == rec.size && crate::scan::mtime_ms(&m) == rec.mtime
            }) && rec.sidecar == on_disk
                && rec.sidecar_mtime == sc_mtime;
            issues.push(issue(
                if unchanged {
                    "index_differs"
                } else {
                    "not_rescanned"
                },
                diffs.join("; "),
            ));
        }

        // 2. What Hyperfocal saved.
        if let Some(s) = ctx.saved.get(&rec.id).filter(|_| out.writable) {
            if on_disk.is_none() {
                issues.push(issue(
                    "no_sidecar_after_write",
                    format!("last saved {}; no sidecar in the folder now", when(s.last)),
                ));
            } else {
                let (mut lost, mut changed) = (Vec::new(), Vec::new());
                let mut fields: Vec<_> = s.fields.iter().collect();
                fields.sort_by_key(|(k, _)| FIELDS.iter().position(|f| f == *k));
                for (k, (v, ts)) in fields {
                    out.verified.saved_values += 1;
                    if norm(k, v) == norm(k, &b[*k]) {
                        continue;
                    }
                    let line = format!(
                        "{}: saved {} on {}, now {}",
                        label(k),
                        show(v),
                        when(*ts),
                        show(&b[*k])
                    );
                    // A sidecar last modified before the save: the save is not in it (the
                    // file was replaced by an older copy, or the write never landed).
                    if sc_mtime.is_some_and(|m| m + 2000 < *ts) {
                        lost.push(line)
                    } else {
                        changed.push(line)
                    }
                }
                if !lost.is_empty() {
                    issues.push(issue(
                        "write_lost",
                        format!(
                            "{} (sidecar last modified {})",
                            lost.join("; "),
                            sc_mtime.map(when).unwrap_or_default()
                        ),
                    ));
                }
                if !changed.is_empty() {
                    issues.push(issue(
                        "changed_elsewhere",
                        format!(
                            "{} (sidecar modified {})",
                            changed.join("; "),
                            sc_mtime.map(when).unwrap_or_default()
                        ),
                    ));
                }
            }
        }

        let v = &mut out.verified;
        v.rated = (disk.rating > 0) as u64;
        v.picked = (disk.pick > 0) as u64;
        v.rejected_flag = (disk.pick < 0) as u64;
        v.labelled = disk.label.is_some() as u64;
        v.keywords = (!disk.keywords.is_empty() || !disk.hkeywords.is_empty()) as u64;
        v.located = disk.lat.is_some() as u64;
        v.places =
            (disk.city.is_some() || disk.country.is_some() || disk.sublocation.is_some()) as u64;
        v.texts = (disk.title.is_some() || disk.description.is_some()) as u64;
        disk.orientation = rec.orientation;
        out.disk = Some(disk);
    }
    out.issues = issues;
    out
}

/// Checks one folder (or only `only` of its photos). Photo checks run on the indexing
/// pool; the people check then runs here, on one connection.
fn check_folder(
    ctx: &Ctx,
    prog: &Progress,
    f: &FolderRow,
    only: Option<&HashSet<i64>>,
) -> Result<(Vec<Issue>, Verified)> {
    let state = ctx.state;
    let mut issues = Vec::new();
    let mut verified = Verified {
        folders: 1,
        ..Default::default()
    };
    let recs: Vec<PhotoRec> = {
        let c = state.db.get()?;
        let mut st = c.prepare_cached(&format!(
            "SELECT {} FROM photos p WHERE p.folder_id = ?1 ORDER BY p.name",
            repo::PHOTO_COLS
        ))?;
        st.query_map([f.id], repo::photo_from_row)?
            .filter_map(|r| r.ok())
            .filter(|r| only.is_none_or(|o| o.contains(&r.id)))
            .collect()
    };
    let dir = crate::scan::abs_dir(state, &f.path);
    let shown = if f.path.is_empty() {
        "(library root)".to_string()
    } else {
        f.path.clone()
    };
    let listing = match crate::scan::listing(state, &f.path, f.is_reject) {
        Ok(l) => l,
        Err(e) => {
            if only.is_none() {
                issues.push(Issue {
                    kind: "folder_unreadable",
                    path: shown,
                    photo: None,
                    detail: format!(
                        "{e:#}; {} photos in the index not checked ({}; Hyperfocal runs as {}:{})",
                        recs.len(),
                        owner_of(&dir),
                        euid(),
                        egid()
                    ),
                });
            }
            prog.photos_done
                .fetch_add(recs.len() as u64, Ordering::Relaxed);
            return Ok((issues, verified));
        }
    };
    if only.is_none()
        && !recs.is_empty()
        && let Err(e) = access(&dir, libc::W_OK | libc::X_OK)
    {
        issues.push(Issue {
            kind: "folder_not_writable",
            path: shown,
            photo: None,
            detail: format!("{e}: no new sidecars, and ExifTool cannot replace existing ones here ({}; Hyperfocal runs as {}:{}; {} photos)", owner_of(&dir), euid(), egid(), recs.len()),
        });
    }
    let plan = Plan::new(&listing);
    let outs: Vec<PhotoOut> = state.images.index_pool.install(|| {
        recs.par_iter()
            .map(|r| {
                if prog.cancel.load(Ordering::Relaxed) {
                    return PhotoOut {
                        issues: Vec::new(),
                        verified: Verified::default(),
                        disk: None,
                        writable: false,
                    };
                }
                let o = check_photo(ctx, f, &plan, r);
                prog.photos_done.fetch_add(1, Ordering::Relaxed);
                o
            })
            .collect()
    });

    // Named faces and pets: what the people writer would still write.
    let pending: HashSet<i64> = state.people.pending.lock().photos.keys().copied().collect();
    let c = state.db.get()?;
    for (rec, o) in recs.iter().zip(outs) {
        issues.extend(o.issues);
        verified.add(&o.verified);
        let Some(disk) = o.disk.filter(|_| o.writable) else {
            continue;
        };
        let loc = Located {
            rec: disk,
            folder_path: f.path.clone(),
            folder_is_reject: f.is_reject,
            folder_parent: f.parent,
        };
        let (names, want) = crate::people::xmp::desired(&c, &loc)?;
        if !names.is_empty() {
            verified.people_photos += 1;
            verified.people_names += names.len() as u64;
        }
        let Some(p) = crate::people::xmp::patch_for(&c, &loc, &HashSet::new())? else {
            continue;
        };
        let here = rel(&f.path, &rec.name);
        let kind = if pending.contains(&rec.id) {
            "people_pending"
        } else if !state.cfg.people_xmp {
            "people_off"
        } else {
            "people_unsaved"
        };
        let mut what = Vec::new();
        if !p.keywords_add.is_empty() {
            what.push(format!("missing keywords {}", p.keywords_add.join(", ")));
        }
        let have = loc
            .rec
            .regions
            .as_ref()
            .map(|r| r.list.iter().filter(|g| g.is_people()).count())
            .unwrap_or(0);
        if have != want.regions.len() {
            what.push(format!(
                "{} face/pet regions in the sidecar, {} expected",
                have,
                want.regions.len()
            ));
        } else if p.keywords_add.is_empty() {
            what.push("face/pet regions or names differ from the confirmed ones".into());
        }
        if want.persons != loc.rec.persons {
            what.push(format!(
                "people shown: sidecar has [{}], expected [{}]",
                loc.rec.persons.join(", "),
                want.persons.join(", ")
            ));
        }
        issues.push(Issue {
            kind,
            path: here,
            photo: Some(rec.id),
            detail: what.join("; "),
        });
    }
    Ok((issues, verified))
}

// ---------------------------------------------------------------- the whole library

fn folders(state: &AppState) -> Result<Vec<(FolderRow, u64)>> {
    let c = state.db.get()?;
    let mut st = c.prepare(
        "SELECT f.id, f.path, f.is_reject, f.parent_id, (SELECT count(*) FROM photos p WHERE p.folder_id = f.id) FROM folders f ORDER BY f.path",
    )?;
    let rows = st.query_map([], |r| {
        Ok((
            FolderRow {
                id: r.get(0)?,
                path: r.get(1)?,
                is_reject: r.get::<_, i64>(2)? != 0,
                parent: r.get(3)?,
            },
            r.get::<_, i64>(4)? as u64,
        ))
    })?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

/// Global checks that need no photo: AppData writable (backups), the library mode.
fn global_checks(state: &AppState, report: &mut Report) {
    let dir = &state.cfg.config_dir;
    if let Err(e) = access(dir, libc::W_OK | libc::X_OK) {
        report.issues.push(Issue {
            kind: "appdata_not_writable",
            path: dir.display().to_string(),
            photo: None,
            detail: format!(
                "{e} ({}; Hyperfocal runs as {}:{})",
                owner_of(dir),
                euid(),
                egid()
            ),
        });
    }
    let backups = dir.join("backups").join("sidecars");
    if backups.exists()
        && let Err(e) = access(&backups, libc::W_OK | libc::X_OK)
    {
        report.issues.push(Issue {
            kind: "appdata_not_writable",
            path: backups.display().to_string(),
            photo: None,
            detail: format!(
                "{e} ({}; Hyperfocal runs as {}:{})",
                owner_of(&backups),
                euid(),
                egid()
            ),
        });
    }
    if state.is_readonly() {
        report.notes.push("The library is in read-only mode (HYPERFOCAL_READONLY): Hyperfocal writes no sidecars at all.".into());
    }
    if !state.cfg.people_xmp {
        report.notes.push(
            "Writing names of people and pets to sidecars is off (HYPERFOCAL_PEOPLE_XMP=false)."
                .into(),
        );
    }
    report
        .notes
        .push(format!("Hyperfocal runs as user {}:{}.", euid(), egid()));
}

/// Runs the check over the whole library (blocking; call from a blocking thread).
pub fn run(state: &AppState, prog: &Progress) -> Result<Report> {
    let mut report = Report::default();
    *prog.phase.lock() = "starting";
    global_checks(state, &mut report);
    let saved = load_saved(state)?;
    let ctx = Ctx {
        state,
        saved: &saved,
    };
    let all = folders(state)?;
    prog.folders_total
        .store(all.len() as u64, Ordering::Relaxed);
    prog.photos_total
        .store(all.iter().map(|f| f.1).sum(), Ordering::Relaxed);
    *prog.phase.lock() = "checking";
    let mut by_id: HashMap<i64, &FolderRow> = HashMap::new();
    for (f, _) in &all {
        if prog.cancel.load(Ordering::Relaxed) {
            report.cancelled = true;
            break;
        }
        by_id.insert(f.id, f);
        let (issues, v) = check_folder(&ctx, prog, f, None)?;
        report.issues.extend(issues);
        report.verified.add(&v);
        prog.folders_done.fetch_add(1, Ordering::Relaxed);
    }

    // A second look at what a change landing during the check could explain.
    let again: HashSet<i64> = report
        .issues
        .iter()
        .filter(|i| RECHECK.contains(&i.kind))
        .filter_map(|i| i.photo)
        .collect();
    if !again.is_empty() && !report.cancelled {
        *prog.phase.lock() = "second look";
        std::thread::sleep(std::time::Duration::from_secs(3));
        let saved = load_saved(state)?;
        let ctx = Ctx {
            state,
            saved: &saved,
        };
        let folder_of: HashMap<i64, i64> = {
            let c = state.db.get()?;
            let mut st = c.prepare("SELECT id, folder_id FROM photos")?;
            st.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
                .filter_map(|r| r.ok())
                .filter(|(id, _)| again.contains(id))
                .collect()
        };
        let mut per_folder: BTreeMap<i64, HashSet<i64>> = BTreeMap::new();
        for (p, f) in &folder_of {
            per_folder.entry(*f).or_default().insert(*p);
        }
        let mut fresh: Vec<Issue> = Vec::new();
        let quiet = Progress::default();
        for (fid, ids) in &per_folder {
            let row;
            let f = match by_id.get(fid) {
                Some(f) => *f,
                None => {
                    // Moved to a folder made during the check (a reject folder).
                    let c = state.db.get()?;
                    let Some(r) = c
                        .query_row(
                            "SELECT id, path, is_reject, parent_id FROM folders WHERE id = ?1",
                            [fid],
                            |r| {
                                Ok(FolderRow {
                                    id: r.get(0)?,
                                    path: r.get(1)?,
                                    is_reject: r.get::<_, i64>(2)? != 0,
                                    parent: r.get(3)?,
                                })
                            },
                        )
                        .ok()
                    else {
                        continue;
                    };
                    row = r;
                    &row
                }
            };
            fresh.extend(
                check_folder(&ctx, &quiet, f, Some(ids))?
                    .0
                    .into_iter()
                    .filter(|i| RECHECK.contains(&i.kind)),
            );
        }
        let before = report
            .issues
            .iter()
            .filter(|i| RECHECK.contains(&i.kind))
            .count();
        report.issues.retain(|i| !RECHECK.contains(&i.kind));
        report.issues.extend(fresh);
        let after = report
            .issues
            .iter()
            .filter(|i| RECHECK.contains(&i.kind))
            .count();
        if after < before {
            report.notes.push(format!("{} findings cleared on a second look a few seconds later (changes that landed while the check ran).", before - after));
        }
    }
    report.issues.sort_by(|a, b| {
        let r = |k: &str| KINDS.iter().position(|x| x.0 == k).unwrap_or(usize::MAX);
        r(a.kind).cmp(&r(b.kind)).then_with(|| a.path.cmp(&b.path))
    });
    if report.issues.len() > MAX_ISSUES {
        report.dropped = (report.issues.len() - MAX_ISSUES) as u64;
        report.issues.truncate(MAX_ISSUES);
    }
    *prog.phase.lock() = "done";
    Ok(report)
}

// ---------------------------------------------------------------- the running check

#[derive(Default)]
struct Check {
    running: bool,
    started: i64,
    finished: i64,
    progress: Arc<Progress>,
    report: Option<Arc<Report>>,
    error: Option<String>,
}

static CHECK: std::sync::LazyLock<Mutex<Check>> =
    std::sync::LazyLock::new(|| Mutex::new(Check::default()));

pub fn routes() -> Router<Arc<AppState>> {
    Router::new()
        .route("/debug/sidecars", get(status))
        .route("/debug/sidecars/start", post(start))
        .route("/debug/sidecars/stop", post(stop))
        .route("/debug/sidecars/report", get(csv_report))
}

fn debug_on() -> ApiResult<()> {
    if crate::telemetry::on() {
        Ok(())
    } else {
        Err(ApiError(
            StatusCode::NOT_FOUND,
            "debug mode is off (set HYPERFOCAL_DEBUG=true on the container)".into(),
        ))
    }
}

async fn start(State(state): State<Arc<AppState>>) -> ApiResult<Json<Value>> {
    debug_on()?;
    let prog = {
        let mut c = CHECK.lock();
        if c.running {
            return Err(ApiError(
                StatusCode::CONFLICT,
                "the sidecar check is already running".into(),
            ));
        }
        *c = Check {
            running: true,
            started: crate::db::now_ms(),
            ..Default::default()
        };
        c.progress.clone()
    };
    tokio::spawn(async move {
        let mut t = crate::tel_op!("debug.sidecar_check", 3_600_000);
        // ExifTool answers (every write goes through it).
        let et = match tokio::time::timeout(std::time::Duration::from_secs(20), async {
            state.exiftool.lock().await.version().await
        })
        .await
        {
            Ok(Ok(v)) => Ok(v),
            Ok(Err(e)) => Err(format!("{e:#}")),
            Err(_) => Err("no answer in 20 s (busy with a long write, or stuck)".into()),
        };
        let st = state.clone();
        let p = prog.clone();
        let r = tokio::task::spawn_blocking(move || run(&st, &p)).await;
        let mut c = CHECK.lock();
        c.running = false;
        c.finished = crate::db::now_ms();
        match r {
            Ok(Ok(mut rep)) => {
                match et {
                    Ok(v) => rep.notes.push(format!("ExifTool {v} answers.")),
                    Err(e) => rep.issues.insert(
                        0,
                        Issue {
                            kind: "exiftool",
                            path: "exiftool".into(),
                            photo: None,
                            detail: e,
                        },
                    ),
                }
                t.detail(|| {
                    format!(
                        "{} photos, {} sidecars, {} problems",
                        rep.verified.photos,
                        rep.verified.sidecars,
                        rep.errors()
                    )
                });
                c.report = Some(Arc::new(rep));
            }
            Ok(Err(e)) => {
                t.fail();
                c.error = Some(format!("{e:#}"));
            }
            Err(e) => {
                t.fail();
                c.error = Some(format!("the check stopped: {e}"));
            }
        }
    });
    Ok(Json(json!({ "ok": true })))
}

async fn stop() -> ApiResult<Json<Value>> {
    debug_on()?;
    CHECK.lock().progress.cancel.store(true, Ordering::Relaxed);
    Ok(Json(json!({ "ok": true })))
}

fn kinds_json() -> Value {
    KINDS
        .iter()
        .map(|(k, s, l)| json!({ "kind": k, "severity": s, "label": l }))
        .collect()
}

async fn status() -> ApiResult<Json<Value>> {
    debug_on()?;
    let c = CHECK.lock();
    let p = &c.progress;
    let mut out = json!({
        "running": c.running,
        "started": c.started,
        "finished": c.finished,
        "error": c.error,
        "phase": *p.phase.lock(),
        "progress": {
            "folders_done": p.folders_done.load(Ordering::Relaxed), "folders_total": p.folders_total.load(Ordering::Relaxed),
            "photos_done": p.photos_done.load(Ordering::Relaxed), "photos_total": p.photos_total.load(Ordering::Relaxed),
        },
        "kinds": kinds_json(),
    });
    if let Some(r) = &c.report {
        let mut counts: BTreeMap<&str, usize> = BTreeMap::new();
        let mut examples: BTreeMap<&str, Vec<&Issue>> = BTreeMap::new();
        let mut folders: HashMap<String, usize> = HashMap::new();
        for i in &r.issues {
            *counts.entry(i.kind).or_default() += 1;
            let e = examples.entry(i.kind).or_default();
            if e.len() < EXAMPLES {
                e.push(i);
            }
            if severity(i.kind) == "error" {
                let folder = if i.photo.is_some() {
                    i.path
                        .rsplit_once('/')
                        .map(|x| x.0)
                        .unwrap_or("")
                        .to_string()
                } else {
                    i.path.clone()
                };
                *folders.entry(folder).or_default() += 1;
            }
        }
        let mut top: Vec<(String, usize)> = folders.into_iter().collect();
        top.sort_by(|a, b| b.1.cmp(&a.1).then_with(|| a.0.cmp(&b.0)));
        top.truncate(15);
        out["report"] = json!({
            "verified": r.verified,
            "counts": counts,
            "examples": examples,
            "folders": top.into_iter().map(|(p, n)| json!({ "path": p, "n": n })).collect::<Vec<_>>(),
            "notes": r.notes,
            "errors": r.errors(),
            "dropped": r.dropped,
            "cancelled": r.cancelled,
        });
    }
    Ok(Json(out))
}

fn csv_field(s: &str) -> String {
    if s.contains([',', '"', '\n', '\r']) {
        format!("\"{}\"", s.replace('"', "\"\""))
    } else {
        s.to_string()
    }
}

/// Every issue of the last check, one line each.
pub fn csv(r: &Report) -> String {
    let mut o = String::from("severity,kind,path,photo_id,detail\n");
    for i in &r.issues {
        o.push_str(&format!(
            "{},{},{},{},{}\n",
            severity(i.kind),
            i.kind,
            csv_field(&i.path),
            i.photo.map(|p| p.to_string()).unwrap_or_default(),
            csv_field(&i.detail)
        ));
    }
    o
}

async fn csv_report() -> ApiResult<Response> {
    debug_on()?;
    let r = CHECK.lock().report.clone().ok_or_else(|| {
        ApiError(
            StatusCode::NOT_FOUND,
            "no sidecar check has finished yet".into(),
        )
    })?;
    let fmt = time::macros::format_description!("[year][month][day]-[hour][minute]");
    let name = format!(
        "hyperfocal-sidecar-check-{}.csv",
        time::OffsetDateTime::now_utc()
            .format(&fmt)
            .unwrap_or_default()
    );
    Ok((
        [
            (header::CONTENT_TYPE, "text/csv; charset=utf-8".to_string()),
            (
                header::CONTENT_DISPOSITION,
                format!("attachment; filename=\"{name}\""),
            ),
            (header::CACHE_CONTROL, "no-store".to_string()),
        ],
        csv(&r),
    )
        .into_response())
}

/// For the debug summary and report: the last check, in a line, and its CSV.
pub fn last() -> Option<(String, String)> {
    let c = CHECK.lock();
    let r = c.report.as_ref()?;
    let v = &r.verified;
    let mut counts: BTreeMap<&str, usize> = BTreeMap::new();
    for i in &r.issues {
        *counts.entry(i.kind).or_default() += 1;
    }
    let found = if counts.is_empty() {
        "nothing wrong".to_string()
    } else {
        counts
            .iter()
            .map(|(k, n)| format!("{k} {n}"))
            .collect::<Vec<_>>()
            .join(", ")
    };
    let line = format!(
        "{}{}: {} photos, {} sidecars, {} folders; {} ratings, {} picks, {} with keywords, {} located, {} photos with {} names, {} saved values; {found}",
        when(c.finished),
        if r.cancelled { " (stopped early)" } else { "" },
        v.photos,
        v.sidecars,
        v.folders,
        v.rated,
        v.picked,
        v.keywords,
        v.located,
        v.people_photos,
        v.people_names,
        v.saved_values
    );
    Some((line, csv(r)))
}

#[cfg(test)]
mod tests;
