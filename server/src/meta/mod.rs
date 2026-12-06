//! Reading metadata from image files and XMP sidecars. Reading only: nothing in
//! this module ever opens a file for writing.

pub mod exiftool;
pub mod heif;
pub mod regions;
pub mod xmp;

use crate::model::{Kind, PhotoRec, taken_to_secs};
use std::fs::File;
use std::io::{BufReader, Read, Seek, SeekFrom};
use std::path::Path;
use xmp::{Xmp, label_color};

/// Metadata found inside the image file itself.
#[derive(Debug, Default, Clone, serde::Serialize)]
pub struct FileMeta {
    pub width: Option<u32>,
    pub height: Option<u32>,
    pub orientation: u8,
    pub taken: Option<String>,
    pub make: Option<String>,
    pub model: Option<String>,
    pub lens: Option<String>,
    pub focal: Option<f64>,
    pub fnum: Option<f64>,
    pub exposure: Option<f64>,
    pub iso: Option<u32>,
    pub bias: Option<f64>,
    pub creator: Option<String>,
    pub rights: Option<String>,
    pub lat: Option<f64>,
    pub lon: Option<f64>,
    pub alt: Option<f64>,
    #[serde(skip)]
    pub xmp: Option<Xmp>,
}

/// f32 metadata values as tidy f64 (5.6, not 5.599999904632568).
fn round2(v: f32) -> f64 {
    (v as f64 * 100.0).round() / 100.0
}

fn clean(s: &str) -> Option<String> {
    let t = s.trim_matches(|c: char| c.is_whitespace() || c == '\0');
    if t.is_empty() { None } else { Some(t.to_string()) }
}

/// A camera's make and model as FlashRaw names them for its RAW files ("Canon",
/// "EOS R6"), from what EXIF says ("Canon", "Canon EOS R6"; "RICOH IMAGING COMPANY,
/// LTD.", "RICOH GR III"): a body's JPEGs, TIFFs and HEICs are then the same camera as
/// its RAW files, in the camera filter and for series.
pub fn camera_names(make: Option<&str>, model: Option<&str>) -> (Option<String>, Option<String>) {
    let Some(model) = model.and_then(clean) else { return (make.and_then(clean), None) };
    let mut m = flashraw_core::RawMetadata::default();
    m.make = make.unwrap_or("").to_string();
    m.model = model.clone();
    flashraw_formats::common::db_lookup(&mut m, "");
    (clean(&m.canonical_make).or_else(|| make.and_then(clean)), clean(&m.canonical_model).or(Some(model)))
}

/// Read the metadata embedded in a file (EXIF + embedded XMP).
pub fn read_file_meta(path: &Path, kind: Kind) -> Result<FileMeta, String> {
    match kind {
        Kind::Raw => read_raw_meta(path),
        Kind::Jpeg => read_jpeg_meta(path),
        Kind::Heic => read_heif_meta(path),
        _ => read_container_meta(path),
    }
}

/// FlashRaw first (in-process, fast), LibRaw when FlashRaw cannot read the file.
fn read_raw_meta(path: &Path) -> Result<FileMeta, String> {
    if crate::native::prefer_libraw() {
        return read_raw_meta_libraw(path);
    }
    match crate::images::raw::catch(|| read_raw_meta_flashraw(path)) {
        Ok(m) => Ok(m),
        Err(e) => read_raw_meta_libraw(path).map_err(|e2| format!("{e}; LibRaw: {e2}")),
    }
}

pub fn read_raw_meta_libraw(path: &Path) -> Result<FileMeta, String> {
    let m = crate::native::libraw_meta(path).map_err(|e| format!("{e:#}"))?;
    let mut out = FileMeta {
        width: Some(m.width).filter(|w| *w > 0),
        height: Some(m.height).filter(|h| *h > 0),
        orientation: m.orientation,
        taken: m.taken,
        make: m.make,
        model: m.model,
        lens: m.lens,
        focal: m.focal,
        fnum: m.fnum,
        exposure: m.exposure,
        iso: m.iso,
        creator: m.artist,
        lat: m.lat,
        lon: m.lon,
        alt: m.alt,
        ..Default::default()
    };
    if let Some(x) = m.xmp {
        let p = Xmp::parse(&x);
        if !p.is_empty() {
            out.xmp = Some(p);
        }
    }
    Ok(out)
}

pub fn read_raw_meta_flashraw(path: &Path) -> Result<FileMeta, String> {
    let raw = crate::images::raw::open_path(path).map_err(|e| e.to_string())?;
    Ok(flashraw_meta(&raw))
}

/// The metadata of a RAW file FlashRaw opened.
pub fn flashraw_meta(raw: &flashraw::FlashRaw) -> FileMeta {
    let m = raw.metadata();
    let mut out = FileMeta {
        width: Some(m.width).filter(|w| *w > 0),
        height: Some(m.height).filter(|h| *h > 0),
        orientation: m.orientation.exif() as u8,
        taken: m.capture_time.clone(),
        make: clean(&m.canonical_make).or_else(|| clean(&m.make)),
        model: clean(&m.canonical_model).or_else(|| clean(&m.model)),
        lens: m.lens.model.as_deref().and_then(clean),
        focal: m.exposure.focal_length.map(round2),
        fnum: m.exposure.f_number.map(round2),
        exposure: m.exposure.exposure_time,
        iso: m.exposure.iso,
        bias: m.exposure.exposure_bias.map(round2),
        creator: m.artist.as_deref().and_then(clean),
        rights: m.copyright.as_deref().and_then(clean),
        ..Default::default()
    };
    if let Some(g) = &m.gps {
        if let (Some(lat), Some(lon)) = (g.latitude, g.longitude) {
            if lat.is_finite() && lon.is_finite() && !(lat == 0.0 && lon == 0.0) {
                out.lat = Some(lat);
                out.lon = Some(lon);
                out.alt = g.altitude;
            }
        }
    }
    if let Some(x) = raw.xmp_bytes() {
        let p = Xmp::parse(x);
        if !p.is_empty() {
            out.xmp = Some(p);
        }
    }
    out
}

/// Header segments of a JPEG, read without touching the compressed image data.
#[derive(Default)]
pub struct JpegHeaders {
    pub exif: Option<Vec<u8>>,
    pub xmp: Option<Vec<u8>>,
    pub width: Option<u32>,
    pub height: Option<u32>,
}

pub fn read_jpeg_headers<R: Read + Seek>(r: &mut R) -> std::io::Result<JpegHeaders> {
    let mut h = JpegHeaders::default();
    let mut b2 = [0u8; 2];
    r.read_exact(&mut b2)?;
    if b2 != [0xFF, 0xD8] {
        return Err(std::io::Error::new(std::io::ErrorKind::InvalidData, "not a JPEG"));
    }
    for _ in 0..512 {
        // Find the next marker (skip fill bytes).
        let mut b = [0u8; 1];
        r.read_exact(&mut b)?;
        if b[0] != 0xFF {
            break;
        }
        let mut marker = 0xFFu8;
        while marker == 0xFF {
            r.read_exact(&mut b)?;
            marker = b[0];
        }
        if marker == 0xDA || marker == 0xD9 {
            break; // start of scan / end of image
        }
        if (0xD0..=0xD7).contains(&marker) || marker == 0x01 {
            continue;
        }
        r.read_exact(&mut b2)?;
        let len = u16::from_be_bytes(b2) as usize;
        if len < 2 {
            break;
        }
        let plen = len - 2;
        match marker {
            0xE1 => {
                let mut payload = vec![0u8; plen];
                r.read_exact(&mut payload)?;
                if payload.starts_with(b"Exif\0\0") && h.exif.is_none() {
                    h.exif = Some(payload[6..].to_vec());
                } else if payload.starts_with(b"http://ns.adobe.com/xap/1.0/\0") && h.xmp.is_none() {
                    h.xmp = Some(payload[29..].to_vec());
                }
            }
            0xC0..=0xCF if marker != 0xC4 && marker != 0xC8 && marker != 0xCC => {
                let mut sof = vec![0u8; plen.min(16)];
                r.read_exact(&mut sof)?;
                if sof.len() >= 5 {
                    h.height = Some(u16::from_be_bytes([sof[1], sof[2]]) as u32);
                    h.width = Some(u16::from_be_bytes([sof[3], sof[4]]) as u32);
                }
                if plen > sof.len() {
                    r.seek(SeekFrom::Current((plen - sof.len()) as i64))?;
                }
            }
            _ => {
                r.seek(SeekFrom::Current(plen as i64))?;
            }
        }
    }
    Ok(h)
}

fn read_jpeg_meta(path: &Path) -> Result<FileMeta, String> {
    let f = File::open(path).map_err(|e| e.to_string())?;
    jpeg_meta(&mut BufReader::with_capacity(64 * 1024, f))
}

/// The metadata of a JPEG (EXIF and embedded XMP).
pub fn jpeg_meta<R: Read + Seek>(r: &mut R) -> Result<FileMeta, String> {
    let h = read_jpeg_headers(r).map_err(|e| e.to_string())?;
    let mut out = FileMeta { orientation: 1, width: h.width, height: h.height, ..Default::default() };
    if let Some(ex) = h.exif {
        if let Ok(e) = exif::Reader::new().read_raw(ex) {
            apply_exif(&e, &mut out);
        }
    }
    if let Some(x) = h.xmp {
        let p = Xmp::parse(&x);
        if !p.is_empty() {
            out.xmp = Some(p);
        }
    }
    Ok(out)
}

/// HEIC/HEIF: read in pure Rust. The decoder shows the image upright (the container's
/// rotation and mirroring applied), so an EXIF or embedded-XMP orientation must not
/// rotate it again: the file's own orientation is always 1. A sidecar orientation
/// (a rotation made in Hyperfocal or another app) still applies on top.
fn read_heif_meta(path: &Path) -> Result<FileMeta, String> {
    heif_meta(heif::read(path)?)
}

/// The metadata of a HEIF file from what its container holds.
pub fn heif_meta(h: heif::HeifMeta) -> Result<FileMeta, String> {
    let mut out = FileMeta { orientation: 1, width: h.width, height: h.height, ..Default::default() };
    if let Some(ex) = h.exif {
        if let Ok(e) = exif::Reader::new().read_raw(ex) {
            apply_exif(&e, &mut out);
        }
    }
    out.orientation = 1;
    if let Some(x) = h.xmp {
        let mut p = Xmp::parse(&x);
        p.orientation = None;
        if !p.is_empty() {
            out.xmp = Some(p);
        }
    }
    Ok(out)
}

fn read_container_meta(path: &Path) -> Result<FileMeta, String> {
    let f = File::open(path).map_err(|e| e.to_string())?;
    Ok(container_meta(&mut BufReader::new(f)))
}

/// The EXIF metadata of a TIFF or PNG file.
pub fn container_meta<R: std::io::BufRead + Seek>(r: &mut R) -> FileMeta {
    let mut out = FileMeta { orientation: 1, ..Default::default() };
    if let Ok(e) = exif::Reader::new().read_from_container(r) {
        apply_exif(&e, &mut out);
    }
    out
}

/// The metadata of raw EXIF data (starting at its TIFF header), as a photo's file
/// metadata takes it.
pub fn exif_meta(data: &[u8]) -> FileMeta {
    let mut out = FileMeta { orientation: 1, ..Default::default() };
    if let Ok(e) = exif::Reader::new().read_raw(data.to_vec()) {
        apply_exif(&e, &mut out);
    }
    out
}

fn apply_exif(e: &exif::Exif, out: &mut FileMeta) {
    use exif::{In, Tag, Value};
    let ascii = |t: Tag| -> Option<String> {
        let f = e.get_field(t, In::PRIMARY)?;
        match &f.value {
            Value::Ascii(v) => v.first().and_then(|s| clean(&String::from_utf8_lossy(s))),
            _ => None,
        }
    };
    let num = |t: Tag| -> Option<f64> {
        let f = e.get_field(t, In::PRIMARY)?;
        match &f.value {
            Value::Rational(v) => v.first().map(|r| r.to_f64()),
            Value::SRational(v) => v.first().map(|r| r.to_f64()),
            Value::Short(v) => v.first().map(|x| *x as f64),
            Value::Long(v) => v.first().map(|x| *x as f64),
            _ => None,
        }
    };
    let rationals = |t: Tag| -> Option<Vec<f64>> {
        let f = e.get_field(t, In::PRIMARY)?;
        match &f.value {
            Value::Rational(v) => Some(v.iter().map(|r| r.to_f64()).collect()),
            _ => None,
        }
    };
    out.make = ascii(Tag::Make).or(out.make.take());
    out.model = ascii(Tag::Model).or(out.model.take());
    (out.make, out.model) = camera_names(out.make.as_deref(), out.model.as_deref());
    out.lens = ascii(Tag::LensModel).or(out.lens.take());
    out.focal = num(Tag::FocalLength).or(out.focal);
    out.fnum = num(Tag::FNumber).or(out.fnum);
    out.exposure = num(Tag::ExposureTime).or(out.exposure);
    out.iso = num(Tag::PhotographicSensitivity).map(|v| v as u32).or(out.iso);
    out.bias = num(Tag::ExposureBiasValue).or(out.bias);
    out.creator = ascii(Tag::Artist).or(out.creator.take());
    out.rights = ascii(Tag::Copyright).or(out.rights.take());
    if let Some(o) = num(Tag::Orientation) {
        let o = o as u8;
        if (1..=8).contains(&o) {
            out.orientation = o;
        }
    }
    if out.width.is_none() {
        out.width = num(Tag::PixelXDimension).or_else(|| num(Tag::ImageWidth)).map(|v| v as u32);
        out.height = num(Tag::PixelYDimension).or_else(|| num(Tag::ImageLength)).map(|v| v as u32);
    }
    if let Some(dt) = ascii(Tag::DateTimeOriginal).or_else(|| ascii(Tag::DateTimeDigitized)).or_else(|| ascii(Tag::DateTime)) {
        if let Some(mut s) = exif_datetime(&dt) {
            if let Some(off) = ascii(Tag::OffsetTimeOriginal).filter(|o| o.is_ascii()) {
                s.push_str(&off);
            }
            out.taken = Some(s);
        }
    }
    if let (Some(lat), Some(lon)) = (rationals(Tag::GPSLatitude), rationals(Tag::GPSLongitude)) {
        let dms = |v: &[f64]| -> f64 {
            v.first().copied().unwrap_or(0.0) + v.get(1).copied().unwrap_or(0.0) / 60.0 + v.get(2).copied().unwrap_or(0.0) / 3600.0
        };
        let mut la = dms(&lat);
        let mut lo = dms(&lon);
        if ascii(Tag::GPSLatitudeRef).as_deref() == Some("S") {
            la = -la;
        }
        if ascii(Tag::GPSLongitudeRef).as_deref() == Some("W") {
            lo = -lo;
        }
        if la.is_finite() && lo.is_finite() && !(la == 0.0 && lo == 0.0) {
            out.lat = Some(la);
            out.lon = Some(lo);
            out.alt = num(Tag::GPSAltitude).map(|a| {
                let below = e
                    .get_field(Tag::GPSAltitudeRef, In::PRIMARY)
                    .and_then(|f| f.value.get_uint(0))
                    .map(|v| v == 1)
                    .unwrap_or(false);
                if below { -a } else { a }
            });
        }
    }
}

/// An EXIF date ("YYYY:MM:DD HH:MM:SS") as ISO 8601 ("YYYY-MM-DDTHH:MM:SS"). The parts
/// are taken by byte position, so the first 19 bytes must be ASCII: a damaged date with
/// other bytes in it (read as U+FFFD, three bytes) had split a character and panicked.
fn exif_datetime(dt: &str) -> Option<String> {
    let b = dt.as_bytes().get(..19)?;
    if !b.is_ascii() {
        return None;
    }
    Some(format!("{}-{}-{}T{}", &dt[0..4], &dt[5..7], &dt[8..10], &dt[11..19]))
}

/// Merge file metadata and XMP layers into a record (sidecar wins over embedded XMP,
/// embedded XMP wins over EXIF).
pub fn merge_into(rec: &mut PhotoRec, file: &FileMeta, sidecar: Option<&Xmp>) {
    rec.width = file.width.map(|v| v as i64);
    rec.height = file.height.map(|v| v as i64);
    rec.orientation = file.orientation.max(1) as i32;
    rec.taken_str = file.taken.clone();
    rec.make = file.make.clone();
    rec.model = file.model.clone();
    rec.lens = file.lens.clone();
    rec.focal = file.focal;
    rec.fnum = file.fnum;
    rec.exposure = file.exposure;
    rec.iso = file.iso.map(|v| v as i64);
    rec.bias = file.bias;
    rec.creator = file.creator.clone();
    rec.rights = file.rights.clone();
    rec.lat = file.lat;
    rec.lon = file.lon;
    rec.alt = file.alt;
    rec.rating = 0;
    rec.label = None;
    rec.pick = 0;
    rec.title = None;
    rec.description = None;
    rec.keywords.clear();
    rec.hkeywords.clear();
    rec.city = None;
    rec.state = None;
    rec.country = None;
    rec.country_code = None;
    rec.sublocation = None;
    rec.regions = None;
    rec.persons.clear();

    for layer in [file.xmp.as_ref(), sidecar].into_iter().flatten() {
        apply_xmp(rec, layer);
    }
    rec.taken = rec.taken_str.as_deref().and_then(taken_to_secs);
}

fn apply_xmp(rec: &mut PhotoRec, x: &Xmp) {
    if let Some(v) = x.rating {
        rec.rating = v;
    }
    if x.label.is_some() {
        rec.label = x.label.clone();
    }
    if let Some(v) = x.pick {
        rec.pick = v;
    }
    if x.title.is_some() {
        rec.title = x.title.clone();
    }
    if x.description.is_some() {
        rec.description = x.description.clone();
    }
    if let Some(s) = &x.subject {
        rec.keywords = dedup(s.clone());
    }
    if let Some(s) = &x.hsubject {
        rec.hkeywords = dedup(s.clone());
    }
    if x.creator.is_some() {
        rec.creator = x.creator.clone();
    }
    if x.rights.is_some() {
        rec.rights = x.rights.clone();
    }
    if let (Some(lat), Some(lon)) = (x.lat, x.lon) {
        rec.lat = Some(lat);
        rec.lon = Some(lon);
        rec.alt = x.alt;
    }
    for (dst, src) in [
        (&mut rec.city, &x.city),
        (&mut rec.state, &x.state),
        (&mut rec.country, &x.country),
        (&mut rec.country_code, &x.country_code),
        (&mut rec.sublocation, &x.sublocation),
    ] {
        if src.is_some() {
            *dst = src.clone();
        }
    }
    if let Some(o) = x.orientation {
        rec.orientation = o as i32;
    }
    if x.regions.is_some() {
        rec.regions = x.regions.clone();
    }
    if let Some(p) = &x.persons {
        rec.persons = p.clone();
    }
    if rec.taken_str.is_none() {
        rec.taken_str = x.date_taken.clone();
    }
}

fn dedup(v: Vec<String>) -> Vec<String> {
    let mut seen = std::collections::HashSet::new();
    v.into_iter().filter(|s| seen.insert(s.to_lowercase())).collect()
}

pub fn lcolor(label: Option<&str>) -> Option<&'static str> {
    label.and_then(label_color)
}

/// Read and parse a sidecar file.
pub fn read_sidecar(path: &Path) -> Option<Xmp> {
    let data = std::fs::read(path).ok()?;
    if data.len() > 32 * 1024 * 1024 {
        return None;
    }
    Some(Xmp::parse(&data))
}

#[cfg(test)]
mod date_tests {
    use super::exif_datetime;

    #[test]
    fn exif_dates() {
        assert_eq!(exif_datetime("2013:06:08 11:14:40").as_deref(), Some("2013-06-08T11:14:40"));
        assert_eq!(exif_datetime("2013:06:08 11:14:40.123").as_deref(), Some("2013-06-08T11:14:40"));
        assert_eq!(exif_datetime("2013:06:08"), None);
        // A damaged date: bytes that are not ASCII used to panic (a character split).
        assert_eq!(exif_datetime("2013:\u{fffd}\u{fffd}:08 11:14:40"), None);
        assert_eq!(exif_datetime("20\u{e9}3:06:08 11:14:40"), None);
        assert_eq!(exif_datetime("2013:06:08 11:14:4\u{e9}0"), None);
    }

    /// A JPEG whose EXIF date holds bytes that are not ASCII: its metadata reads (the
    /// write path reads it outside the scanner's panic guard) and the date is left out.
    #[test]
    fn damaged_exif_date_does_not_panic() {
        // EXIF (little endian): IFD0 -> ExifIFD with DateTimeOriginal "2013:\xff\xff:08 11:14:40".
        let mut tiff: Vec<u8> = b"II*\0\x08\0\0\0".to_vec();
        // IFD0: one entry, ExifIFD pointer (0x8769, LONG) -> offset 26.
        tiff.extend_from_slice(&1u16.to_le_bytes());
        tiff.extend_from_slice(&0x8769u16.to_le_bytes());
        tiff.extend_from_slice(&4u16.to_le_bytes());
        tiff.extend_from_slice(&1u32.to_le_bytes());
        tiff.extend_from_slice(&26u32.to_le_bytes());
        tiff.extend_from_slice(&0u32.to_le_bytes());
        // ExifIFD at 26: DateTimeOriginal (0x9003, ASCII, 20) -> offset 44.
        tiff.extend_from_slice(&1u16.to_le_bytes());
        tiff.extend_from_slice(&0x9003u16.to_le_bytes());
        tiff.extend_from_slice(&2u16.to_le_bytes());
        tiff.extend_from_slice(&20u32.to_le_bytes());
        tiff.extend_from_slice(&44u32.to_le_bytes());
        tiff.extend_from_slice(&0u32.to_le_bytes());
        assert_eq!(tiff.len(), 44);
        tiff.extend_from_slice(b"2013:\xff\xff:08 11:14:40\0");
        let app1 = [b"Exif\0\0".as_slice(), &tiff].concat();
        let seg = |m: u8, body: &[u8]| [&[0xFF, m][..], &((body.len() + 2) as u16).to_be_bytes(), body].concat();
        let jpeg = [vec![0xFF, 0xD8], seg(0xE1, &app1), seg(0xC0, &[8, 0, 8, 0, 8, 1, 1, 0x11, 0]), vec![0xFF, 0xD9]].concat();
        let t = tempfile::tempdir().unwrap();
        let p = t.path().join("damaged.jpg");
        std::fs::write(&p, jpeg).unwrap();
        let m = super::read_file_meta(&p, crate::model::Kind::Jpeg).unwrap();
        assert_eq!(m.taken, None);
        assert_eq!((m.width, m.height), (Some(8), Some(8)));
    }
}

#[cfg(test)]
mod camera_tests {
    use super::camera_names;

    fn names(make: &str, model: &str) -> (String, String) {
        let (a, b) = camera_names(Some(make), Some(model));
        (a.unwrap_or_default(), b.unwrap_or_default())
    }

    /// The cameras of a real library (the debug report of 2026-11-28): the JPEGs and TIFFs
    /// of a body listed apart from its RAW files ("Canon EOS R6" next to "EOS R6").
    #[test]
    fn exif_cameras_take_the_names_of_their_raw_files() {
        let s = |a: &str, b: &str| (a.to_string(), b.to_string());
        assert_eq!(names("Canon", "Canon EOS R6"), s("Canon", "EOS R6"));
        assert_eq!(names("Canon", "Canon EOS 5D Mark IV"), s("Canon", "EOS 5D Mark IV"));
        assert_eq!(names("RICOH IMAGING COMPANY, LTD.", "RICOH GR III"), s("Ricoh", "GR III"));
        assert_eq!(names("Apple", "iPhone 5s"), s("Apple", "iPhone 5s"));
        // What older versions stored (the make put in front): named the same way.
        assert_eq!(names("Apple", "Apple iPhone 5s"), s("Apple", "iPhone 5s"));
        assert_eq!(names("DJI", "DJI FC8482").1, "FC8482");
        // Named twice gives the same names.
        let (a, b) = names("Canon", "Canon EOS R6");
        assert_eq!(names(&a, &b), s("Canon", "EOS R6"));
        assert_eq!(camera_names(None, None), (None, None));
        assert_eq!(camera_names(Some("Canon"), None), (Some("Canon".into()), None));
    }
}
