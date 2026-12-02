//! Your own boxes: drawing a face or a pet the detectors missed, adjusting a box, and
//! deleting one.
//!
//! A box you draw is looked at again by the AI engine, on that part of the photo only
//! (closer up, the detectors find faces and animals they missed in the whole photo, two
//! dogs taken for one): when it finds the face or animal there, the new detection takes
//! the detector's box and embedding, so it is matched like any other; when it finds
//! nothing, your box is kept as you drew it (an animal still gets a pet embedding of
//! what is inside it; a face can only be named by hand). An adjusted box gets a new
//! embedding the same way. Drawn boxes are `SRC_DRAWN`, adjusted ones `SRC_MANUAL`: a
//! new analysis of the photo leaves both as they are (see `worker::carry_over`).

use super::api::{Writes, blocking, change, subject_keyword};
use super::engine::pet_quality;
use super::index::{quantize, to_blob};
use super::regions::{Rect, iou};
use super::worker::{self, CROP, FRAME_KIND, covered, rect_of};
use super::{AUTO, CAT, CONFIRMED, DOG, FACE, IGNORED, KIND_DETECTED, SRC_DRAWN, SRC_MANUAL};
use crate::api::{ApiResult, St, bad};
use crate::images::jpeg::{self, Rgb};
use crate::ml::client::{Client, MlError, decode_embedding};
use crate::state::AppState;
use axum::extract::{Path, State};
use axum::routing::{delete, post};
use axum::{Json, Router};
use rusqlite::{OptionalExtension, params};
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::Arc;

pub fn routes() -> Router<Arc<AppState>> {
    Router::new()
        .route("/people/boxes", post(add_box))
        .route("/detection/{id}/box", post(move_box))
        .route("/detection/{id}", delete(delete_box))
}

/// A face or an animal the AI engine found in a part of a photo, in the whole photo's
/// coordinates.
#[derive(Debug, Clone)]
struct Found {
    /// FACE, DOG or CAT.
    kind: i64,
    rect: Rect,
    score: f64,
    quality: f64,
    emb: Option<Vec<i8>>,
}

/// A box from the client: inside the photo and not too small to mean anything.
fn clean_box(b: [f64; 4]) -> Result<Rect, crate::api::ApiError> {
    if b.iter().any(|v| !v.is_finite()) {
        return Err(bad("box: four numbers"));
    }
    let x = b[0].clamp(0.0, 1.0);
    let y = b[1].clamp(0.0, 1.0);
    let w = b[2].min(1.0 - x);
    let h = b[3].min(1.0 - y);
    if w < 0.004 || h < 0.004 {
        return Err(bad("box: too small"));
    }
    Ok(Rect { x, y, w, h })
}

/// `r` grown to `factor` times its size around its centre (and to at least `min` of the
/// image's long side, `aspect` = w / h of the image), kept inside the image.
fn grow(r: Rect, factor: f64, min: f64, aspect: f64) -> Rect {
    let (min_w, min_h) = if aspect >= 1.0 { (min, min * aspect) } else { (min / aspect, min) };
    let w = (r.w * factor).max(min_w).min(1.0);
    let h = (r.h * factor).max(min_h).min(1.0);
    let x = (r.x + r.w / 2.0 - w / 2.0).clamp(0.0, 1.0 - w);
    let y = (r.y + r.h / 2.0 - h / 2.0).clamp(0.0, 1.0 - h);
    Rect { x, y, w, h }
}

/// The pixels of a box of the image, and the box they really cover (whole pixels).
fn cut(img: &Rgb, r: Rect) -> (Rgb, Rect) {
    let (iw, ih) = (img.w as f64, img.h as f64);
    let x0 = ((r.x * iw).floor() as usize).min(img.w.saturating_sub(1));
    let y0 = ((r.y * ih).floor() as usize).min(img.h.saturating_sub(1));
    let x1 = (((r.x + r.w) * iw).ceil() as usize).clamp(x0 + 1, img.w);
    let y1 = (((r.y + r.h) * ih).ceil() as usize).clamp(y0 + 1, img.h);
    let (w, h) = (x1 - x0, y1 - y0);
    let mut px = Vec::with_capacity(w * h * 3);
    for y in y0..y1 {
        px.extend_from_slice(&img.px[(y * img.w + x0) * 3..(y * img.w + x1) * 3]);
    }
    (Rgb { w, h, px }, Rect { x: x0 as f64 / iw, y: y0 as f64 / ih, w: w as f64 / iw, h: h as f64 / ih })
}

/// What the AI engine finds in `region` of the photo (faces and animals), in the photo's
/// coordinates.
fn scan_region(client: &Client, img: &Rgb, region: Rect) -> Result<Vec<Found>, MlError> {
    let (sub, at) = cut(img, region);
    if sub.w < 24 || sub.h < 24 {
        return Ok(Vec::new());
    }
    let data = jpeg::encode(&sub, 92, false).map_err(|e| MlError::Rejected(e.to_string()))?;
    let a = client.analyze(&data)?;
    let place = |b: &[f32; 4]| {
        let r = rect_of(b);
        Rect { x: at.x + r.x * at.w, y: at.y + r.y * at.h, w: r.w * at.w, h: r.h * at.h }
    };
    let emb = |e: &Option<String>| e.as_deref().and_then(|e| decode_embedding(e).ok()).map(|v| quantize(&v));
    let mut out = Vec::new();
    for f in &a.faces {
        out.push(Found { kind: FACE, rect: place(&f.bbox), score: f.score as f64, quality: f.q as f64, emb: emb(&f.emb) });
    }
    for x in &a.animals {
        let kind = if x.species == "cat" { CAT } else { DOG };
        out.push(Found { kind, rect: place(&x.bbox), score: x.score as f64, quality: pet_quality(x.px, x.score) as f64, emb: emb(&x.emb) });
    }
    Ok(out)
}

/// A pet embedding of what is inside a box (`head`: an animal you made out of a face,
/// framed as a face like the worker does), with its quality.
fn embed_animal(client: &Client, img: &Rgb, r: Rect, head: bool) -> Result<Option<(Vec<i8>, f64)>, MlError> {
    let (jpeg, side) = if head {
        match worker::head(img, r) {
            Some(x) => x,
            None => return Ok(None),
        }
    } else {
        let sq = worker::square_around(img, r, 1.06, 0.0);
        let side = sq.w;
        if side < 32 {
            return Ok(None);
        }
        let sq = if side > 448 { jpeg::resize(sq, 448, 448).map_err(|e| MlError::Rejected(e.to_string()))? } else { sq };
        (jpeg::encode(&sq, 92, false).map_err(|e| MlError::Rejected(e.to_string()))?, side)
    };
    let mut embs = client.embed_pets(&[jpeg])?;
    Ok(embs.pop().flatten().map(|v| (quantize(&v), pet_quality(side as f32, 1.0) as f64)))
}

/// The AI engine, when face and pet recognition is on and it can be reached (None: your
/// box is kept as you drew it, without an embedding).
fn engine_client(st: &AppState) -> Option<Client> {
    if !st.cfg.ml.faces_on() {
        return None;
    }
    st.ml.client().ok()
}

/// The photo as it is analysed (upright, the analysis size).
fn photo_image(st: &AppState, photo: i64) -> anyhow::Result<Rgb> {
    match worker::prepare(st, photo) {
        Ok(Some(p)) => Ok(p.img),
        Ok(None) => Err(crate::api::invalid("faces and pets are not looked for in this photo (a reject, or the JPEG of a RAW)")),
        Err(e) => Err(crate::api::invalid(format!("the photo could not be read: {e}"))),
    }
}

fn kind_of(s: &str) -> Option<i64> {
    match s {
        "face" | "person" => Some(FACE),
        "dog" => Some(DOG),
        "cat" => Some(CAT),
        "pet" => Some(0),
        _ => None,
    }
}

#[derive(Deserialize)]
struct AddBody {
    photo: i64,
    #[serde(rename = "box")]
    rect: [f64; 4],
    /// face | dog | cat | pet (a dog or a cat, whichever the engine sees).
    kind: String,
}

/// The best of what the engine found for a box you drew: of the kind you asked for,
/// mostly inside your box (or your box mostly inside it: a head drawn, the whole animal
/// found), and not a detection the photo already has.
fn best_match(found: &[Found], drawn: Rect, face: bool, existing: &[Rect]) -> Option<Found> {
    found
        .iter()
        .filter(|f| (f.kind == FACE) == face)
        .filter(|f| !existing.iter().any(|e| iou(*e, f.rect) >= 0.75))
        .filter_map(|f| {
            let fit = iou(f.rect, drawn).max(covered(f.rect, drawn) * 0.9).max(covered(drawn, f.rect) * 0.7);
            (fit >= 0.45).then_some((f, fit + f.score * 0.05))
        })
        .max_by(|a, b| a.1.total_cmp(&b.1))
        .map(|(f, _)| f.clone())
}

/// Draw a face or an animal: `{photo, box, kind}`. Answers `{id, found, kind}`: `found`
/// when the AI engine recognised it there (the detection then has the engine's box).
async fn add_box(State(state): St, Json(b): Json<AddBody>) -> ApiResult<Json<Value>> {
    let drawn = clean_box(b.rect)?;
    let Some(want) = kind_of(&b.kind) else { return Err(bad("kind: face, dog, cat or pet")) };
    let face = want == FACE;
    let st = state.clone();
    let photo = b.photo;
    let (v, crop) = blocking(move || {
        let img = photo_image(&st, photo)?;
        let aspect = img.w as f64 / img.h.max(1) as f64;
        let existing: Vec<Rect> = {
            let c = st.db.get()?;
            let mut q = c.prepare("SELECT x, y, w, h FROM detections WHERE photo_id = ?1 AND state != ?2 AND (kind = ?3) = ?4")?;
            q.query_map(params![photo, IGNORED, FACE, face], |r| Ok(Rect { x: r.get(0)?, y: r.get(1)?, w: r.get(2)?, h: r.get(3)? }))?.collect::<rusqlite::Result<_>>()?
        };
        // Drawn over a box the photo has: that one is to be adjusted, not doubled.
        if existing.iter().any(|e| iou(*e, drawn) >= 0.7) {
            return Err(crate::api::invalid(if face { "that face has a box already: adjust that one" } else { "that animal has a box already: adjust that one" }));
        }
        // Looked at again closer up: faces with room around them, animals as drawn and a
        // little more.
        let client = engine_client(&st);
        let mut found: Option<Found> = None;
        let mut emb: Option<(Vec<i8>, f64)> = None;
        if let Some(cl) = &client {
            let region = grow(drawn, if face { 1.8 } else { 1.3 }, 0.08, aspect);
            match scan_region(cl, &img, region) {
                Ok(all) => found = best_match(&all, drawn, face, &existing),
                Err(e) => tracing::info!("people: looking again at a box in photo {photo}: {e}"),
            }
            // An animal found too small to embed, or none found: a pet embedding of the box.
            if !face && found.as_ref().is_none_or(|f| f.emb.is_none()) {
                let r = found.as_ref().map_or(drawn, |f| f.rect);
                emb = embed_animal(cl, &img, r, false).unwrap_or_else(|e| {
                    tracing::info!("people: a pet embedding for a box in photo {photo}: {e}");
                    None
                });
            }
        }
        let kind = match (want, &found) {
            (0, Some(f)) => f.kind,
            (0, None) => DOG,
            (k, _) => k,
        };
        let (rect, score, quality, emb) = match &found {
            Some(f) => {
                let (e, q) = match (&f.emb, &emb) {
                    (Some(e), _) => (Some(e.clone()), f.quality),
                    (None, Some((e, q))) => (Some(e.clone()), *q),
                    _ => (None, f.quality.max(0.2)),
                };
                (f.rect, f.score, q, e)
            }
            // Nothing recognised: your box, as good a view as can be told without one.
            None => match &emb {
                Some((e, q)) => (drawn, 1.0, *q, Some(e.clone())),
                None => (drawn, 1.0, 0.5, None),
            },
        };
        let blob = emb.as_ref().map(|e| to_blob(e));
        let crop = worker::crop(&img, rect, kind, CROP).ok();
        let v = change(&st, |tx, eng, w: &mut Writes| {
            let id: i64 = tx.query_row(
                "INSERT INTO detections(photo_id, kind, x, y, w, h, score, quality, emb, subject_id, state, source, created, kind_fixed)
                 VALUES(?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, NULL, ?10, ?11, ?12, ?13) RETURNING id",
                params![photo, kind, rect.x, rect.y, rect.w, rect.h, score, quality, blob, AUTO, SRC_DRAWN, crate::db::now_ms(), KIND_DETECTED],
                |r| r.get(0),
            )?;
            eng.refresh(tx, &[id])?;
            if emb.is_some() {
                let r = eng.assign(tx, &[id])?;
                w.seen.extend(r.photos);
            }
            w.seen.insert(photo);
            w.faces.insert(photo);
            Ok(json!({ "id": id, "found": found.is_some(), "kind": super::kind_name(kind), "box": [rect.x, rect.y, rect.w, rect.h], "matched": emb.is_some() }))
        })?;
        Ok((v, crop))
    })
    .await?;
    if let (Some(id), Some(c)) = (v["id"].as_i64(), crop) {
        state.people.crops.put(&[(id, c)]);
    }
    Ok(Json(v))
}

#[derive(Deserialize)]
struct MoveBody {
    #[serde(rename = "box")]
    rect: [f64; 4],
}

/// Adjust a box: `{box}`. It keeps who it is when confirmed; a suggestion is matched
/// again with the new embedding.
async fn move_box(State(state): St, Path(id): Path<i64>, Json(b): Json<MoveBody>) -> ApiResult<Json<Value>> {
    let rect = clean_box(b.rect)?;
    let st = state.clone();
    let (v, crop) = blocking(move || {
        let row: Option<(i64, i64, i64, i64)> = {
            let c = st.db.get()?;
            c.query_row(&format!("SELECT photo_id, kind, kind_fixed, {FRAME_KIND} FROM detections WHERE id = ?1 AND state != ?2"), params![id, IGNORED], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
            })
            .optional()?
        };
        let Some((photo, kind, fixed, frame)) = row else { return Err(crate::api::missing("detection")) };
        let img = photo_image(&st, photo)?;
        let aspect = img.w as f64 / img.h.max(1) as f64;
        // A new embedding for what the box now holds (none found: the old one stays).
        let mut emb: Option<(Vec<i8>, f64)> = None;
        if let Some(cl) = engine_client(&st) {
            let got = if kind == FACE {
                scan_region(&cl, &img, grow(rect, 1.8, 0.08, aspect)).map(|all| {
                    all.into_iter()
                        .filter(|f| f.kind == FACE && f.emb.is_some())
                        .map(|f| (iou(f.rect, rect).max(covered(f.rect, rect) * 0.8), f))
                        .filter(|(s, _)| *s >= 0.3)
                        .max_by(|a, b| a.0.total_cmp(&b.0))
                        .and_then(|(_, f)| f.emb.map(|e| (e, f.quality)))
                })
            } else {
                embed_animal(&cl, &img, rect, fixed != KIND_DETECTED)
            };
            match got {
                Ok(e) => emb = e,
                Err(e) => tracing::info!("people: a new embedding for detection {id}: {e}"),
            }
        }
        let crop = worker::crop(&img, rect, frame, CROP).ok();
        let v = change(&st, |tx, eng, w: &mut Writes| {
            let (state_now, subject): (i64, Option<i64>) =
                tx.query_row("SELECT state, subject_id FROM detections WHERE id = ?1", [id], |r| Ok((r.get(0)?, r.get(1)?))).optional()?.ok_or_else(|| crate::api::missing("detection"))?;
            tx.execute(
                "UPDATE detections SET x = ?2, y = ?3, w = ?4, h = ?5, source = CASE WHEN source = ?9 THEN source ELSE ?6 END,
                    emb = COALESCE(?7, emb), quality = COALESCE(?8, quality) WHERE id = ?1",
                params![id, rect.x, rect.y, rect.w, rect.h, SRC_MANUAL, emb.as_ref().map(|e| to_blob(&e.0)), emb.as_ref().map(|e| e.1), SRC_DRAWN],
            )?;
            // A suggestion made from the old box is made again from the new one.
            let again = state_now == AUTO && emb.is_some();
            if again {
                tx.execute("UPDATE detections SET subject_id = NULL, sim = NULL WHERE id = ?1", [id])?;
            }
            eng.refresh(tx, &[id])?;
            if again {
                let r = eng.assign(tx, &[id])?;
                w.seen.extend(r.photos);
            }
            // A confirmed one's region in the sidecar moves with it.
            if state_now == CONFIRMED && subject.is_some() {
                w.photo(photo);
            }
            w.seen.insert(photo);
            w.faces.insert(photo);
            Ok(json!({ "id": id, "box": [rect.x, rect.y, rect.w, rect.h], "embedded": emb.is_some() }))
        })?;
        Ok((v, crop))
    })
    .await?;
    if let Some(c) = crop {
        state.people.crops.put(&[(id, c)]);
    }
    Ok(Json(v))
}

/// Delete a box. One you drew goes for good; one the detector found (adjusted or not)
/// is marked "not a face" (not a dog or cat), so it does not come back when the photo
/// is analysed again (answered as `ignored`, for an undo).
async fn delete_box(State(state): St, Path(id): Path<i64>) -> ApiResult<Json<Value>> {
    let st = state.clone();
    let v = blocking(move || {
        change(&st, |tx, eng, w| {
            let row: Option<(i64, i64, Option<i64>, i64)> = tx
                .query_row("SELECT photo_id, state, subject_id, source FROM detections WHERE id = ?1", [id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))
                .optional()?;
            let Some((photo, dstate, subject, source)) = row else { return Err(crate::api::missing("detection")) };
            if dstate == CONFIRMED
                && let Some(s) = subject
                && let Some(kw) = subject_keyword(tx, s)?
            {
                w.drop_kw(photo, kw);
            } else {
                w.photo(photo);
            }
            let deleted = source == SRC_DRAWN;
            if deleted {
                tx.execute("DELETE FROM detections WHERE id = ?1", [id])?;
            } else if dstate != IGNORED {
                tx.execute("UPDATE detections SET subject_id = NULL, state = ?2, sim = NULL WHERE id = ?1", params![id, IGNORED])?;
            }
            eng.refresh(tx, &[id])?;
            w.seen.insert(photo);
            w.faces.insert(photo);
            Ok(json!({ "deleted": deleted, "ignored": if deleted { vec![] } else { vec![id] } }))
        })
    })
    .await?;
    if v["deleted"].as_bool() == Some(true) {
        state.people.crops.delete(&[id]);
    }
    Ok(Json(v))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn r(x: f64, y: f64, w: f64, h: f64) -> Rect {
        Rect { x, y, w, h }
    }

    fn f(kind: i64, rect: Rect, score: f64) -> Found {
        Found { kind, rect, score, quality: 0.5, emb: None }
    }

    async fn call(app: &Router, method: &str, uri: &str, body: Option<Value>) -> (axum::http::StatusCode, Value) {
        use tower::ServiceExt;
        let req = axum::http::Request::builder().method(method).uri(uri).header("content-type", "application/json");
        let req = req.body(axum::body::Body::from(body.map(|b| b.to_string()).unwrap_or_default())).unwrap();
        let resp = app.clone().oneshot(req).await.unwrap();
        let status = resp.status();
        let bytes = axum::body::to_bytes(resp.into_body(), usize::MAX).await.unwrap();
        (status, serde_json::from_slice(&bytes).unwrap_or(Value::Null))
    }

    /// Drawing, adjusting and deleting boxes, and a profile photo, through the real
    /// router (the AI engine off: your boxes are kept as drawn).
    #[tokio::test]
    async fn draw_adjust_delete_and_profile_photo() {
        use axum::http::StatusCode;
        let tmp = tempfile::tempdir().unwrap();
        std::fs::create_dir_all(tmp.path().join("photos")).unwrap();
        let img = Rgb { w: 400, h: 300, px: (0..400 * 300 * 3).map(|i| (i % 251) as u8).collect() };
        let data = jpeg::encode(&img, 90, false).unwrap();
        std::fs::write(tmp.path().join("photos/a.jpg"), &data).unwrap();
        let mut cfg = crate::config::Config::for_tests(tmp.path());
        cfg.readonly = true;
        let state = crate::build_state(cfg).await.unwrap();
        let detected = {
            let c = state.db.get().unwrap();
            c.execute("INSERT INTO folders(id, parent_id, path, name, scanned_at) VALUES(1, NULL, '', 'Library', 1)", []).unwrap();
            let rec = crate::model::PhotoRec {
                folder_id: 1,
                name: "a.jpg".into(),
                stem: "a".into(),
                ext: "jpg".into(),
                kind: crate::model::Kind::Jpeg as i32,
                size: data.len() as i64,
                orientation: 1,
                ..Default::default()
            };
            crate::repo::upsert(&c, &rec).unwrap();
            crate::repo::refresh_folder(&c, 1).unwrap();
            c.query_row("INSERT INTO detections(photo_id, kind, x, y, w, h, score, quality, state, created) VALUES(1, 2, 0.1, 0.4, 0.8, 0.55, 0.9, 0.9, 0, 0) RETURNING id", [], |r| {
                r.get::<_, i64>(0)
            })
            .unwrap()
        };
        let app = crate::api::router(state.clone());

        // A dog the detector missed beside the first one.
        let (st, v) = call(&app, "POST", "/api/people/boxes", Some(json!({"photo": 1, "box": [0.55, 0.35, 0.4, 0.6], "kind": "dog"}))).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        assert_eq!((v["found"].as_bool(), v["kind"].as_str()), (Some(false), Some("dog")));
        let id = v["id"].as_i64().unwrap();
        let (_, p) = call(&app, "GET", "/api/photo/1/people", None).await;
        let d = p["detections"].as_array().unwrap().iter().find(|d| d["id"] == id).unwrap().clone();
        assert_eq!((d["src"].as_i64(), d["kind"].as_str()), (Some(SRC_DRAWN), Some("dog")));
        let (st, _) = call(&app, "GET", &format!("/api/detection/{id}/crop"), None).await;
        assert_eq!(st, StatusCode::OK);
        // A face the detector missed, too; a box outside the photo is cut to it; a box of
        // nothing is refused, and so is a kind that is not one.
        let (st, v) = call(&app, "POST", "/api/people/boxes", Some(json!({"photo": 1, "box": [0.9, 0.0, 0.3, 0.2], "kind": "face"}))).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        assert!((v["box"][2].as_f64().unwrap() - 0.1).abs() < 1e-9);
        assert_eq!(call(&app, "POST", "/api/people/boxes", Some(json!({"photo": 1, "box": [0.5, 0.5, 0.0, 0.1], "kind": "face"}))).await.0, StatusCode::BAD_REQUEST);
        assert_eq!(call(&app, "POST", "/api/people/boxes", Some(json!({"photo": 1, "box": [0.5, 0.5, 0.1, 0.1], "kind": "horse"}))).await.0, StatusCode::BAD_REQUEST);

        // The detector's box over both dogs, made the left one's: yours from now on.
        let (st, v) = call(&app, "POST", &format!("/api/detection/{detected}/box"), Some(json!({"box": [0.05, 0.4, 0.45, 0.55]}))).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        let (x, w, src): (f64, f64, i64) = state.db.get().unwrap().query_row("SELECT x, w, source FROM detections WHERE id = ?1", [detected], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?))).unwrap();
        assert_eq!((x, w, src), (0.05, 0.45, SRC_MANUAL));

        // Named, and picked as the profile photo; then the best one again.
        let (st, a) = call(&app, "POST", "/api/people/assign", Some(json!({"ids": [id], "name": "Aria"}))).await;
        assert_eq!(st, StatusCode::OK, "{a}");
        let aria = a["subject"].as_i64().unwrap();
        let (_, s) = call(&app, "GET", &format!("/api/people/{aria}"), None).await;
        assert!(s["cover"]["chosen"].is_null(), "{s}");
        let (st, e) = call(&app, "POST", &format!("/api/people/{aria}"), Some(json!({"cover": detected}))).await;
        assert_eq!(st, StatusCode::UNPROCESSABLE_ENTITY, "not one of hers: {e}");
        let (st, _) = call(&app, "POST", &format!("/api/people/{aria}"), Some(json!({"cover": id}))).await;
        assert_eq!(st, StatusCode::OK);
        let (_, s) = call(&app, "GET", &format!("/api/people/{aria}"), None).await;
        assert_eq!((s["cover"]["id"].as_i64(), s["cover"]["chosen"].as_bool()), (Some(id), Some(true)));
        let (_, list) = call(&app, "GET", "/api/people?kind=pet", None).await;
        assert_eq!(list["subjects"][0]["cover"]["chosen"], true);
        let (st, _) = call(&app, "POST", &format!("/api/people/{aria}"), Some(json!({"cover": null}))).await;
        assert_eq!(st, StatusCode::OK);
        let (_, s) = call(&app, "GET", &format!("/api/people/{aria}"), None).await;
        assert!(s["cover"]["chosen"].is_null() && s["cover"]["id"] == id, "{s}");
        // Renaming leaves the profile photo alone.
        call(&app, "POST", &format!("/api/people/{aria}"), Some(json!({"cover": id}))).await;
        call(&app, "POST", &format!("/api/people/{aria}"), Some(json!({"name": "Aria B"}))).await;
        let (_, s) = call(&app, "GET", &format!("/api/people/{aria}"), None).await;
        assert_eq!(s["cover"]["chosen"], true);

        // Deleted: the box you drew goes for good (and Aria with it); the detector's is
        // marked "not a dog or cat", so it stays gone.
        let (st, v) = call(&app, "DELETE", &format!("/api/detection/{id}"), None).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        assert_eq!(v["deleted"], true);
        let n: i64 = state.db.get().unwrap().query_row("SELECT count(*) FROM detections WHERE id = ?1", [id], |r| r.get(0)).unwrap();
        assert_eq!(n, 0);
        let (st, v) = call(&app, "DELETE", &format!("/api/detection/{detected}"), None).await;
        assert_eq!(st, StatusCode::OK, "{v}");
        assert_eq!((v["deleted"].as_bool(), v["ignored"].clone()), (Some(false), json!([detected])));
        let (_, p) = call(&app, "GET", "/api/photo/1/people", None).await;
        assert_eq!(p["ignored_list"][0]["id"], detected);
        assert_eq!(call(&app, "DELETE", &format!("/api/detection/{id}"), None).await.0, StatusCode::NOT_FOUND);
    }

    #[test]
    fn grow_stays_inside() {
        let g = grow(r(0.9, 0.9, 0.1, 0.1), 2.0, 0.0, 1.5);
        assert!(g.x >= 0.0 && g.y >= 0.0 && g.x + g.w <= 1.0 + 1e-12 && g.y + g.h <= 1.0 + 1e-12);
        assert!((g.w - 0.2).abs() < 1e-9);
        // At least `min` of the long side: a tiny box on a landscape photo grows to a
        // square region.
        let g = grow(r(0.5, 0.5, 0.001, 0.001), 1.0, 0.1, 1.5);
        assert!((g.w - 0.1).abs() < 1e-9 && (g.h - 0.15).abs() < 1e-9);
    }

    #[test]
    fn cut_maps_back() {
        let img = Rgb { w: 200, h: 100, px: vec![0; 200 * 100 * 3] };
        let (sub, at) = cut(&img, r(0.25, 0.5, 0.5, 0.5));
        assert_eq!((sub.w, sub.h), (100, 50));
        assert_eq!(sub.px.len(), 100 * 50 * 3);
        assert!((at.x - 0.25).abs() < 1e-9 && (at.y - 0.5).abs() < 1e-9);
    }

    #[test]
    fn the_second_dog_is_found_beside_the_first() {
        // One box over two dogs (the detector's), and you draw the right-hand one: the
        // engine, closer up, finds both; the one in your box is taken.
        let existing = [r(0.12, 0.38, 0.82, 0.62)];
        let drawn = r(0.5, 0.36, 0.45, 0.6);
        let all = [f(DOG, r(0.15, 0.42, 0.35, 0.4), 0.9), f(DOG, r(0.48, 0.35, 0.47, 0.62), 0.85), f(FACE, r(0.6, 0.45, 0.1, 0.1), 0.9)];
        let m = best_match(&all, drawn, false, &existing).unwrap();
        assert_eq!(m.rect, all[1].rect);
        // Asked for a face: the face.
        assert_eq!(best_match(&all, drawn, true, &[]).unwrap().kind, FACE);
        // The detection the photo already has is not found "again".
        assert!(best_match(&[f(DOG, existing[0], 0.9)], existing[0], false, &existing).is_none());
        // A head drawn: the whole animal around it.
        assert_eq!(best_match(&all[1..2], r(0.55, 0.36, 0.2, 0.2), false, &[]).unwrap().rect, all[1].rect);
        // Something elsewhere is not it.
        assert!(best_match(&all[..1], drawn, false, &[]).is_none());
    }
}
