//! Entry points for fuzzing (`server/fuzz`, cargo-fuzz): each runs the parsers of one
//! kind of untrusted input over arbitrary bytes. Errors are fine; a panic, a hang or an
//! unbounded allocation is a bug. The smoke test below runs every entry point over
//! mutated copies of the test fixtures on stable Rust, as part of `cargo test`.

use std::io::{BufReader, Cursor};
use xxhash_rust::xxh3::Xxh3;

/// HEIF/HEIC metadata (EXIF, XMP, size, rotation) and the image items the integrity
/// monitor hashes.
pub fn heif(data: &[u8]) {
    let len = data.len() as u64;
    let _ = crate::meta::heif::read_from(&mut Cursor::new(data), len);
    let _ = crate::meta::heif::image_parts(&mut Cursor::new(data), len, &mut |_| {});
}

/// An XMP packet (a sidecar or one embedded in a photo), and the value parsers it uses.
pub fn xmp(data: &[u8]) {
    let x = crate::meta::xmp::Xmp::parse(data);
    let _ = x.is_empty();
    let s = String::from_utf8_lossy(data);
    let _ = crate::meta::xmp::parse_coord(&s);
    let _ = crate::meta::xmp::label_color(&s);
}

/// JPEG headers (EXIF, XMP, size) and the image data the integrity monitor hashes.
pub fn jpeg(data: &[u8]) {
    let _ = crate::meta::read_jpeg_headers(&mut Cursor::new(data));
    let _ = crate::integrity::jpeg_image(data, &mut Xxh3::new());
}

/// TIFF/DNG main-image data (strips and tiles) and Canon CR3 white levels.
pub fn tiff(data: &[u8]) {
    let _ = crate::integrity::tiff_parts(&mut Cursor::new(data), data.len() as u64, &mut Xxh3::new());
    let _ = crate::images::canon::white_levels(data);
}

/// The native helper's output: the framing and every response decoder.
pub fn helper(data: &[u8]) {
    if let Ok(f) = crate::native::frames::Frames::parse(data) {
        for tag in [b"INFO", b"DATA", b"RGB8", b"XMP "] {
            let _ = f.get(tag);
        }
    }
    let _ = crate::native::frames::u16s(data);
    let _ = crate::native::parse_heic(data);
    let _ = crate::native::parse_libraw_meta(data);
    let _ = crate::native::parse_libraw_preview(data);
    let _ = crate::native::parse_libraw_raw(data);
}

/// GPS tracks (GPX, KML, TCX, NMEA, phone location history) and their time stamps.
pub fn track(data: &[u8]) {
    let _ = crate::tracks::parse(BufReader::new(data));
    let s = String::from_utf8_lossy(data);
    let _ = crate::tracks::parse_time(&s);
    let _ = crate::tracks::zone_of(&s);
}

/// EXIF as photos carry it: raw (from the TIFF header on, as HEIF files and FlashRaw
/// hand it over), and inside JPEG, HEIF, TIFF and PNG files, read into a photo's metadata
/// the way the scanner and the write path read it (dates, GPS, camera names).
pub fn exif(data: &[u8]) {
    let _ = crate::meta::exif_meta(data);
    let _ = crate::meta::jpeg_meta(&mut Cursor::new(data));
    let _ = crate::meta::container_meta(&mut Cursor::new(data));
    if let Ok(h) = crate::meta::heif::read_from(&mut Cursor::new(data), data.len() as u64) {
        let _ = crate::meta::heif_meta(h);
    }
}

thread_local! {
    /// A panic now is one the server catches (see `tolerating_panics`).
    static TOLERATED: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Runs `f`, where the server itself catches panics (`images::raw::catch`, around the
/// RAW decoder, a library of its own): libFuzzer's panic hook, which aborts at once, lets
/// those pass. Hangs, aborts, overflows and memory errors are still found there.
fn tolerating_panics<T>(f: impl FnOnce() -> T) -> T {
    static HOOK: std::sync::Once = std::sync::Once::new();
    HOOK.call_once(|| {
        let next = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            if !TOLERATED.with(|t| t.get()) {
                next(info);
            }
        }));
    });
    TOLERATED.with(|t| t.set(true));
    let r = f();
    TOLERATED.with(|t| t.set(false));
    r
}

/// RAW files as FlashRaw opens them in the server: their metadata as the index takes it,
/// and the embedded JPEGs the viewer and the thumbnails use.
pub fn raw(data: &[u8]) {
    let previews = tolerating_panics(|| {
        crate::images::raw::catch(|| -> Result<Vec<Vec<u8>>, String> {
            let raw = flashraw::FlashRaw::open_with(data, crate::images::raw::limits()).map_err(|e| e.to_string())?;
            let _ = crate::meta::flashraw_meta(&raw);
            let mut out = Vec::new();
            for p in raw.previews().iter().filter(|p| p.encoding == flashraw::PreviewEncoding::Jpeg).take(4) {
                if let Ok(b) = raw.preview_bytes(p) {
                    out.push(b.to_vec());
                }
            }
            Ok(out)
        })
    });
    // Hyperfocal's own handling of the previews it got.
    for p in previews.unwrap_or_default() {
        let _ = crate::images::jpeg::strip_exif(&p);
        let _ = crate::meta::read_jpeg_headers(&mut Cursor::new(&p));
    }
    let _ = crate::images::canon::white_levels(data);
}

/// File names, as a folder lists them (a line each; lines starting with `>` are in the
/// partner folders: the reject folder or its home): which photo owns which sidecar, which
/// files move together on a reject, and the keyword paths of the same text. The rules
/// must hold for any names, or one photo's edits could land in another's sidecar.
pub fn names(data: &[u8]) {
    let text = String::from_utf8_lossy(data);
    let mut local = Vec::new();
    let mut partners = Vec::new();
    for l in text.lines().take(64) {
        let l = l.trim_end_matches('\r');
        if l.is_empty() || l.contains('/') || l.starts_with('.') {
            continue;
        }
        match l.strip_prefix('>') {
            Some(p) if !p.is_empty() && !p.starts_with('.') => partners.push(p.to_string()),
            Some(_) => {}
            None => local.push(l.to_string()),
        }
    }
    let listing = crate::sets::Listing::new(local.clone(), partners.clone());
    let plan = crate::sets::Plan::new(&listing);
    // Which file a name is: on a disk that ignores case (a folder never lists two names
    // that differ only in case there), any case; on one that does not, exactly.
    let ignores_case = {
        let mut seen = std::collections::HashSet::new();
        local.iter().all(|n| seen.insert(n.to_lowercase()))
    };
    let file = |n: &str| if ignores_case { n.to_lowercase() } else { n.to_string() };
    let mut owners: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    let mut movers: std::collections::HashMap<String, String> = std::collections::HashMap::new();
    for name in &local {
        let _ = crate::model::split_name(name);
        let _ = crate::model::taken_to_secs(name);
        let role = plan.role(name);
        if let Ok(set) = plan.move_set(name) {
            assert!(set.contains(name), "{name} does not move with itself: {set:?}");
            for f in &set {
                assert!(local.contains(f), "{name} would move {f}, which is not in the folder");
                // A file moves with one photo only.
                if let Some(other) = movers.insert(f.clone(), name.clone()) {
                    assert!(other == *name, "{f} would move with {other} and with {name}");
                }
            }
        }
        if let Some(r) = plan.read_sidecar(name) {
            assert!(local.contains(&r), "{name} reads {r}, which is not in the folder");
        }
        if let Ok(w) = plan.write_sidecar(name) {
            assert!(!w.contains('/') && w.to_lowercase().ends_with(".xmp"), "{name} would write {w:?}");
            assert!(!matches!(role, Some(crate::sets::Role::Paired { .. })), "the JPEG half {name} would get a sidecar");
            // Two photos never share a sidecar.
            if let Some(other) = owners.insert(file(&w), name.clone()) {
                assert!(other == *name, "{other} and {name} would both write {w} (folder: {local:?}, partners: {partners:?})");
            }
        }
        let _ = plan.standard_rename(name);
    }
    let _ = plan.standard_renames();
    // The same text as keywords: a photo's lists, a move of one of its nodes, the tree.
    let lines: Vec<String> = text.lines().take(32).map(str::to_string).collect();
    let (subj, hier): (Vec<String>, Vec<String>) = lines.iter().cloned().partition(|l| !l.contains('|'));
    let _ = crate::keywords::nodes(&subj, &hier);
    if let Some(first) = lines.first() {
        let from = crate::keywords::split(first);
        let to = lines.get(1).map(|l| crate::keywords::split(l));
        if crate::keywords::check_move(&from, to.as_deref()).is_ok() {
            let _ = crate::keywords::apply_move(&subj, &hier, &from, to.as_deref());
        }
        let _ = crate::keywords::has_node(&subj, &hier, &from);
    }
    let _ = crate::keywords::tree(std::iter::once((subj.as_slice(), hier.as_slice())));
}

/// The photo list's query string, as the browser sends it (`/api/photos?…`): filters,
/// search text, sort, map bounds. It is turned into SQL and run against an index with a
/// few photos: whatever the query, the SQL must be valid (no FTS5 syntax error, no
/// unbound or too many values) and the list must agree with its count.
pub fn query(data: &[u8]) {
    use std::fmt::Write;
    // Bytes a URL may not hold as they are go percent-encoded: they arrive decoded.
    let mut q = String::with_capacity(data.len() * 2);
    for &b in data.iter().take(8192) {
        if b.is_ascii_alphanumeric() || b"-._~!$&'()*+,;=:@/?%".contains(&b) {
            q.push(b as char);
        } else {
            let _ = write!(q, "%{b:02X}");
        }
    }
    let c = list_index().get().expect("index connection");
    if let Err(e) = crate::api::run_list_query(&c, &q) {
        panic!("the photo list failed for ?{q}: {e:#}");
    }
}

/// The index the list queries of `query` run against: the real schema, with photos in
/// three folders (one a reject folder), keywords, labels, ratings and places.
fn list_index() -> &'static crate::db::Pool {
    static DB: std::sync::OnceLock<crate::db::Pool> = std::sync::OnceLock::new();
    DB.get_or_init(|| {
        let dir = std::env::temp_dir().join(format!("hyperfocal-fuzz-{}", std::process::id()));
        std::fs::create_dir_all(&dir).expect("temp dir");
        let path = dir.join("index.db");
        let _ = std::fs::remove_file(&path);
        let pool = crate::db::open(&path).expect("index");
        let c = pool.get().expect("connection");
        c.execute_batch(
            "INSERT INTO folders(id, parent_id, path, name, scanned_at) VALUES(1, NULL, '', 'Library', 1), (2, 1, '2024', '2024', 1),
               (3, 2, '2024/Trip', 'Trip', 1), (4, 3, '2024/Trip/_Rejected', '_Rejected', 1);
             UPDATE folders SET is_reject = 1 WHERE id = 4;",
        )
        .expect("folders");
        for k in 0..12i64 {
            let folder = [3, 3, 3, 4, 2][k as usize % 5];
            let rec = crate::model::PhotoRec {
                folder_id: folder,
                name: format!("IMG_{k:04}.{}", ["CR3", "JPG", "HEIC"][k as usize % 3]),
                stem: format!("IMG_{k:04}"),
                ext: ["cr3", "jpg", "heic"][k as usize % 3].into(),
                kind: [1, 2, 5][k as usize % 3],
                size: 1000 + k,
                mtime: k,
                taken: (k % 4 != 3).then_some(1_700_000_000 + k * 3600),
                rating: (k % 6) as i32 - (k == 5) as i32,
                label: (k % 3 == 0).then(|| ["Red", "Green", "Blue"][k as usize % 3].to_string()),
                pick: (k % 4 == 1) as i32,
                title: Some(format!("Paris - France {k}")),
                keywords: vec!["Lisbon".into(), format!("dog{k}")],
                hkeywords: vec!["Places|Portugal|Lisbon".into()],
                model: Some(["EOS R6", "ILCE-7M3"][k as usize % 2].into()),
                lens: Some("RF24-105mm F4 L IS USM".into()),
                lat: (k % 2 == 0).then_some(38.7 + k as f64 / 100.0),
                lon: (k % 2 == 0).then_some(-9.1),
                ..Default::default()
            };
            let id = crate::repo::upsert(&c, &rec).expect("photo");
            crate::repo::index_text(&c, id, &rec, "2024/Trip").expect("text");
        }
        for f in 1..=4 {
            crate::repo::refresh_folder(&c, f).expect("folder");
        }
        drop(c);
        pool
    })
}

/// Bursts and runs of attempts turned into series (culling's stacks and the Duplicates
/// report), and the best frame of each: from frames with any times, folders, cameras,
/// hashes and measurements, and any series settings.
pub fn series(data: &[u8]) {
    use crate::cull::series::{self as cs, Frame};
    let mut b = data.iter().copied();
    let mut byte = || b.next().unwrap_or(0);
    let f = |x: u8| x as f64 / 16.0;
    let rules = crate::dupes::bursts::Rules {
        burst_gap: f(byte()),
        max_gap: f(byte()) * 16.0,
        strictness: byte() as f32 / 200.0,
        scene: byte() as f32 / 200.0,
        min_len: (byte() % 6) as usize,
        cameras: byte() & 1 == 1,
    };
    let choice = cs::Choice { eyes_first: byte() & 1 == 1, tie: f(byte()) / 8.0 };
    let frames: Vec<Frame> = data
        .get(8..)
        .unwrap_or_default()
        .chunks(12)
        .enumerate()
        .map(|(i, c)| {
            let g = |k: usize| c.get(k).copied().unwrap_or(0);
            let t = i64::from_le_bytes([g(0), g(1), g(2), g(3), g(4), g(5), g(6), g(7)]);
            Frame {
                id: i as i64,
                folder: (g(8) % 3) as i64,
                camera: ["A", "B"][(g(8) >> 2) as usize % 2].into(),
                taken: (g(8) & 0x80 == 0).then_some(t),
                name: format!("IMG_{:02}", g(9)),
                hash: (g(9) & 1 == 1).then(|| u64::from(g(10)) * 0x0101_0101_0101_0101),
                emb: None,
                rating: (g(10) % 7) as i64 - 1,
                pick: (g(11) % 3) as i64 - 1,
                focus: (g(11) & 0x10 != 0).then(|| f(g(11))),
                closed: (g(11) & 0x20 != 0).then(|| (g(10) % 4) as i64),
                sharp: (g(11) & 0x40 != 0).then(|| f(g(10))),
            }
        })
        .take(256)
        .collect();
    let groups = cs::group(&frames, rules, None);
    let mut seen = vec![false; frames.len()];
    for g in &groups {
        assert!(g.len() >= 2 && g.len() >= rules.min_len, "a series of {} frames (min {})", g.len(), rules.min_len);
        for &i in g {
            assert!(!seen[i], "frame {i} is in two series");
            seen[i] = true;
            assert!(frames[i].taken.is_some(), "a frame without a time is in a series");
        }
        let best = cs::best_with(&frames, g, choice);
        assert!(g.contains(&best), "the best frame {best} is not in its series {g:?}");
    }
}

/// Every entry point, for the smoke test.
pub const ALL: [(&str, fn(&[u8])); 11] = [
    ("heif", heif),
    ("xmp", xmp),
    ("jpeg", jpeg),
    ("tiff", tiff),
    ("helper", helper),
    ("track", track),
    ("exif", exif),
    ("raw", raw),
    ("names", names),
    ("query", query),
    ("series", series),
];

#[cfg(test)]
mod tests {
    use super::*;

    /// A small deterministic generator (xorshift), so failures reproduce.
    struct Rng(u64);
    impl Rng {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 << 13;
            self.0 ^= self.0 >> 7;
            self.0 ^= self.0 << 17;
            self.0
        }
        fn below(&mut self, n: usize) -> usize {
            (self.next() % n.max(1) as u64) as usize
        }
    }

    /// Mutations in the spirit of a fuzzer: flipped bits, overwritten bytes with
    /// interesting values, truncation, duplicated and removed runs.
    fn mutate(rng: &mut Rng, src: &[u8]) -> Vec<u8> {
        let mut v = src.to_vec();
        for _ in 0..1 + rng.below(8) {
            if v.is_empty() {
                v.push(rng.next() as u8);
                continue;
            }
            let i = rng.below(v.len());
            match rng.below(6) {
                0 => v[i] ^= 1 << rng.below(8),
                1 => v[i] = [0, 0xff, 0x7f, 0x80, 1][rng.below(5)],
                2 => v.truncate(i),
                3 => {
                    let n = rng.below(64).min(v.len() - i);
                    let run = v[i..i + n].to_vec();
                    let at = rng.below(v.len());
                    v.splice(at..at, run);
                }
                4 => {
                    let n = rng.below(64).min(v.len() - i);
                    v.drain(i..i + n);
                }
                _ => {
                    // A length field: four bytes of a big or small number.
                    let n = [0u32, 1, 0xffff_ffff, 0x7fff_ffff, 0x10, src.len() as u32][rng.below(6)];
                    let b = if rng.below(2) == 0 { n.to_le_bytes() } else { n.to_be_bytes() };
                    for (k, x) in b.iter().enumerate() {
                        if let Some(d) = v.get_mut(i + k) {
                            *d = *x;
                        }
                    }
                }
            }
        }
        v
    }

    fn seeds() -> Vec<Vec<u8>> {
        let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures");
        let mut out: Vec<Vec<u8>> = std::fs::read_dir(&dir)
            .unwrap()
            .flatten()
            .filter(|e| e.path().extension().is_some_and(|x| x != "py"))
            .map(|e| std::fs::read(e.path()).unwrap())
            .collect();
        // Text inputs: a sidecar, tracks, helper output.
        out.push(br#"<?xpacket?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:exif="http://ns.adobe.com/exif/1.0/" xmp:Rating="3" xmp:Label="Red" exif:GPSLatitude="38,43.4N" exif:GPSLongitude="9,8.4W"><dc:subject><rdf:Bag><rdf:li>a|b</rdf:li></rdf:Bag></dc:subject></rdf:Description></rdf:RDF></x:xmpmeta>"#.to_vec());
        out.push(br#"<gpx><trk><trkseg><trkpt lat="38.7" lon="-9.1"><ele>20</ele><time>2024-05-01T10:00:00Z</time></trkpt><trkpt lat="38.71" lon="-9.12"><time>2024-05-01T10:05:00+01:00</time></trkpt></trkseg></trk></gpx>"#.to_vec());
        out.push(b"$GPRMC,100000,A,3842.000,N,00908.000,W,0.0,0.0,010524,,*00\n$GPGGA,100100,3842.010,N,00908.010,W,1,8,1.0,20.0,M,,M,,*00\n".to_vec());
        out.push(r#"{"locations":[{"latitudeE7":387000000,"longitudeE7":-91000000,"timestamp":"2024-05-01T10:00:00Z"}],"semanticSegments":[{"startTime":"2024-05-01T09:00:00Z","endTime":"2024-05-01T11:00:00Z","visit":{"topCandidate":{"placeLocation":{"latLng":"38.7°, -9.1°"}}}}]}"#.as_bytes().to_vec());
        // A list query, a folder listing (with case variants and a partner folder), keywords.
        out.push(b"folder=1&rec=1&q=Paris%20-%20France&rmin=3&lc=red,none&kind=1,2&kw=Places%7CPortugal&sort=focus&desc=1&ppl=3-5&issue=blur&subj=1".to_vec());
        out.push(b"IMG_1.CR3\nIMG_1.JPG\nIMG_1.xmp\nIMG_1.CR3.pp3\nA.JPG\na.jpg\na.jpg.xmp\n>IMG_1.TIF\nPlaces|Portugal|Lisbon\nLisbon\n".to_vec());
        // Found by the `names` target: a sidecar named after two photos, in other cases.
        out.push(b"A.JPG\na.jpg\na.Jpg.xmp\nimg_1.cr3\nIMG_1.JPG\nImg_1.XMP\nIMG_1.JPG.tif\nIMG_1.JPG.tif.xmp\nIMG_1.edit.jpg\n".to_vec());
        // Found by the `names` target on the v0.5.0 and v0.6.0 tags: a photo named after
        // one of two photos that differ only in case took the sidecar name that photo writes.
        out.push(b"A.JPG\na.JPG\na.JPG.TIF\nIMG_1.cr3\nIMg_1.cr3\nIMg_1.cr3.cr3\nIMg_1.cr3.xmp\n".to_vec());
        let mut frames = Vec::new();
        crate::native::frames::begin(&mut frames).unwrap();
        crate::native::frames::json(&mut frames, b"INFO", &serde_json::json!({"w": 2, "h": 1, "source": "decoded"})).unwrap();
        crate::native::frames::frame(&mut frames, b"RGB8", &[1, 2, 3, 4, 5, 6]).unwrap();
        out.push(frames);
        out
    }

    /// The `names` rules for every folder of up to four of these names, alone and with
    /// one of them in the partner folder: photos whose names differ only in case, photos
    /// named after photos, and the sidecars around them. The fuzzer met two such folders
    /// by chance, a release apart; this walks all of them every time.
    #[test]
    fn names_rules_hold_in_every_small_folder_of_awkward_names() {
        const POOL: [&str; 18] = [
            "A.JPG", "a.JPG", "a.jpg", "a.CR3", "a.cr3", "a.TIF", "a.JPG.TIF", "a.Jpg.TIF", "a.jpg.jpg", "a.cr3.cr3", "a.xmp", "A.xmp", "a.JPG.xmp",
            "A.JPG.xmp", "a.Jpg.xmp", "a.CR3.xmp", "a.JPG.TIF.xmp", "a.JPG.pp3",
        ];
        let mut folders = 0u32;
        for mask in 1u32..(1 << POOL.len()) {
            if mask.count_ones() > 4 {
                continue;
            }
            let local: Vec<&str> = (0..POOL.len()).filter(|i| mask & (1 << i) != 0).map(|i| POOL[i]).collect();
            super::names(local.join("\n").as_bytes());
            for partner in POOL {
                super::names(format!("{}\n>{partner}", local.join("\n")).as_bytes());
            }
            folders += 1;
        }
        assert_eq!(folders, 18 + 153 + 816 + 3060);
    }

    #[test]
    fn parsers_survive_mutated_inputs() {
        let seeds = seeds();
        assert!(seeds.len() >= 8);
        let mut rng = Rng(0x9e37_79b9_7f4a_7c15);
        let rounds = if cfg!(debug_assertions) { 300 } else { 3000 };
        for seed in &seeds {
            for (_, f) in ALL {
                f(seed);
            }
            for _ in 0..rounds {
                let input = mutate(&mut rng, seed);
                for (_, f) in ALL {
                    f(&input);
                }
            }
        }
        // Pure noise and edge sizes.
        for n in [0, 1, 2, 3, 4, 7, 8, 12, 16, 64, 4096] {
            let input: Vec<u8> = (0..n).map(|_| rng.next() as u8).collect();
            for (_, f) in ALL {
                f(&input);
            }
        }
    }
}
