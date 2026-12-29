// Tests of the core (Sources/Core): reading capture dates and cameras, filing rules,
// the verified copy, duplicates, holding and delivering; Open in's links are tested in
// OpenInTests.swift. No XCTest needed:
//   mac-import/test.sh

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

setvbuf(stdout, nil, _IOLBF, 0)

// check.sh asks for the tests' card as a folder: build/core-tests --make-card FOLDER
// (--make-big-card: three 6 MB photos, enough to watch a copy's speed.)
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--make-card" {
    makeCard(Scratch(at: CommandLine.arguments[2]))
    exit(0)
}
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--make-big-card" {
    let card = Scratch(at: CommandLine.arguments[2])
    for n in 1...3 {
        let f = ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:0\(n)")
        card.write("DCIM/100CANON/IMG_100\(n).CR3", cr3Bytes(f, padding: 6_000_000))
    }
    exit(0)
}

// --make-picture-card FOLDER COUNT BYTES: COUNT JPEGs of about BYTES each, and one RAW
// file, for the checks of several uploads at once.
if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--make-picture-card", let pictures = Int(CommandLine.arguments[3]),
    let bytes = Int(CommandLine.arguments[4])
{
    let card = Scratch(at: CommandLine.arguments[2])
    for n in 1...max(pictures, 1) {
        let f = ExifFields(make: "Canon", model: "Canon EOS R6", original: String(format: "2026:12:05 10:%02d:%02d", n / 60, n % 60))
        card.write(String(format: "DCIM/100CANON/IMG_%04d.JPG", n), jpegBytes(f, padding: bytes))
    }
    card.write("DCIM/100CANON/IMG_0001.CR3", cr3Bytes(ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:01"), padding: 5000))
    exit(0)
}

// --make-mixed-card FOLDER RAWS RAW_BYTES PICTURES PICTURE_BYTES: that many RAW files and
// JPEGs of about those sizes, for check-mac.sh's imports of several files at once from a
// real card image and through a real share.
if CommandLine.arguments.count == 7, CommandLine.arguments[1] == "--make-mixed-card", let raws = Int(CommandLine.arguments[3]),
    let rawBytes = Int(CommandLine.arguments[4]), let pictures = Int(CommandLine.arguments[5]), let pictureBytes = Int(CommandLine.arguments[6])
{
    let card = Scratch(at: CommandLine.arguments[2])
    for n in 1...max(raws, 1) {
        let f = ExifFields(make: "Canon", model: "Canon EOS R6", original: String(format: "2026:12:05 11:%02d:%02d", n / 60, n % 60))
        card.write(String(format: "DCIM/100CANON/R6_%04d.CR3", n), cr3Bytes(f, padding: rawBytes) + [UInt8(n & 255)])
    }
    for n in 1...max(pictures, 1) {
        let f = ExifFields(make: "Canon", model: "Canon EOS R6", original: String(format: "2026:12:05 11:%02d:%02d", n / 60, n % 60))
        card.write(String(format: "DCIM/100CANON/R6_%04d.JPG", n), jpegBytes(f, padding: pictureBytes))
    }
    exit(0)
}

var failures = 0
var count = 0

func expect(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    count += 1
    if !ok {
        failures += 1
        print("FAIL (line \(line)): \(what())")
    }
}

func section(_ name: String) { print("· \(name)") }

#if canImport(Darwin)
let SOCK_STREAM_VALUE = SOCK_STREAM
#else
let SOCK_STREAM_VALUE = Int32(SOCK_STREAM.rawValue)
#endif

let utc = TimeZone(identifier: "UTC")!
let newYork = TimeZone(identifier: "America/New_York")!
/// 2026-12-10 22:00:00 UTC, the tests' "now".
let fixedNow = Date(timeIntervalSince1970: 1_796_940_000)

// MARK: Capture times

section("capture times")
do {
    let t = WallTime(exif: "2019:04:14 18:09:19")
    expect(t == WallTime(year: 2019, month: 4, day: 14, hour: 18, minute: 9, second: 19), "plain EXIF time: \(String(describing: t))")
    expect(t?.exif == "2019:04:14 18:09:19", "round trip")
    expect(WallTime(exif: "2019-04-14T18:09:19") == t, "ISO separators")
    expect(WallTime(exif: "2019:04:14 18:09:19.52") == t, "fraction of a second ignored")
    expect(WallTime(exif: "2021:05:10 11:02:58-04:00") == WallTime(year: 2021, month: 5, day: 10, hour: 11, minute: 2, second: 58), "zone ignored")
    expect(WallTime(exif: "2019:04:14 18:09:19Z") == t, "Z ignored")
    expect(WallTime(exif: "2019:04:14") == WallTime(year: 2019, month: 4, day: 14), "date alone is midnight")
    expect(WallTime(exif: "0000:00:00 00:00:00") == nil, "all zeros is no date")
    expect(WallTime(exif: "    :  :     :  :  ") == nil, "blank is no date")
    expect(WallTime(exif: "") == nil, "empty is no date")
    expect(WallTime(exif: "2019:02:30 10:00:00") == nil, "30 February is no date")
    expect(WallTime(exif: "2020:02:29 10:00:00") != nil, "29 February in a leap year")
    expect(WallTime(exif: "2019:13:01 10:00:00") == nil, "month 13")
    expect(WallTime(exif: "2019:04:14 25:00:00") == nil, "hour 25")
    expect(WallTime(exif: "20190414180919") == nil, "no separators")
    expect(WallTime(exif: "not a date") == nil, "words")
}

// MARK: Hashes

section("hashes")
do {
    func pure256(_ s: String) -> String {
        var h = PureSHA256()
        Array(s.utf8).withUnsafeBytes { h.update($0) }
        return hexString(h.finish())
    }
    func pure1(_ s: String) -> String {
        var h = PureSHA1()
        Array(s.utf8).withUnsafeBytes { h.update($0) }
        return hexString(h.finish())
    }
    let long = "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
    expect(pure256("") == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "SHA-256 of nothing")
    expect(pure256("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "SHA-256 abc")
    expect(pure256(long) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1", "SHA-256 two blocks")
    expect(pure1("") == "da39a3ee5e6b4b0d3255bfef95601890afd80709", "SHA-1 of nothing")
    expect(pure1("abc") == "a9993e364706816aba3e25717850c26c9cd0d89d", "SHA-1 abc")
    expect(pure1(long) == "84983e441c3bd26ebaae4aa1f95129e5e54670f1", "SHA-1 two blocks")
    expect(sha256Hex(Data("abc".utf8)) == pure256("abc"), "the app's SHA-256 agrees")
    expect(sha1Hex(Data("abc".utf8)) == pure1("abc"), "the app's SHA-1 agrees")

    // Fed in uneven pieces, the result is the same as in one go.
    let data = filler(200_003, seed: 7)
    var whole256 = PureSHA256()
    data.withUnsafeBytes { whole256.update($0) }
    var whole1 = PureSHA1()
    data.withUnsafeBytes { whole1.update($0) }
    var pieces256 = PureSHA256()
    var pieces1 = PureSHA1()
    var stream256 = SHA256Stream()
    var stream1 = SHA1Stream()
    var at = 0
    var step = 1
    while at < data.count {
        let n = min(step, data.count - at)
        data[at..<at + n].withUnsafeBytes {
            pieces256.update($0)
            pieces1.update($0)
            stream256.update($0)
            stream1.update($0)
        }
        at += n
        step = step * 3 % 977 + 1
    }
    let w256 = hexString(whole256.finish())
    let w1 = hexString(whole1.finish())
    expect(hexString(pieces256.finish()) == w256, "SHA-256 in pieces")
    expect(hexString(pieces1.finish()) == w1, "SHA-1 in pieces")
    expect(stream256.finish() == w256, "the app's SHA-256 on 200 KB")
    expect(stream1.finish() == w1, "the app's SHA-1 on 200 KB")
    expect(hexString([0x00, 0x0f, 0xa0, 0xff]) == "000fa0ff", "hex")
}

// MARK: Reading cameras and dates out of files

section("metadata")
do {
    let fields = ExifFields(
        make: "Canon", model: "Canon EOS 5DS R", modified: "2019:01:22 19:30:27", original: "2019:01:22 19:30:26", digitized: "2019:01:22 19:30:25")
    for little in [true, false] {
        let m = MetadataReader.read(MemoryBytes(tiffBytes(fields, little: little)))
        expect(m.make == "Canon" && m.model == "Canon EOS 5DS R", "TIFF \(little ? "II" : "MM") maker and model: \(m)")
        expect(m.original?.exif == "2019:01:22 19:30:26", "TIFF original")
        expect(m.digitized?.exif == "2019:01:22 19:30:25", "TIFF digitized")
        expect(m.modified?.exif == "2019:01:22 19:30:27", "TIFF modified")
        expect(m.container == "tiff", "TIFF container")
    }
    for magic in [0x4F52, 0x5352, 0x0055] {
        let m = MetadataReader.read(MemoryBytes(tiffBytes(fields, magic: magic)))
        expect(m.original?.exif == "2019:01:22 19:30:26", "Olympus/Panasonic magic \(String(magic, radix: 16))")
    }
    expect(MetadataReader.read(MemoryBytes(tiffBytes(fields, magic: 43))).container == nil, "an unknown magic isn't read as TIFF")

    let short = MetadataReader.read(MemoryBytes(tiffBytes(ExifFields(make: "GR", model: "X1", original: "2020:01:02 03:04:05"))))
    expect(short.make == "GR" && short.model == "X1", "strings short enough to sit inside the entry: \(short)")

    let jpeg = MetadataReader.read(MemoryBytes(jpegBytes(fields)))
    expect(jpeg.model == "Canon EOS 5DS R" && jpeg.original?.exif == "2019:01:22 19:30:26" && jpeg.container == "jpeg", "JPEG with EXIF: \(jpeg)")
    let bare = MetadataReader.read(MemoryBytes(jpegBytes(nil)))
    expect(bare.model == nil && bare.original == nil && bare.container == "jpeg", "JPEG without EXIF")

    let cr3 = MetadataReader.read(MemoryBytes(cr3Bytes(ExifFields(make: "Canon", model: "Canon EOS R6", modified: "2021:05:12 12:18:20", original: "2021:05:12 12:18:20"))))
    expect(cr3.make == "Canon" && cr3.model == "Canon EOS R6" && cr3.original?.exif == "2021:05:12 12:18:20" && cr3.container == "cr3", "CR3: \(cr3)")

    let raf = MetadataReader.read(MemoryBytes(rafBytes(ExifFields(make: "FUJIFILM", model: "X-T3", original: "2018:09:25 16:54:03"))))
    expect(raf.model == "X-T3" && raf.original?.exif == "2018:09:25 16:54:03" && raf.container == "raf", "RAF: \(raf)")

    // Damage must never crash or hang: cut every fixture short at every length, and try noise.
    for bytes in [tiffBytes(fields), jpegBytes(fields), cr3Bytes(fields), rafBytes(fields)] {
        for cut in stride(from: 0, to: bytes.count, by: 3) {
            _ = MetadataReader.read(MemoryBytes(Array(bytes[..<cut])))
        }
    }
    for seed in 1...200 {
        var noise = filler(600, seed: UInt64(seed))
        let heads: [[UInt8]] = [[0x49, 0x49, 0x2A, 0, 8, 0, 0, 0, 0xFF, 0xFF], [0xFF, 0xD8, 0xFF, 0xE1, 0xFF, 0xFF], [0, 0, 0, 1, 0x66, 0x74, 0x79, 0x70, 0x63, 0x72, 0x78, 0x20]]
        let head = heads[seed % heads.count]
        noise.replaceSubrange(0..<head.count, with: head)
        _ = MetadataReader.read(MemoryBytes(noise))
    }
    expect(true, "damaged files are survived")

    // The stars given in the camera.
    for stars in 0...5 {
        var f = fields
        f.stars = stars
        for (what, bytes) in [("CR2", tiffBytes(f)), ("big-endian TIFF", tiffBytes(f, little: false)), ("JPEG", jpegBytes(f)), ("CR3", cr3Bytes(f)), ("RAF", rafBytes(f))] {
            let m = MetadataReader.read(MemoryBytes(bytes))
            expect(m.rating == stars && m.original?.exif == "2019:01:22 19:30:26" && m.model == "Canon EOS 5DS R", "\(what) with \(stars) stars: \(m)")
        }
    }
    expect(jpeg.rating == nil && bare.rating == nil && cr3.rating == nil && raf.rating == nil, "a file that says nothing about stars")
    func rating(_ xml: String) -> Int? { xmpRating(Array(xml.utf8)) }
    expect(rating("<rdf:Description xmp:CreatorTool='x'\n xmp:Rating=\"4\" xmp:Label=\"Red\">") == 4 && rating("<a xmp:Rating = '2'/>") == 2, "stars as an attribute")
    expect(rating("<xmp:Rating> 3 </xmp:Rating>") == 3 && rating("<xmp:Rating>5.0</xmp:Rating>") == 5, "stars as an element")
    expect(rating("<xmp:RatingPercent>75</xmp:RatingPercent><xmp:Rating>4</xmp:Rating>") == 4 && rating("<xmp:RatingPercent>4</xmp:RatingPercent>") == nil, "a percentage isn't stars")
    expect(rating("<xmp:Rating>-1</xmp:Rating>") == nil && rating("<xmp:Rating>99</xmp:Rating>") == nil && rating("<xmp:Rating></xmp:Rating>") == nil && rating("<xmp:Rating/>") == nil, "a reject, nonsense and nothing aren't stars")
    expect(rating("<xmp:Rating") == nil && rating("<xmp:Rating>") == nil && rating("<a xmp:Rating=") == nil && rating("") == nil, "a packet that is cut off")
    var rated = fields
    rated.stars = 3
    for bytes in [tiffBytes(rated), jpegBytes(rated), cr3Bytes(rated), rafBytes(rated)] {
        for cut in stride(from: 0, to: bytes.count, by: 7) { _ = MetadataReader.read(MemoryBytes(Array(bytes[..<cut]))) }
    }

    expect(PhotoMeta(make: "Canon", model: "Canon EOS R6").camera == "Canon EOS R6", "camera: maker already in the model")
    expect(PhotoMeta(make: "RICOH IMAGING COMPANY, LTD.", model: "RICOH GR III").camera == "RICOH GR III", "camera: Ricoh")
    expect(PhotoMeta(make: "FUJIFILM", model: "X-T3").camera == "FUJIFILM X-T3", "camera: maker added")
    expect(PhotoMeta(make: "NIKON CORPORATION", model: "NIKON Z 6").camera == "NIKON Z 6", "camera: Nikon")
    expect(PhotoMeta(make: nil, model: "X").camera == "X" && PhotoMeta().camera == nil, "camera: missing parts")
}

// Real files, when a folder of them is given (the workflow downloads CC0 samples from raw.pixls.us).
if let samples = ProcessInfo.processInfo.environment["HFIMPORT_SAMPLES"], isDirectory(samples) {
    section("metadata of real files in \(samples)")
    let known: [(file: String, camera: String, taken: String)] = [
        ("GR3.DNG", "RICOH GR III", "2019:04:14 18:09:19"),
        ("GR3x.DNG", "RICOH GR IIIx", "2022:05:20 15:16:42"),
        ("R6.CR3", "Canon EOS R6", "2021:05:12 12:18:20"),
        ("R.CR3", "Canon EOS R", "2021:05:10 16:02:58"),
        ("5DSR.CR2", "Canon EOS 5DS R", "2019:01:22 19:30:26"),
        ("1DX.CR2", "Canon EOS-1D X", "2012:09:06 07:48:25"),
        ("Z6.NEF", "NIKON Z 6", "2019:11:29 17:13:55"),
        ("A7M3.ARW", "SONY ILCE-7M3", "2018:03:14 10:42:42"),
        ("XT3.RAF", "FUJIFILM X-T3", "2018:09:25 16:54:03"),
        ("GH5.RW2", "Panasonic DC-GH5", "2017:06:13 16:05:44"),
        ("EM1.ORF", "OLYMPUS E-M1MarkII", "2017:11:30 20:21:49"),
        ("K1.PEF", "RICOH PENTAX K-1", "2018:03:23 13:21:34"),
    ]
    var seen = 0
    for k in known {
        let path = joinPath(samples, k.file)
        guard fileExists(path) else { continue }
        seen += 1
        let m = MetadataReader.read(path: path)
        expect(m.camera == k.camera, "\(k.file) camera: \(String(describing: m.camera))")
        expect(m.original?.exif == k.taken, "\(k.file) taken: \(String(describing: m.original?.exif))")
        // Their cameras wrote "no stars" (0); the others say nothing about them.
        if ["R6.CR3", "R.CR3", "5DSR.CR2", "1DX.CR2", "Z6.NEF", "A7M3.ARW", "GH5.RW2"].contains(k.file) {
            expect(m.rating == 0, "\(k.file) stars: \(String(describing: m.rating))")
            // The same file as its camera writes it when the photo is rated: one digit differs.
            let zero = Array("<xmp:Rating>0<".utf8)
            var bytes = Array(FileManager.default.contents(atPath: path)!.prefix(1 << 20))
            if let at = bytes.indices.dropLast(zero.count).first(where: { bytes[$0] == zero[0] && bytes[$0..<$0 + zero.count].elementsEqual(zero) }) {
                bytes[at + zero.count - 2] = 0x34
                let there = MetadataReader.read(MemoryBytes(bytes))
                expect(there.rating == 4 && there.original == m.original, "\(k.file) with 4 stars: \(String(describing: there.rating))")
            } else {
                expect(false, "\(k.file) has its stars where they were")
            }
        } else {
            expect(m.rating == nil, "\(k.file) stars: \(String(describing: m.rating))")
        }
    }
    print("  \(seen) real files read")
    let rules = FolderRules()
    if fileExists(joinPath(samples, "GR3.DNG")) {
        let m = MetadataReader.read(path: joinPath(samples, "GR3.DNG"))
        expect(rules.folder(camera: m.camera, date: m.original ?? WallTime(year: 1, month: 1, day: 1)) == "2019/GRIII/04", "a real GR III file goes to 2019/GRIII/04")
    }
    if fileExists(joinPath(samples, "R6.CR3")) {
        let m = MetadataReader.read(path: joinPath(samples, "R6.CR3"))
        expect(rules.folder(camera: m.camera, date: m.original ?? WallTime(year: 1, month: 1, day: 1)) == "2021/0512", "a real R6 file goes to 2021/0512")
    }
}

// MARK: Which date files a photo

section("filing dates")
do {
    let created = Date(timeIntervalSince1970: 1_700_000_000)  // 2023-11-14 22:13:20 UTC
    let modified = Date(timeIntervalSince1970: 1_700_090_000)  // 2023-11-15 23:13:20 UTC
    var meta = PhotoMeta()
    meta.original = WallTime(exif: "2019:04:14 18:09:19")
    meta.digitized = WallTime(exif: "2019:04:15 00:00:00")
    meta.modified = WallTime(exif: "2019:04:16 00:00:00")
    var d = filedDate(meta: meta, created: created, modified: modified, now: fixedNow, zone: utc)
    expect(d.source == .exifOriginal && d.time.exif == "2019:04:14 18:09:19", "EXIF capture time first")
    meta.original = nil
    d = filedDate(meta: meta, created: created, modified: modified, now: fixedNow, zone: utc)
    expect(d.source == .exifDigitized && d.time.day == 15, "then EXIF create date")
    meta.digitized = nil
    d = filedDate(meta: meta, created: created, modified: modified, now: fixedNow, zone: utc)
    expect(d.source == .exifModified && d.time.day == 16, "then the EXIF file date")
    meta.modified = nil
    d = filedDate(meta: meta, created: created, modified: modified, now: fixedNow, zone: utc)
    expect(d.source == .fileCreated && d.time.exif == "2023:11:14 22:13:20", "no EXIF: the file's creation date: \(d)")
    d = filedDate(meta: meta, created: created, modified: modified, now: fixedNow, zone: newYork)
    expect(d.time.exif == "2023:11:14 17:13:20", "a file date is read in this Mac's time zone: \(d)")
    d = filedDate(meta: meta, created: nil, modified: modified, now: fixedNow, zone: utc)
    expect(d.source == .fileModified && d.time.day == 15, "no creation date: the modified date")
    d = filedDate(meta: meta, created: Date(timeIntervalSince1970: 315_532_800), modified: modified, now: fixedNow, zone: utc)
    expect(d.source == .fileModified, "a 1980 creation date (a card with no clock) isn't believed")
    d = filedDate(meta: meta, created: fixedNow.addingTimeInterval(30 * 86_400), modified: nil, now: fixedNow, zone: utc)
    expect(d.source == .importTime && d.time.exif == "2026:12:10 22:00:00", "a date in the future isn't believed; last resort is the import: \(d)")
    d = filedDate(meta: meta, created: nil, modified: nil, now: fixedNow, zone: newYork)
    expect(d.source == .importTime && d.time.exif == "2026:12:10 17:00:00", "date of import, in this Mac's time zone")
    expect(DateSource.exifOriginal.isExif && !DateSource.fileCreated.isExif, "which sources are EXIF")

    let t = WallTime(year: 2026, month: 12, day: 10, hour: 9, minute: 5, second: 7)
    expect(wallTime(date(t, in: newYork), in: newYork) == t, "wall time to date and back")
}

// MARK: Folders

section("folders")
do {
    let rules = FolderRules()
    let day = WallTime(year: 2026, month: 12, day: 5)
    expect(rules.folder(camera: "Canon EOS R6", date: day) == "2026/1205", "default: YYYY/MMDD")
    expect(rules.folder(camera: "RICOH GR III", date: day) == "2026/GRIII/12", "GR III: YYYY/GRIII/MM")
    expect(rules.folder(camera: "RICOH GR IIIx", date: day) == "2026/GRIII/12", "GR IIIx counts as GR III")
    expect(rules.folder(camera: "ricoh gr iii hdf", date: day) == "2026/GRIII/12", "case doesn't matter")
    expect(rules.folder(camera: "RICOH GR II", date: day) == "2026/1205", "a GR II is not a GR III")
    expect(rules.folder(camera: "RICOH GR IV", date: day) == "2026/1205", "nor is a GR IV")
    expect(rules.folder(camera: nil, date: day) == "2026/1205", "no camera known: default")
    expect(rules.folder(camera: "Canon EOS R6", date: WallTime(year: 2026, month: 1, day: 9)) == "2026/0109", "zero padded")

    var custom = FolderRules(defaultFolder: "{YYYY}/{YYYY}-{MM}-{DD}", cameras: [CameraRule(match: "R6", folder: "{YY}/R6/{MM}/{DD}"), CameraRule(match: "  ", folder: "x")])
    expect(custom.folder(camera: "Canon EOS R6", date: day) == "26/R6/12/05", "custom camera rule")
    expect(custom.folder(camera: "Canon EOS R", date: day) == "2026/2026-12-05", "custom default; an empty match matches nothing")
    custom.defaultFolder = "{YYYY}/{oops}"
    expect(custom.folder(camera: "Canon EOS R", date: day) == "2026/1205", "a broken default falls back to YYYY/MMDD")
    custom.cameras = [CameraRule(match: "R6", folder: "../outside")]
    expect(custom.folder(camera: "Canon EOS R6", date: day) == "2026/1205", "a broken camera rule is skipped")

    expect(folderTemplateProblem("{YYYY}/{MM}{DD}") == nil, "good template")
    expect(folderTemplateProblem("Photos/{YYYY}") == nil, "fixed words are fine")
    for bad in ["", "  ", "/abs/{YYYY}", "~/x", "{YYY}/{MM}", "{YYYY", "YYYY}", "a//b", "a/", "../x", "a/./b", "{}"] {
        expect(folderTemplateProblem(bad) != nil, "bad template \"\(bad)\"")
    }
    expect(expandFolder("{YYYY}/a:b*c?/{MM}", date: day) == "2026/a_b_c_/12", "characters a share refuses are replaced")
    expect(expandFolder("{YYYY}/trailing. /{DD}", date: day) == "2026/trailing/05", "trailing dots and spaces go")
    expect(safeName("a\\b\"c<d>e|f") == "a_b_c_d_e_f", "safe name")
}

section("file kinds")
do {
    for n in ["IMG_1.CR3", "x.cr2", "R0000357.DNG", "a.NEF", "a.ARW", "a.RAF", "a.orf", "a.rw2", "a.pef", "a.3fr", "a.iiq", "a.x3f"] {
        expect(fileKind(name: n) == .raw, "\(n) is RAW")
    }
    for n in ["IMG_1.JPG", "a.jpeg", "a.jpe", "a.HIF", "a.heic", "a.heif"] { expect(fileKind(name: n) == .picture, "\(n) is a picture") }
    for n in ["MVI_1.MP4", "a.mov", "a.MTS", "a.crm", "a.insv", "a.lrv"] { expect(fileKind(name: n) == .video, "\(n) is a video") }
    for n in ["a.THM", "a.xmp", "a.txt", "noext", ".hidden", "a.tif", "a.png", "a.wav", "a."] { expect(fileKind(name: n) == .other, "\(n) is something else") }
    expect(splitName("IMG_0001.CR3") == ("IMG_0001", "CR3"), "split name")
    expect(splitName("a.b.c") == ("a.b", "c") && splitName("noext") == ("noext", "") && splitName(".hidden") == (".hidden", ""), "split odd names")
}

// MARK: Settings

section("settings")
do {
    var s = Settings()
    expect(!s.hasLibrary && !s.usesShare && s.shareURL == nil && s.expectedLibraryPath == "", "nothing set")
    expect(s.rules == FolderRules() && s.rejectFolder == "_Rejected" && s.holdByDefault == .none && s.sendHeldByItself && s.offerHold && s.askDelete && !s.autoImport, "defaults")
    let defaults = s.engineOptions(home: "/Users/adam")
    expect(defaults.slowBytesPerSecond == 5_000_000 && defaults.slowMinSecondsLeft == 300 && defaults.slowAfterSeconds == 15, "slow means under 5 MB/s with over 5 minutes left")
    expect(defaults.holdFolder == "/Users/adam/Pictures/Hyperfocal Import" && defaults.offerHold && defaults.hold == .none && defaults.rejectFolder == "_Rejected", "options from the settings")
    expect(!defaults.immichExpected, "no Immich address: pictures aren't expected to go anywhere")
    var withImmich = s
    withImmich.immichURL = "http://10.0.10.5:2283"
    expect(withImmich.engineOptions(home: "/Users/adam").immichExpected, "an Immich address: they are")
    s.server = " 10.0.10.5 "
    s.share = "Photo"
    s.user = "adam"
    s.folder = "/Library/"
    expect(s.usesShare && s.hasLibrary, "share set")
    expect(s.shareURL == "smb://adam@10.0.10.5/Photo", "share address: \(String(describing: s.shareURL))")
    expect(s.expectedLibraryPath == "/Volumes/Photo/Library", "expected path from the share: \(s.expectedLibraryPath)")
    s.libraryPath = "/Volumes/Photo/Library/"
    expect(s.expectedLibraryPath == "/Volumes/Photo/Library", "expected path as set")
    // Open in: would connecting the library's share bring a folder back?
    expect(s.expectedSharePoint == "/Volumes/Photo", "where the share is mounted: \(s.expectedSharePoint)")
    expect(s.shareHolds("/Volumes/Photo/Library") && s.shareHolds("/Volumes/Photo") && s.shareHolds("/Volumes/Photo/Other/2019"), "folders on the share")
    expect(!s.shareHolds("/Volumes/Photo2/Library") && !s.shareHolds("/Volumes") && !s.shareHolds("/") && !s.shareHolds("/Users/adam/Pictures"), "folders elsewhere")
    var whole = s
    whole.folder = ""
    whole.libraryPath = "/Volumes/Photo"
    expect(whole.expectedSharePoint == "/Volumes/Photo" && whole.shareHolds("/Volumes/Photo/2019"), "a share that is the library itself")
    var onDisk = Settings()
    onDisk.libraryPath = "/Volumes/Disk/Library"
    expect(onDisk.expectedSharePoint == "" && !onDisk.shareHolds("/Volumes/Disk/Library"), "a library on a disk has no share to connect")
    expect(smbURL(server: "tower.local", share: "Photo Library", user: "") == "smb://tower.local/Photo%20Library", "share with a space, no user")
    expect(smbURL(server: "nas", share: "p", user: "a b@c") == "smb://a%20b%40c@nas/p", "user with odd characters")
    expect(smbURL(server: "fe80::1", share: "p", user: "") == "smb://[fe80::1]/p", "IPv6 address")
    expect(smbURL(server: "nas:4450", share: "p", user: "") == "smb://nas:4450/p", "a port is kept")

    expect(parseShareSource("//adam@10.0.10.5/Photo") == ShareSource(user: "adam", server: "10.0.10.5", share: "Photo"), "mounted from: user, IP, share")
    expect(parseShareSource("//10.0.10.5/Photo") == ShareSource(user: "", server: "10.0.10.5", share: "Photo"), "mounted from: no user")
    expect(parseShareSource("//GUEST:@Tower._smb._tcp.local/Photo%20Library") == ShareSource(user: "GUEST", server: "Tower._smb._tcp.local", share: "Photo Library"), "mounted from: Bonjour name, encoded share")
    expect(parseShareSource("//WORKGROUP;adam@nas/share/sub") == ShareSource(user: "adam", server: "nas", share: "share"), "mounted from: domain and subfolder")
    expect(parseShareSource("/dev/disk3s1") == nil && parseShareSource("//host") == nil && parseShareSource("//host/") == nil, "not a share")
    expect(sameServer("Tower._smb._tcp.local", "tower") && sameServer("tower.local", "TOWER") && sameServer("10.0.10.5", "10.0.10.5"), "same server")
    expect(!sameServer("10.0.10.5", "10.0.10.6") && !sameServer("tower", "tower2"), "different servers")
    expect(cleanSubfolder("/a//b/../c/") == "a/b/c", "clean subfolder")

    expect(s.resolvedHoldFolder(home: "/Users/adam") == "/Users/adam/Pictures/Hyperfocal Import", "default holding folder")
    s.holdFolder = "~/Held"
    expect(s.resolvedHoldFolder(home: "/Users/adam") == "/Users/adam/Held", "holding folder with ~")

    let scratch = Scratch("settings")
    let path = joinPath(scratch.path, "deep/settings.json")
    s.rules.cameras.append(CameraRule(match: "R6", folder: "{YYYY}/R6"))
    s.immichURL = "http://10.0.10.5:2283"
    s.autoImport = true
    try! s.save(to: path)
    expect(Settings.load(from: path) == s, "saved and loaded")
    scratch.write("old.json", Array(#"{"server":"nas","share":"p","someFutureKey":1,"askDelete":false}"#.utf8))
    let old = Settings.load(from: joinPath(scratch.path, "old.json"))
    expect(old.server == "nas" && !old.askDelete && old.rules == FolderRules() && old.ejectWhenDone, "a file with missing and unknown keys keeps the defaults")
    scratch.write("bad.json", Array("not json".utf8))
    expect(Settings.load(from: joinPath(scratch.path, "bad.json")) == Settings(), "an unreadable file gives the defaults")

    // Where the library may be inside Hyperfocal's photo folder, for the copies it checks.
    var inside = Settings()
    expect(inside.placesInHyperfocal == [""] && inside.checkOnServer, "no library set: the same folder, and Hyperfocal may check copies")
    inside.libraryPath = "/Users/adam/Photos"
    expect(inside.placesInHyperfocal == [""], "a plain folder: only the same folder")
    inside.libraryPath = "/Volumes/Photo/Library/"
    expect(inside.placesInHyperfocal == ["", "Library", "Photo/Library"], "a folder on a volume: \(inside.placesInHyperfocal)")
    inside = Settings()
    inside.server = "tower"
    inside.share = " Photo "
    expect(inside.placesInHyperfocal == ["", "Photo"], "a share that is the library: \(inside.placesInHyperfocal)")
    inside.folder = "Library"
    expect(inside.placesInHyperfocal == ["", "Library", "Photo/Library"], "a folder inside the share: \(inside.placesInHyperfocal)")
    inside.folder = "/a/b/Library/"
    expect(inside.placesInHyperfocal == ["", "a/b/Library", "b/Library", "Library", "Photo/a/b/Library"], "a folder deep inside the share: \(inside.placesInHyperfocal)")
    inside.libraryPath = "/Volumes/Photo-1/a/b/Library"
    expect(inside.placesInHyperfocal.count == 5 && inside.placesInHyperfocal[1] == "a/b/Library", "the share and its folder decide, wherever this Mac mounted it")
    let asSet = inside.engineOptions(home: "/Users/adam")
    expect(asSet.checkOnServer && asSet.placesInHyperfocal == inside.placesInHyperfocal, "the engine gets them")
    inside.checkOnServer = false
    expect(!inside.engineOptions(home: "/Users/adam").checkOnServer, "checking on the server can be turned off")
    scratch.write("readback.json", Array(#"{"server":"nas","share":"p","checkOnServer":false}"#.utf8))
    expect(!Settings.load(from: joinPath(scratch.path, "readback.json")).checkOnServer && old.checkOnServer, "and is kept; a settings file from before has it on")

    expect(normalizeServerURL("10.0.10.5:2283/") == "http://10.0.10.5:2283", "address without a scheme")
    expect(normalizeServerURL(" https://photos.example.com/api/ ") == "https://photos.example.com", "address with /api and spaces")
    expect(normalizeServerURL("http://tower:2283") == "http://tower:2283", "plain address")
    expect(normalizeServerURL("") == nil && normalizeServerURL("http://") == nil, "not an address")
}

// MARK: Upload body

section("upload body")
do {
    // Nothing to ask is never sent: a real Immich answers 500 to a duplicate check with an
    // empty list. No server is needed to see that nothing is asked.
    if let nowhere = ImmichClient(url: "http://127.0.0.1:9", key: "k") {
        let asked = try? nowhere.check([])
        expect(asked != nil && asked?.isEmpty == true, "a duplicate check with nothing in it asks nothing")
    } else {
        expect(false, "a client for a plain address")
    }
    let body = ImmichClient.multipart(
        boundary: "B", fields: [("deviceId", "Hyperfocal Import"), ("fileCreatedAt", "2026-12-10T22:00:00.000Z")], fileField: "assetData",
        fileName: "IMG \"1\".JPG", file: Data([1, 2, 3]))
    let text = String(decoding: body, as: UTF8.self)
    expect(text.hasPrefix("--B\r\nContent-Disposition: form-data; name=\"deviceId\"\r\n\r\nHyperfocal Import\r\n--B\r\n"), "fields first")
    expect(text.contains("name=\"assetData\"; filename=\"IMG %221%22.JPG\"\r\nContent-Type: application/octet-stream\r\n\r\n"), "file part, quotes in the name encoded")
    expect(Array(body.suffix(12)) == [1, 2, 3] + Array("\r\n--B--\r\n".utf8), "file bytes, then the closing boundary")
}

// MARK: Import history

section("import history")
do {
    let scratch = Scratch("ledger")
    let path = joinPath(scratch.path, "state/imported.jsonl")
    func rec(_ key: String, _ kind: String, _ state: String, at: Double = 1) -> LedgerRecord {
        LedgerRecord(key: key, kind: kind, state: state, name: key, size: 1, dest: "2026/1205/" + key, hold: nil, sha256: nil, sha1: nil, asset: nil, at: at, filed: nil, filedBy: nil, modified: nil)
    }
    let a = Ledger(path: path)
    expect(a.count == 0, "starts empty")
    try! a.put(rec("a", LedgerRecord.library, LedgerRecord.imported))
    try! a.put(rec("a", LedgerRecord.immich, LedgerRecord.imported))
    try! a.put(rec("b", LedgerRecord.library, LedgerRecord.held, at: 5))
    try! a.put(rec("c", LedgerRecord.library, LedgerRecord.held, at: 3))
    try! a.put(rec("d", LedgerRecord.library, LedgerRecord.imported))
    try! a.forget(kind: LedgerRecord.library, key: "d")
    expect(a.count == 4, "four records")
    expect(a.record(kind: LedgerRecord.library, key: "a")?.state == LedgerRecord.imported, "found by kind and key")
    expect(a.record(kind: LedgerRecord.immich, key: "b") == nil, "kinds are separate")
    expect(a.held.map { $0.key } == ["c", "b"], "held, oldest first")

    let b = Ledger(path: path)
    expect(b.count == 4 && b.record(kind: LedgerRecord.library, key: "d") == nil, "persisted, forgotten record stays forgotten")
    try! b.put(rec("b", LedgerRecord.library, LedgerRecord.imported))
    expect(Ledger(path: path).held.map { $0.key } == ["c"], "the last line for a photo wins")

    // A torn last line (power cut) doesn't lose the rest.
    let fd = open(path, O_WRONLY | O_APPEND)
    _ = "{\"key\":\"torn".withCString { write(fd, $0, strlen($0)) }
    close(fd)
    let c = Ledger(path: path)
    expect(c.count == 4, "a torn line is skipped")
    try! c.forgetImported()
    expect(c.count == 1 && c.held.map { $0.key } == ["c"], "forgetting what was imported keeps what is held")
    expect(Ledger(path: path).count == 1, "and that is what is on disk")

    let none = Ledger()
    try! none.put(rec("x", LedgerRecord.library, LedgerRecord.imported))
    expect(none.count == 1, "a ledger without a file still remembers within the run")
}

// MARK: Reading a card

/// A card with two Canon bodies' files, a GR III, pictures, a video and clutter.
func makeCard(_ s: Scratch) {
    let r6 = ExifFields(make: "Canon", model: "Canon EOS R6", modified: "2026:12:05 14:03:22", original: "2026:12:05 14:03:22")
    var r6b = r6
    r6b.original = "2026:12:05 14:03:25"
    var r6late = r6
    r6late.original = "2026:12:06 00:10:00"
    let gr = ExifFields(make: "RICOH IMAGING COMPANY, LTD.", model: "RICOH GR III", modified: "2026:12:05 09:00:00", original: "2026:12:05 09:00:00")
    var rated = r6
    rated.stars = 3
    s.write("DCIM/100CANON/IMG_0001.CR3", cr3Bytes(rated, padding: 5000))
    s.write("DCIM/100CANON/IMG_0001.JPG", jpegBytes(rated, padding: 3000))
    s.write("DCIM/100CANON/IMG_0002.CR3", cr3Bytes(r6b, padding: 5000))
    s.write("DCIM/100CANON/IMG_0003.CR3", cr3Bytes(r6late, padding: 5000))
    s.write("DCIM/100CANON/MVI_0004.MP4", filler(2000))
    s.write("DCIM/100CANON/._IMG_0001.CR3", filler(100))
    s.write("DCIM/100RICOH/R0000001.DNG", tiffBytes(gr, padding: 6000))
    s.write("DCIM/100RICOH/R0000001.JPG", jpegBytes(gr, padding: 3000))
    s.write("DCIM/CANONMSC/M0100.CTG", filler(64))
    s.write("MISC/thumbs/T0001.JPG", jpegBytes(r6, padding: 100))
    s.write(".Spotlight-V100/store.db", filler(64))
    s.write("System Volume Information/x.CR2", tiffBytes(r6))
}

section("reading a card")
do {
    let card = Scratch("card")
    makeCard(card)
    let (listing, items) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc)
    expect(listing.scanned.hasSuffix("/DCIM"), "a card is read from its DCIM folder")
    let rels = items.map { $0.file.rel }
    expect(
        rels == [
            "DCIM/100CANON/IMG_0001.CR3", "DCIM/100CANON/IMG_0001.JPG", "DCIM/100CANON/IMG_0002.CR3", "DCIM/100CANON/IMG_0003.CR3",
            "DCIM/100CANON/MVI_0004.MP4", "DCIM/100RICOH/R0000001.DNG", "DCIM/100RICOH/R0000001.JPG", "DCIM/CANONMSC/M0100.CTG",
        ], "files in order; hidden files and folders outside DCIM left out: \(rels)")
    func route(_ rel: String) -> Route? { items.first { $0.file.rel == rel }?.route }
    expect(route("DCIM/100CANON/IMG_0001.CR3") == .library(folder: "2026/1205"), "R6 RAW to YYYY/MMDD")
    expect(route("DCIM/100CANON/IMG_0003.CR3") == .library(folder: "2026/1206"), "after midnight is the next day's folder")
    expect(route("DCIM/100RICOH/R0000001.DNG") == .library(folder: "2026/GRIII/12"), "GR III RAW to YYYY/GRIII/MM")
    expect(route("DCIM/100CANON/IMG_0001.JPG") == .immich && route("DCIM/100RICOH/R0000001.JPG") == .immich, "pictures to Immich")
    expect(route("DCIM/100CANON/MVI_0004.MP4") == .ignored && route("DCIM/CANONMSC/M0100.CTG") == .ignored, "videos and clutter ignored")
    expect(items.allSatisfy { $0.file.kind == .video || $0.file.kind == .other || $0.filed.source == .exifOriginal }, "photos filed by EXIF capture time")
    expect(items[0].key == "img_0001.cr3|\(items[0].file.size)|2026:12:05 14:03:22", "history key: \(items[0].key)")

    // No DCIM: the whole folder is read.
    let folder = Scratch("folder")
    folder.write("shoot/a.CR2", tiffBytes(ExifFields(make: "Canon", model: "Canon EOS R", original: "2024:03:02 10:00:00")))
    folder.write("b.NEF", filler(500), modified: Date(timeIntervalSince1970: 1_700_000_000))
    let (l2, i2) = try! scanSource(root: folder.path + "/", rules: FolderRules(), now: fixedNow, zone: utc)
    expect(l2.scanned == folder.path && i2.map { $0.file.rel } == ["b.NEF", "shoot/a.CR2"], "a folder without DCIM is read whole")
    let undated = i2[0]
    expect(!undated.filed.source.isExif && undated.route == .library(folder: "2023/1114"), "a RAW with no EXIF is filed by its file date: \(undated.filed) \(undated.route)")

    expect((try? scanSource(root: "/no/such/card-\(randomHex(6))", rules: FolderRules())) == nil, "a missing source is an error")
    var calls = 0
    _ = try? scanSource(root: card.path, rules: FolderRules(), isCancelled: { calls += 1; return calls > 3 })
    expect(calls > 3, "scanning can be stopped")
    let undatedKey = ledgerKey(name: "A.CR3", size: 5, filed: FiledDate(time: WallTime(year: 2026, month: 1, day: 1), source: .importTime))
    expect(undatedKey == "a.cr3|5|undated", "a photo filed by the import date has no date in its key")
}

// MARK: The verified copy

section("verified copy")
do {
    let s = Scratch("copy")
    let bytes = filler(9_000_000, seed: 42)  // more than two 4 MB chunks
    let src = s.write("card/IMG_1.CR3", bytes, modified: Date(timeIntervalSince1970: 1_600_000_000))
    let dst = s.dir("lib/2026/1205")
    var phases: [CopyPhase: Int] = [:]
    let r = try! copyVerified(source: src, sourceStat: fileStat(src)!, toDirectory: dst, name: "IMG_1.CR3") { n, phase, _ in phases[phase, default: 0] += n }
    expect(s.read("lib/2026/1205/IMG_1.CR3") == bytes, "the copy is the original")
    expect(r.sha256 == sha256Hex(Data(bytes)) && r.size == 9_000_000, "its SHA-256 and size are reported")
    expect(phases[.write] == 9_000_000 && phases[.verify] == 9_000_000, "every byte is written and read back: \(phases)")
    expect(abs(fileStat(r.path)!.modified.timeIntervalSince1970 - 1_600_000_000) < 2, "the copy keeps the original's date")
    expect(listDirectory(dst) == ["IMG_1.CR3"], "no temporary file is left")

    // Never replaces.
    let other = s.write("card/other.CR3", filler(1000))
    do {
        _ = try copyVerified(source: other, sourceStat: fileStat(other)!, toDirectory: dst, name: "IMG_1.CR3") { _, _, _ in }
        expect(false, "copying onto an existing file must fail")
    } catch let e as ImportError {
        expect(e.kind == .destination && e.code == EEXIST, "refused: \(e)")
    } catch { expect(false, "\(error)") }
    expect(s.read("lib/2026/1205/IMG_1.CR3") == bytes && listDirectory(dst) == ["IMG_1.CR3"], "the existing file is untouched")

    // A copy that doesn't read back the same is thrown away.
    var damaged = false
    do {
        _ = try copyVerified(source: other, sourceStat: fileStat(other)!, toDirectory: dst, name: "bad.CR3") { _, phase, _ in
            if phase == .write, !damaged, let part = listDirectory(dst)?.first(where: { isPartialName($0) }) {
                let fd = open(joinPath(dst, part), O_WRONLY)
                var b: UInt8 = 0x5A
                pwrite(fd, &b, 1, 10)
                var c: UInt8 = 0xA5
                pwrite(fd, &c, 1, 11)
                close(fd)
                damaged = true
            }
        }
        expect(false, "a damaged copy must fail")
    } catch let e as ImportError {
        expect(e.kind == .verify, "caught at read-back: \(e)")
    } catch { expect(false, "\(error)") }
    expect(damaged && listDirectory(dst) == ["IMG_1.CR3"], "nothing of the damaged copy remains")

    // A source that changes while it is copied.
    for rewriteInPlace in [false, true] {
        let moving = s.write("card/moving.CR3", filler(5000))
        let before = fileStat(moving)!
        var touched = false
        do {
            _ = try copyVerified(source: moving, sourceStat: before, toDirectory: dst, name: "moving.CR3") { _, phase, _ in
                guard phase == .write, !touched else { return }
                touched = true
                if rewriteInPlace {
                    // Same size, different bytes, a later time.
                    let fd = open(moving, O_WRONLY)
                    var b: UInt8 = 1
                    pwrite(fd, &b, 1, 100)
                    close(fd)
                    try! FileManager.default.setAttributes([.modificationDate: before.modified.addingTimeInterval(5)], ofItemAtPath: moving)
                } else {
                    let fd = open(moving, O_WRONLY | O_APPEND)
                    var b: UInt8 = 1
                    write(fd, &b, 1)
                    close(fd)
                }
            }
            expect(false, "a source that changed must fail")
        } catch let e as ImportError {
            expect(e.kind == .source, "source change noticed (\(rewriteInPlace ? "rewritten" : "grown")): \(e)")
        } catch { expect(false, "\(error)") }
        expect(listDirectory(dst) == ["IMG_1.CR3"], "nothing of it remains")
    }

    // Stopping part way leaves nothing.
    do {
        _ = try copyVerified(source: src, sourceStat: fileStat(src)!, toDirectory: dst, name: "stopped.CR3") { _, phase, _ in
            if phase == .write { throw ImportError(kind: .cancelled, message: "Stopped.") }
        }
        expect(false, "a stopped copy must throw")
    } catch let e as ImportError {
        expect(e.kind == .cancelled, "stopped")
    } catch { expect(false, "\(error)") }
    expect(listDirectory(dst) == ["IMG_1.CR3"], "a stopped copy leaves nothing")

    do {
        _ = try copyVerified(source: joinPath(s.path, "card/missing.CR3"), sourceStat: fileStat(src)!, toDirectory: dst, name: "x.CR3") { _, _, _ in }
        expect(false, "a missing source must fail")
    } catch let e as ImportError {
        expect(e.kind == .source, "missing source")
    } catch { expect(false, "\(error)") }
    do {
        _ = try copyVerified(source: src, sourceStat: fileStat(src)!, toDirectory: joinPath(s.path, "nowhere"), name: "x.CR3") { _, _, _ in }
        expect(false, "a missing folder must fail")
    } catch let e as ImportError {
        expect(e.kind == .destination && e.looksLikeLostConnection, "missing destination looks like a lost share: \(e)")
    } catch { expect(false, "\(error)") }

    // Empty files copy too.
    let empty = s.write("card/empty.CR3", [])
    let er = try! copyVerified(source: empty, sourceStat: fileStat(empty)!, toDirectory: dst, name: "empty.CR3") { _, _, _ in }
    expect(er.size == 0 && er.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", "an empty file")

    // A destination that vouches for the copy itself (a server that hashed it where it
    // lies): the copy isn't read back.
    do {
        let d = s.dir("lib/vouched")
        var phases: [CopyPhase: Int] = [:]
        var verifyTicks = 0
        var asked: [(copy: String, sha256: String, size: Int64, there: Int64?, named: Bool)] = []
        let r = try! copyVerified(
            source: src, sourceStat: fileStat(src)!, toDirectory: d, name: "IMG_1.CR3",
            confirm: { copy, sha, size in
                asked.append((copy, sha, size, fileStat(copy)?.size, fileExists(joinPath(d, "IMG_1.CR3"))))
                return true
            }
        ) { n, phase, _ in
            phases[phase, default: 0] += n
            if phase == .verify { verifyTicks += 1 }
        }
        expect(r.checkedOnServer && r.sha256 == sha256Hex(Data(bytes)) && s.read("lib/vouched/IMG_1.CR3") == bytes, "vouched for: the copy is the original and says how it was proven")
        expect(phases[.write] == 9_000_000 && (phases[.verify] ?? 0) == 0 && verifyTicks == 1, "written once, not read back; the check is announced: \(phases) \(verifyTicks)")
        expect(asked.count == 1 && asked[0].sha256 == r.sha256 && asked[0].size == 9_000_000, "asked once, with the checksum and size that came off the card")
        expect(
            asked.count == 1 && (asked[0].copy as NSString).deletingLastPathComponent == d && isPartialName((asked[0].copy as NSString).lastPathComponent)
                && asked[0].there == 9_000_000 && !asked[0].named,
            "asked about the whole copy under its temporary name, before it has its real one")
        expect(listDirectory(d) == ["IMG_1.CR3"] && abs(fileStat(r.path)!.modified.timeIntervalSince1970 - 1_600_000_000) < 2, "then named and dated as ever")

        // It can't say: read back as ever.
        var back = 0
        let r2 = try! copyVerified(source: src, sourceStat: fileStat(src)!, toDirectory: d, name: "IMG_2.CR3", confirm: { _, _, _ in false }) { n, phase, _ in
            if phase == .verify { back += n }
        }
        expect(!r2.checkedOnServer && back == 9_000_000 && s.read("lib/vouched/IMG_2.CR3") == bytes, "not vouched for: read back and compared")

        // It can't say, and the copy is damaged: caught by the read-back.
        var hurt = false
        do {
            _ = try copyVerified(
                source: other, sourceStat: fileStat(other)!, toDirectory: d, name: "bad.CR3",
                confirm: { copy, _, _ in
                    let fd = open(copy, O_WRONLY)
                    var b: UInt8 = 0x5A
                    pwrite(fd, &b, 1, 10)
                    var c: UInt8 = 0xA5
                    pwrite(fd, &c, 1, 11)
                    close(fd)
                    hurt = true
                    return false
                }
            ) { _, _, _ in }
            expect(false, "a damaged copy that isn't vouched for must fail")
        } catch let e as ImportError {
            expect(e.kind == .verify, "caught at read-back: \(e)")
        } catch { expect(false, "\(error)") }
        expect(hurt && listDirectory(d)?.sorted() == ["IMG_1.CR3", "IMG_2.CR3"], "nothing of it remains")

        // A source that changed is refused before anyone is asked to vouch for its copy.
        let moving = s.write("card/moving2.CR3", filler(5000))
        let before = fileStat(moving)!
        var touched = false
        var vouchAsked = false
        do {
            _ = try copyVerified(source: moving, sourceStat: before, toDirectory: d, name: "moving.CR3", confirm: { _, _, _ in vouchAsked = true; return true }) { _, phase, _ in
                guard phase == .write, !touched else { return }
                touched = true
                let fd = open(moving, O_WRONLY | O_APPEND)
                var b: UInt8 = 1
                write(fd, &b, 1)
                close(fd)
            }
            expect(false, "a source that changed must fail")
        } catch let e as ImportError {
            expect(e.kind == .source && !vouchAsked, "a changed source is refused before its copy is checked: \(e)")
        } catch { expect(false, "\(error)") }

        // Stop, just as the check would begin.
        do {
            _ = try copyVerified(source: src, sourceStat: fileStat(src)!, toDirectory: d, name: "stopped.CR3", confirm: { _, _, _ in vouchAsked = true; return true }) { _, phase, _ in
                if phase == .verify { throw ImportError(kind: .cancelled, message: "Stopped.") }
            }
            expect(false, "a stopped copy must throw")
        } catch let e as ImportError {
            expect(e.kind == .cancelled && !vouchAsked, "stopped before the check")
        } catch { expect(false, "\(error)") }
        expect(listDirectory(d)?.sorted() == ["IMG_1.CR3", "IMG_2.CR3"], "and nothing is left")
    }

    // A photo whose name begins with an underscore (a Canon set to Adobe RGB): its
    // temporary name never begins "._", which file servers take for a Mac's companion
    // file and hide or refuse.
    do {
        let part = partialName(for: "_MG_0001.CR2")
        expect(part.hasPrefix(".hf_MG_0001.CR2.") && !part.hasPrefix("._") && isPartialName(part), "a temporary name for _MG_0001.CR2: \(part)")
        expect(partialName(for: "__A.CR2").hasPrefix(".hf__A.CR2.") && partialName(for: "IMG_1.CR3").hasPrefix(".IMG_1.CR3."), "other names are as they were")
        let hex = partialName(for: "IMG_1.CR3").dropLast(".hfpart".count).suffix(8)
        expect(hex.count == 8 && hex.allSatisfy { "0123456789abcdef".contains($0) } && partialName(for: "IMG_1.CR3").count == ".IMG_1.CR3.".count + 8 + ".hfpart".count, "eight hex digits, as the server expects: \(hex)")
        let d = s.dir("lib/underscore")
        let u = s.write("card/_MG_0001.CR2", filler(3000, seed: 3))
        var seen: [String] = []
        let r = try! copyVerified(source: u, sourceStat: fileStat(u)!, toDirectory: d, name: "_MG_0001.CR2", confirm: { copy, _, _ in seen.append((copy as NSString).lastPathComponent); return true }) { _, _, _ in }
        expect(r.path == joinPath(d, "_MG_0001.CR2") && listDirectory(d) == ["_MG_0001.CR2"] && seen.count == 1 && seen[0].hasPrefix(".hf_MG_0001.CR2."), "the photo keeps its own name: \(seen)")
    }

    // Same head and tail.
    let a = s.write("cmp/a", bytes)
    var changedMiddle = bytes
    changedMiddle[4_000_000] ^= 1
    var changedHead = bytes
    changedHead[10] ^= 1
    var changedTail = bytes
    changedTail[bytes.count - 5] ^= 1
    expect(sameHeadAndTail(a, s.write("cmp/b", bytes), size: 9_000_000), "identical files match")
    expect(!sameHeadAndTail(a, s.write("cmp/c", changedHead), size: 9_000_000), "a different start doesn't")
    expect(!sameHeadAndTail(a, s.write("cmp/d", changedTail), size: 9_000_000), "a different end doesn't")
    expect(sameHeadAndTail(a, s.write("cmp/e", changedMiddle), size: 9_000_000), "the middle isn't looked at (that is what the full check is for)")
    expect(!sameHeadAndTail(a, s.write("cmp/f", Array(bytes.dropLast())), size: 9_000_000), "a different size doesn't")
    let small = s.write("cmp/s1", [1, 2, 3])
    expect(sameHeadAndTail(small, s.write("cmp/s2", [1, 2, 3]), size: 3) && !sameHeadAndTail(small, s.write("cmp/s3", [1, 2, 4]), size: 3), "small files")

    let whole = try! readWhole(a)
    expect(whole.data == Data(bytes) && whole.sha1 == sha1Hex(Data(bytes)), "a whole file and its SHA-1")
    expect((try? readWhole(a, limit: 100)) == nil, "a file over the limit is refused")
}

// MARK: Imports

/// Scans a card and imports it into a library folder with the given history.
struct Run {
    var items: [Item]
    var summary: ImportSummary
    var log: [String]
    func outcome(_ rel: String) -> ItemResult? {
        guard let i = items.firstIndex(where: { $0.file.rel == rel }) else { return nil }
        return summary.results[i]
    }
}

/// One file at a time unless `atOnce` says otherwise: most of these tests are about
/// what happens in which order.
func importCard(
    _ card: String, library: String?, ledger: Ledger, hold: String, includeGone: Bool = false, atOnce: Int = 1,
    configure: (inout EngineOptions, inout EngineHooks) -> Void = { _, _ in }
) -> Run {
    let (_, items) = try! scanSource(root: card, rules: FolderRules(), now: fixedNow, zone: utc)
    var options = EngineOptions(holdFolder: hold)
    options.zone = utc
    options.includeGone = includeGone
    options.parallelCopies = atOnce
    options.parallelUploads = atOnce
    var log: [String] = []
    var hooks = EngineHooks(library: {
        guard let l = library, isDirectory(l) else { throw ImportError(kind: .destination, message: "The share isn't mounted.") }
        return l
    })
    configure(&options, &hooks)
    let logged = hooks.log
    hooks.log = { line in
        log.append(line)
        logged(line)
    }
    let summary = ImportEngine(items: items, options: options, ledger: ledger, immich: nil, hyperfocal: nil, hooks: hooks).run()
    return Run(items: items, summary: summary, log: log)
}

let raw1 = "DCIM/100CANON/IMG_0001.CR3"
let raw2 = "DCIM/100CANON/IMG_0002.CR3"
let raw3 = "DCIM/100CANON/IMG_0003.CR3"
let rawGR = "DCIM/100RICOH/R0000001.DNG"
let jpg1 = "DCIM/100CANON/IMG_0001.JPG"

section("a first import, and the card again")
do {
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    makeCard(card)
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    var progress: [ImportProgress] = []
    var finished: [Int] = []
    let run = importCard(card.path, library: lib.path, ledger: ledger, hold: joinPath(state.path, "hold")) { _, hooks in
        hooks.progress = { progress.append($0) }
        hooks.finished = { i, _ in finished.append(i) }
    }
    expect(lib.tree() == ["2026/1205/IMG_0001.CR3", "2026/1205/IMG_0002.CR3", "2026/1206/IMG_0003.CR3", "2026/GRIII/12/R0000001.DNG"], "RAW files land in their folders: \(lib.tree())")
    expect(lib.read("2026/1205/IMG_0001.CR3") == card.read(raw1) && lib.read("2026/GRIII/12/R0000001.DNG") == card.read(rawGR), "and are the originals")
    expect(run.summary.count(.imported) == 4 && run.summary.count(.ignored) == 2, "4 imported, 2 ignored: \(run.summary.counts)")
    expect(run.outcome(raw1) == ItemResult(outcome: .imported, detail: "2026/1205/IMG_0001.CR3", verified: true), "result of one photo")
    expect(run.summary.count(.failed) == 2 && run.outcome(jpg1)?.detail.contains("Immich isn't set up") == true, "pictures need Immich set up: \(String(describing: run.outcome(jpg1)))")
    expect(run.summary.deletable.map { $0.rel } == [raw1, raw2, raw3, rawGR], "only the verified photos may be deleted: \(run.summary.deletable.map { $0.rel })")
    expect(run.summary.folders.map { "\($0.folder)=\($0.count)" } == ["2026/1205=2", "2026/1206=1", "2026/GRIII/12=1"], "new photos per folder")
    expect(!run.summary.stopped && run.summary.problem == nil && !run.summary.rescanAsked, "not stopped; no Hyperfocal to tell")
    expect(finished.sorted() == Array(0..<run.items.count), "every file is reported once")
    expect(progress.first?.activity == "Connecting to the library" && progress.first?.fraction == 0, "it says so while it connects")
    expect(progress.last?.raws == StageCount(done: 4, total: 4) && progress.last?.stage == .finishing, "and counts the RAW files: \(String(describing: progress.last?.raws))")
    expect(progress.last?.fraction == 1 && progress.dropFirst().allSatisfy { $0.fraction >= 0 && $0.fraction <= 1 && $0.count == 4 }, "progress runs to the end over 4 files")
    expect(zip(progress, progress.dropFirst()).allSatisfy { $0.fraction <= $1.fraction + 1e-9 }, "progress never goes back")
    expect(ledger.count == 4 && ledger.record(kind: LedgerRecord.library, key: run.items[0].key)?.dest == "2026/1205/IMG_0001.CR3", "the history knows them")
    expect(ledger.record(kind: LedgerRecord.library, key: run.items[0].key)?.sha256 == sha256Hex(Data(card.read(raw1)!)), "with their checksums")

    // The same card again: nothing is copied, everything is known.
    let before = lib.tree()
    let again = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: joinPath(state.path, "hold"))
    expect(again.summary.count(.present) == 4 && again.summary.count(.imported) == 0 && lib.tree() == before, "the card again: all already there")
    expect(again.outcome(raw1) == ItemResult(outcome: .present, detail: "2026/1205/IMG_0001.CR3", verified: true), "known to this Mac, so still safe to delete")
    expect(again.summary.deletable.count == 4, "deletable on a later visit too")

    // Rejected in Hyperfocal: it stays rejected.
    lib.dir("2026/1205/_Rejected")
    try! FileManager.default.moveItem(atPath: joinPath(lib.path, "2026/1205/IMG_0002.CR3"), toPath: joinPath(lib.path, "2026/1205/_Rejected/IMG_0002.CR3"))
    // Moved or deleted with another tool: left alone.
    try! FileManager.default.removeItem(atPath: joinPath(lib.path, "2026/1206/IMG_0003.CR3"))
    let third = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: joinPath(state.path, "hold"))
    expect(third.outcome(raw2) == ItemResult(outcome: .rejected, detail: "2026/1205/_Rejected/IMG_0002.CR3", verified: true), "a rejected photo isn't brought back: \(String(describing: third.outcome(raw2)))")
    expect(third.outcome(raw3) == ItemResult(outcome: .gone, detail: "2026/1206/IMG_0003.CR3", verified: false), "a photo that was removed isn't brought back, and isn't deletable")
    expect(!lib.exists("2026/1205/IMG_0002.CR3") && !lib.exists("2026/1206/IMG_0003.CR3"), "nothing was copied")
    expect(third.summary.deletable.map { $0.rel } == [raw1, raw2, rawGR], "the removed one may not be deleted from the card")

    // Asked to bring the removed one back.
    let fourth = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: joinPath(state.path, "hold"), includeGone: true)
    expect(fourth.outcome(raw3)?.outcome == .imported && lib.exists("2026/1206/IMG_0003.CR3"), "import again when asked")
    expect(fourth.outcome(raw2)?.outcome == .rejected, "a rejected one stays rejected even then")

    // The preview says the same without copying anything.
    let (_, items) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc)
    let plan = planImport(items: items, libraryRoot: lib.path, rejectFolder: "_Rejected", ledger: Ledger(path: ledger.path), includeGone: false)
    expect(
        plan == [.present(path: "2026/1205/IMG_0001.CR3"), .upload, .rejected(path: "2026/1205/_Rejected/IMG_0002.CR3"), .present(path: "2026/1206/IMG_0003.CR3"), .ignored, .present(path: "2026/GRIII/12/R0000001.DNG"), .upload, .ignored],
        "the preview: \(plan)")
}

section("a library that already has the photos (no history)")
do {
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    makeCard(card)
    // Put there by something else (the server's own script), one of them since rejected (lower-case folder).
    lib.write("2026/1205/IMG_0001.CR3", card.read(raw1)!)
    lib.write("2026/1205/_rejected/IMG_0002.CR3", card.read(raw2)!)
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    let (_, items) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc)
    let plan = planImport(items: items, libraryRoot: lib.path, rejectFolder: "_Rejected", ledger: ledger, includeGone: false)
    expect(plan[0] == .present(path: "2026/1205/IMG_0001.CR3") && plan[2] == .rejected(path: "2026/1205/_rejected/IMG_0002.CR3"), "found by content: \(plan)")
    expect(plan[3] == .copy(dest: "2026/1206/IMG_0003.CR3") && plan[5] == .copy(dest: "2026/GRIII/12/R0000001.DNG"), "the rest is new")
    expect(lib.tree().count == 2, "a preview copies nothing")

    let run = importCard(card.path, library: lib.path, ledger: ledger, hold: joinPath(state.path, "hold"))
    expect(run.outcome(raw1) == ItemResult(outcome: .present, detail: "2026/1205/IMG_0001.CR3", verified: false), "there already, but not verified by this Mac")
    expect(run.outcome(raw2) == ItemResult(outcome: .rejected, detail: "2026/1205/_rejected/IMG_0002.CR3", verified: false), "rejected already")
    expect(run.summary.count(.imported) == 2 && run.summary.deletable.map { $0.rel } == [raw3, rawGR], "only what this run verified may be deleted")
    expect(lib.tree().count == 4, "two files added")

    // No Immich set up: pictures have nowhere to go, which is not a failure.
    let noImmich = planImport(items: items, libraryRoot: lib.path, rejectFolder: "_Rejected", ledger: ledger, includeGone: false, immichSetUp: false)
    expect(noImmich[1] == .ignored && noImmich[6] == .ignored && noImmich[0] == .present(path: "2026/1205/IMG_0001.CR3"), "without Immich, pictures stay on the card: \(noImmich)")
    let quiet = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: joinPath(state.path, "hold")) { options, _ in options.immichExpected = false }
    expect(quiet.summary.count(.failed) == 0 && quiet.summary.count(.ignored) == 4 && quiet.outcome(jpg1)?.detail == "left on the card: Immich isn't set up", "and the import doesn't count them as failed: \(quiet.summary.counts)")
    let quietHold = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold-quiet")) { options, _ in
        options.immichExpected = false
        options.hold = .all
    }
    expect(quietHold.summary.count(.held) == 4 && quietHold.summary.count(.ignored) == 4, "nor are they held for an Immich that isn't there: \(quietHold.summary.counts)")

    // No library to check against: the preview says so.
    let blind = planImport(items: items, libraryRoot: nil, rejectFolder: "_Rejected", ledger: Ledger(), includeGone: false)
    expect(blind[0] == .unchecked(dest: "2026/1205/IMG_0001.CR3") && blind[1] == .upload && blind[4] == .ignored, "preview without the library: \(blind)")
    expect(Planned.copy(dest: "x").isWork && Planned.unchecked(dest: "x").isWork && Planned.upload.isWork && !Planned.present(path: "x").isWork && !Planned.ignored.isWork, "what counts as work")
}

section("two photos with one name")
do {
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    let shot = ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:00")
    var later = shot
    later.original = "2026:12:05 11:00:00"
    // Two bodies on one day both reached IMG_0001, and a third photo of that name is already in the library.
    card.write("DCIM/100CANON/IMG_0001.CR3", cr3Bytes(shot, padding: 4000))
    card.write("DCIM/101CANON/IMG_0001.CR3", cr3Bytes(later, padding: 4000))
    let existing = cr3Bytes(shot, padding: 4000)
    lib.write("2026/1205/img_0001.cr3", existing)
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    let (_, items) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc)
    let plan = planImport(items: items, libraryRoot: lib.path, rejectFolder: "_Rejected", ledger: ledger, includeGone: false)
    expect(plan == [.copy(dest: "2026/1205/IMG_0001-2.CR3"), .copy(dest: "2026/1205/IMG_0001-3.CR3")], "the preview gives each its own name: \(plan)")

    let run = importCard(card.path, library: lib.path, ledger: ledger, hold: joinPath(state.path, "hold"))
    expect(lib.tree() == ["2026/1205/IMG_0001-2.CR3", "2026/1205/IMG_0001-3.CR3", "2026/1205/img_0001.cr3"], "both imported beside it: \(lib.tree())")
    expect(lib.read("2026/1205/img_0001.cr3") == existing, "the photo that was there is untouched")
    expect(lib.read("2026/1205/IMG_0001-2.CR3") == card.read("DCIM/100CANON/IMG_0001.CR3") && lib.read("2026/1205/IMG_0001-3.CR3") == card.read("DCIM/101CANON/IMG_0001.CR3"), "each is its own photo")
    expect(run.summary.count(.imported) == 2, "two imported")

    let again = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: joinPath(state.path, "hold"))
    expect(again.summary.count(.present) == 2 && lib.tree().count == 3, "the card again: nothing new")
    // Even with the history lost, they are recognised under their -2 and -3 names.
    let amnesia = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"))
    expect(amnesia.summary.count(.present) == 2 && lib.tree().count == 3, "recognised by content under the names they were given: \(amnesia.summary.counts)")

    // The same photo twice on one card is imported once.
    let twice = Scratch("card")
    let same = cr3Bytes(shot, padding: 4000)
    twice.write("DCIM/100CANON/IMG_0009.CR3", same)
    twice.write("DCIM/101CANON/IMG_0009.CR3", same)
    let (_, t) = try! scanSource(root: twice.path, rules: FolderRules(), now: fixedNow, zone: utc)
    let tp = planImport(items: t, libraryRoot: lib.path, rejectFolder: "_Rejected", ledger: Ledger(), includeGone: false)
    expect(tp == [.copy(dest: "2026/1205/IMG_0009.CR3"), .present(path: "2026/1205/IMG_0009.CR3")], "a duplicate on the card: \(tp)")
    let tr = importCard(twice.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"))
    expect(tr.summary.count(.imported) == 1 && tr.summary.count(.present) == 1 && lib.tree().count == 4, "imported once")
}

section("holding on this Mac, and delivering")
do {
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    makeCard(card)
    let hold = joinPath(state.path, "hold")
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    let run = importCard(card.path, library: lib.path, ledger: ledger, hold: hold) { options, _ in options.hold = .all }
    expect(lib.tree().isEmpty, "nothing goes to the server")
    let held = Scratch.treeOf(hold)
    expect(
        held == ["2026/1205/IMG_0001.CR3", "2026/1205/IMG_0002.CR3", "2026/1206/IMG_0003.CR3", "2026/GRIII/12/R0000001.DNG", "Immich/IMG_0001.JPG", "Immich/R0000001.JPG"],
        "RAW files and pictures wait in the holding folder, laid out like the library: \(held)")
    expect(run.summary.count(.held) == 6 && run.summary.deletable.isEmpty, "held, and nothing may be deleted from the card: \(run.summary.counts)")
    expect(ledger.held.count == 6, "the history knows what waits")

    // The card again while they wait: still held, copied once.
    let again = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: hold) { options, _ in options.hold = .all }
    expect(again.summary.count(.held) == 6 && Scratch.treeOf(hold).count == 6, "the card again: still six held")
    // …and with the server back but nothing delivered yet, they aren't imported a second time.
    let direct = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: hold)
    expect(direct.outcome(raw1)?.outcome == .held && lib.tree().isEmpty, "a held photo isn't imported around its held copy")

    // Deliver. (No Immich here, so the pictures stay held.)
    let fresh = Ledger(path: ledger.path)
    let items = deliveryItems(ledger: fresh, zone: utc)
    expect(items.count == 6 && items.allSatisfy { $0.held != nil }, "six to deliver")
    var options = EngineOptions(holdFolder: hold)
    options.offerHold = false
    let hooks = EngineHooks(library: { lib.path })
    let summary = ImportEngine(items: items, options: options, ledger: fresh, immich: nil, hyperfocal: nil, hooks: hooks).run()
    expect(lib.tree() == ["2026/1205/IMG_0001.CR3", "2026/1205/IMG_0002.CR3", "2026/1206/IMG_0003.CR3", "2026/GRIII/12/R0000001.DNG"], "delivered to their folders: \(lib.tree())")
    expect(lib.read("2026/1206/IMG_0003.CR3") == card.read(raw3), "and are the originals")
    expect(summary.count(.imported) == 4 && summary.deletable.isEmpty, "four delivered; a delivery deletes nothing from a card")
    expect(Scratch.treeOf(hold) == ["Immich/IMG_0001.JPG", "Immich/R0000001.JPG"], "delivered copies leave the holding folder, empty folders with them: \(Scratch.treeOf(hold))")
    expect(fresh.held.count == 2 && fresh.record(kind: LedgerRecord.library, key: items.first { $0.file.name == "IMG_0001.CR3" }!.key)?.state == LedgerRecord.imported, "the history moves them to imported")
    expect(abs(fileStat(joinPath(lib.path, "2026/1205/IMG_0001.CR3"))!.modified.timeIntervalSince(fileStat(joinPath(card.path, raw1))!.modified)) < 2, "a delivered photo keeps the card file's date")

    // After delivery the card's photos are known and deletable.
    let after = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: hold)
    expect(after.summary.count(.present) == 4 && after.summary.deletable.count == 4, "after delivery the card's photos are known: \(after.summary.counts)")

    // A held copy that vanished is forgotten, so its card imports afresh.
    try! FileManager.default.removeItem(atPath: joinPath(hold, "Immich/IMG_0001.JPG"))
    let l3 = Ledger(path: ledger.path)
    expect(deliveryItems(ledger: l3, zone: utc).count == 1 && l3.held.count == 1, "a vanished held copy is forgotten")

    // The library already has a delivered photo's file: settled only if it is the same.
    let card2 = Scratch("card")
    let lib2 = Scratch("lib")
    let state2 = Scratch("state")
    let shot = ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:00")
    let bytes = cr3Bytes(shot, padding: 4000)
    card2.write("DCIM/100CANON/IMG_0007.CR3", bytes)
    let hold2 = joinPath(state2.path, "hold")
    let ledger2 = Ledger(path: joinPath(state2.path, "imported.jsonl"))
    _ = importCard(card2.path, library: nil, ledger: ledger2, hold: hold2) { options, _ in options.hold = .all }
    lib2.write("2026/1205/IMG_0007.CR3", bytes)
    var o2 = EngineOptions(holdFolder: hold2)
    o2.offerHold = false
    let d2 = deliveryItems(ledger: ledger2, zone: utc)
    let s2 = ImportEngine(items: d2, options: o2, ledger: ledger2, immich: nil, hyperfocal: nil, hooks: EngineHooks(library: { lib2.path })).run()
    expect(s2.results.first == ItemResult(outcome: .present, detail: "2026/1205/IMG_0007.CR3", verified: true) && Scratch.treeOf(hold2).isEmpty && ledger2.held.isEmpty, "same file already in the library: settled, held copy removed: \(s2.results)")
}

extension Scratch {
    static func treeOf(_ path: String) -> [String] {
        guard let e = FileManager.default.enumerator(atPath: path) else { return [] }
        var out: [String] = []
        for case let p as String in e {
            if let st = fileStat(joinPath(path, p)), st.isFile { out.append(p) }
        }
        return out.sorted()
    }
}

section("only the RAW files held, and the setting for it")
do {
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    makeCard(card)
    let hold = joinPath(state.path, "hold")
    var connected = 0
    var stages: [ImportStage] = []
    let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: hold) { options, hooks in
        options.hold = .raw
        options.immichExpected = false
        hooks.library = {
            connected += 1
            return lib.path
        }
        hooks.progress = { p in
            if stages.last != p.stage { stages.append(p.stage) }
            if p.stage == .raws { expect(p.raws.held && !p.pictures.held && p.holding, "the RAW files are the ones held") }
        }
    }
    expect(run.summary.count(.held) == 4 && lib.tree().isEmpty && Scratch.treeOf(hold).count == 4, "the RAW files wait here: \(run.summary.counts)")
    expect(connected == 0, "the library isn't even connected")
    expect(stages.last == .finishing, "the stages end with finishing: \(stages)")

    var slow = SlowServer(bytesPerSecond: 1, secondsLeft: 1, picturesLeft: 3, rawsLeft: 2)
    expect(slow.choices == [.raw, .all], "with pictures still going up: hold the RAW files, or everything")
    slow.picturesLeft = 0
    expect(slow.choices == [.raw], "with the pictures done there is only RAW to hold")
    slow = SlowServer(bytesPerSecond: 1, secondsLeft: 1, picturesLeft: 3, rawsLeft: 0)
    expect(slow.choices == [.all], "and with only pictures, all of them")

    func settings(_ json: String) -> Settings { try! JSONDecoder().decode(Settings.self, from: Data(json.utf8)) }
    expect(settings("{\"holdAlways\": true}").holdByDefault == .all, "the old switch is carried over")
    expect(settings("{\"holdAlways\": false}").holdByDefault == .none, "off as well")
    expect(settings("{\"holdAlways\": true, \"holdByDefault\": \"raw\"}").holdByDefault == .raw, "the new setting wins")
    expect(settings("{\"holdByDefault\": \"nonsense\"}").holdByDefault == .none, "an unknown value is the default")
}

section("a server that can't be reached, or is slow")
do {
    let card = Scratch("card")
    let state = Scratch("state")
    makeCard(card)
    let hold = joinPath(state.path, "hold")

    // Unreachable, and the answer is Stop.
    var asked: [(String, Bool)] = []
    let stop = importCard(card.path, library: nil, ledger: Ledger(), hold: hold) { options, hooks in
        options.immichExpected = false
        hooks.unreachable = { what, _, canHold in
            asked.append((what, canHold))
            return .stop
        }
    }
    expect(asked.count == 1 && asked[0].0 == "The library" && asked[0].1, "asked once, with holding on offer: \(asked)")
    expect(stop.summary.stopped && stop.summary.problem?.contains("The share isn't mounted") == true, "stopped, with the reason: \(String(describing: stop.summary.problem))")
    expect(stop.summary.count(.skipped) == 4 && stop.summary.count(.imported) == 0 && stop.summary.deletable.isEmpty, "nothing done: \(stop.summary.counts)")
    expect(Scratch.treeOf(hold).isEmpty, "nothing held")

    // Unreachable, and the answer is Hold.
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    let held = importCard(card.path, library: nil, ledger: ledger, hold: hold) { options, hooks in
        options.immichExpected = false
        hooks.unreachable = { _, _, _ in .hold }
    }
    expect(held.summary.count(.held) == 4 && !held.summary.stopped && Scratch.treeOf(hold).count == 4, "held instead: \(held.summary.counts)")

    // Holding not on offer: Hold isn't accepted as an answer.
    var answers: [UnreachableChoice] = [.hold, .retry, .stop]
    var offered: [Bool] = []
    let refused = importCard(card.path, library: nil, ledger: Ledger(), hold: joinPath(state.path, "hold2")) { options, hooks in
        options.offerHold = false
        hooks.unreachable = { _, _, canHold in
            offered.append(canHold)
            return answers.removeFirst()
        }
    }
    expect(offered == [false, false, false] && refused.summary.stopped && refused.summary.count(.held) == 0, "without the offer, holding isn't possible: \(offered)")

    // Try again, and the share is back.
    let lib = Scratch("lib")
    var tries = 0
    let retried = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold3")) { _, hooks in
        hooks.library = {
            tries += 1
            if tries == 1 { throw ImportError(kind: .destination, message: "The share isn't mounted.") }
            return lib.path
        }
        hooks.unreachable = { _, _, _ in .retry }
    }
    expect(retried.summary.count(.imported) == 4 && tries >= 2, "try again connects and imports: \(retried.summary.counts), \(tries) tries")

    // The share drops part way: one silent reconnect, then the import carries on.
    let lib2 = Scratch("lib")
    var dropped = false
    let recovered = importCard(card.path, library: lib2.path, ledger: Ledger(), hold: joinPath(state.path, "hold4")) { _, hooks in
        hooks.finished = { _, r in
            if r.outcome == .imported && !dropped {
                dropped = true
                try! FileManager.default.removeItem(atPath: lib2.path)  // the mount disappears
            }
        }
        hooks.library = {
            if dropped && !isDirectory(lib2.path) { try! FileManager.default.createDirectory(atPath: lib2.path, withIntermediateDirectories: true) }  // "remounted"
            return lib2.path
        }
    }
    expect(dropped && recovered.summary.count(.imported) == 4 && recovered.summary.count(.failed) == 2, "a dropped share is reconnected and the import finishes: \(recovered.summary.counts)")
}

do {
    // Slow server: three 5 MB files, every speed counts as slow.
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    for n in 1...3 {
        let f = ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:0\(n)")
        card.write("DCIM/100CANON/IMG_000\(n).CR3", cr3Bytes(f, padding: 5_000_000))
    }
    let hold = joinPath(state.path, "hold")
    func slow(_ o: inout EngineOptions) {
        o.slowBytesPerSecond = 1e15
        o.slowAfterSeconds = 0
        o.slowMinSecondsLeft = 0
    }
    var offers = 0
    let accepted = importCard(card.path, library: lib.path, ledger: Ledger(), hold: hold) { options, hooks in
        slow(&options)
        hooks.slowServer = { slow in
            offers += 1
            return slow.bytesPerSecond > 0 && slow.secondsLeft >= 0 && slow.choices == [.raw] ? .raw : .none
        }
    }
    expect(offers == 1, "the offer is made once: \(offers)")
    expect(accepted.summary.count(.imported) + accepted.summary.count(.held) == 3 && accepted.summary.count(.held) >= 1, "the rest is held: \(accepted.summary.counts)")
    expect(lib.tree().count == accepted.summary.count(.imported) && Scratch.treeOf(hold).count == accepted.summary.count(.held), "each photo is in exactly one place")
    expect(!lib.tree().contains { $0.contains(".hfpart") }, "the copy that was under way left nothing behind")
    expect(accepted.summary.deletable.count == accepted.summary.count(.imported), "only what reached the server may be deleted")

    let lib2 = Scratch("lib")
    offers = 0
    let declined = importCard(card.path, library: lib2.path, ledger: Ledger(), hold: joinPath(state.path, "hold2")) { options, hooks in
        slow(&options)
        hooks.slowServer = { _ in
            offers += 1
            return .none
        }
    }
    expect(offers == 1 && declined.summary.count(.imported) == 3, "declined: asked once, everything goes to the server: \(declined.summary.counts)")

    let lib3 = Scratch("lib")
    offers = 0
    let off = importCard(card.path, library: lib3.path, ledger: Ledger(), hold: joinPath(state.path, "hold3")) { options, hooks in
        slow(&options)
        options.offerHold = false
        hooks.slowServer = { _ in
            offers += 1
            return .all
        }
    }
    expect(offers == 0 && off.summary.count(.imported) == 3, "with the offer turned off nothing is asked")

    // A fast server is never called slow.
    let lib4 = Scratch("lib")
    offers = 0
    let fast = importCard(card.path, library: lib4.path, ledger: Ledger(), hold: joinPath(state.path, "hold4")) { options, hooks in
        options.slowBytesPerSecond = 1
        options.slowAfterSeconds = 0
        options.slowMinSecondsLeft = 0
        hooks.slowServer = { _ in
            offers += 1
            return .all
        }
    }
    expect(offers == 0 && fast.summary.count(.imported) == 3, "a fast server gets no offer")
}

section("stopping, room, and leftovers")
do {
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    makeCard(card)
    var done = 0
    let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
        options.immichExpected = false
        hooks.finished = { _, r in if r.outcome == .imported { done += 1 } }
        hooks.isCancelled = { done >= 2 }
    }
    expect(run.summary.stopped && run.summary.count(.imported) == 2 && run.summary.count(.skipped) == 2, "stopped after two: \(run.summary.counts)")
    expect(lib.tree().count == 2 && !lib.tree().contains { $0.contains(".hfpart") }, "what was done stays, nothing half-done remains")
    expect(run.summary.deletable.count == 2, "the two that finished are verified")

    // Leftovers of an interrupted copy: an old one is cleared, a fresh one (maybe another Mac, right now) is left.
    let old = lib.write("2026/1205/.IMG_0009.CR3.deadbeef.hfpart", filler(10), modified: Date().addingTimeInterval(-3 * 86_400))
    let recent = lib.write("2026/1205/.IMG_0010.CR3.cafebabe.hfpart", filler(10))
    let again = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"))
    expect(!fileExists(old) && fileExists(recent), "an old leftover is removed, a recent one kept")
    expect(again.summary.count(.imported) == 2 && again.summary.count(.present) == 2, "the rest of the card: \(again.summary.counts)")
    expect(isPartialName(".IMG_1.CR3.0a1b2c3d.hfpart") && !isPartialName("IMG_1.CR3") && !isPartialName(".DS_Store"), "what a leftover looks like")
    expect(partialName(for: "IMG_1.CR3").hasPrefix(".IMG_1.CR3.") && isPartialName(partialName(for: "IMG_1.CR3")), "temporary names are hidden")

    // A destination that is a file where a folder should be.
    let lib2 = Scratch("lib")
    lib2.write("2026", [1])
    let blocked = importCard(card.path, library: lib2.path, ledger: Ledger(), hold: joinPath(state.path, "hold"))
    expect(blocked.summary.count(.failed) == 6 && blocked.summary.count(.imported) == 0, "a blocked folder fails those photos: \(blocked.summary.counts)")
    expect(blocked.summary.failures.contains { $0.why.contains("Couldn't create the folder") }, "and says why: \(blocked.summary.failures.first?.why ?? "")")
    expect(lib2.read("2026") == [1], "the file in the way is untouched")
}

// MARK: Several files at once

/// A card of `count` Canon photos of about `bytes` each, taken on three days.
func plainCard(_ count: Int, bytes: Int) -> Scratch {
    let card = Scratch("card")
    for n in 1...count {
        let f = ExifFields(make: "Canon", model: "Canon EOS R6", original: String(format: "2026:12:%02d 10:00:%02d", 5 + n % 3, n))
        card.write(String(format: "DCIM/100CANON/IMG_%04d.CR3", n), cr3Bytes(f, padding: bytes))
    }
    return card
}

section("several files at once")
do {
    // Time is counted once, however many are at it.
    let clock = BusyClock()
    clock.enter()
    clock.enter()
    Thread.sleep(forTimeInterval: 0.05)
    clock.leave()
    let one = clock.seconds
    Thread.sleep(forTimeInterval: 0.05)
    clock.leave()
    let both = clock.seconds
    Thread.sleep(forTimeInterval: 0.03)
    expect(one >= 0.04 && both >= 0.09 && both < 1 && clock.seconds == both, "busy time is counted once for two, and stands still when both are done: \(one) \(both)")
    expect(formatRate(54_000_000, 1) == "54 MB/s" && formatRate(7_500_000, 1) == "7.5 MB/s" && formatRate(1, 0) == "0.0 MB/s", "rates")
    let asleep = secondsAsleep()
    Thread.sleep(forTimeInterval: 0.05)
    expect(asleep >= 0 && abs(secondsAsleep() - asleep) < 1, "the time spent asleep doesn't move while awake: \(asleep)")

    // A name taken for a copy that is under way, and given back.
    let names = Scratch("lib")
    let index = LibraryIndex(root: names.path, rejectFolder: "_Rejected")
    let shot = ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:00")
    var other = shot
    other.original = "2026:12:05 10:00:09"
    let onCard = Scratch("card")
    onCard.write("DCIM/100CANON/IMG_0001.CR3", cr3Bytes(shot, padding: 900))
    onCard.write("DCIM/101CANON/IMG_0001.CR3", cr3Bytes(other, padding: 900))
    let (_, pair) = try! scanSource(root: onCard.path, rules: FolderRules(), now: fixedNow, zone: utc)
    expect(index.standing(of: pair[0], folder: "2026/1205", ledger: Ledger(), includeGone: false) == .new(name: "IMG_0001.CR3"), "a free name")
    index.noteAdded(folder: "2026/1205", name: "IMG_0001.CR3", plannedFrom: pair[0].file.path)
    expect(index.standing(of: pair[1], folder: "2026/1205", ledger: Ledger(), includeGone: false) == .new(name: "IMG_0001-2.CR3"), "a name taken by a copy under way is taken")
    index.noteRemoved(folder: "2026/1205", name: "IMG_0001.CR3")
    expect(index.standing(of: pair[1], folder: "2026/1205", ledger: Ledger(), includeGone: false) == .new(name: "IMG_0001.CR3"), "and free again when that copy came to nothing")

    // The same card one at a time and three at a time: the same library.
    for atOnce in [1, 3] {
        let card = plainCard(7, bytes: 4_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
        var progress: [ImportProgress] = []
        var finished: [Int] = []
        let run = importCard(card.path, library: lib.path, ledger: ledger, hold: joinPath(state.path, "hold"), atOnce: atOnce) { _, hooks in
            hooks.progress = { progress.append($0) }
            hooks.finished = { i, _ in finished.append(i) }
        }
        expect(run.summary.count(.imported) == 7 && run.summary.deletable.count == 7 && lib.tree().count == 7, "\(atOnce) at a time: all seven imported and verified: \(run.summary.counts)")
        expect(zip(run.items, run.summary.results).allSatisfy { lib.read($1.detail) == card.read($0.file.rel) }, "\(atOnce) at a time: each is the original, where its result says")
        expect(finished.sorted() == Array(0..<7) && ledger.count == 7, "\(atOnce) at a time: every file is reported once and is in the history")
        expect(zip(progress, progress.dropFirst()).allSatisfy { $0.fraction <= $1.fraction + 1e-9 } && progress.last?.fraction == 1, "\(atOnce) at a time: progress never goes back")
        let most = progress.map { $0.atOnce }.max() ?? 0
        expect(atOnce == 1 ? most == 1 : (most >= 2 && most <= 3), "\(atOnce) at a time: \(most) were in hand at once")
        expect(progress.allSatisfy { $0.count == 0 || ($0.count == 7 && $0.index >= 1 && $0.index <= 7) }, "\(atOnce) at a time: counted over seven files")
        expect(!lib.tree().contains { $0.contains(".hfpart") }, "\(atOnce) at a time: nothing half-done is left")
        expect(run.summary.speeds?.contains("to the library at") == true && run.log.contains { $0.hasPrefix("Speeds: ") && $0.contains("7 RAW files") }, "\(atOnce) at a time: the speed is in the summary and the log: \(run.summary.speeds ?? "nil")")
        let again = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: joinPath(state.path, "hold"), atOnce: atOnce)
        expect(again.summary.count(.present) == 7 && again.summary.deletable.count == 7 && lib.tree().count == 7, "\(atOnce) at a time: the card again adds nothing")
    }

    // Six photos of one name from different folders, and a seventh of that name already in
    // the library, three at a time: each still gets a name of its own.
    do {
        let card = Scratch("card")
        let lib = Scratch("lib")
        let state = Scratch("state")
        for n in 0..<6 {
            var f = shot
            f.original = String(format: "2026:12:05 11:00:%02d", n)
            card.write("DCIM/10\(n)CANON/IMG_0001.CR3", cr3Bytes(f, padding: 300_000))
        }
        let existing = cr3Bytes(shot, padding: 4000)
        lib.write("2026/1205/img_0001.cr3", existing)
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"), atOnce: 3)
        expect(run.summary.count(.imported) == 6, "six photos of one name, three at a time: \(run.summary.counts)")
        expect(
            lib.tree() == ["2026/1205/IMG_0001-2.CR3", "2026/1205/IMG_0001-3.CR3", "2026/1205/IMG_0001-4.CR3", "2026/1205/IMG_0001-5.CR3", "2026/1205/IMG_0001-6.CR3", "2026/1205/IMG_0001-7.CR3", "2026/1205/img_0001.cr3"],
            "each beside the others under a name of its own: \(lib.tree())")
        expect(zip(run.items, run.summary.results).allSatisfy { lib.read($1.detail) == card.read($0.file.rel) }, "each result names the file that holds that photo")
        expect(lib.read("2026/1205/img_0001.cr3") == existing, "the photo that was there is untouched")

        // The same photo twice on one card, three at a time: imported once.
        let twice = Scratch("card")
        let same = cr3Bytes(shot, padding: 2_000_000)
        for n in 0..<4 { twice.write("DCIM/10\(n)CANON/IMG_0009.CR3", same) }
        let lib2 = Scratch("lib")
        let tr = importCard(twice.path, library: lib2.path, ledger: Ledger(), hold: joinPath(state.path, "hold"), atOnce: 3)
        expect(tr.summary.count(.imported) == 1 && tr.summary.count(.present) == 3 && lib2.tree() == ["2026/1205/IMG_0009.CR3"], "the same photo four times is imported once: \(tr.summary.counts) \(lib2.tree())")
    }

    // A slow server with three files in hand: asked once, and every photo ends in exactly one place.
    do {
        let card = plainCard(3, bytes: 5_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let hold = joinPath(state.path, "hold")
        var offers = 0
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: hold, atOnce: 3) { options, hooks in
            options.slowBytesPerSecond = 1e15
            options.slowAfterSeconds = 0
            options.slowMinSecondsLeft = 0
            hooks.slowServer = { _ in
                offers += 1
                return .all
            }
        }
        expect(offers == 1, "three in hand: the offer is still made once: \(offers)")
        expect(run.summary.count(.imported) + run.summary.count(.held) == 3 && run.summary.count(.held) >= 1, "the rest is held: \(run.summary.counts)")
        expect(lib.tree().count == run.summary.count(.imported) && Scratch.treeOf(hold).count == run.summary.count(.held), "each photo is in exactly one place: \(lib.tree()) \(Scratch.treeOf(hold))")
        expect(!lib.tree().contains { $0.contains(".hfpart") }, "the copies that were under way left nothing behind")
        expect(run.summary.deletable.count == run.summary.count(.imported), "only what reached the server may be deleted")
    }

    // Stop with three in hand.
    do {
        let card = plainCard(8, bytes: 1_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        var done = 0
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"), atOnce: 3) { _, hooks in
            hooks.finished = { _, r in if r.outcome == .imported { done += 1 } }
            hooks.isCancelled = { done >= 2 }
        }
        let imported = run.summary.count(.imported)
        expect(run.summary.stopped && imported >= 2 && imported <= 4 && imported + run.summary.count(.skipped) == 8, "stopped with three in hand: \(run.summary.counts)")
        expect(lib.tree().count == imported && !lib.tree().contains { $0.contains(".hfpart") } && run.summary.deletable.count == imported, "what was done stays and is verified; nothing half-done remains: \(lib.tree())")
    }

    // The share drops with three in hand: one reconnect for all of them, and the import finishes.
    do {
        let card = plainCard(8, bytes: 1_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let gone = lib.path + "-gone"
        var dropped = false
        var connects = 0
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"), atOnce: 3) { _, hooks in
            hooks.finished = { _, r in
                if r.outcome == .imported && !dropped {
                    dropped = true
                    rename(lib.path, gone)  // the mount disappears, with the copies under way
                }
            }
            hooks.library = {
                connects += 1
                if dropped && !isDirectory(lib.path) { try! FileManager.default.createDirectory(atPath: lib.path, withIntermediateDirectories: true) }  // "remounted"
                return lib.path
            }
        }
        // (What was half-copied when the share went stays behind on it under its hidden name, as on a real server: cleared a day later.)
        let landed = (lib.tree() + Scratch.treeOf(gone)).filter { !$0.contains(".hfpart") }
        expect(dropped && run.summary.count(.imported) == 8 && run.summary.count(.failed) == 0, "a share that drops with three in hand is reconnected and the import finishes: \(run.summary.counts)")
        expect(landed.count == 8 && Set(landed).count == 8 && !lib.tree().contains { $0.contains(".hfpart") }, "every photo landed once, on one side of the drop or the other: \(landed)")
        expect(zip(run.items, run.summary.results).allSatisfy { !lib.exists($1.detail) || lib.read($1.detail) == card.read($0.file.rel) }, "and is the original")
        expect(connects >= 2 && connects <= 4, "connected again once for all of them, not once each: \(connects)")
        try? FileManager.default.removeItem(atPath: gone)
    }

    // The share goes for good with three in hand, and the answer is Hold: asked once.
    do {
        let card = plainCard(8, bytes: 1_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let hold = joinPath(state.path, "hold")
        let gone = lib.path + "-gone"
        var dropped = false
        var asked = 0
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: hold, atOnce: 3) { options, hooks in
            options.reconnectSeconds = 0
            hooks.finished = { _, r in
                if r.outcome == .imported && !dropped {
                    dropped = true
                    rename(lib.path, gone)
                }
            }
            hooks.library = {
                if dropped { throw ImportError(kind: .destination, message: "The server didn't answer.") }
                return lib.path
            }
            hooks.unreachable = { _, _, _ in
                asked += 1
                return .hold
            }
        }
        let imported = run.summary.count(.imported)
        expect(asked == 1, "asked once, not once for each file in hand: \(asked)")
        expect(imported >= 1 && imported + run.summary.count(.held) == 8 && !run.summary.stopped, "what hadn't arrived is held: \(run.summary.counts)")
        expect(Scratch.treeOf(hold).count == run.summary.count(.held) && Scratch.treeOf(gone).filter { !$0.contains(".hfpart") }.count == imported, "each photo is in one place: \(Scratch.treeOf(hold)) \(Scratch.treeOf(gone))")
        expect(run.summary.deletable.count == imported, "and only what reached the server may be deleted")
        try? FileManager.default.removeItem(atPath: gone)
    }
}

section("sleep, and servers that come back")
do {
    // This Mac sleeps in the middle of a copy that then carries on: noted, nothing else.
    do {
        let card = plainCard(3, bytes: 5_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        var asleep = 100.0
        var starts = 0
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
            options.asleep = { asleep }
            hooks.progress = { p in
                if !p.name.isEmpty && p.fraction == p.fraction { starts += 1 }
                if starts == 2 { asleep = 700 }
            }
        }
        expect(run.summary.count(.imported) == 3 && run.log.filter { $0.contains("This Mac slept (about 10 min)") }.count == 1, "a sleep under a copy that carries on is noted once: \(run.log.filter { $0.contains("slept") })")
    }

    // The share drops twice under one file. Without a sleep in between that is the file's
    // failure; when this Mac slept in between, it isn't, and the file is copied.
    for slept in [false, true] {
        let card = plainCard(2, bytes: 200_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        var asleep = 0.0
        var attempts = 0
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
            options.asleep = { asleep }
            hooks.progress = { p in
                guard p.name == "IMG_0001.CR3" else { return }
                attempts += 1
                if attempts <= 2 {
                    rename(lib.path, lib.path + "-gone\(attempts)")
                    if slept && attempts == 2 { asleep += 300 }
                }
            }
            hooks.library = {
                if !isDirectory(lib.path) { try! FileManager.default.createDirectory(atPath: lib.path, withIntermediateDirectories: true) }
                return lib.path
            }
        }
        if slept {
            expect(run.summary.count(.imported) == 2 && attempts == 3, "dropped twice with a sleep in between: copied on the third try: \(run.summary.counts), \(attempts) tries")
        } else {
            expect(run.summary.count(.failed) == 1 && run.summary.count(.imported) == 1 && attempts == 2, "dropped twice in a row: that file fails, the next goes on: \(run.summary.counts), \(attempts) tries")
        }
        for n in 1...2 { try? FileManager.default.removeItem(atPath: lib.path + "-gone\(n)") }
    }

    // A share that is away for a moment in the middle of an import comes back without a question…
    do {
        let card = plainCard(4, bytes: 200_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let gone = lib.path + "-gone"
        var away = -1
        var asked = 0
        var notes: [String] = []
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
            options.reconnectSeconds = 20
            options.retryEverySeconds = 0.01
            hooks.progress = { if $0.name.isEmpty { notes.append($0.activity) } }
            hooks.finished = { _, r in
                if r.outcome == .imported && away < 0 {
                    away = 3
                    rename(lib.path, gone)
                }
            }
            hooks.library = {
                if away > 0 {
                    away -= 1
                    throw ImportError(kind: .destination, message: "The server didn't answer.")
                }
                if !isDirectory(lib.path) { try! FileManager.default.createDirectory(atPath: lib.path, withIntermediateDirectories: true) }
                return lib.path
            }
            hooks.unreachable = { _, _, _ in
                asked += 1
                return .stop
            }
        }
        expect(asked == 0 && run.summary.count(.imported) == 4 && !run.summary.stopped, "away for three tries, back on the fourth: nobody is asked: \(run.summary.counts), asked \(asked)")
        expect(run.log.contains("The library answers again.") && notes.contains("Reconnecting to the library"), "the log and the window say what it is doing: \(notes)")
        try? FileManager.default.removeItem(atPath: gone)

        // …and one that stays away is asked about once the patience runs out.
        let lib2 = Scratch("lib")
        let gone2 = lib2.path + "-gone"
        var dropped = false
        asked = 0
        let stopped = importCard(card.path, library: lib2.path, ledger: Ledger(), hold: joinPath(state.path, "hold2")) { options, hooks in
            options.reconnectSeconds = 0.2
            options.retryEverySeconds = 0.01
            hooks.finished = { _, r in
                if r.outcome == .imported && !dropped {
                    dropped = true
                    rename(lib2.path, gone2)
                }
            }
            hooks.library = {
                if dropped { throw ImportError(kind: .destination, message: "The server didn't answer.") }
                return lib2.path
            }
            hooks.unreachable = { _, _, _ in
                asked += 1
                return .stop
            }
        }
        expect(asked == 1 && stopped.summary.stopped && stopped.summary.count(.imported) == 1 && stopped.summary.count(.skipped) == 3, "away for good: asked once, after trying: \(stopped.summary.counts), asked \(asked)")
        expect(stopped.summary.problem?.contains("The library couldn't be reached: The server didn't answer.") == true, "with the reason: \(stopped.summary.problem ?? "")")
        try? FileManager.default.removeItem(atPath: gone2)
    }

    // The question about a library that can't be reached is taken back when it can.
    do {
        let card = plainCard(4, bytes: 200_000)
        let state = Scratch("state")
        let world = Scratch("world")
        let target = joinPath(world.path, "Library")
        let window = DispatchSemaphore(value: 0)
        var asked = 0
        var quiet = 0
        var withdrawn = 0
        let run = importCard(card.path, library: nil, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
            options.recheckSeconds = 0.02
            hooks.library = {
                guard isDirectory(target) else { throw ImportError(kind: .destination, message: "The share isn't mounted.") }
                return target
            }
            hooks.probeLibrary = {
                quiet += 1
                if quiet == 3 { try! FileManager.default.createDirectory(atPath: target, withIntermediateDirectories: true) }  // the server is back
                guard isDirectory(target) else { throw ImportError(kind: .destination, message: "The share isn't mounted.") }
                return target
            }
            hooks.unreachable = { _, _, _ in
                asked += 1
                window.wait()  // a question that stays up until it is answered or taken away
                return .stop
            }
            hooks.withdraw = {
                withdrawn += 1
                window.signal()
            }
        }
        expect(asked == 1 && withdrawn == 1 && quiet == 3, "asked once, and the question is taken back when the library answers: asked \(asked), withdrawn \(withdrawn), tries \(quiet)")
        expect(run.summary.count(.imported) == 4 && !run.summary.stopped && world.tree().count == 4, "and the import goes ahead by itself: \(run.summary.counts)")
        expect(run.log.contains { $0.contains("carrying on without waiting for an answer") }, "the log says so")

        // Stop while the question is up: it is taken back, and the import stops.
        let world3 = Scratch("world")
        let window3 = DispatchSemaphore(value: 0)
        var stopNow = false
        withdrawn = 0
        let halted = importCard(card.path, library: nil, ledger: Ledger(), hold: joinPath(state.path, "hold3")) { options, hooks in
            options.recheckSeconds = 0.02
            hooks.library = { throw ImportError(kind: .destination, message: "The share isn't mounted.") }
            hooks.probeLibrary = {
                stopNow = true  // (as if Stop were pressed while it keeps trying)
                throw ImportError(kind: .destination, message: "The share isn't mounted.")
            }
            hooks.unreachable = { _, _, _ in
                window3.wait()
                return .stop
            }
            hooks.withdraw = {
                withdrawn += 1
                window3.signal()
            }
            hooks.isCancelled = { stopNow }
        }
        expect(halted.summary.stopped && withdrawn == 1 && halted.summary.count(.skipped) == 4 && world3.tree().isEmpty, "stopped while the question was up: \(halted.summary.counts), withdrawn \(withdrawn)")

        // An answer still counts while the library is being tried.
        let world2 = Scratch("world")
        let target2 = joinPath(world2.path, "Library")
        let hold2 = joinPath(state.path, "hold2")
        withdrawn = 0
        let held = importCard(card.path, library: nil, ledger: Ledger(), hold: hold2) { options, hooks in
            options.recheckSeconds = 0.02
            hooks.library = { throw ImportError(kind: .destination, message: "The share isn't mounted.") }
            hooks.probeLibrary = { throw ImportError(kind: .destination, message: "The share isn't mounted.") }
            hooks.unreachable = { _, _, _ in
                Thread.sleep(forTimeInterval: 0.15)  // someone reading the question
                return .hold
            }
            hooks.withdraw = { withdrawn += 1 }
        }
        expect(held.summary.count(.held) == 4 && withdrawn == 0 && !fileExists(target2), "an answer given while it keeps trying is the answer: \(held.summary.counts)")
    }
}

// MARK: Copies checked on the server

/// A stand-in for Hyperfocal beside the library: it hashes a copy where it lies, as the
/// real one does, unless a test has it do something else.
final class ServerBeside {
    let root: String
    private let lock = NSLock()
    private var askedPaths: [String] = []
    private var preparedFor: [String] = []
    private var renewals = 0
    /// Why it can't check copies; nil: it can.
    var why: String? = nil
    /// What to answer in place of the truth, given the path, the size and how many it
    /// has been asked about so far (from 1). `.some(nil)`: it can't say. `nil`: the truth.
    var instead: ((String, Int64, Int) -> String??)? = nil

    init(_ root: String) { self.root = root }

    var asked: [String] { lock.lock(); defer { lock.unlock() }; return askedPaths }
    var prepared: [String] { lock.lock(); defer { lock.unlock() }; return preparedFor }
    var renewed: Int { lock.lock(); defer { lock.unlock() }; return renewals }

    var checker: CopyChecker {
        CopyChecker(
            prepare: { library in
                self.lock.lock()
                self.preparedFor.append(library)
                self.lock.unlock()
                return self.why
            },
            sha256: { path, size, _ in
                self.lock.lock()
                self.askedPaths.append(path)
                let n = self.askedPaths.count
                self.lock.unlock()
                if let other = self.instead?(path, size, n) { return other }
                let file = joinPath(self.root, path)
                guard let st = fileStat(file), st.isFile, st.size == size else { return nil }
                return (try? hashFile(file, kind: .destination))?.sha256
            },
            renew: {
                self.lock.lock()
                self.renewals += 1
                self.lock.unlock()
            })
    }
}

section("copies checked on the server")
do {
    // Every copy is checked where it lies: none is read back, and each is the original.
    for atOnce in [1, 3] {
        let card = plainCard(8, bytes: 2_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
        let server = ServerBeside(lib.path)
        var progress: [ImportProgress] = []
        let run = importCard(card.path, library: lib.path, ledger: ledger, hold: joinPath(state.path, "hold"), atOnce: atOnce) { _, hooks in
            hooks.checker = server.checker
            hooks.progress = { progress.append($0) }
        }
        expect(run.summary.count(.imported) == 8 && run.summary.deletable.count == 8 && ledger.count == 8, "\(atOnce) at a time: all eight imported and verified: \(run.summary.counts)")
        expect(run.summary.checkedOnServer == 8 && run.summary.readBack == 0, "\(atOnce) at a time: all checked on the server, none read back: \(run.summary.checkedOnServer) \(run.summary.readBack)")
        expect(zip(run.items, run.summary.results).allSatisfy { lib.read($1.detail) == card.read($0.file.rel) }, "\(atOnce) at a time: each is the original, where its result says")
        expect(server.prepared == [lib.path] && server.asked.count == 8 && Set(server.asked).count == 8, "\(atOnce) at a time: the server is asked once whether it can, and once about each copy: \(server.asked)")
        expect(
            server.asked.allSatisfy { isPartialName(($0 as NSString).lastPathComponent) && $0.hasPrefix("2026/120") && !$0.hasPrefix("/") },
            "\(atOnce) at a time: asked about copies in progress, by their path inside the library: \(server.asked.first ?? "")")
        expect(!lib.tree().contains { $0.contains(".hfpart") } && lib.tree().count == 8, "\(atOnce) at a time: nothing half-done is left")
        expect(run.log.contains { $0.hasPrefix("Hyperfocal checks each copy where it lies") }, "\(atOnce) at a time: the log says how copies are proven")
        // (When there are speeds to state: a fast machine is done with these too quickly.)
        let speeds = run.log.filter { $0.hasPrefix("Speeds: ") }
        expect(
            speeds.allSatisfy { $0.contains("Hyperfocal checked 8 where they lie") && !$0.contains("read back") }
                && (run.summary.speeds.map { $0.hasSuffix(", checked by Hyperfocal") } ?? true),
            "\(atOnce) at a time: and so do the speeds: \(run.summary.speeds ?? "nil") \(speeds)")
        expect(zip(progress, progress.dropFirst()).allSatisfy { $0.fraction <= $1.fraction + 1e-9 } && progress.last?.fraction == 1, "\(atOnce) at a time: progress never goes back")
        let checking = progress.first { $0.activity == "Checking the copy of" }
        expect(checking != nil, "\(atOnce) at a time: the bar says when a copy is being checked")
        if atOnce == 1, let checking = checking {
            // Planned as written once: the first of eight is an eighth of the way when it is written.
            expect(abs(checking.fraction - 0.125) < 0.01, "a copy that is written is done, but for the check: \(checking.fraction)")
        }
        let again = importCard(card.path, library: lib.path, ledger: Ledger(path: ledger.path), hold: joinPath(state.path, "hold"), atOnce: atOnce) { _, hooks in
            hooks.checker = server.checker
        }
        expect(again.summary.count(.present) == 8 && again.summary.deletable.count == 8 && server.asked.count == 8, "\(atOnce) at a time: the card again adds nothing and asks about nothing")
    }

    // A server that can't check copies: every copy is read back, as without one.
    do {
        let card = plainCard(4, bytes: 1_000_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let server = ServerBeside(lib.path)
        server.why = "This Hyperfocal doesn't check copies yet (a newer version does)."
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { _, hooks in hooks.checker = server.checker }
        expect(run.summary.count(.imported) == 4 && run.summary.deletable.count == 4 && run.summary.readBack == 4 && run.summary.checkedOnServer == 0, "all four read back: \(run.summary.counts)")
        expect(server.prepared.count == 1 && server.asked.isEmpty, "asked whether it can, and then about nothing")
        expect(run.log.contains("This Hyperfocal doesn't check copies yet (a newer version does). Each copy is read back over the network instead."), "the log says why: \(run.log.prefix(3))")
        expect(run.summary.speeds?.contains("checked by Hyperfocal") != true && !run.log.contains { $0.contains("where they lie in") }, "and neither the summary nor the speeds claim otherwise")
    }

    // Turned off, or holding on this Mac: the server isn't even asked whether it can.
    do {
        let card = plainCard(3, bytes: 200_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let server = ServerBeside(lib.path)
        let off = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
            options.checkOnServer = false
            hooks.checker = server.checker
        }
        expect(off.summary.count(.imported) == 3 && off.summary.readBack == 3 && server.prepared.isEmpty && server.asked.isEmpty, "turned off: read back, and nothing asked of the server")
        let lib2 = Scratch("lib")
        let held = importCard(card.path, library: lib2.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
            options.hold = .all
            hooks.checker = server.checker
        }
        expect(held.summary.count(.held) == 3 && held.summary.checkedOnServer == 0 && server.prepared.isEmpty && server.asked.isEmpty, "holding: copies on this Mac are no business of the server's")
    }

    // A server that stops being able to say: after three in a row it is no longer
    // asked, and everything is read back. Nothing is lost on the way.
    for atOnce in [1, 3] {
        let card = plainCard(9, bytes: 600_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let server = ServerBeside(lib.path)
        server.instead = { _, _, n in n > 2 ? .some(nil) : nil }
        var progress: [ImportProgress] = []
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"), atOnce: atOnce) { _, hooks in
            hooks.checker = server.checker
            hooks.progress = { progress.append($0) }
        }
        expect(run.summary.count(.imported) == 9 && run.summary.deletable.count == 9, "\(atOnce) at a time: all nine imported and verified all the same: \(run.summary.counts)")
        expect(run.summary.checkedOnServer == 2 && run.summary.readBack == 7, "\(atOnce) at a time: two checked on the server, seven read back: \(run.summary.checkedOnServer) \(run.summary.readBack)")
        expect(atOnce == 1 ? server.asked.count == 5 : (5...8).contains(server.asked.count), "\(atOnce) at a time: asked about three more, and then no longer: \(server.asked.count)")
        expect(run.log.filter { $0.contains("couldn't vouch for 3 copies in a row") }.count == 1, "\(atOnce) at a time: the log says so, once: \(run.log.filter { $0.contains("vouch") })")
        expect(zip(run.items, run.summary.results).allSatisfy { lib.read($1.detail) == card.read($0.file.rel) } && !lib.tree().contains { $0.contains(".hfpart") }, "\(atOnce) at a time: each is the original")
        expect(zip(progress, progress.dropFirst()).allSatisfy { $0.fraction <= $1.fraction + 1e-9 } && progress.last?.fraction == 1, "\(atOnce) at a time: the bar waits, it doesn't go back")
        // (A fast machine is done with these too quickly for any speed to be stated.)
        let speeds = run.log.filter { $0.hasPrefix("Speeds: ") }
        expect(speeds.allSatisfy { $0.contains("Hyperfocal checked 2 where they lie") && $0.contains("7 read back") }, "\(atOnce) at a time: the speeds say both: \(speeds)")
    }

    // A checksum that isn't the original's, now and then: those copies are read back to
    // see, and pass. One miss between hits doesn't turn the checking off.
    do {
        let card = plainCard(6, bytes: 300_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let server = ServerBeside(lib.path)
        server.instead = { _, _, n in n % 2 == 1 ? .some(String(repeating: "0", count: 64)) : nil }
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { _, hooks in hooks.checker = server.checker }
        expect(run.summary.count(.imported) == 6 && run.summary.deletable.count == 6 && run.summary.checkedOnServer == 3 && run.summary.readBack == 3, "three read back to see, three checked on the server: \(run.summary.counts) \(run.summary.checkedOnServer)")
        expect(run.log.filter { $0.contains("isn't the original's") && $0.contains("Reading the copy back to see.") }.count == 3 && !run.log.contains { $0.contains("in a row") }, "the log says which, and the server is still asked: \(run.log.filter { $0.contains("Hyperfocal") })")
        expect(server.asked.count == 6 && zip(run.items, run.summary.results).allSatisfy { lib.read($1.detail) == card.read($0.file.rel) }, "each is the original")
    }

    // A copy that went bad on the server's disk: the server's checksum gives it away,
    // reading it back confirms it, and the copy is made again.
    do {
        let card = plainCard(3, bytes: 300_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let server = ServerBeside(lib.path)
        var hurt: [String] = []
        server.instead = { path, _, n in
            if n == 2 {
                let fd = open(joinPath(lib.path, path), O_WRONLY)
                var b: UInt8 = 0x5A
                pwrite(fd, &b, 1, 1000)
                var c: UInt8 = 0xA5
                pwrite(fd, &c, 1, 1001)
                close(fd)
                hurt.append(path)
            }
            return nil
        }
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { _, hooks in hooks.checker = server.checker }
        expect(hurt.count == 1 && run.summary.count(.imported) == 3 && run.summary.deletable.count == 3, "all three imported in the end: \(run.summary.counts)")
        expect(run.log.contains { $0.contains("isn't the original's") } && run.log.contains { $0.contains("didn't match the original when it was read back. Copying it again.") }, "caught by the server, confirmed by reading back, copied again: \(run.log.filter { !$0.hasPrefix("imported") })")
        expect(server.asked.count == 4 && run.summary.checkedOnServer == 3 && run.summary.readBack == 0, "the second copy is checked on the server like the rest: \(server.asked.count) \(run.summary.checkedOnServer)")
        expect(zip(run.items, run.summary.results).allSatisfy { lib.read($1.detail) == card.read($0.file.rel) } && lib.tree().count == 3, "each is the original, and nothing else is there: \(lib.tree())")
    }

    // This Mac sleeps while copies are being checked: those are read back, the server's
    // connections are renewed, and it isn't held against the server.
    do {
        let card = plainCard(8, bytes: 300_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let server = ServerBeside(lib.path)
        var asleep = 0.0
        server.instead = { _, _, n in
            guard n <= 4 else { return nil }
            asleep += 300
            return .some(nil)
        }
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { options, hooks in
            options.asleep = { asleep }
            hooks.checker = server.checker
        }
        expect(run.summary.count(.imported) == 8 && run.summary.deletable.count == 8, "all eight imported: \(run.summary.counts)")
        expect(run.summary.readBack == 4 && run.summary.checkedOnServer == 4, "the four that slept are read back, the rest checked on the server: \(run.summary.readBack) \(run.summary.checkedOnServer)")
        expect(!run.log.contains { $0.contains("in a row") } && !run.log.contains { $0.contains("couldn't check the copy") } && server.renewed == 4, "a sleep says nothing against the server, and its connections are renewed: \(server.renewed)")
    }

    // Stop while a copy is being checked: it is dropped, what was done stays.
    do {
        let card = plainCard(5, bytes: 300_000)
        let lib = Scratch("lib")
        let state = Scratch("state")
        let server = ServerBeside(lib.path)
        var stop = false
        server.instead = { _, _, n in
            guard n == 2 else { return nil }
            stop = true
            return .some(nil)
        }
        let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold")) { _, hooks in
            hooks.checker = server.checker
            hooks.isCancelled = { stop }
        }
        expect(run.summary.stopped && run.summary.count(.imported) == 1 && run.summary.count(.skipped) == 4 && run.summary.deletable.count == 1, "stopped at the second: \(run.summary.counts)")
        expect(lib.tree().count == 1 && !lib.tree().contains { $0.contains(".hfpart") }, "what was done stays, nothing half-done remains: \(lib.tree())")
    }

    // Photos held on this Mac are checked on the server when they are delivered.
    do {
        let card = Scratch("card")
        let lib = Scratch("lib")
        let state = Scratch("state")
        makeCard(card)
        let hold = joinPath(state.path, "hold")
        let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
        _ = importCard(card.path, library: lib.path, ledger: ledger, hold: hold) { options, _ in options.hold = .all }
        let fresh = Ledger(path: ledger.path)
        let items = deliveryItems(ledger: fresh, zone: utc)
        var options = EngineOptions(holdFolder: hold)
        options.offerHold = false
        let server = ServerBeside(lib.path)
        var hooks = EngineHooks(library: { lib.path })
        hooks.checker = server.checker
        let summary = ImportEngine(items: items, options: options, ledger: fresh, immich: nil, hyperfocal: nil, hooks: hooks).run()
        expect(summary.count(.imported) == 4 && summary.checkedOnServer == 4 && summary.readBack == 0, "four delivered, checked on the server: \(summary.counts) \(summary.checkedOnServer)")
        expect(lib.read("2026/1206/IMG_0003.CR3") == card.read(raw3) && Scratch.treeOf(hold) == ["Immich/IMG_0001.JPG", "Immich/R0000001.JPG"], "they are the originals, and left the holding folder")
    }
}

// MARK: Sidecars

section("sidecars")
do {
    expect(sidecarCandidates(of: "IMG_0001.CR3") == ["img_0001.cr3.xmp", "img_0001.cr3.dop", "img_0001.xmp"], "the names a sidecar may have")
    let found = sidecarsByPhoto(["IMG_0001.CR3", "IMG_0001.CR3.dop", "IMG_0001.xmp", "IMG_0001.JPG", "img_0002.cr3", "IMG_0002.CR3.XMP", "IMG_0003.CR3", "notes.txt", "IMG_0004.xmp"])
    expect(found["IMG_0001.CR3"] == ["IMG_0001.CR3.dop", "IMG_0001.xmp"] && found["img_0002.cr3"] == ["IMG_0002.CR3.XMP"], "found beside their photos, whatever the capitals: \(found)")
    expect(found["IMG_0003.CR3"] == nil && found.count == 2, "a photo without any has none, and a sidecar without its photo goes nowhere")
    let twins = sidecarsByPhoto(["A.CR3", "A.DNG", "A.xmp"])
    expect(twins["A.CR3"] == ["A.xmp"] && twins["A.DNG"] == nil, "a sidecar shared by two photos goes with the first: \(twins)")
    expect(sidecarName("IMG_0001.CR3.dop", photo: "IMG_0001.CR3", copy: "IMG_0001-2.CR3") == "IMG_0001-2.CR3.dop", "renamed with the photo (DxO)")
    expect(sidecarName("IMG_0001.xmp", photo: "IMG_0001.CR3", copy: "IMG_0001-2.CR3") == "IMG_0001-2.xmp", "renamed with the photo (plain XMP)")
    expect(sidecarName("img_0002.cr3.XMP", photo: "img_0002.cr3", copy: "IMG_0002.CR3") == "IMG_0002.CR3.XMP", "named after the copy, its own extension kept")
    expect(sidecarName("IMG_0001.CR3.dop", photo: "IMG_0001.CR3", copy: "IMG_0001.CR3") == "IMG_0001.CR3.dop", "unchanged when the photo keeps its name")

    // On a card: sidecars go with their photo and aren't files of their own.
    let card = Scratch("card")
    makeCard(card)
    card.write("DCIM/100CANON/IMG_0001.CR3.dop", Array("dop".utf8))
    card.write("DCIM/100CANON/IMG_0001.xmp", Array("xmp".utf8))
    card.write("DCIM/100CANON/IMG_0099.xmp", Array("orphan".utf8))
    let (_, plain) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc)
    let (_, with) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc, sidecars: true)
    expect(plain.count == with.count + 2 && plain.allSatisfy { $0.sidecars.isEmpty }, "off: sidecars are files like any other")
    expect(with.first { $0.file.name == "IMG_0001.CR3" }?.sidecars.map { $0.name } == ["IMG_0001.CR3.dop", "IMG_0001.xmp"], "on: they belong to IMG_0001.CR3")
    expect(with.contains { $0.file.name == "IMG_0099.xmp" && $0.route == .ignored }, "a sidecar without its photo stays on the card")

    // Imported with their photo, renamed with it when its name is taken.
    let lib = Scratch("lib")
    lib.write("2026/1205/IMG_0001.CR3", filler(77))  // another photo by that name
    lib.write("2026/1205/IMG_0002.xmp", Array("the library's".utf8))
    card.write("DCIM/100CANON/IMG_0002.xmp", Array("the card's".utf8))
    let state = Scratch("state")
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    let (_, items) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc, sidecars: true)
    var options = EngineOptions(holdFolder: joinPath(state.path, "hold"))
    options.zone = utc
    options.parallelCopies = 3
    var log: [String] = []
    var hooks = EngineHooks(library: { lib.path })
    hooks.log = { log.append($0) }
    let summary = ImportEngine(items: items, options: options, ledger: ledger, immich: nil, hyperfocal: nil, hooks: hooks).run()
    expect(summary.count(.imported) == 4 && summary.sidecars == 2, "four photos and two sidecars: \(summary.counts) \(summary.sidecars)")
    expect(lib.read("2026/1205/IMG_0001-2.CR3") == card.read(raw1), "the photo whose name was taken became IMG_0001-2.CR3")
    expect(lib.read("2026/1205/IMG_0001-2.CR3.dop") == Array("dop".utf8) && lib.read("2026/1205/IMG_0001-2.xmp") == Array("xmp".utf8), "its sidecars went with it, renamed: \(lib.tree())")
    expect(lib.read("2026/1205/IMG_0002.xmp") == Array("the library's".utf8), "a sidecar already in the library is never replaced")
    expect(log.contains { $0.contains("IMG_0002.xmp is already beside IMG_0002.CR3") } && log.contains("2 sidecars (.xmp, .dop) copied with their photos."), "the log says both: \(log.filter { $0.contains("sidecar") })")
    expect(Set(summary.deletableSidecars.map { $0.name }) == ["IMG_0001.CR3.dop", "IMG_0001.xmp"], "the sidecars that were copied may leave the card with their photo; the one that wasn't, stays")
    expect(!lib.tree().contains { $0.contains(".hfpart") }, "nothing half-done is left")
    let d = deleteFromCard(summary.deletable + summary.deletableSidecars)
    expect(d.deleted == 6 && card.read("DCIM/100CANON/IMG_0002.xmp") != nil && card.read("DCIM/100CANON/IMG_0099.xmp") != nil, "deleted: the photos and their copied sidecars, nothing else")

    // Held on this Mac, then delivered: the sidecars wait with the photo and go with it.
    let card2 = Scratch("card")
    makeCard(card2)
    card2.write("DCIM/100CANON/IMG_0003.CR3.dop", Array("held dop".utf8))
    let lib2 = Scratch("lib")
    let state2 = Scratch("state")
    let hold = joinPath(state2.path, "hold")
    let ledger2 = Ledger(path: joinPath(state2.path, "imported.jsonl"))
    let (_, items2) = try! scanSource(root: card2.path, rules: FolderRules(), now: fixedNow, zone: utc, sidecars: true)
    var o2 = EngineOptions(holdFolder: hold)
    o2.zone = utc
    o2.hold = .all
    let held = ImportEngine(items: items2, options: o2, ledger: ledger2, immich: nil, hyperfocal: nil, hooks: EngineHooks(library: { lib2.path })).run()
    expect(held.count(.held) == 6 && Scratch.treeOf(hold).contains("2026/1206/IMG_0003.CR3.dop") && held.deletableSidecars.isEmpty, "held: the sidecar waits beside its photo, and nothing may leave the card: \(Scratch.treeOf(hold))")
    // DxO edits the held photo meanwhile, adding an XMP beside it.
    _ = FileManager.default.createFile(atPath: joinPath(hold, "2026/1206/IMG_0003.xmp"), contents: Data("edited while held".utf8))
    var o3 = EngineOptions(holdFolder: hold)
    o3.offerHold = false
    let fresh = Ledger(path: ledger2.path)
    let delivered = ImportEngine(items: deliveryItems(ledger: fresh, zone: utc, sidecars: true), options: o3, ledger: fresh, immich: nil, hyperfocal: nil, hooks: EngineHooks(library: { lib2.path })).run()
    expect(delivered.count(.imported) == 4 && delivered.sidecars == 2, "delivered, with both sidecars: \(delivered.counts) \(delivered.sidecars)")
    expect(lib2.read("2026/1206/IMG_0003.CR3.dop") == Array("held dop".utf8) && lib2.read("2026/1206/IMG_0003.xmp") == Array("edited while held".utf8), "they are in the library beside the photo")
    expect(!Scratch.treeOf(hold).contains { $0.hasPrefix("2026/") }, "and left the holding folder with it: \(Scratch.treeOf(hold))")
    let plainDelivery = deliveryItems(ledger: Ledger(path: ledger2.path), zone: utc)
    expect(plainDelivery.allSatisfy { $0.sidecars.isEmpty }, "with the setting off, delivery takes no sidecars")

    var settings = Settings()
    expect(settings.copySidecars, "on by default")
    settings.copySidecars = false
    let sp = joinPath(state.path, "settings.json")
    try! settings.save(to: sp)
    expect(!Settings.load(from: sp).copySidecars, "and can be turned off")
}

// MARK: Favorites in Immich, from the stars given in the camera

section("favorites from stars")
do {
    let card = Scratch("card")
    func shot(_ n: Int, _ stars: Int?) -> ExifFields {
        ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:0\(n)", stars: stars)
    }
    for n in 0...5 {
        card.write("DCIM/100CANON/IMG_000\(n).CR3", cr3Bytes(shot(n, n)))
        card.write("DCIM/100CANON/IMG_000\(n).JPG", jpegBytes(shot(n, n)))
    }
    card.write("DCIM/100CANON/IMG_0006.CR3", cr3Bytes(shot(6, 4)))
    card.write("DCIM/100CANON/IMG_0006.jpg", jpegBytes(shot(6, 0)))  // only the RAW file has them
    card.write("DCIM/100CANON/IMG_0007.CR3", cr3Bytes(shot(7, 5)))
    card.write("DCIM/100CANON/IMG_0007.JPG", jpegBytes(shot(7, 2)))  // its own come first
    card.write("DCIM/100CANON/IMG_0008.JPG", jpegBytes(shot(8, 3)))  // no RAW file
    card.write("DCIM/101CANON/IMG_0005.JPG", jpegBytes(shot(9, nil)))  // another folder's IMG_0005 is another photo
    let (_, items) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc)
    func favorites(_ least: Int?) -> [String] {
        items.filter { $0.isFavorite(by: FavoriteRule(stars: least)) }.map { splitName($0.file.name).stem.suffix(1) + ($0.file.kind == .raw ? " RAW" : "") }.sorted()
    }
    expect(favorites(nil) == [], "turned off: none")
    expect(favorites(1) == ["1", "2", "3", "4", "5", "6", "7", "8"], "1 star and up: \(favorites(1))")
    expect(favorites(2) == ["2", "3", "4", "5", "6", "7", "8"], "2 stars and up: \(favorites(2))")
    expect(favorites(3) == ["3", "4", "5", "6", "8"], "3 stars and up: \(favorites(3))")
    expect(favorites(4) == ["4", "5", "6"], "4 stars and up: \(favorites(4))")
    expect(favorites(5) == ["5"], "5 stars only: \(favorites(5))")
    expect(favorites(0) == favorites(1), "a picture without stars never is one")

    // Held pictures keep their stars, the RAW file's included, until they are delivered.
    let state = Scratch("state")
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    _ = importCard(card.path, library: nil, ledger: ledger, hold: joinPath(state.path, "hold")) { options, _ in options.hold = .all }
    let waiting = deliveryItems(ledger: Ledger(path: ledger.path), zone: utc)
    let there = waiting.filter { $0.isFavorite(by: FavoriteRule(stars: 4)) }.map { $0.file.name }.sorted()
    expect(waiting.count == 18 && there == ["IMG_0004.JPG", "IMG_0005.JPG", "IMG_0006.jpg"], "held, then delivered: \(there)")
    // One held by a version that didn't note them: its own are read again.
    var before = ledger.held.first { $0.name == "IMG_0004.JPG" }!
    before.stars = nil
    try! ledger.put(before)
    expect(deliveryItems(ledger: Ledger(path: ledger.path), zone: utc).first { $0.file.name == "IMG_0004.JPG" }?.stars == 4, "held by an older version")

    var s = Settings()
    expect(!s.favoriteFromStars && s.favoriteStars == 1 && !s.favoriteProtected && !s.favorites.isOn && !s.engineOptions(home: "/Users/adam").favorites.isOn, "off by default")
    s.favoriteFromStars = true
    s.favoriteStars = 3
    s.favoriteProtected = true
    let path = joinPath(state.path, "settings.json")
    try! s.save(to: path)
    expect(Settings.load(from: path) == s && s.engineOptions(home: "/Users/adam").favorites == FavoriteRule(stars: 3, protected: true), "saved, loaded, and given to the engine")
    state.write("odd.json", Array(#"{"favoriteFromStars":true,"favoriteStars":9}"#.utf8))
    expect(Settings.load(from: joinPath(state.path, "odd.json")).favorites == FavoriteRule(stars: 5), "never more than 5")
    expect(starsAndUp(1) == "1 star and up" && starsAndUp(2) == "2 stars and up" && starsAndUp(5) == "5 stars", "in words")
}

section("favorites from protected photos")
do {
    let card = Scratch("card")
    func gr(_ n: Int) -> ExifFields { ExifFields(make: "RICOH IMAGING COMPANY, LTD.", model: "RICOH GR III", original: "2026:12:23 16:59:0\(n)") }
    func r6(_ n: Int, _ stars: Int) -> ExifFields { ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:23 17:00:0\(n)", stars: stars) }
    for n in 1...4 {
        card.write("DCIM/100RICOH/R000000\(n).DNG", tiffBytes(gr(n)))
        card.write("DCIM/100RICOH/R000000\(n).JPG", jpegBytes(gr(n)))
    }
    for (n, stars) in [(5, 0), (6, 3)] {
        card.write("DCIM/101CANON/IMG_000\(n).CR3", cr3Bytes(r6(n, stars)))
        card.write("DCIM/101CANON/IMG_000\(n).JPG", jpegBytes(r6(n, stars)))
    }
    let locked = [
        "100RICOH/R0000001.DNG", "100RICOH/R0000001.JPG",  // both, as the GR III does it
        "100RICOH/R0000002.JPG", "100RICOH/R0000003.DNG",  // or only one of the two
        "101CANON/IMG_0005.CR3", "101CANON/IMG_0005.JPG",  // a Canon, without stars
    ]
    for f in locked { expect(setLocked(joinPath(card.path, "DCIM/" + f), true) && fileStat(joinPath(card.path, "DCIM/" + f))!.locked, "locked: \(f)") }
    expect(!fileStat(joinPath(card.path, "DCIM/100RICOH/R0000004.JPG"))!.locked, "the others aren't")
    let (_, items) = try! scanSource(root: card.path, rules: FolderRules(), now: fixedNow, zone: utc)
    func favorites(_ rule: FavoriteRule) -> [String] { items.filter { $0.isFavorite(by: rule) }.map { $0.file.name }.sorted() }
    let protected = ["IMG_0005.JPG", "R0000001.JPG", "R0000002.JPG", "R0000003.JPG"]
    expect(favorites(FavoriteRule()) == [] && favorites(FavoriteRule(stars: 1)) == ["IMG_0006.JPG"], "turned off, protection doesn't count")
    expect(favorites(FavoriteRule(protected: true)) == protected, "protected: \(favorites(FavoriteRule(protected: true)))")
    expect(favorites(FavoriteRule(stars: 3, protected: true)) == ["IMG_0005.JPG", "IMG_0006.JPG", "R0000001.JPG", "R0000002.JPG", "R0000003.JPG"], "both ways at once")
    expect(FavoriteRule(stars: 3, protected: true).words == "3 stars and up, or protected in the camera" && FavoriteRule(protected: true).words == "protected in the camera", "in words")

    // Held, it is remembered: the copy on this Mac isn't locked.
    let state = Scratch("state")
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))
    _ = importCard(card.path, library: nil, ledger: ledger, hold: joinPath(state.path, "hold")) { options, _ in options.hold = .all }
    let waiting = deliveryItems(ledger: Ledger(path: ledger.path), zone: utc)
    expect(waiting.count == 12 && waiting.allSatisfy { !fileStat($0.file.path)!.locked }, "held copies aren't locked")
    expect(waiting.filter { $0.isFavorite(by: FavoriteRule(protected: true)) }.map { $0.file.name }.sorted() == protected, "held, then delivered")

    // Clearing the card takes the protected ones along.
    let d = deleteFromCard(items.map { $0.file })
    expect(d.deleted == 12 && d.failed.isEmpty && card.tree() == [], "protected photos are deleted: \(d)")
}

// MARK: Reaching the share

section("reaching the share")
do {
    expect(isBonjourName("Tower._smb._tcp.local") && isBonjourName("tower.local") && isBonjourName("Tower.local.") && isBonjourName(" TOWER.LOCAL "), "Bonjour names")
    expect(!isBonjourName("10.0.10.5") && !isBonjourName("tower") && !isBonjourName("nas.example.com") && !isBonjourName("localhost"), "other names")
    expect(bonjourHost("Tower._smb._tcp.local") == "Tower.local" && bonjourHost("tower.local") == "tower.local" && bonjourHost("10.0.10.5") == nil, "the host behind a Bonjour name")
    expect(bonjourHost("My NAS._smb._tcp.local") == nil, "a service name with a space has no host name to go by")
    expect(LibraryAddress.hostOnly("10.0.10.5:445") == "10.0.10.5" && LibraryAddress.hostOnly("fe80::1") == "fe80::1" && LibraryAddress.hostOnly("[fe80::1]:445") == "fe80::1", "a server without its port")
    expect(isIPAddress("10.0.10.5") && isIPAddress("10.0.10.5:445") && isIPAddress("fe80::1") && isIPAddress("[fe80::1]") && !isIPAddress("tower.local") && !isIPAddress("10.0.10"), "addresses")
    expect(LibraryAddress.ipv4(of: "localhost").contains("127.0.0.1"), "a host's addresses: \(LibraryAddress.ipv4(of: "localhost"))")
    expect(LibraryAddress.ipv4(of: "no-such-host-\(randomHex(6)).invalid").isEmpty, "a name that isn't there has none")

    // The address that answers first: one with something listening wins over one without.
    let fd = socket(AF_INET, Int32(SOCK_STREAM_VALUE), 0)
    var sa = sockaddr_in()
    sa.sin_family = sa_family_t(AF_INET)
    sa.sin_port = 0
    inet_pton(AF_INET, "127.0.0.1", &sa.sin_addr)
    _ = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    listen(fd, 4)
    var bound = sockaddr_in()
    var len = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &bound) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
    let port = UInt16(bigEndian: bound.sin_port)
    let t0 = monotonicSeconds()
    let first = LibraryAddress.firstToAnswer(["127.0.0.2", "127.0.0.1"], port: port, timeout: 2)
    expect(first == "127.0.0.1" || first == "127.0.0.2", "an address with something listening answers: \(first ?? "nil")")
    close(fd)
    expect(LibraryAddress.firstToAnswer(["127.0.0.1"], port: port, timeout: 1) == nil && monotonicSeconds() - t0 < 4, "nothing listening: no answer, and no long wait")
    expect(LibraryAddress.firstToAnswer([], port: port) == nil && LibraryAddress.forBonjour("10.0.10.5") == nil, "nothing to try")

    // Write speed.
    let folder = Scratch("speed")
    let rate = try! measureWriteSpeed(in: folder.path, bytes: 16 << 20)
    expect(rate > 1e6 && folder.tree().isEmpty, "a speed, and nothing left behind: \(formatRate(Int64(rate), 1))")
    expect((try? measureWriteSpeed(in: joinPath(folder.path, "missing"))) == nil, "a folder that isn't there is an error")
    expect(writeSpeedAdvice(bytesPerSecond: 110e6, mountedFrom: "Tower._smb._tcp.local") == nil, "fast: nothing to say")
    expect(writeSpeedAdvice(bytesPerSecond: 7.5e6, mountedFrom: "Tower._smb._tcp.local")?.contains("Bonjour name (Tower._smb._tcp.local)") == true, "slow by Bonjour name: says so")
    expect(writeSpeedAdvice(bytesPerSecond: 7.5e6, mountedFrom: "10.0.10.5")?.contains("Wi-Fi") == true && writeSpeedAdvice(bytesPerSecond: 7.5e6, mountedFrom: nil) == nil, "slow by address: a hint; a local disk: nothing")
}

section("deleting from the card")
do {
    let card = Scratch("card")
    let lib = Scratch("lib")
    let state = Scratch("state")
    makeCard(card)
    let run = importCard(card.path, library: lib.path, ledger: Ledger(), hold: joinPath(state.path, "hold"))
    // One of the verified files changes on the card before the answer comes.
    card.write(raw2, filler(77))
    let d = deleteFromCard(run.summary.deletable)
    expect(d.deleted == 3 && d.failed.count == 1 && d.failed[0].name == "IMG_0002.CR3", "three deleted, the changed one kept: \(d)")
    // (On a Mac, deleting a file takes its "._" twin along, which holds nothing but that file's Finder details.)
    let left = card.tree().filter { !($0 as NSString).lastPathComponent.hasPrefix("._") }
    expect(
        left == [".Spotlight-V100/store.db", "DCIM/100CANON/IMG_0001.JPG", "DCIM/100CANON/IMG_0002.CR3", "DCIM/100CANON/MVI_0004.MP4", "DCIM/100RICOH/R0000001.JPG", "DCIM/CANONMSC/M0100.CTG", "MISC/thumbs/T0001.JPG", "System Volume Information/x.CR2"],
        "videos, pictures that weren't uploaded and everything else stay: \(left)")
    let gone = deleteFromCard(run.summary.deletable)
    expect(gone.deleted == 0 && gone.failed.count == 4, "deleting twice does nothing more")
}

section("what opens the app when a card goes in")
do {
    let state = Scratch("state")
    let ledger = Ledger(path: joinPath(state.path, "imported.jsonl"))

    let empty = Scratch("empty-card")
    try! FileManager.default.createDirectory(atPath: joinPath(empty.path, "DCIM/100CANON"), withIntermediateDirectories: true)
    let e = cardContents(root: empty.path, ledger: ledger, picturesToo: true)
    expect(e.photos == 0 && !e.worthOpening, "a freshly formatted card doesn't open the app: \(e)")

    let clips = Scratch("video-card")
    clips.write("DCIM/100CANON/MVI_0001.MP4", filler(500))
    clips.write("DCIM/100CANON/._IMG_0001.CR3", filler(100))
    clips.write("MISC/x.JPG", jpegBytes(nil))
    let c = cardContents(root: clips.path, ledger: ledger, picturesToo: true)
    expect(c.photos == 0 && !c.worthOpening, "videos, hidden twins and photos outside DCIM don't either: \(c)")

    let pics = Scratch("picture-card")
    pics.write("DCIM/100CANON/IMG_0001.JPG", jpegBytes(ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:05 10:00:00")))
    expect(!cardContents(root: pics.path, ledger: ledger, picturesToo: false).worthOpening, "pictures with no Immich to go to don't")
    expect(cardContents(root: pics.path, ledger: ledger, picturesToo: true).firstNew == "DCIM/100CANON/IMG_0001.JPG", "with one, they do")

    let card = Scratch("card")
    makeCard(card)
    let fresh = cardContents(root: card.path, ledger: ledger, picturesToo: false, now: fixedNow, zone: utc)
    expect(fresh.worthOpening && fresh.firstNew == raw1 && fresh.photos == 4, "a card of new photos does, found at the first one: \(fresh)")

    let lib = Scratch("lib")
    _ = importCard(card.path, library: lib.path, ledger: ledger, hold: joinPath(state.path, "hold"))
    let done = cardContents(root: card.path, ledger: ledger, picturesToo: false, now: fixedNow, zone: utc)
    expect(!done.worthOpening && done.photos == 4, "once its RAW files are imported it doesn't: \(done)")
    let pending = cardContents(root: card.path, ledger: ledger, picturesToo: true, now: fixedNow, zone: utc)
    expect(pending.firstNew == jpg1, "unless pictures are still to go to Immich: \(pending)")
    card.write("DCIM/100CANON/IMG_0009.CR3", cr3Bytes(ExifFields(make: "Canon", model: "Canon EOS R6", original: "2026:12:07 09:00:00")))
    expect(cardContents(root: card.path, ledger: ledger, picturesToo: false, now: fixedNow, zone: utc).firstNew == "DCIM/100CANON/IMG_0009.CR3", "or a new photo was taken since")

    let missing = cardContents(root: "/no/such/card-\(randomHex(6))", ledger: ledger, picturesToo: true)
    expect(missing.unsure != nil && missing.worthOpening, "a card that can't be read opens the app rather than hide photos")
    let late = cardContents(root: card.path, ledger: ledger, picturesToo: true, deadline: Date(timeIntervalSinceNow: -1))
    expect(late.unsure != nil && late.worthOpening, "so does one that takes too long to look through")

    // Looking only: the background item reads the history while the app may be writing it.
    let busy = joinPath(state.path, "busy.jsonl")
    let w = Ledger(path: busy)
    let r = LedgerRecord(key: "k", kind: LedgerRecord.library, state: LedgerRecord.imported, name: "k", size: 1, dest: "x/k", hold: nil, sha256: nil, sha1: nil, asset: nil, at: 1, filed: nil, filedBy: nil, modified: nil)
    for _ in 0..<300 { try! w.put(r) }
    let before = (try? String(contentsOfFile: busy, encoding: .utf8))?.count ?? 0
    expect(Ledger(path: busy, readOnly: true).count == 1, "read only, the history is still read")
    expect(((try? String(contentsOfFile: busy, encoding: .utf8))?.count ?? 0) == before, "and its file isn't tidied")
    _ = Ledger(path: busy)
    expect(((try? String(contentsOfFile: busy, encoding: .utf8))?.count ?? 0) < before, "(which the app's own reading does)")
}

section("words")
do {
    expect(formatBytes(0) == "0 bytes" && formatBytes(48_000) == "48 KB" && formatBytes(3_200_000) == "3.2 MB" && formatBytes(312_000_000) == "312 MB", "sizes")
    expect(formatBytes(1_400_000_000) == "1.4 GB" && formatBytes(64_000_000_000) == "64 GB", "big sizes")
    expect(formatDuration(20) == "under a minute" && formatDuration(125) == "about 2 min" && formatDuration(3600) == "about 1 h" && formatDuration(12_000) == "about 3 h 20 min", "durations")
    expect(plural(1, "photo") == "1 photo" && plural(3, "photo") == "3 photos" && plural(2, "copy", "copies") == "2 copies", "plurals")
    expect(joinPath("a", "b") == "a/b" && joinPath("a/", "b") == "a/b" && joinPath("", "b") == "b" && joinPath("a", "") == "a", "paths")
}

section("updates")
do {
    expect(isNewerVersion("1.1.31", than: "1.1.30") && isNewerVersion("1.1.31", than: "1.1.9") && isNewerVersion("1.2", than: "1.1.40") && isNewerVersion("2.0.0", than: "1.9.99"), "newer versions")
    expect(!isNewerVersion("1.1.30", than: "1.1.30") && !isNewerVersion("1.1", than: "1.1.0") && !isNewerVersion("1.1.9", than: "1.1.31") && !isNewerVersion("1.1.30", than: "1.2"), "same or older")
    expect(isNewerVersion("1.1.30", than: "dev") && !isNewerVersion("dev", than: "1.1.30") && !isNewerVersion("1.1.x", than: "1.1.3") && !isNewerVersion("", than: "1.0"), "a development build is older; nonsense is never newer")
    expect(versionInTitle("Hyperfocal Import 1.1.31 for Mac (latest build)") == "1.1.31" && versionInTitle("Hyperfocal Import for Mac") == nil, "version from the release title")

    func release(name: String = "Hyperfocal Import 1.1.31 for Mac (latest build)", asset: String = "HyperfocalImport.pkg", state: String = "uploaded",
                 url: String = "https://github.com/au12/Hyperfocal/releases/download/import-latest/HyperfocalImport.pkg") -> Data {
        let json: [String: Any] = [
            "tag_name": "import-latest", "name": name, "prerelease": true,
            "assets": [
                ["name": "HyperfocalImport.zip", "state": "uploaded", "size": 4_400_000, "browser_download_url": "https://github.com/au12/Hyperfocal/releases/download/import-latest/HyperfocalImport.zip"],
                ["name": asset, "state": state, "size": 4_700_000, "browser_download_url": url],
            ],
        ]
        return try! JSONSerialization.data(withJSONObject: json)
    }
    func outcome(_ d: Data) -> Result<AvailableBuild, UpdateCheckError> {
        do { return .success(try parseLatestBuild(d)) } catch let e as UpdateCheckError { return .failure(e) } catch { fatalError("\(error)") }
    }
    let ok = try? parseLatestBuild(release())
    expect(ok == AvailableBuild(version: "1.1.31", package: URL(string: "https://github.com/au12/Hyperfocal/releases/download/import-latest/HyperfocalImport.pkg")!, size: 4_700_000), "the newest build and its package: \(String(describing: ok))")
    expect(outcome(Data("<html>".utf8)) == .failure(.unreadable) && outcome(Data("[]".utf8)) == .failure(.unreadable), "an answer that isn't a release")
    expect(outcome(release(name: "latest build")) == .failure(.noVersion), "a title without a version")
    expect(outcome(release(asset: "Other.pkg")) == .failure(.noPackage), "no package")
    expect(outcome(release(state: "starter")) == .failure(.packageNotReady), "a package still uploading")
    expect(outcome(release(url: "https://example.com/HyperfocalImport.pkg")) == .failure(.foreignPackage("https://example.com/HyperfocalImport.pkg")), "a package from somewhere else")
    expect(outcome(release(url: "https://github.com/au12/Hyperfocal/releases/download/../../../evil/x.pkg")) == .failure(.foreignPackage("https://github.com/au12/Hyperfocal/releases/download/../../../evil/x.pkg")), "no way out of the repository's releases")
}

openInTests()

print(failures == 0 ? "✓ \(count) checks passed" : "✗ \(failures) of \(count) checks failed")
exit(failures == 0 ? 0 : 1)
