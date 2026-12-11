// Reads what filing a photo needs from the file itself: when it was taken and which
// camera took it. Covers JPEG, TIFF-based RAW (CR2, DNG, NEF, ARW, PEF, ORF, RW2, SRW,
// 3FR…), Canon CR3 and Fuji RAF with a few small reads; on a Mac anything else (HEIF,
// CRW, MRW, X3F) is asked of ImageIO.

import Foundation
#if canImport(ImageIO)
import ImageIO
#endif

/// A camera's local wall-clock time, as EXIF records it (no time zone).
struct WallTime: Equatable, Hashable, Codable {
    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int

    init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0, second: Int = 0) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
    }

    /// "2019:04:14 18:09:19"; "-" or "/" in the date and a "T" in the middle are accepted,
    /// and a date alone counts as midnight. Nil for a blank or impossible date, which is
    /// what a camera with an unset clock can write ("0000:00:00 00:00:00").
    init?(exif s: String) {
        var groups: [Int] = []
        var current: Int? = nil
        var digits = 0
        for ch in s.unicodeScalars.prefix(32) {
            if ch.value >= 48 && ch.value <= 57 {
                current = (current ?? 0) * 10 + Int(ch.value - 48)
                digits += 1
                if digits > 4 { return nil }
            } else {
                if let c = current { groups.append(c) }
                current = nil
                digits = 0
                if groups.count == 6 { break }
                if ch == "." || ch == "+" || ch == "Z" { break }  // fractions and zones follow the seconds
                if ch == "-" && groups.count > 3 { break }          // "-05:00" after the time
            }
        }
        if let c = current, groups.count < 6 { groups.append(c) }
        guard groups.count >= 3 else { return nil }
        while groups.count < 6 { groups.append(0) }
        let (y, mo, d, h, mi, sec) = (groups[0], groups[1], groups[2], groups[3], groups[4], groups[5])
        guard (1800...2200).contains(y), (1...12).contains(mo), (0...23).contains(h), (0...59).contains(mi), (0...60).contains(sec) else { return nil }
        let leap = (y % 4 == 0 && y % 100 != 0) || y % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard d >= 1, d <= days[mo - 1] else { return nil }
        self.init(year: y, month: mo, day: d, hour: h, minute: mi, second: min(sec, 59))
    }

    /// The EXIF form, "2019:04:14 18:09:19".
    var exif: String {
        String(format: "%04d:%02d:%02d %02d:%02d:%02d", year, month, day, hour, minute, second)
    }

    /// For people: "2019-04-14 18:09".
    var display: String {
        String(format: "%04d-%02d-%02d %02d:%02d", year, month, day, hour, minute)
    }
}

struct PhotoMeta: Equatable {
    var make: String?
    var model: String?
    /// DateTimeOriginal: when the shutter opened.
    var original: WallTime?
    /// DateTimeDigitized (exiftool's CreateDate).
    var digitized: WallTime?
    /// TIFF DateTime: when the file was last written, the capture time for a file straight from a camera.
    var modified: WallTime?
    /// How it was read: "jpeg", "tiff", "cr3", "raf", "imageio"; nil when nothing could be read.
    var container: String?

    /// "Canon EOS R6", "RICOH GR III": the model, with the maker in front when the model doesn't already name it.
    var camera: String? {
        guard let model = model, !model.isEmpty else { return make }
        guard let make = make, let first = make.split(separator: " ").first else { return model }
        return model.lowercased().hasPrefix(first.lowercased()) ? model : "\(first) \(model)"
    }
}

enum MetadataReader {
    static func read(_ s: ByteSource) -> PhotoMeta {
        var m = PhotoMeta()
        guard s.length >= 12, let h = s.bytes(at: 0, count: 12) else { return m }
        if h[0] == 0xFF && h[1] == 0xD8 {
            m.container = "jpeg"
            parseJPEG(s, into: &m)
        } else if Array(h[4..<8]) == Array("ftyp".utf8) {
            if Array(h[8..<12]) == Array("crx ".utf8) {
                m.container = "cr3"
                parseCR3(s, into: &m)
            }
        } else if let tag = s.ascii(0, count: 15), tag == "FUJIFILMCCD-RAW" {
            m.container = "raf"
            parseRAF(s, into: &m)
        } else if (h[0] == 0x49 && h[1] == 0x49) || (h[0] == 0x4D && h[1] == 0x4D) {
            if parseTIFF(s, into: &m) { m.container = "tiff" }
        }
        return m
    }

    static func read(path: String) -> PhotoMeta {
        var m = PhotoMeta()
        if let f = FileBytes(path: path) {
            m = read(f)
        }
        #if canImport(ImageIO)
        if m.original == nil || m.model == nil {
            fillFromImageIO(path, &m)
        }
        #endif
        return m
    }
}

private func cleanText(_ s: String?) -> String? {
    guard var t = s else { return nil }
    if let nul = t.firstIndex(of: "\0") { t = String(t[..<nul]) }
    t = t.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
}

// MARK: TIFF

/// TIFF's own magic, plus the ones Olympus ("OR", "SR") and Panasonic (0x55) use for the same structure.
private let tiffMagics: Set<UInt16> = [0x002A, 0x4F52, 0x5352, 0x0055]

@discardableResult
private func parseTIFF(_ s: ByteSource, into m: inout PhotoMeta) -> Bool {
    guard let h = s.bytes(at: 0, count: 8) else { return false }
    let little: Bool
    if h[0] == 0x49 && h[1] == 0x49 {
        little = true
    } else if h[0] == 0x4D && h[1] == 0x4D {
        little = false
    } else {
        return false
    }
    guard tiffMagics.contains(readU16(h, 2, little: little)) else { return false }
    var exifIFDs: [UInt64] = []
    parseIFD(s, at: UInt64(readU32(h, 4, little: little)), little: little, into: &m, exifIFDs: &exifIFDs)
    for p in exifIFDs.prefix(2) {
        var nested: [UInt64] = []
        parseIFD(s, at: p, little: little, into: &m, exifIFDs: &nested)
    }
    return true
}

private func parseIFD(_ s: ByteSource, at offset: UInt64, little: Bool, into m: inout PhotoMeta, exifIFDs: inout [UInt64]) {
    guard offset >= 8, let n16 = s.u16(offset, little: little) else { return }
    let n = Int(n16)
    guard n > 0, n <= 4096, let raw = s.bytes(at: offset + 2, count: n * 12) else { return }
    for i in 0..<n {
        let e = i * 12
        let tag = readU16(raw, e, little: little)
        let type = readU16(raw, e + 2, little: little)
        let count = readU32(raw, e + 4, little: little)
        switch tag {
        case 0x010F, 0x0110, 0x0132, 0x9003, 0x9004:
            guard type == 2, count > 0 else { continue }
            let len = Int(min(count, 256))
            let text: String?
            if count <= 4 {
                text = String(bytes: raw[(e + 8)..<(e + 8 + len)], encoding: .isoLatin1)
            } else {
                text = s.ascii(UInt64(readU32(raw, e + 8, little: little)), count: len)
            }
            guard let value = cleanText(text) else { continue }
            switch tag {
            case 0x010F: if m.make == nil { m.make = value }
            case 0x0110: if m.model == nil { m.model = value }
            case 0x0132: if m.modified == nil { m.modified = WallTime(exif: value) }
            case 0x9003: if m.original == nil { m.original = WallTime(exif: value) }
            default: if m.digitized == nil { m.digitized = WallTime(exif: value) }
            }
        case 0x8769:
            guard type == 4 || type == 13, count == 1 else { continue }
            exifIFDs.append(UInt64(readU32(raw, e + 8, little: little)))
        default:
            break
        }
    }
}

// MARK: JPEG

private func parseJPEG(_ s: ByteSource, into m: inout PhotoMeta) {
    var pos: UInt64 = 2
    var seen = 0
    while seen < 400, let h = s.bytes(at: pos, count: 4) {
        seen += 1
        guard h[0] == 0xFF else { return }
        let marker = h[1]
        if marker == 0xFF {  // fill byte
            pos += 1
            continue
        }
        if marker == 0xD8 || marker == 0x01 || (0xD0...0xD7).contains(marker) {  // no length
            pos += 2
            continue
        }
        if marker == 0xDA || marker == 0xD9 { return }  // image data: the headers are over
        let len = UInt64(h[2]) << 8 | UInt64(h[3])
        guard len >= 2 else { return }
        if marker == 0xE1, len >= 14, let id = s.bytes(at: pos + 4, count: 6), id == [0x45, 0x78, 0x69, 0x66, 0, 0],
           let tiff = SliceBytes(s, start: pos + 10, length: len - 8) {
            parseTIFF(tiff, into: &m)
            return
        }
        pos += 2 + len
    }
}

// MARK: Canon CR3 (ISO base media file; the EXIF sits in Canon's uuid box as small TIFFs)

private let canonUUID: [UInt8] = [0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0, 0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48]

/// Walks the boxes between `start` and `end`; `visit` gets a box's type and where its
/// contents start and end, and returns false to stop.
private func walkBoxes(_ s: ByteSource, from start: UInt64, to end: UInt64, _ visit: (String, UInt64, UInt64) -> Bool) {
    var pos = start
    var steps = 0
    while pos <= end, end - pos >= 8, steps < 10_000 {
        steps += 1
        guard let size32 = s.u32(pos, little: false), let type = s.ascii(pos + 4, count: 4) else { return }
        var header: UInt64 = 8
        var size = UInt64(size32)
        if size32 == 1 {
            guard let big = s.u64be(pos + 8) else { return }
            size = big
            header = 16
        } else if size32 == 0 {
            size = end - pos
        }
        guard size >= header, size <= end - pos else { return }
        if !visit(type, pos + header, pos + size) { return }
        pos += size
    }
}

private func parseCR3(_ s: ByteSource, into m: inout PhotoMeta) {
    walkBoxes(s, from: 0, to: s.length) { type, a, b in
        guard type == "moov" else { return true }
        walkBoxes(s, from: a, to: b) { type, a, b in
            guard type == "uuid", b - a >= 16, s.bytes(at: a, count: 16) == canonUUID else { return true }
            walkBoxes(s, from: a + 16, to: b) { type, a, b in
                // CMT1 is IFD0 (maker, model); CMT2 is the Exif IFD (when it was taken).
                if type == "CMT1" || type == "CMT2", let tiff = SliceBytes(s, start: a, length: b - a) {
                    parseTIFF(tiff, into: &m)
                }
                return true
            }
            return false
        }
        return false
    }
}

// MARK: Fuji RAF (a header that points at a full JPEG, which carries the EXIF)

private func parseRAF(_ s: ByteSource, into m: inout PhotoMeta) {
    guard let off = s.u32(84, little: false), let len = s.u32(88, little: false), off > 0, len > 4,
          let jpeg = SliceBytes(s, start: UInt64(off), length: min(UInt64(len), s.length > UInt64(off) ? s.length - UInt64(off) : 0)),
          jpeg.u8(0) == 0xFF, jpeg.u8(1) == 0xD8
    else { return }
    parseJPEG(jpeg, into: &m)
}

// MARK: ImageIO (Mac only): formats the reader above doesn't know

#if canImport(ImageIO)
private func fillFromImageIO(_ path: String, _ m: inout PhotoMeta) {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options),
          let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any]
    else { return }
    let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]
    let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
    if m.make == nil { m.make = cleanText(tiff?[kCGImagePropertyTIFFMake as String] as? String) }
    if m.model == nil { m.model = cleanText(tiff?[kCGImagePropertyTIFFModel as String] as? String) }
    if m.original == nil, let v = exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String { m.original = WallTime(exif: v) }
    if m.digitized == nil, let v = exif?[kCGImagePropertyExifDateTimeDigitized as String] as? String { m.digitized = WallTime(exif: v) }
    if m.modified == nil, let v = tiff?[kCGImagePropertyTIFFDateTime as String] as? String { m.modified = WallTime(exif: v) }
    if m.container == nil && (m.model != nil || m.original != nil) { m.container = "imageio" }
}
#endif
