//! The sidecar check against a scratch library: clean after real writes, then each kind
//! of damage it exists to find. Needs `exiftool` on PATH (CI installs it); skipped
//! without it.

use super::*;
use crate::config::Config;
use crate::ops::{self, Patch};
use crate::scan;

fn exiftool_available() -> bool {
    std::process::Command::new("exiftool")
        .arg("-ver")
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}

fn write_bytes(path: &Path, len: usize, seed: u32) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let mut x = seed.wrapping_mul(2_654_435_761).wrapping_add(1);
    let data: Vec<u8> = (0..len)
        .map(|_| {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            (x >> 24) as u8
        })
        .collect();
    std::fs::write(path, data).unwrap();
}

fn scan_all(state: &Arc<AppState>) {
    assert!(scan::sync_tree(state).unwrap());
    let ids: Vec<i64> = {
        let c = state.db.get().unwrap();
        let mut st = c.prepare("SELECT id FROM folders ORDER BY path").unwrap();
        st.query_map([], |r| r.get(0))
            .unwrap()
            .map(|r| r.unwrap())
            .collect()
    };
    for id in ids {
        scan::scan_folder(state, id, true).unwrap();
    }
}

fn photo_id(state: &AppState, folder: &str, name: &str) -> i64 {
    let c = state.db.get().unwrap();
    c.query_row("SELECT p.id FROM photos p JOIN folders f ON f.id = p.folder_id WHERE f.path = ?1 AND p.name = ?2", [folder, name], |r| r.get(0))
        .unwrap()
}

async fn check(state: &Arc<AppState>) -> Report {
    let st = state.clone();
    tokio::task::spawn_blocking(move || run(&st, &Progress::default()))
        .await
        .unwrap()
        .unwrap()
}

fn kinds_of(r: &Report, photo: i64) -> Vec<&'static str> {
    let mut k: Vec<_> = r
        .issues
        .iter()
        .filter(|i| i.photo == Some(photo))
        .map(|i| i.kind)
        .collect();
    k.sort();
    k
}

fn dump(r: &Report) -> String {
    r.issues
        .iter()
        .map(|i| format!("{} {} {}", i.kind, i.path, i.detail))
        .collect::<Vec<_>>()
        .join("\n")
}

const EXCIRE: &str = r#"<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
<rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="2" xmp:CreatorTool="Excire Foto"/>
</rdf:RDF></x:xmpmeta>"#;

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn finds_what_is_not_saved() {
    if !exiftool_available() {
        eprintln!("skipping: exiftool is not installed");
        return;
    }
    let tmp = tempfile::tempdir().unwrap();
    let lib = tmp.path().join("photos");
    write_bytes(&lib.join("2024/Trip/IMG_0001.CR2"), 50_000, 1);
    write_bytes(&lib.join("2024/Trip/IMG_0002.CR3"), 50_000, 2);
    std::fs::write(lib.join("2024/Trip/IMG_0002.xmp"), EXCIRE).unwrap();
    write_bytes(&lib.join("2024/Trip/R0000001.DNG"), 50_000, 3);
    write_bytes(&lib.join("2023/Other/IMG_9998.CR3"), 50_000, 4);
    write_bytes(&lib.join("2023/Other/IMG_9999.CR3"), 50_000, 5);

    let state = crate::build_state(Config::for_tests(tmp.path()))
        .await
        .unwrap();
    {
        let st = state.clone();
        tokio::task::spawn_blocking(move || scan_all(&st))
            .await
            .unwrap();
    }
    let p1 = photo_id(&state, "2024/Trip", "IMG_0001.CR2");
    let p2 = photo_id(&state, "2024/Trip", "IMG_0002.CR3");
    let p3 = photo_id(&state, "2024/Trip", "R0000001.DNG");
    let p8 = photo_id(&state, "2023/Other", "IMG_9998.CR3");
    let p9 = photo_id(&state, "2023/Other", "IMG_9999.CR3");

    // Real writes: rating, pick, label, keyword, location on three photos, a culling-only
    // change (the quick path) on one of them.
    let patch: Patch = serde_json::from_value(json!({
        "rating": 5, "label": "Red", "pick": 1, "keywords_add": ["Places|Portugal|Lisbon"],
        "gps": {"lat": 38.7223, "lon": -9.1393}, "city": "Lisbon", "country": "Portugal"
    }))
    .unwrap();
    let r = ops::apply_meta(&state, &[p1, p2, p3], &patch, None)
        .await
        .unwrap();
    assert!(r.failed.is_empty(), "{:?}", r.failed);
    let quick: Patch = serde_json::from_value(json!({ "rating": 4 })).unwrap();
    assert!(
        ops::apply_meta(&state, &[p3], &quick, None)
            .await
            .unwrap()
            .failed
            .is_empty()
    );

    // 1. Everything saved: nothing to report, and the values are counted.
    let rep = check(&state).await;
    assert!(rep.issues.is_empty(), "{}", dump(&rep));
    assert_eq!(rep.verified.photos, 5);
    assert_eq!(rep.verified.sidecars, 3);
    assert_eq!(rep.verified.rated, 3);
    assert_eq!(rep.verified.picked, 3);
    assert_eq!(rep.verified.located, 3);
    assert!(rep.verified.saved_values >= 3 * 8, "{:?}", rep.verified);

    // 2. A confirmed, named face that is not in the sidecar.
    {
        let c = state.db.get().unwrap();
        c.execute(
            "INSERT INTO subjects(kind, name, created, updated) VALUES(1, 'Ann', 0, 0)",
            [],
        )
        .unwrap();
        let s = c.last_insert_rowid();
        c.execute(
            "INSERT INTO detections(photo_id, kind, x, y, w, h, score, quality, subject_id, state, source, created) VALUES(?1, 1, 0.2, 0.2, 0.1, 0.1, 0.9, 0.9, ?2, 1, 0, 0)",
            rusqlite::params![p3, s],
        )
        .unwrap();
    }
    // 3. Another app rates IMG_0002 later: changed, not lost.
    std::thread::sleep(std::time::Duration::from_millis(20));
    let x2 = std::fs::read_to_string(lib.join("2024/Trip/IMG_0002.xmp")).unwrap();
    assert!(
        x2.contains("Rating=\"5\"") || x2.contains("<xmp:Rating>5<"),
        "{x2}"
    );
    std::fs::write(
        lib.join("2024/Trip/IMG_0002.xmp"),
        x2.replace("Rating=\"5\"", "Rating=\"1\"")
            .replace("<xmp:Rating>5<", "<xmp:Rating>1<"),
    )
    .unwrap();
    // 4. R0000001's sidecar replaced by an old copy (a restore, a sync tool): lost.
    let old = lib.join("2024/Trip/R0000001.xmp");
    std::fs::write(&old, EXCIRE).unwrap();
    std::fs::File::options()
        .write(true)
        .open(&old)
        .unwrap()
        .set_modified(std::time::SystemTime::now() - std::time::Duration::from_secs(86_400))
        .unwrap();
    // 5. IMG_0001's sidecar deleted.
    std::fs::remove_file(lib.join("2024/Trip/IMG_0001.xmp")).unwrap();
    // 6. Something that is not XMP where IMG_9998's sidecar goes.
    std::fs::write(lib.join("2023/Other/IMG_9998.xmp"), b"\0\0garbage").unwrap();
    // 7. The index says a rating no file has.
    state
        .db
        .get()
        .unwrap()
        .execute("UPDATE photos SET rating = 3 WHERE id = ?1", [p9])
        .unwrap();

    let rep = check(&state).await;
    let d = dump(&rep);
    assert_eq!(
        kinds_of(&rep, p1),
        vec!["no_sidecar_after_write", "not_rescanned", "sidecar_missing"],
        "{d}"
    );
    assert!(kinds_of(&rep, p2).contains(&"changed_elsewhere"), "{d}");
    assert!(!kinds_of(&rep, p2).contains(&"write_lost"), "{d}");
    let k3 = kinds_of(&rep, p3);
    assert!(
        k3.contains(&"write_lost") && k3.contains(&"people_unsaved"),
        "{d}"
    );
    assert!(
        rep.issues.iter().any(|i| i.photo == Some(p3)
            && i.kind == "write_lost"
            && i.detail.contains("rating: saved 4")),
        "{d}"
    );
    assert!(
        rep.issues.iter().any(|i| i.photo == Some(p3)
            && i.kind == "people_unsaved"
            && i.detail.contains("People|Ann")),
        "{d}"
    );
    assert_eq!(kinds_of(&rep, p8), vec!["sidecar_invalid"], "{d}");
    assert_eq!(kinds_of(&rep, p9), vec!["index_differs"], "{d}");
    assert!(
        rep.issues
            .iter()
            .any(|i| i.photo == Some(p9) && i.detail.contains("rating: app shows 3, files say 0")),
        "{d}"
    );
    assert!(rep.errors() >= 6, "{d}");
    // The CSV has a line per issue.
    assert_eq!(csv(&rep).lines().count(), rep.issues.len() + 1);

    // 8. Permissions (only meaningful when not root: root writes through mode bits).
    if euid() != 0 {
        use std::os::unix::fs::PermissionsExt;
        let sc = lib.join("2024/Trip/IMG_0002.xmp");
        std::fs::set_permissions(&sc, std::fs::Permissions::from_mode(0o444)).unwrap();
        std::fs::set_permissions(
            lib.join("2023/Other"),
            std::fs::Permissions::from_mode(0o555),
        )
        .unwrap();
        let rep = check(&state).await;
        std::fs::set_permissions(
            lib.join("2023/Other"),
            std::fs::Permissions::from_mode(0o755),
        )
        .unwrap();
        let d = dump(&rep);
        assert!(kinds_of(&rep, p2).contains(&"sidecar_not_writable"), "{d}");
        assert!(
            rep.issues
                .iter()
                .any(|i| i.kind == "folder_not_writable" && i.path == "2023/Other"),
            "{d}"
        );
    }
}

#[test]
fn values_compare_loosely_where_exiftool_rewrites_them() {
    assert_eq!(norm("title", &json!("  x ")), norm("title", &json!("x")));
    assert_eq!(norm("title", &json!("")), Value::Null);
    assert_eq!(
        norm("keywords", &json!(["B", "a"])),
        norm("keywords", &json!(["A", "b", "a"]))
    );
    assert_eq!(norm("keywords", &json!([])), Value::Null);
    assert_eq!(
        norm(
            "gps",
            &json!({"lat": 38.722300001, "lon": -9.1393, "alt": 12.0})
        ),
        norm("gps", &json!({"lat": 38.7223, "lon": -9.1393, "alt": null}))
    );
    assert_ne!(
        norm("gps", &json!({"lat": 38.7223, "lon": -9.1393})),
        norm("gps", &json!({"lat": 38.7323, "lon": -9.1393}))
    );
    assert_eq!(norm("rating", &json!(0)), Value::Null);
    assert_eq!(norm("orientation", &json!(1)), Value::Null);
    assert_ne!(norm("rating", &json!(-1)), Value::Null);
}

#[test]
fn access_reports_the_reason() {
    let t = tempfile::tempdir().unwrap();
    assert!(access(t.path(), libc::W_OK | libc::X_OK).is_ok());
    assert!(
        access(&t.path().join("nope"), libc::W_OK)
            .unwrap_err()
            .contains("No such file")
    );
    assert!(owner_of(t.path()).starts_with("owner "));
}
