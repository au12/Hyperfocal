// Builds small files with real structure for the tests: TIFF-based RAW, JPEG with EXIF,
// Canon CR3 and Fuji RAF, each carrying a maker, a model and capture times.

import Foundation

struct ExifFields {
    var make: String? = nil
    var model: String? = nil
    /// TIFF DateTime (0x0132).
    var modified: String? = nil
    /// DateTimeOriginal (0x9003).
    var original: String? = nil
    /// DateTimeDigitized (0x9004).
    var digitized: String? = nil
    /// The stars it was given in the camera, in an XMP packet written as Canon's are.
    var stars: Int? = nil
}

/// The packet Canon's cameras put in every photo (read off an EOS R6 file), with these stars.
func cameraXMP(_ stars: Int) -> [UInt8] {
    Array(
        ("<?xpacket begin='\u{FEFF}' id='W5M0MpCehiHzreSzNTczkc9d'?><x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"><xmp:Rating>\(stars)</xmp:Rating></rdf:Description></rdf:RDF></x:xmpmeta>"
            + String(repeating: " ", count: 400) + "<?xpacket end='w'?>").utf8)
}

private func u16(_ v: Int, _ little: Bool) -> [UInt8] {
    little ? [UInt8(v & 255), UInt8(v >> 8 & 255)] : [UInt8(v >> 8 & 255), UInt8(v & 255)]
}

private func u32(_ v: Int, _ little: Bool) -> [UInt8] {
    little
        ? [UInt8(v & 255), UInt8(v >> 8 & 255), UInt8(v >> 16 & 255), UInt8(v >> 24 & 255)]
        : [UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]
}

/// One IFD with ASCII entries and optional pointers (LONG), placed at `at`; returns its
/// bytes (the IFD followed by the strings that don't fit inline).
private func ifd(at: Int, ascii: [(Int, String)], pointers: [(Int, Int)], xmp: [UInt8]? = nil, little: Bool) -> [UInt8] {
    let count = ascii.count + pointers.count + (xmp == nil ? 0 : 1)
    var table: [UInt8] = u16(count, little)
    var data: [UInt8] = []
    let dataStart = at + 2 + count * 12 + 4
    for (tag, text) in ascii {
        let bytes = Array(text.utf8) + [0]
        table += u16(tag, little) + u16(2, little) + u32(bytes.count, little)
        if bytes.count <= 4 {
            table += bytes + [UInt8](repeating: 0, count: 4 - bytes.count)
        } else {
            table += u32(dataStart + data.count, little)
            data += bytes
            if data.count % 2 == 1 { data.append(0) }
        }
    }
    if let xmp = xmp {
        table += u16(0x02BC, little) + u16(1, little) + u32(xmp.count, little) + u32(dataStart + data.count, little)
        data += xmp
        if data.count % 2 == 1 { data.append(0) }
    }
    for (tag, target) in pointers {
        table += u16(tag, little) + u16(4, little) + u32(1, little) + u32(target, little)
    }
    table += u32(0, little)
    return table + data
}

/// A TIFF: IFD0 with maker, model and DateTime, and an Exif IFD with the capture times.
func tiffBytes(_ f: ExifFields, little: Bool = true, magic: Int = 42, padding: Int = 0) -> [UInt8] {
    let xmp = f.stars.map { cameraXMP($0) }
    var ascii0: [(Int, String)] = []
    if let v = f.make { ascii0.append((0x010F, v)) }
    if let v = f.model { ascii0.append((0x0110, v)) }
    if let v = f.modified { ascii0.append((0x0132, v)) }
    var asciiExif: [(Int, String)] = []
    if let v = f.original { asciiExif.append((0x9003, v)) }
    if let v = f.digitized { asciiExif.append((0x9004, v)) }
    let header: [UInt8] = (little ? [0x49, 0x49] : [0x4D, 0x4D]) + u16(magic, little) + u32(8, little)
    // Lay IFD0 out once to learn its size, then again with the Exif IFD's real position.
    let probe = ifd(at: 8, ascii: ascii0, pointers: asciiExif.isEmpty ? [] : [(0x8769, 0)], xmp: xmp, little: little)
    let exifAt = 8 + probe.count
    let first = ifd(at: 8, ascii: ascii0, pointers: asciiExif.isEmpty ? [] : [(0x8769, exifAt)], xmp: xmp, little: little)
    let exif = asciiExif.isEmpty ? [] : ifd(at: exifAt, ascii: asciiExif, pointers: [], little: little)
    return header + first + exif + filler(padding)
}

/// A TIFF whose IFD0 holds the Exif tags themselves, as a CR3's CMT2 box does.
private func exifOnlyTiff(_ f: ExifFields) -> [UInt8] {
    var ascii: [(Int, String)] = []
    if let v = f.original { ascii.append((0x9003, v)) }
    if let v = f.digitized { ascii.append((0x9004, v)) }
    return [0x49, 0x49] + u16(42, true) + u32(8, true) + ifd(at: 8, ascii: ascii, pointers: [], little: true)
}

/// Bytes that differ from file to file and along the file, so no two fixtures look alike.
func filler(_ count: Int, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) -> [UInt8] {
    guard count > 0 else { return [] }
    var x = seed | 1
    var out = [UInt8](repeating: 0, count: count)
    for i in 0..<count {
        x ^= x << 13
        x ^= x >> 7
        x ^= x << 17
        out[i] = UInt8(truncatingIfNeeded: x)
    }
    return out
}

func jpegBytes(_ f: ExifFields?, padding: Int = 256) -> [UInt8] {
    var out: [UInt8] = [0xFF, 0xD8]
    // JFIF header first, as cameras and phones write it.
    out += [0xFF, 0xE0, 0x00, 0x10] + Array("JFIF".utf8) + [0, 1, 1, 0, 0, 1, 0, 1, 0, 0]
    if let f = f {
        var fields = f
        fields.stars = nil  // a JPEG has them in a segment of its own, after the EXIF
        let tiff = tiffBytes(fields)
        let len = 2 + 6 + tiff.count
        out += [0xFF, 0xE1, UInt8(len >> 8), UInt8(len & 255)] + Array("Exif".utf8) + [0, 0] + tiff
        if let stars = f.stars {
            let packet = Array("http://ns.adobe.com/xap/1.0/\0".utf8) + cameraXMP(stars)
            out += [0xFF, 0xE1, UInt8((packet.count + 2) >> 8), UInt8((packet.count + 2) & 255)] + packet
        }
    }
    out += [0xFF, 0xDB, 0x00, 0x04, 0x00, 0x01]
    out += [0xFF, 0xDA, 0x00, 0x02] + filler(padding).map { $0 == 0xFF ? 0xFE : $0 } + [0xFF, 0xD9]
    return out
}

private func box(_ type: String, _ payload: [UInt8]) -> [UInt8] {
    u32(8 + payload.count, false) + Array(type.utf8) + payload
}

func cr3Bytes(_ f: ExifFields, padding: Int = 256) -> [UInt8] {
    let canon: [UInt8] = [0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0, 0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48]
    let ftyp = box("ftyp", Array("crx ".utf8) + u32(1, false) + Array("crx isom".utf8))
    var first = ExifFields()
    first.make = f.make
    first.model = f.model
    first.modified = f.modified
    let inner = box("CNCV", Array("CanonCR3_001/00.11.00/00.00.00".utf8)) + box("CMT1", tiffBytes(first)) + box("CMT2", exifOnlyTiff(f))
    let moov = box("moov", box("uuid", canon + inner) + box("mvhd", [UInt8](repeating: 0, count: 100)))
    // A 64-bit box size for the image data, as real files over 4 GB use.
    let payload = filler(padding)
    let mdat = u32(1, false) + Array("mdat".utf8) + u32(0, false) + u32(16 + payload.count, false) + payload
    let xmpID: [UInt8] = [0xBE, 0x7A, 0xCF, 0xCB, 0x97, 0xA9, 0x42, 0xE8, 0x9C, 0x71, 0x99, 0x94, 0x91, 0xE3, 0xAF, 0xAC]
    let xmp = f.stars.map { box("uuid", xmpID + cameraXMP($0)) } ?? []
    return ftyp + moov + xmp + mdat
}

func rafBytes(_ f: ExifFields, padding: Int = 256) -> [UInt8] {
    let jpeg = jpegBytes(f, padding: padding)
    var out = Array("FUJIFILMCCD-RAW 0201FF129502X-T3".utf8)
    out += [UInt8](repeating: 0, count: 84 - out.count)
    out += u32(160, false) + u32(jpeg.count, false)
    out += [UInt8](repeating: 0, count: 160 - out.count)
    return out + jpeg
}

// MARK: Scratch folders

final class Scratch {
    let path: String
    private let keep: Bool

    /// A new folder that is removed when the test is done with it.
    init(_ label: String) {
        path = NSTemporaryDirectory() + "hfimport-test-\(label)-\(randomHex(8))"
        keep = false
        try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    /// A folder that stays (check.sh's card).
    init(at path: String) {
        self.path = path
        keep = true
        try! FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    deinit { if !keep { try? FileManager.default.removeItem(atPath: path) } }

    @discardableResult
    func write(_ rel: String, _ bytes: [UInt8], modified: Date? = nil) -> String {
        let full = joinPath(path, rel)
        try! FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: full, contents: Data(bytes))
        if let m = modified {
            try! FileManager.default.setAttributes([.modificationDate: m], ofItemAtPath: full)
        }
        return full
    }

    @discardableResult
    func dir(_ rel: String) -> String {
        let full = joinPath(path, rel)
        try! FileManager.default.createDirectory(atPath: full, withIntermediateDirectories: true)
        return full
    }

    func exists(_ rel: String) -> Bool { fileExists(joinPath(path, rel)) }

    func read(_ rel: String) -> [UInt8]? { FileManager.default.contents(atPath: joinPath(path, rel)).map { Array($0) } }

    /// Every file under the folder, as sorted relative paths.
    func tree(_ rel: String = "") -> [String] {
        let base = rel.isEmpty ? path : joinPath(path, rel)
        guard let e = FileManager.default.enumerator(atPath: base) else { return [] }
        var out: [String] = []
        for case let p as String in e {
            if let st = fileStat(joinPath(base, p)), st.isFile { out.append(p) }
        }
        return out.sorted()
    }
}
