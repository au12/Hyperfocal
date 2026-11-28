//! Image service: thumbnails, previews, embedded JPEG pass-through and RAW renders,
//! with disk and memory caches. Everything here only *reads* the library; caches
//! live in the cache directory.

pub mod cancel;
pub mod canon;
#[cfg(any(feature = "heic", test))]
pub mod color;
pub mod demosaic;
mod flight;
pub mod jpeg;
pub mod pyramid;
pub mod raw;
pub mod simd;
pub mod thumbstore;
pub mod tone;

use crate::config::Config;
use crate::model::{Kind, PhotoRec};
use crate::native;
use crate::repo::{self, Located};
use crate::scan;
use crate::state::AppState;
use anyhow::{Result, anyhow};
use cancel::CancelToken;
use flight::Flights;
use jpeg::Rgb;
use parking_lot::{Condvar, Mutex};
use raw::{Developed, WbMode};
use std::collections::{HashMap, HashSet, VecDeque};
use std::hash::Hash;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::time::{Duration, Instant};
use tone::ToneMode;

pub const THUMB_LONG: usize = 512;
/// JPEG quality of thumbnails and previews: made while someone waits (libjpeg-turbo, fast)
/// or in the background (`jpeg::encode_small`, the same visual quality in fewer bytes).
const THUMB_Q: i32 = 78;
const THUMB_Q_SMALL: u8 = 80;
const PREVIEW_Q: i32 = 85;
const PREVIEW_Q_SMALL: u8 = 88;
/// Exposure added to every RAW render: none. The tone curves (`tone`) are calibrated on
/// FastRawViewer's output, and the developed data already renders Canon's NormalWhiteLevel
/// as white (see `raw::BayerFrame::render_white`). Kept for the API's `boost_ev`.
pub const RENDER_BOOST_EV: f32 = 0.0;

/// Byte-weighted LRU (small number of large entries).
pub struct Lru<K, V> {
    map: HashMap<K, (V, u64, usize)>,
    tick: u64,
    bytes: usize,
    cap: usize,
    /// Lookups that found an entry and that did not, and entries pushed out (debug mode
    /// reports them; counting costs nothing next to the lock already held).
    hits: u64,
    misses: u64,
    evictions: u64,
}

impl<K: Hash + Eq + Clone, V: Clone> Lru<K, V> {
    pub fn new(cap: usize) -> Self {
        Lru { map: HashMap::new(), tick: 0, bytes: 0, cap, hits: 0, misses: 0, evictions: 0 }
    }
    pub fn get(&mut self, k: &K) -> Option<V> {
        self.tick += 1;
        let t = self.tick;
        let v = self.map.get_mut(k).map(|e| {
            e.1 = t;
            e.0.clone()
        });
        if v.is_some() {
            self.hits += 1;
        } else {
            self.misses += 1;
        }
        v
    }
    pub fn put(&mut self, k: K, v: V, size: usize) {
        self.tick += 1;
        if let Some(old) = self.map.insert(k, (v, self.tick, size)) {
            self.bytes -= old.2;
        }
        self.bytes += size;
        while self.bytes > self.cap && self.map.len() > 1 {
            let oldest = self.map.iter().min_by_key(|(_, e)| e.1).map(|(k, _)| k.clone());
            match oldest {
                Some(k) => {
                    if let Some(e) = self.map.remove(&k) {
                        self.bytes -= e.2;
                        self.evictions += 1;
                    }
                }
                None => break,
            }
        }
    }
    pub fn bytes(&self) -> usize {
        self.bytes
    }
    pub fn len(&self) -> usize {
        self.map.len()
    }
    /// Entries, MB held, MB allowed, hits, misses, evictions (for debug mode).
    pub fn report(&self) -> serde_json::Value {
        let mb = |b: usize| (b as f64 / 1_048_576.0 * 10.0).round() / 10.0;
        serde_json::json!({"n": self.map.len(), "mb": mb(self.bytes), "cap_mb": mb(self.cap), "hits": self.hits, "misses": self.misses, "evictions": self.evictions})
    }
}

/// Counts a viewer request in [`Images::interactive`] for as long as it lives. A guard,
/// not a pair of calls: a request the browser gives up on (a thumbnail scrolled past, a
/// tile panned away) is dropped at an `.await`, and the count must still go down, or the
/// background thumbnail builder and preview pre-generation wait forever.
struct Busy<'a>(&'a AtomicUsize);

impl<'a> Busy<'a> {
    fn new(n: &'a AtomicUsize) -> Busy<'a> {
        n.fetch_add(1, Ordering::SeqCst);
        Busy(n)
    }
}

impl Drop for Busy<'_> {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::SeqCst);
    }
}

/// Lets the photo on screen jump ahead of prefetching. A permit is owned, so the work
/// it was taken for can hold it until that work has actually stopped.
pub struct Gate {
    sem: Arc<tokio::sync::Semaphore>,
    total: usize,
    high: AtomicUsize,
    notify: tokio::sync::Notify,
}

/// Counts a high-priority wait in [`Gate::high`] for as long as it lives: a wait can be
/// given up at its `.await`, and the count must still go down, or low priority would
/// wait forever.
struct HighWait<'a>(&'a Gate);

impl<'a> HighWait<'a> {
    fn new(g: &'a Gate) -> HighWait<'a> {
        g.high.fetch_add(1, Ordering::SeqCst);
        HighWait(g)
    }
}

impl Drop for HighWait<'_> {
    fn drop(&mut self) {
        self.0.high.fetch_sub(1, Ordering::SeqCst);
        self.0.notify.notify_waiters();
    }
}

impl Gate {
    fn new(permits: usize) -> Gate {
        Gate { sem: Arc::new(tokio::sync::Semaphore::new(permits.max(1))), total: permits.max(1), high: AtomicUsize::new(0), notify: tokio::sync::Notify::new() }
    }

    pub async fn acquire(&self, high: bool) -> tokio::sync::OwnedSemaphorePermit {
        self.acquire_as(&AtomicBool::new(high)).await
    }

    /// As [`Gate::acquire`], with a priority that can rise while it waits (a viewer
    /// request joined work a prefetch started).
    pub async fn acquire_as(&self, high: &AtomicBool) -> tokio::sync::OwnedSemaphorePermit {
        loop {
            if high.load(Ordering::SeqCst) {
                let _wait = HighWait::new(self);
                return self.sem.clone().acquire_owned().await.expect("gate closed");
            }
            if self.high.load(Ordering::SeqCst) == 0
                && let Ok(p) = self.sem.clone().try_acquire_owned()
            {
                return p;
            }
            tokio::select! {
                _ = self.notify.notified() => {}
                _ = tokio::time::sleep(Duration::from_millis(15)) => {}
            }
        }
    }
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct DevKey {
    id: i64,
    sig: u64,
    wb: WbMode,
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct RenderKey {
    dev: DevKey,
    mode: ToneMode,
    ev: i32,
    long: usize,
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct TileKey {
    dev: DevKey,
    /// None: the demosaic input for the viewer's GPU path; mode and ev do not apply.
    mode: Option<ToneMode>,
    ev: i32,
    tx: usize,
    ty: usize,
}

pub struct Images {
    pub index_pool: rayon::ThreadPool,
    /// Thumbnails, in pack files (see `thumbstore`).
    pub thumbs: thumbstore::ThumbStore,
    previews_dir: PathBuf,
    preview_budget: u64,
    thumb_sem: tokio::sync::Semaphore,
    gate: Arc<Gate>,
    developed: Arc<Mutex<Lru<DevKey, Arc<Developed>>>>,
    /// Developments running (see `flight`): shared by the requests that wait for them,
    /// cancelled when they have all gone.
    dev_flights: Arc<Flights<DevKey, Developed>>,
    rendered: Mutex<Lru<RenderKey, Arc<Vec<u8>>>>,
    luts: Mutex<HashMap<(ToneMode, i32), Arc<Vec<u8>>>>,
    queue: Mutex<(VecDeque<i64>, HashSet<i64>)>,
    queue_cv: Condvar,
    interactive: AtomicUsize,
    /// The cancel token of background work that gives way to the viewer (see
    /// [`Images::background_token`]).
    preempt: Mutex<Option<CancelToken>>,
    /// Preview requests per size, for pre-rendering at the size viewers use.
    preview_sizes: Mutex<[u64; PREVIEW_SIZES.len()]>,
    /// Sensor data of the photos being inspected, for full-resolution tiles.
    bayers: Arc<Mutex<BayerLru>>,
    bayer_flights: Arc<Flights<(i64, u64), raw::Bayer>>,
    tiles: Mutex<Lru<TileKey, Arc<Vec<u8>>>>,
    /// Tiles demosaic on one core each: about as many at once as there are cores.
    tile_sem: tokio::sync::Semaphore,
    /// Clipping masks with the overexposure display moved by an exposure correction (PNG).
    ev_masks: Mutex<Lru<(DevKey, i32), Arc<Vec<u8>>>>,
    /// Zoom tiles of the non-RAW view (see `pyramid`): sources, level images, tiles.
    pyr_sources: Mutex<Lru<(i64, u64), Arc<PyrSource>>>,
    pyr_levels: Mutex<Lru<(i64, u64, usize), Arc<Rgb>>>,
    pyr_inflight: Mutex<HashMap<(i64, u64, usize), PyrInflight>>,
    pyr_tiles: Mutex<Lru<(i64, u64, usize, usize, usize), Arc<Vec<u8>>>>,
}

/// What a photo's zoom tiles are cut from: a JPEG (decoded per level with DCT scaling),
/// or pixels (HEIC, TIFF, PNG).
pub enum PyrSource {
    Jpeg { data: Vec<u8>, w: usize, h: usize },
    Pixels(Rgb),
}

impl PyrSource {
    fn dims(&self) -> (usize, usize) {
        match self {
            PyrSource::Jpeg { w, h, .. } => (*w, *h),
            PyrSource::Pixels(img) => (img.w, img.h),
        }
    }
    fn bytes(&self) -> usize {
        match self {
            PyrSource::Jpeg { data, .. } => data.len(),
            PyrSource::Pixels(img) => img.px.len(),
        }
    }
}

type PyrInflight = Arc<tokio::sync::Mutex<Option<std::result::Result<Arc<Rgb>, String>>>>;
type BayerLru = Lru<(i64, u64), Arc<raw::Bayer>>;

/// The preview sizes (long edge) the API serves.
pub const PREVIEW_SIZES: [usize; 6] = [1024, 1600, 2048, 2560, 3200, 4096];

/// Content signature of a photo for cache keys: changes when the file, its size or
/// its effective orientation changes.
pub fn sig(rec: &PhotoRec) -> u64 {
    let mut h: u64 = 0xcbf29ce484222325;
    for v in [rec.size, rec.mtime, rec.orientation as i64, rec.id] {
        for b in v.to_le_bytes() {
            h ^= b as u64;
            h = h.wrapping_mul(0x100000001b3);
        }
    }
    h
}

pub fn sig_str(rec: &PhotoRec) -> String {
    format!("{:x}", sig48(rec))
}

/// The version a photo list gives (`sig_str`) as a number: the thumbnail store's key.
pub fn sig48(rec: &PhotoRec) -> u64 {
    sig(rec) & 0xffff_ffff_ffff
}

/// A version string from a URL (`v`), if it is one.
pub fn parse_sig(v: &str) -> Option<u64> {
    (!v.is_empty() && v.len() <= 12 && v.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))).then(|| u64::from_str_radix(v, 16).ok()).flatten()
}

fn write_atomic(path: &Path, data: &[u8]) -> Result<()> {
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let tmp = path.with_extension(format!("tmp{}", std::process::id()));
    std::fs::write(&tmp, data)?;
    std::fs::rename(&tmp, path)?;
    Ok(())
}

/// Decoded display source for a photo, in sensor orientation (HEIF: upright), with a
/// long edge of at least `min_long` where the file allows it.
pub fn load_display_rgb(path: &Path, kind: Kind, min_long: usize) -> Result<Rgb> {
    let mut t = crate::tel_op!("img.load_display", 2000);
    t.detail(|| format!("{} ({min_long} px)", path.display()));
    let r = load_display_rgb_inner(path, kind, min_long);
    t.check(&r);
    r
}

fn load_display_rgb_inner(path: &Path, kind: Kind, min_long: usize) -> Result<Rgb> {
    match kind {
        Kind::Raw => load_raw_display(path, min_long),
        Kind::Jpeg => {
            let data = std::fs::read(path)?;
            jpeg::decode_scaled(&data, min_long)
        }
        Kind::Tiff | Kind::Png => decode_container(path),
        // An embedded thumbnail when it is big enough, else the primary image.
        Kind::Heic => Ok(native::heic_thumb(path, min_long, 0)?.0),
    }
}

/// The most a TIFF or PNG may take to decode (a stitched panorama, a gigapixel scan).
const BIG_IMAGE_BYTES: u64 = 4 << 30;

/// A TIFF or PNG, decoded. Past the image crate's usual 512 MB (stitched panoramas,
/// "Enhanced" super-resolution files), one at a time, up to [`BIG_IMAGE_BYTES`]: those
/// failed with "Memory limit exceeded" and had no thumbnail.
fn decode_container(path: &Path) -> Result<Rgb> {
    let rgb = |img: image::DynamicImage| {
        let img = img.into_rgb8();
        let (w, h) = (img.width() as usize, img.height() as usize);
        Rgb { w, h, px: img.into_raw() }
    };
    match image::ImageReader::open(path)?.with_guessed_format()?.decode() {
        Ok(img) => Ok(rgb(img)),
        Err(image::ImageError::Limits(_)) => {
            static BIG: parking_lot::Mutex<()> = parking_lot::Mutex::new(());
            let _one = BIG.lock();
            let mut r = image::ImageReader::open(path)?.with_guessed_format()?;
            let mut lim = image::Limits::default();
            lim.max_alloc = Some(BIG_IMAGE_BYTES);
            r.limits(lim);
            Ok(rgb(r.decode()?))
        }
        Err(e) => Err(e.into()),
    }
}

/// Logs a development the viewer gave up on (on a failure of the work under way).
fn stopped(src: &Path) {
    if cancel::is_cancelled() {
        tracing::debug!("stopped developing {}: nobody waits for it any more", src.display());
    }
}

/// HEIC drafts: an embedded thumbnail at least this big is shown at once, while the
/// full-quality thumbnail is made (iPhones embed 320x240).
pub const DRAFT_MIN: usize = 240;

/// An embedded preview at least this big (or `min_long`, if smaller) is good enough;
/// otherwise the RAW data is developed.
fn good_enough(long: usize, min_long: usize) -> bool {
    long >= min_long.min(1024)
}

/// RAW: the smallest embedded JPEG that is big enough (FlashRaw, else LibRaw), else a
/// development of the sensor data.
fn load_raw_display(path: &Path, min_long: usize) -> Result<Rgb> {
    let flash_ok = !native::prefer_libraw()
        && match raw::catch(|| flash_preview(path, min_long)) {
            Ok(Some(img)) => {
                crate::tel_count!("raw.display.embedded");
                return Ok(img);
            }
            Ok(None) => true,
            Err(_) => false,
        };
    // FlashRaw cannot read the file (or LibRaw is preferred): LibRaw's previews.
    if !flash_ok && native::LIBRAW {
        match native::libraw_preview(path, min_long) {
            Ok(p) if good_enough(p.long_edge(), min_long) => {
                crate::tel_count!("raw.display.libraw_preview");
                match p {
                    native::Preview::Jpeg { data, .. } => return jpeg::decode_scaled(&data, min_long),
                    native::Preview::Rgb(img) => return Ok(img),
                }
            }
            Ok(_) => {}
            Err(e) => tracing::debug!("LibRaw preview of {}: {e:#}", path.display()),
        }
    }
    // No embedded preview big enough: the sensor data is developed (much slower).
    crate::tel_count!("raw.display.developed");
    let dev = raw::develop_path(path, WbMode::Asshot, 10.0)?;
    let lut = tone::build_lut(ToneMode::Normal, RENDER_BOOST_EV);
    Ok(raw::render(&dev, &lut, min_long.max(1)))
}

/// FlashRaw's embedded JPEG: Ok(None) when the file has none that is big enough.
fn flash_preview(path: &Path, min_long: usize) -> Result<Option<Rgb>> {
    let raw = flashraw::FlashRaw::open_path(path).map_err(|e| anyhow!("{e}"))?;
    let mut jpegs: Vec<&flashraw::PreviewInfo> =
        raw.previews().iter().filter(|p| p.encoding == flashraw::PreviewEncoding::Jpeg && p.width > 0).collect();
    jpegs.sort_by_key(|p| p.width as u64 * p.height as u64);
    let pick = jpegs.iter().find(|p| (p.width.max(p.height) as usize) >= min_long).or(jpegs.last()).copied();
    if let Some(p) = pick
        && good_enough(p.width.max(p.height) as usize, min_long)
        && let Ok(bytes) = raw.preview_bytes(p)
        && let Ok(img) = jpeg::decode_scaled(bytes, min_long)
    {
        return Ok(Some(img));
    }
    Ok(None)
}

/// The largest embedded JPEG of a RAW file, if it is at least 1000 pixels wide.
fn full_embedded_jpeg(path: &Path) -> Option<Vec<u8>> {
    if !native::prefer_libraw() {
        match raw::catch(|| flashraw::FlashRaw::open_path(path)) {
            Ok(raw) => {
                let best = raw
                    .previews()
                    .iter()
                    .filter(|p| p.encoding == flashraw::PreviewEncoding::Jpeg)
                    .max_by_key(|p| p.width as u64 * p.height as u64)
                    .cloned()?;
                if best.width < 1000 {
                    return None;
                }
                return raw.preview_bytes(&best).ok().map(jpeg::strip_exif);
            }
            Err(_) if !native::LIBRAW => return None,
            Err(_) => {}
        }
    }
    match native::libraw_preview(path, usize::MAX) {
        Ok(native::Preview::Jpeg { data, w, h }) if w.max(h) >= 1000 => Some(jpeg::strip_exif(&data)),
        _ => None,
    }
}

impl Images {
    pub fn new(cfg: &Config) -> Result<Images> {
        let index_pool = rayon::ThreadPoolBuilder::new()
            .num_threads(cfg.index_threads.max(1))
            .thread_name(|i| format!("index-{i}"))
            .build()?;
        let cores = std::thread::available_parallelism().map(|n| n.get()).unwrap_or(2);
        Ok(Images {
            index_pool,
            thumbs: thumbstore::ThumbStore::open(&cfg.cache_dir.join("thumbs"))?,
            previews_dir: cfg.cache_dir.join("previews"),
            preview_budget: cfg.preview_cache_mb as u64 * 1024 * 1024,
            thumb_sem: tokio::sync::Semaphore::new(cores.clamp(2, 8)),
            gate: Arc::new(Gate::new(cfg.decode_concurrency)),
            developed: Arc::new(Mutex::new(Lru::new(cfg.raw_cache_mb * 1024 * 1024))),
            dev_flights: Flights::new("develop"),
            rendered: Mutex::new(Lru::new(256 * 1024 * 1024)),
            luts: Mutex::new(HashMap::new()),
            queue: Mutex::new((VecDeque::new(), HashSet::new())),
            queue_cv: Condvar::new(),
            interactive: AtomicUsize::new(0),
            preempt: Mutex::new(None),
            preview_sizes: Mutex::new([0; PREVIEW_SIZES.len()]),
            bayers: Arc::new(Mutex::new(Lru::new(320 * 1024 * 1024))),
            bayer_flights: Flights::new("bayer"),
            tiles: Mutex::new(Lru::new(96 * 1024 * 1024)),
            tile_sem: tokio::sync::Semaphore::new(std::thread::available_parallelism().map(|n| n.get()).unwrap_or(2).clamp(1, 16)),
            ev_masks: Mutex::new(Lru::new(48 * 1024 * 1024)),
            pyr_sources: Mutex::new(Lru::new(192 * 1024 * 1024)),
            pyr_levels: Mutex::new(Lru::new(448 * 1024 * 1024)),
            pyr_inflight: Mutex::new(HashMap::new()),
            pyr_tiles: Mutex::new(Lru::new(64 * 1024 * 1024)),
        })
    }

    /// The cached thumbnail of photo `id` at version `v` (`sig_str`, as photo lists give
    /// it), without looking the photo up: for the grid's many requests.
    pub fn cached_thumb(&self, id: i64, v: &str) -> Option<Vec<u8>> {
        let sig = parse_sig(v)?;
        if id <= 0 {
            return None;
        }
        let b = self.thumbs.get(id, sig, thumbstore::Kind::Thumb).or_else(|| self.legacy_thumb(id, sig));
        if b.is_some() {
            crate::tel_count!("thumb.hit");
        }
        b
    }

    /// A thumbnail of the old one-file-per-photo layout, while it is being moved into packs.
    fn legacy_thumb(&self, id: i64, sig: u64) -> Option<Vec<u8>> {
        if !self.thumbs.has_legacy() {
            return None;
        }
        std::fs::read(self.thumbs.legacy_path(id, &format!("{sig:x}"))).ok().filter(|b| !b.is_empty())
    }

    /// Whether the thumbnail of a photo's current version is made.
    pub fn has_thumb(&self, rec: &PhotoRec) -> bool {
        let sig = sig48(rec);
        self.thumbs.contains(rec.id, sig, thumbstore::Kind::Thumb) || (self.thumbs.has_legacy() && self.thumbs.legacy_path(rec.id, &format!("{sig:x}")).exists())
    }

    fn preview_path(&self, rec: &PhotoRec, long: usize) -> PathBuf {
        self.previews_dir.join(format!("{:02x}", rec.id % 256)).join(format!("{}_{}_{}.jpg", rec.id, sig_str(rec), long))
    }

    pub fn cache_stats(&self) -> serde_json::Value {
        let d = self.developed.lock();
        let r = self.rendered.lock();
        let t = self.thumbs.stats();
        serde_json::json!({
            "developed": d.len(), "developed_mb": d.bytes() / 1048576,
            "rendered": r.len(), "rendered_mb": r.bytes() / 1048576,
            "thumb_queue": self.queue.lock().0.len(),
            "thumbs": t.entries, "thumb_packs": t.packs, "thumb_mb": t.bytes / 1048576, "thumb_live_mb": t.live_bytes / 1048576,
            "thumb_legacy": t.legacy_files,
        })
    }

    /// Every memory cache (entries, MB, cap, hits, misses, evictions), the thumbnail store,
    /// and the queues and gates in front of the decoders: for debug mode's samples.
    pub fn cache_report(&self) -> serde_json::Value {
        let t = self.thumbs.stats();
        let mb = |b: u64| (b as f64 / 1_048_576.0 * 10.0).round() / 10.0;
        serde_json::json!({
            "developed": self.developed.lock().report(),
            "rendered": self.rendered.lock().report(),
            "bayers": self.bayers.lock().report(),
            "tiles": self.tiles.lock().report(),
            "ev_masks": self.ev_masks.lock().report(),
            "pyr_sources": self.pyr_sources.lock().report(),
            "pyr_levels": self.pyr_levels.lock().report(),
            "pyr_tiles": self.pyr_tiles.lock().report(),
            "thumbs": {"n": t.entries, "packs": t.packs, "disk_mb": mb(t.bytes), "live_mb": mb(t.live_bytes), "legacy": t.legacy_files, "mb": mb(self.thumbs.index_bytes() as u64)},
            "luts": self.luts.lock().len(),
            "thumb_queue": self.queue.lock().0.len(),
            "interactive": self.interactive.load(Ordering::Relaxed),
            "decode_permits_free": self.gate.sem.available_permits(),
            "decode_permits": self.gate.total,
            "developing": self.dev_flights.len(),
            "pyr_inflight": self.pyr_inflight.lock().len(),
        })
    }

    /// Bytes of the previews on disk (walks the cache directory: not for every request).
    pub fn previews_bytes(&self) -> u64 {
        dir_size(&self.previews_dir)
    }

    /// Someone is waiting on a thumbnail, preview or RAW development right now:
    /// background readers (the integrity monitor) pause.
    pub fn busy(&self) -> bool {
        self.interactive.load(Ordering::SeqCst) > 0 || self.gate.sem.available_permits() < self.gate.total
    }

    /// A cancel token for background RAW work that gives way to the viewer (culling):
    /// it is cancelled as soon as a viewer request starts work of its own, and FlashRaw
    /// then frees the cores within milliseconds. Take it before checking [`Images::busy`];
    /// work stopped this way waits for a quiet moment and starts again.
    pub fn background_token(&self) -> CancelToken {
        self.preempt.lock().get_or_insert_with(CancelToken::new).clone()
    }

    /// Stops the background work running now (see [`Images::background_token`]).
    fn preempt(&self) {
        if let Some(t) = self.preempt.lock().take() {
            t.cancel();
        }
    }

    #[cfg(test)]
    fn dev_flights_running(&self) -> usize {
        self.dev_flights.running()
    }

    /// Viewer work starting now: counted while the guard lives, and the background work
    /// it outranks stops.
    fn viewer_work(&self) -> Busy<'_> {
        self.preempt();
        Busy::new(&self.interactive)
    }

    /// Thumbnails waiting to be built in the background.
    pub fn thumbs_queued(&self) -> usize {
        self.queue.lock().0.len()
    }

    /// A photo's thumbnail (made on first request), and whether it is a draft: for a HEIC
    /// file whose embedded thumbnail is smaller than a thumbnail, that is shown at once
    /// while the full-quality one is made in the background.
    pub async fn thumb(&self, state: &AppState, loc: &Located) -> Result<(Vec<u8>, bool)> {
        let (id, sig) = (loc.rec.id, sig48(&loc.rec));
        if let Some(b) = self.thumbs.get(id, sig, thumbstore::Kind::Thumb).or_else(|| self.legacy_thumb(id, sig)) {
            crate::tel_count!("thumb.hit");
            return Ok((b, false));
        }
        crate::tel_count!("thumb.miss");
        let kind = Kind::from_i32(loc.rec.kind);
        if kind == Kind::Heic
            && let Some(d) = self.thumbs.get(id, sig, thumbstore::Kind::Draft)
        {
            self.queue_first(id);
            return Ok((d, true));
        }
        let busy = self.viewer_work();
        let _p = self.thumb_sem.acquire().await?;
        let src = scan::photo_path(state, &loc.folder_path, &loc.rec.name);
        let orient = loc.rec.orientation as u8;
        let mut t = crate::tel_op!("img.thumb.make", 500);
        t.detail(|| loc.rec.name.clone());
        let res = tokio::task::spawn_blocking(move || -> Result<(Vec<u8>, bool)> {
            if kind == Kind::Heic {
                let (img, info) = native::heic_thumb(&src, THUMB_LONG, DRAFT_MIN)?;
                let img = jpeg::orient(jpeg::fit_long(img, THUMB_LONG)?, orient);
                return Ok((jpeg::encode(&img, THUMB_Q, false)?, info.source == "draft"));
            }
            Ok((make_thumb(&src, kind, orient, false)?, false))
        })
        .await;
        drop(busy);
        if !matches!(res, Ok(Ok(_))) {
            t.fail();
        }
        drop(t);
        let (bytes, draft) = res??;
        let store_kind = if draft { thumbstore::Kind::Draft } else { thumbstore::Kind::Thumb };
        if let Err(e) = self.thumbs.put(id, sig, store_kind, &bytes) {
            tracing::warn!("thumbnail of photo {id} not cached: {e:#}");
        }
        if draft {
            self.queue_first(id);
        }
        Ok((bytes, draft))
    }

    /// Put a photo at the front of the thumbnail queue.
    fn queue_first(&self, id: i64) {
        let mut q = self.queue.lock();
        if q.1.insert(id) {
            q.0.push_front(id);
        } else if let Some(i) = q.0.iter().position(|x| *x == id) {
            q.0.remove(i);
            q.0.push_front(id);
        }
        self.queue_cv.notify_all();
    }

    /// The preview size viewers ask for most (2048 until anyone has asked).
    pub fn preferred_preview_size(&self) -> usize {
        let n = self.preview_sizes.lock();
        let best = (0..n.len()).rev().max_by_key(|&i| n[i]).unwrap_or(2);
        if n[best] == 0 { 2048 } else { PREVIEW_SIZES[best] }
    }

    /// Preview counts, as kept in the index between runs.
    pub fn preview_size_counts(&self) -> Vec<u64> {
        self.preview_sizes.lock().to_vec()
    }

    pub fn restore_preview_sizes(&self, counts: &[u64]) {
        let mut n = self.preview_sizes.lock();
        for (d, s) in n.iter_mut().zip(counts) {
            *d = *s;
        }
    }

    /// Medium preview (sensor orientation, long edge `long`), disk cached.
    pub async fn preview(&self, state: &AppState, loc: &Located, long: usize) -> Result<PathBuf> {
        if let Some(i) = PREVIEW_SIZES.iter().position(|s| *s == long) {
            let mut n = self.preview_sizes.lock();
            n[i] += 1;
            if n.iter().sum::<u64>() % 25 == 0 {
                let counts = n.to_vec();
                drop(n);
                if let Ok(c) = state.db.get() {
                    let _ = crate::db::set_meta(&c, "preview_sizes", &serde_json::to_string(&counts).unwrap_or_default());
                }
            }
        }
        let path = self.preview_path(&loc.rec, long);
        if path.exists() {
            crate::tel_count!("preview.hit");
            touch(&path);
            return Ok(path);
        }
        crate::tel_count!("preview.miss");
        let busy = self.viewer_work();
        let _p = self.thumb_sem.acquire().await?;
        let src = scan::photo_path(state, &loc.folder_path, &loc.rec.name);
        let kind = Kind::from_i32(loc.rec.kind);
        let out = path.clone();
        let mut t = crate::tel_op!("img.preview.make", 800);
        t.detail(|| format!("{} ({long} px)", loc.rec.name));
        let res = tokio::task::spawn_blocking(move || make_preview(&src, kind, long, &out, false)).await;
        drop(busy);
        if !matches!(res, Ok(Ok(_))) {
            t.fail();
        }
        drop(t);
        res??;
        Ok(path)
    }

    /// The full-size view as JPEG: the largest embedded JPEG of a RAW file (or the JPEG
    /// itself) without EXIF, in sensor orientation; other formats at up to 4096 pixels,
    /// disk cached.
    pub async fn full_jpeg(&self, state: &AppState, loc: &Located) -> Result<Vec<u8>> {
        let src = scan::photo_path(state, &loc.folder_path, &loc.rec.name);
        let kind = Kind::from_i32(loc.rec.kind);
        match kind {
            Kind::Raw => {
                // Without a full-size embedded JPEG the file is developed (not cached):
                // stopped if the viewer moves on first.
                let stop = cancel::CancelOnDrop::default();
                let token = stop.token();
                let mut t = crate::tel_op!("img.full_jpeg", 1000);
                t.detail(|| loc.rec.name.clone());
                tokio::task::spawn_blocking(move || {
                    let _t = t;
                    cancel::scope(&token, || -> Result<Vec<u8>> {
                        if let Some(b) = full_embedded_jpeg(&src) {
                            return Ok(b);
                        }
                        crate::tel_count!("raw.full_jpeg.developed");
                        let img = load_display_rgb(&src, kind, 4096)?;
                        cancel::check()?;
                        jpeg::encode(&img, 88, false)
                    })
                })
                .await?
            }
            Kind::Jpeg => Ok(tokio::task::spawn_blocking(move || -> Result<Vec<u8>> { Ok(jpeg::strip_exif(&std::fs::read(&src)?)) }).await??),
            Kind::Heic | Kind::Tiff | Kind::Png => {
                let path = self.preview(state, loc, 4096).await?;
                Ok(tokio::fs::read(path).await?)
            }
        }
    }

    /// Developed RAW data (memory cached). Requests for the same photo share one
    /// development, which is cancelled when they have all gone (see `flight`).
    pub async fn developed(&self, state: &AppState, loc: &Located, wb: WbMode, high: bool) -> Result<Arc<Developed>> {
        if Kind::from_i32(loc.rec.kind) != Kind::Raw {
            return Err(anyhow!("not a RAW file"));
        }
        let key = DevKey { id: loc.rec.id, sig: sig(&loc.rec), wb };
        if let Some(d) = self.developed.lock().get(&key) {
            return Ok(d);
        }
        crate::tel_count!("develop.requests");
        self.preempt();
        let src = scan::photo_path(state, &loc.folder_path, &loc.rec.name);
        // The photo being viewed keeps its sensor data, for 1:1 tiles without decoding again.
        let keep = high;
        let (developed, bayers, k) = (self.developed.clone(), self.bayers.clone(), key.clone());
        let work = move || -> Result<Arc<Developed>> {
            let (d, b) = raw::develop_path_keep(&src, wb, raw::UE_EV, keep).inspect_err(|_| stopped(&src))?;
            if let Some(b) = b {
                let size = b.bytes();
                bayers.lock().put((k.id, k.sig), Arc::new(b), size);
            }
            let d = Arc::new(d);
            developed.lock().put(k, d.clone(), d.bytes());
            Ok(d)
        };
        self.dev_flights.get(key.clone(), high, &self.gate, || self.developed.lock().get(&key), work).await
    }

    /// The sensor data of a RAW file (cached for the photos being inspected; shared and
    /// cancelled as [`Images::developed`] is).
    pub async fn bayer(&self, state: &AppState, loc: &Located) -> Result<Arc<raw::Bayer>> {
        let key = (loc.rec.id, sig(&loc.rec));
        if let Some(b) = self.bayers.lock().get(&key) {
            return Ok(b);
        }
        self.preempt();
        let src = scan::photo_path(state, &loc.folder_path, &loc.rec.name);
        let bayers = self.bayers.clone();
        let work = move || -> Result<Arc<raw::Bayer>> {
            let b = Arc::new(raw::bayer_path(&src).inspect_err(|_| stopped(&src))?);
            bayers.lock().put(key, b.clone(), b.bytes());
            Ok(b)
        };
        self.bayer_flights.get(key, true, &self.gate, || self.bayers.lock().get(&key), work).await
    }

    /// A full-resolution tile of a RAW file as JPEG bytes (see `raw::render_tile`).
    #[allow(clippy::too_many_arguments)]
    pub async fn raw_tile(&self, state: &AppState, loc: &Located, mode: ToneMode, ev: f32, wb: WbMode, tx: usize, ty: usize) -> Result<Arc<Vec<u8>>> {
        let dkey = DevKey { id: loc.rec.id, sig: sig(&loc.rec), wb };
        let tkey = TileKey { dev: dkey, mode: Some(mode), ev: (ev * 100.0).round() as i32, tx, ty };
        if let Some(b) = self.tiles.lock().get(&tkey) {
            return Ok(b);
        }
        let busy = self.viewer_work();
        let res = async {
            let dev = self.developed(state, loc, wb, true).await?;
            raw::tile_rect(&dev, tx, ty)?;
            let bayer = self.bayer(state, loc).await?;
            let lut = self.lut(mode, RENDER_BOOST_EV + ev);
            let _p = self.tile_sem.acquire().await?;
            tokio::task::spawn_blocking(move || -> Result<Vec<u8>> {
                let img = raw::catch(|| raw::render_tile(&bayer, &dev, &lut, tx, ty)).map_err(|e| anyhow!(e))?;
                jpeg::encode(&img, 90, true)
            })
            .await?
        }
        .await;
        drop(busy);
        let bytes = Arc::new(res?);
        self.tiles.lock().put(tkey, bytes.clone(), bytes.len());
        Ok(bytes)
    }

    /// The clipping mask of a RAW file as PNG. With an exposure correction (`ev`), the
    /// overexposure display moves with it (`raw::mask_for_ev`), from the sensor data,
    /// which the photo being viewed keeps in memory.
    pub async fn mask_png(&self, state: &AppState, loc: &Located, wb: WbMode, ev: f32) -> Result<Arc<Vec<u8>>> {
        let dev = self.developed(state, loc, wb, true).await?;
        if !raw::ev_moves_mask(ev) {
            let d = dev.clone();
            return Ok(Arc::new(tokio::task::spawn_blocking(move || d.mask_png().to_vec()).await?));
        }
        let key = (DevKey { id: loc.rec.id, sig: sig(&loc.rec), wb }, (ev * 100.0).round() as i32);
        if let Some(b) = self.ev_masks.lock().get(&key) {
            return Ok(b);
        }
        let busy = self.viewer_work();
        let bayer = if dev.oe.is_some() { Some(self.bayer(state, loc).await?) } else { None };
        let res = tokio::task::spawn_blocking(move || -> Result<Vec<u8>> {
            let mask = raw::mask_for_ev(&dev, bayer.as_deref(), ev)?;
            Ok(raw::encode_mask_png(dev.w, dev.h, &mask))
        })
        .await;
        drop(busy);
        let png = Arc::new(res??);
        self.ev_masks.lock().put(key, png.clone(), png.len());
        Ok(png)
    }

    /// What a photo's zoom tiles are cut from (cached for the photos being viewed).
    async fn pyr_source(&self, state: &AppState, loc: &Located) -> Result<Arc<PyrSource>> {
        let key = (loc.rec.id, sig(&loc.rec));
        if let Some(s) = self.pyr_sources.lock().get(&key) {
            return Ok(s);
        }
        let src = scan::photo_path(state, &loc.folder_path, &loc.rec.name);
        let kind = Kind::from_i32(loc.rec.kind);
        let source = tokio::task::spawn_blocking(move || -> Result<PyrSource> {
            match kind {
                Kind::Raw => {
                    let data = full_embedded_jpeg(&src).ok_or_else(|| anyhow!("no full-size embedded JPEG"))?;
                    let (w, h) = jpeg::dims(&data)?;
                    Ok(PyrSource::Jpeg { data, w, h })
                }
                Kind::Jpeg => {
                    let data = std::fs::read(&src)?;
                    let (w, h) = jpeg::dims(&data)?;
                    Ok(PyrSource::Jpeg { data, w, h })
                }
                Kind::Heic => Ok(PyrSource::Pixels(native::heic_decode(&src, 0)?.0)),
                Kind::Tiff | Kind::Png => Ok(PyrSource::Pixels(load_display_rgb(&src, kind, 0)?)),
            }
        })
        .await??;
        let source = Arc::new(source);
        let n = source.bytes();
        self.pyr_sources.lock().put(key, source.clone(), n);
        Ok(source)
    }

    /// The zoom pyramid of a photo's non-RAW view: full size and number of levels.
    pub async fn pyramid(&self, state: &AppState, loc: &Located) -> Result<pyramid::Pyramid> {
        let src = self.pyr_source(state, loc).await?;
        let (w, h) = src.dims();
        Ok(pyramid::Pyramid::new(w, h))
    }

    /// Level `l` of a photo's pyramid as pixels (single-flight, memory cached).
    async fn pyr_level(&self, state: &AppState, loc: &Located, l: usize) -> Result<Arc<Rgb>> {
        let key = (loc.rec.id, sig(&loc.rec), l);
        if let Some(img) = self.pyr_levels.lock().get(&key) {
            return Ok(img);
        }
        let cell = self.pyr_inflight.lock().entry(key).or_insert_with(|| Arc::new(tokio::sync::Mutex::new(None))).clone();
        let mut slot = cell.lock().await;
        if let Some(r) = slot.as_ref() {
            return r.clone().map_err(|e| anyhow!(e));
        }
        if let Some(img) = self.pyr_levels.lock().get(&key) {
            return Ok(img);
        }
        let res = async {
            let src = self.pyr_source(state, loc).await?;
            let _permit = self.gate.acquire(true).await;
            tokio::task::spawn_blocking(move || -> Result<Rgb> {
                match src.as_ref() {
                    PyrSource::Jpeg { data, .. } => pyramid::decode_jpeg_level(data, l),
                    PyrSource::Pixels(img) => pyramid::halve_to(img, l),
                }
            })
            .await?
        }
        .await
        .map(Arc::new)
        .map_err(|e| format!("{e:#}"));
        if let Ok(img) = &res {
            self.pyr_levels.lock().put(key, img.clone(), img.px.len());
        }
        *slot = Some(res.clone());
        drop(slot);
        self.pyr_inflight.lock().remove(&key);
        res.map_err(|e| anyhow!(e))
    }

    /// Zoom tile (tx, ty) of level `l` of a photo's non-RAW view, as JPEG.
    pub async fn pyramid_tile(&self, state: &AppState, loc: &Located, l: usize, tx: usize, ty: usize) -> Result<Arc<Vec<u8>>> {
        let key = (loc.rec.id, sig(&loc.rec), l, tx, ty);
        if let Some(b) = self.pyr_tiles.lock().get(&key) {
            return Ok(b);
        }
        let busy = self.viewer_work();
        let res = async {
            let p = self.pyramid(state, loc).await?;
            let rect = p.tile_rect(l, tx, ty)?;
            let img = self.pyr_level(state, loc, l).await?;
            let _p = self.tile_sem.acquire().await?;
            tokio::task::spawn_blocking(move || -> Result<Vec<u8>> {
                // A level decoded at a slightly different size than its header promised.
                if rect[0] + rect[2] > img.w || rect[1] + rect[3] > img.h {
                    return Err(anyhow!("tile outside the decoded image"));
                }
                jpeg::encode(&pyramid::cut(&img, rect), 90, true)
            })
            .await?
        }
        .await;
        drop(busy);
        let bytes = Arc::new(res?);
        self.pyr_tiles.lock().put(key, bytes.clone(), bytes.len());
        Ok(bytes)
    }

    /// A tile's demosaic input for the viewer's GPU path (`raw::cfa_tile`).
    pub async fn cfa_tile(&self, state: &AppState, loc: &Located, wb: WbMode, tx: usize, ty: usize) -> Result<Arc<Vec<u8>>> {
        let dkey = DevKey { id: loc.rec.id, sig: sig(&loc.rec), wb };
        let tkey = TileKey { dev: dkey, mode: None, ev: 0, tx, ty };
        if let Some(b) = self.tiles.lock().get(&tkey) {
            return Ok(b);
        }
        let busy = self.viewer_work();
        let res = async {
            let dev = self.developed(state, loc, wb, true).await?;
            raw::tile_rect(&dev, tx, ty)?;
            let bayer = self.bayer(state, loc).await?;
            let _p = self.tile_sem.acquire().await?;
            tokio::task::spawn_blocking(move || raw::catch(|| raw::cfa_tile(&bayer, &dev, tx, ty)).map_err(|e| anyhow!(e))).await?
        }
        .await;
        drop(busy);
        let bytes = Arc::new(res?);
        self.tiles.lock().put(tkey, bytes.clone(), bytes.len());
        Ok(bytes)
    }

    /// The tone curve of a view (f16 bits of linear sRGB to 8-bit display values), as the
    /// RAW renders and tiles use it.
    pub fn view_lut(&self, mode: ToneMode, ev: f32) -> Arc<Vec<u8>> {
        self.lut(mode, RENDER_BOOST_EV + ev)
    }

    fn lut(&self, mode: ToneMode, ev: f32) -> Arc<Vec<u8>> {
        let k = (mode, (ev * 100.0).round() as i32);
        if let Some(l) = self.luts.lock().get(&k) {
            return l.clone();
        }
        let l = Arc::new(tone::build_lut(mode, ev));
        let mut m = self.luts.lock();
        if m.len() > 64 {
            m.clear();
        }
        m.insert(k, l.clone());
        l
    }

    /// A RAW render as JPEG bytes.
    pub async fn render(
        &self,
        state: &AppState,
        loc: &Located,
        mode: ToneMode,
        ev: f32,
        wb: WbMode,
        long: usize,
        high: bool,
    ) -> Result<Arc<Vec<u8>>> {
        let dkey = DevKey { id: loc.rec.id, sig: sig(&loc.rec), wb };
        let rkey = RenderKey { dev: dkey, mode, ev: (ev * 100.0).round() as i32, long };
        if let Some(b) = self.rendered.lock().get(&rkey) {
            return Ok(b);
        }
        let dev = self.developed(state, loc, wb, high).await?;
        let lut = self.lut(mode, RENDER_BOOST_EV + ev);
        let bytes = tokio::task::spawn_blocking(move || -> Result<Vec<u8>> {
            let img = raw::render(&dev, &lut, long);
            let img = jpeg::fit_long(img, long)?;
            jpeg::encode(&img, 86, true)
        })
        .await??;
        let bytes = Arc::new(bytes);
        let n = bytes.len();
        self.rendered.lock().put(rkey, bytes.clone(), n);
        Ok(bytes)
    }

    pub fn queue_folder_thumbs(&self, state: &AppState, folder_id: i64) {
        let Ok(conn) = state.db.get() else { return };
        let ids: Vec<i64> = conn
            .prepare("SELECT id FROM photos WHERE folder_id = ?1 AND pair_of IS NULL ORDER BY taken")
            .and_then(|mut st| st.query_map([folder_id], |r| r.get(0))?.collect())
            .unwrap_or_default();
        let mut q = self.queue.lock();
        for id in ids {
            if q.1.insert(id) {
                q.0.push_back(id);
            }
        }
        self.queue_cv.notify_all();
    }

    /// Background thumbnail builders (`HYPERFOCAL_THUMB_THREADS` of them), yielding to
    /// interactive requests. One thread took close to three hours for the thumbnails of a
    /// first scan of 100,000 photos; reading the files is most of it, and a few readers
    /// at once keep the disks busy.
    pub fn spawn_workers(state: Arc<AppState>) {
        for n in 0..state.cfg.thumb_threads.max(1) {
            let st = state.clone();
            std::thread::Builder::new()
                .name(if n == 0 { "thumbs".into() } else { format!("thumbs-{n}") })
                .spawn(move || {
                    // Drafts replaced, told to viewers in batches.
                    let mut replaced: Vec<i64> = Vec::new();
                    let mut told = Instant::now();
                    loop {
                        let flush = |replaced: &mut Vec<i64>, told: &mut Instant| {
                            if !replaced.is_empty() {
                                st.emit(crate::state::Event::Thumbs { ids: std::mem::take(replaced) });
                                *told = Instant::now();
                            }
                        };
                        if told.elapsed() > Duration::from_millis(500) {
                            flush(&mut replaced, &mut told);
                        }
                        let id = {
                            let mut q = st.images.queue.lock();
                            if q.0.is_empty() && !replaced.is_empty() {
                                drop(q);
                                flush(&mut replaced, &mut told);
                                q = st.images.queue.lock();
                            }
                            while q.0.is_empty() {
                                st.images.queue_cv.wait_for(&mut q, Duration::from_secs(30));
                            }
                            let id = q.0.pop_front();
                            if let Some(id) = id {
                                q.1.remove(&id);
                            }
                            st.progress.write().thumbs_pending = q.0.len();
                            id
                        };
                        let Some(id) = id else { continue };
                        while st.images.interactive.load(Ordering::SeqCst) > 0 {
                            std::thread::sleep(Duration::from_millis(40));
                        }
                        if build_thumb(&st, id) {
                            replaced.push(id);
                        }
                    }
                })
                .expect("spawn thumbs");
        }

        if state.cfg.pregen_previews {
            let st = state.clone();
            std::thread::Builder::new().name("previews".into()).spawn(move || pregen_previews(&st)).expect("spawn previews");
        }
        {
            let st = state.clone();
            std::thread::Builder::new().name("thumbstore".into()).spawn(move || thumbstore_upkeep(&st)).expect("spawn thumbstore");
        }

        // Preview cache size limit.
        tokio::spawn(async move {
            loop {
                tokio::time::sleep(Duration::from_secs(600)).await;
                let dir = state.images.previews_dir.clone();
                let budget = state.images.preview_budget;
                let _ = tokio::task::spawn_blocking(move || {
                    let _t = crate::tel_op!("previews.trim", 10_000);
                    trim_dir(&dir, budget)
                })
                .await;
            }
        });
    }
}

/// Make a photo's thumbnail (queued work). True when it replaced a draft.
pub fn build_thumb(st: &AppState, id: i64) -> bool {
    let Ok(conn) = st.db.get() else { return false };
    let Ok(Some(loc)) = repo::load(&conn, id) else { return false };
    drop(conn);
    if st.images.has_thumb(&loc.rec) {
        return false;
    }
    let sig = sig48(&loc.rec);
    let src = scan::photo_path(st, &loc.folder_path, &loc.rec.name);
    let mut t = crate::tel_op!("img.thumb.bg", 3000);
    t.detail(|| src.display().to_string());
    let made = raw::catch(|| make_thumb(&src, Kind::from_i32(loc.rec.kind), loc.rec.orientation as u8, true));
    t.check(&made);
    drop(t);
    match made {
        Ok(bytes) => {
            if let Err(e) = st.images.thumbs.put(id, sig, thumbstore::Kind::Thumb, &bytes) {
                tracing::warn!("thumbnail of {} not cached: {e:#}", src.display());
                return false;
            }
            let had_draft = st.images.thumbs.contains(id, sig, thumbstore::Kind::Draft);
            st.images.thumbs.remove(id, thumbstore::Kind::Draft);
            had_draft
        }
        Err(e) => {
            tracing::debug!("thumbnail for {} failed: {e}", src.display());
            false
        }
    }
}

/// A photo's thumbnail as pixels (upright, long edge `THUMB_LONG`), for analysis: the
/// cached thumbnail when there is one, else made now (and cached: the pack store takes
/// any number of writers).
pub fn thumb_pixels(st: &AppState, loc: &Located) -> Result<Rgb> {
    let sig = sig48(&loc.rec);
    if let Some(data) = st.images.thumbs.get(loc.rec.id, sig, thumbstore::Kind::Thumb).or_else(|| st.images.legacy_thumb(loc.rec.id, sig)) {
        return jpeg::decode_scaled(&data, 0);
    }
    let src = scan::photo_path(st, &loc.folder_path, &loc.rec.name);
    let (kind, orientation) = (Kind::from_i32(loc.rec.kind), loc.rec.orientation as u8);
    let mut t = crate::tel_op!("img.thumb.for_analysis", 3000);
    t.detail(|| src.display().to_string());
    let img = raw::catch(|| -> Result<Rgb> {
        let img = load_display_rgb(&src, kind, THUMB_LONG)?;
        Ok(jpeg::orient(jpeg::fit_long(img, THUMB_LONG)?, orientation))
    })
    .map_err(|e| anyhow!(e))?;
    if let Ok(bytes) = jpeg::encode_small(&img, THUMB_Q_SMALL) {
        let _ = st.images.thumbs.put(loc.rec.id, sig, thumbstore::Kind::Thumb, &bytes);
    }
    Ok(img)
}

/// A photo's cached thumbnail as JPEG bytes, made (and cached) when missing.
pub fn thumb_jpeg(st: &AppState, loc: &Located) -> Result<Vec<u8>> {
    let sig = sig48(&loc.rec);
    if let Some(data) = st.images.thumbs.get(loc.rec.id, sig, thumbstore::Kind::Thumb).or_else(|| st.images.legacy_thumb(loc.rec.id, sig)) {
        return Ok(data);
    }
    let src = scan::photo_path(st, &loc.folder_path, &loc.rec.name);
    let bytes = raw::catch(|| make_thumb(&src, Kind::from_i32(loc.rec.kind), loc.rec.orientation as u8, true)).map_err(|e| anyhow!(e))?;
    let _ = st.images.thumbs.put(loc.rec.id, sig, thumbstore::Kind::Thumb, &bytes);
    Ok(bytes)
}

/// Thumbnail store upkeep, in the background: moves thumbnails of the old layout into
/// packs, forgets thumbnails of photos that left the index or changed, and rewrites packs
/// that are mostly garbage. Always behind interactive work.
fn thumbstore_upkeep(st: &Arc<AppState>) {
    let wait = || {
        while st.images.busy() {
            std::thread::sleep(Duration::from_millis(200));
        }
    };
    // The version of every photo of the index.
    let current = || -> Option<HashMap<i64, u64>> {
        let c = st.db.get().ok()?;
        let mut q = c.prepare("SELECT id, size, mtime, orientation FROM photos").ok()?;
        let rows = q
            .query_map([], |r| Ok(PhotoRec { id: r.get(0)?, size: r.get(1)?, mtime: r.get(2)?, orientation: r.get(3)?, ..Default::default() }))
            .ok()?;
        Some(rows.flatten().map(|rec| (rec.id, sig48(&rec))).collect())
    };
    std::thread::sleep(Duration::from_secs(20));
    if st.images.thumbs.has_legacy() {
        let t = Instant::now();
        // Until the first scan, the index may not know every photo yet: keep everything.
        let known = current().filter(|m| !m.is_empty());
        let keep = |id: i64, sig: u64| known.as_ref().is_none_or(|m| m.get(&id) == Some(&sig));
        match st.images.thumbs.migrate_legacy(&keep, &wait) {
            Ok(n) => tracing::info!("thumbnails: moved {n} into pack files in {:.0}s", t.elapsed().as_secs_f64()),
            Err(e) => tracing::warn!("thumbnails: moving them into pack files stopped: {e:#}"),
        }
    }
    loop {
        std::thread::sleep(Duration::from_secs(180));
        // Only once the library has been scanned: before that, the index is incomplete.
        if st.progress.read().last_full_scan.is_none() {
            continue;
        }
        if let Some(cur) = current() {
            let _t = crate::tel_op!("thumbstore.gc", 10_000);
            let n = st.images.thumbs.gc(|id, sig| cur.get(&id) == Some(&sig));
            if n > 0 {
                tracing::debug!("thumbnails: {n} no longer needed");
            }
        }
        let mut freed = 0u64;
        loop {
            wait();
            let _t = crate::tel_op!("thumbstore.compact", 60_000);
            match st.images.thumbs.compact(&wait) {
                Ok(0) => break,
                Ok(b) => freed += b,
                Err(e) => {
                    tracing::warn!("thumbnails: compacting a pack failed: {e:#}");
                    break;
                }
            }
        }
        if freed > 0 {
            tracing::info!("thumbnails: compacted the packs, {} MB freed", freed / 1048576);
        }
        std::thread::sleep(Duration::from_secs(1800));
    }
}

/// Previews of recent imports, made ahead of the first look while nothing else is going
/// on (no viewer waiting, no thumbnails queued, no scan), at the size viewers ask for
/// most, and only up to 70% of the preview cache, so they never push out what was
/// actually viewed. Photos indexed before this ran (the library as it was) are left.
fn pregen_previews(st: &Arc<AppState>) {
    let since = {
        let Ok(c) = st.db.get() else { return };
        if let Some(v) = crate::db::get_meta(&c, "preview_sizes").and_then(|v| serde_json::from_str::<Vec<u64>>(&v).ok()) {
            st.images.restore_preview_sizes(&v);
        }
        match crate::db::get_meta(&c, "pregen_since").and_then(|v| v.parse::<i64>().ok()) {
            Some(v) => v,
            None => {
                let now = crate::db::now_ms();
                let _ = crate::db::set_meta(&c, "pregen_since", &now.to_string());
                now
            }
        }
    };
    let busy = || st.images.busy() || !st.images.queue.lock().0.is_empty() || st.progress.read().phase != "idle";
    loop {
        std::thread::sleep(Duration::from_secs(120));
        if !busy() {
            pregen_pass(st, since, &busy);
        }
    }
}

/// One pass of [`pregen_previews`]: returns how many previews it made.
pub fn pregen_pass(st: &AppState, since: i64, busy: &dyn Fn() -> bool) -> usize {
    let limit = st.images.preview_budget / 10 * 7;
    let mut used = dir_size(&st.images.previews_dir);
    let mut made = 0;
    if used >= limit {
        return 0;
    }
    {
        let long = st.images.preferred_preview_size();
        let from = (crate::db::now_ms() - st.cfg.pregen_days as i64 * 86_400_000).max(since + 3_600_000);
        let ids: Vec<i64> = st
            .db
            .get()
            .ok()
            .and_then(|c| {
                c.prepare(
                    "SELECT p.id FROM photos p JOIN folders f ON f.id = p.folder_id
                     WHERE p.added_at >= ?1 AND p.pair_of IS NULL AND f.is_reject = 0 ORDER BY p.added_at DESC LIMIT 2000",
                )
                .and_then(|mut q| q.query_map([from], |r| r.get(0))?.collect())
                .ok()
            })
            .unwrap_or_default();
        for id in ids {
            while busy() {
                std::thread::sleep(Duration::from_millis(250));
            }
            let Ok(conn) = st.db.get() else { break };
            let Ok(Some(loc)) = repo::load(&conn, id) else { continue };
            drop(conn);
            let out = st.images.preview_path(&loc.rec, long);
            if out.exists() {
                continue;
            }
            let src = scan::photo_path(st, &loc.folder_path, &loc.rec.name);
            let mut t = crate::tel_op!("img.preview.bg", 3000);
            t.detail(|| src.display().to_string());
            let res = raw::catch(|| make_preview(&src, Kind::from_i32(loc.rec.kind), long, &out, true));
            t.check(&res);
            drop(t);
            match res {
                Ok(()) => {
                    used += std::fs::metadata(&out).map(|m| m.len()).unwrap_or(0);
                    made += 1;
                }
                Err(e) => tracing::debug!("preview of {} not made ahead: {e}", src.display()),
            }
            if used >= limit {
                break;
            }
        }
    }
    made
}

/// Total size of the files in a cache directory (one level of sub folders).
fn dir_size(dir: &Path) -> u64 {
    let Ok(rd) = std::fs::read_dir(dir) else { return 0 };
    rd.flatten()
        .filter_map(|sub| std::fs::read_dir(sub.path()).ok())
        .flat_map(|rd2| rd2.flatten().filter_map(|f| f.metadata().ok().filter(|m| m.is_file()).map(|m| m.len())))
        .sum()
}

/// Mark a cached file as just used (the cache trims the least recently used first);
/// at most once an hour per file.
fn touch(path: &Path) {
    let old = std::fs::metadata(path).and_then(|m| m.modified()).map(|t| t.elapsed().unwrap_or_default() > Duration::from_secs(3600)).unwrap_or(false);
    if old && let Ok(f) = std::fs::File::options().write(true).open(path) {
        let _ = f.set_modified(std::time::SystemTime::now());
    }
}

/// Write a preview of `src` (sensor orientation, long edge `long`) to `out`; `small`: for
/// previews made in the background (see `jpeg::encode_small`).
fn make_preview(src: &Path, kind: Kind, long: usize, out: &Path, small: bool) -> Result<()> {
    let img = load_display_rgb(src, kind, long)?;
    let img = jpeg::fit_long(img, long)?;
    let bytes = if small { jpeg::encode_small(&img, PREVIEW_Q_SMALL)? } else { jpeg::encode(&img, PREVIEW_Q, false)? };
    write_atomic(out, &bytes)
}

/// A photo's thumbnail as JPEG bytes (upright, long edge `THUMB_LONG`); `small`: made in
/// the background (see `jpeg::encode_small`).
fn make_thumb(src: &Path, kind: Kind, orientation: u8, small: bool) -> Result<Vec<u8>> {
    let img = load_display_rgb(src, kind, THUMB_LONG)?;
    let img = jpeg::fit_long(img, THUMB_LONG)?;
    let img = jpeg::orient(img, orientation);
    if small { jpeg::encode_small(&img, THUMB_Q_SMALL) } else { jpeg::encode(&img, THUMB_Q, false) }
}

/// Delete the oldest cached previews beyond `budget` bytes (cache directory only).
fn trim_dir(dir: &Path, budget: u64) {
    let mut files: Vec<(std::time::SystemTime, u64, PathBuf)> = Vec::new();
    let mut total = 0u64;
    let Ok(rd) = std::fs::read_dir(dir) else { return };
    for sub in rd.flatten() {
        let Ok(rd2) = std::fs::read_dir(sub.path()) else { continue };
        for f in rd2.flatten() {
            if let Ok(md) = f.metadata() {
                if md.is_file() {
                    total += md.len();
                    files.push((md.modified().unwrap_or(std::time::UNIX_EPOCH), md.len(), f.path()));
                }
            }
        }
    }
    if total <= budget {
        return;
    }
    files.sort_by_key(|f| f.0);
    let target = budget * 8 / 10;
    for (_, len, p) in files {
        if total <= target {
            break;
        }
        if p.starts_with(dir) && std::fs::remove_file(&p).is_ok() {
            total -= len;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use cancel::Cancelled;

    fn tiny_dng() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/tiny.dng")
    }

    #[test]
    fn viewer_work_stops_background_work() {
        let tmp = tempfile::tempdir().unwrap();
        let images = Images::new(&crate::config::Config::for_tests(tmp.path())).unwrap();
        let t = images.background_token();
        assert!(!t.is_cancelled() && !images.busy());
        let busy = images.viewer_work();
        assert!(t.is_cancelled() && images.busy());
        // Background work that starts later is not born cancelled.
        assert!(!images.background_token().is_cancelled());
        drop(busy);
        assert!(!images.busy());
    }

    /// Stopped is not failed: no LibRaw, no embedded preview, no error for culling to keep.
    #[test]
    fn a_cancelled_development_falls_back_to_nothing() {
        let t = CancelToken::new();
        t.cancel();
        let e = cancel::scope(&t, || raw::develop_path(&tiny_dng(), WbMode::Asshot, raw::UE_EV)).err().unwrap();
        assert!(e.is::<Cancelled>(), "{e:#}");
        let e = cancel::scope(&t, || raw::bayer_path(&tiny_dng())).err().unwrap();
        assert!(e.is::<Cancelled>(), "{e:#}");
        let lut = tone::build_lut(ToneMode::Normal, RENDER_BOOST_EV);
        let e = cancel::scope(&t, || crate::cull::measure::load(&tiny_dng(), Kind::Raw, 1, &lut)).err().unwrap();
        assert!(e.is::<Cancelled>(), "{e:#}");
        // Not cancelled: develops as before.
        assert!(cancel::scope(&CancelToken::new(), || raw::develop_path(&tiny_dng(), WbMode::Asshot, raw::UE_EV)).is_ok());
    }

    /// The viewer's requests for one photo share one development, which is then cached.
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn requests_share_a_development() {
        let tmp = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config::for_tests(tmp.path());
        std::fs::create_dir_all(cfg.photos_root.join("Shoot")).unwrap();
        std::fs::copy(tiny_dng(), cfg.photos_root.join("Shoot/T.DNG")).unwrap();
        let state = crate::build_state(cfg).await.unwrap();
        assert!(scan::sync_tree(&state).unwrap());
        let folder: i64 = state.db.get().unwrap().query_row("SELECT id FROM folders WHERE path = 'Shoot'", [], |r| r.get(0)).unwrap();
        scan::scan_folder(&state, folder, true).unwrap();
        let id: i64 = state.db.get().unwrap().query_row("SELECT id FROM photos", [], |r| r.get(0)).unwrap();
        let loc = repo::load(&state.db.get().unwrap(), id).unwrap().unwrap();
        let (a, b) = tokio::join!(state.images.developed(&state, &loc, WbMode::Asshot, true), state.images.developed(&state, &loc, WbMode::Asshot, true));
        let (a, b) = (a.unwrap(), b.unwrap());
        assert!(Arc::ptr_eq(&a, &b));
        assert!(Arc::ptr_eq(&a, &state.images.developed(&state, &loc, WbMode::Asshot, true).await.unwrap()));
        // The photo being viewed kept its sensor data for 1:1 tiles.
        assert!(state.images.bayers.lock().len() == 1);
        assert_eq!(state.images.dev_flights_running(), 0);
    }
}
