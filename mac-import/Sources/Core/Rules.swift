// What kind of file something is, which date files it, and which folder it goes to.

import Foundation

// MARK: File kinds

enum FileKind: String, Codable {
    /// Goes to the library.
    case raw
    /// A camera's finished picture (JPEG or HEIF): goes to Immich.
    case picture
    /// Left alone.
    case video
    /// Left alone: sidecars, thumbnails, catalogs and anything else.
    case other
}

/// The same RAW list Hyperfocal's server indexes (server/src/model.rs).
let rawExtensions: Set<String> = [
    "cr2", "cr3", "crw", "dng", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr",
    "iiq", "erf", "mos", "mrw", "kdc", "dcr", "rwl", "gpr", "raw",
]
let pictureExtensions: Set<String> = ["jpg", "jpeg", "jpe", "heic", "heif", "hif"]
let videoExtensions: Set<String> = [
    "mov", "mp4", "m4v", "avi", "mts", "m2ts", "mpg", "mpeg", "3gp", "mxf", "crm", "braw", "r3d", "insv", "lrv", "lrf",
    "360", "wmv", "mkv", "webm",
]

func fileKind(name: String) -> FileKind {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return .other }
    let ext = name[name.index(after: dot)...].lowercased()
    if rawExtensions.contains(ext) { return .raw }
    if pictureExtensions.contains(ext) { return .picture }
    if videoExtensions.contains(ext) { return .video }
    return .other
}

/// ("IMG_0001", "CR3") from "IMG_0001.CR3"; the extension keeps its case.
func splitName(_ name: String) -> (stem: String, ext: String) {
    guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
    return (String(name[..<dot]), String(name[name.index(after: dot)...]))
}

// MARK: The date a photo is filed under

enum DateSource: String, Codable {
    case exifOriginal
    case exifDigitized
    case exifModified
    case fileCreated
    case fileModified
    case importTime

    var isExif: Bool { self == .exifOriginal || self == .exifDigitized || self == .exifModified }

    /// For the preview's "filed by" note.
    var label: String {
        switch self {
        case .exifOriginal: return "EXIF capture date"
        case .exifDigitized: return "EXIF create date"
        case .exifModified: return "EXIF date"
        case .fileCreated: return "file creation date"
        case .fileModified: return "file modified date"
        case .importTime: return "date of import"
        }
    }
}

struct FiledDate: Equatable {
    var time: WallTime
    var source: DateSource
}

/// A file date is believed when it is after 1990 (a card with no clock says 1980) and
/// not in the future.
private func plausible(_ d: Date?, now: Date) -> Date? {
    guard let d = d, d.timeIntervalSince1970 > 631_152_000, d < now.addingTimeInterval(2 * 86_400) else { return nil }
    return d
}

func wallTime(_ date: Date, in zone: TimeZone) -> WallTime {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
    return WallTime(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1, hour: c.hour ?? 0, minute: c.minute ?? 0, second: c.second ?? 0)
}

func date(_ t: WallTime, in zone: TimeZone) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    let c = DateComponents(year: t.year, month: t.month, day: t.day, hour: t.hour, minute: t.minute, second: t.second)
    return cal.date(from: c) ?? Date(timeIntervalSince1970: 0)
}

/// The date a photo is filed under: EXIF capture time first (as the camera's clock
/// wrote it, never shifted to another time zone), then the file's creation date, then
/// the moment of the import.
func filedDate(meta: PhotoMeta, created: Date?, modified: Date?, now: Date, zone: TimeZone) -> FiledDate {
    if let t = meta.original { return FiledDate(time: t, source: .exifOriginal) }
    if let t = meta.digitized { return FiledDate(time: t, source: .exifDigitized) }
    if let t = meta.modified { return FiledDate(time: t, source: .exifModified) }
    if let d = plausible(created, now: now) { return FiledDate(time: wallTime(d, in: zone), source: .fileCreated) }
    // A card that records no creation date still has when the file was written.
    if let d = plausible(modified, now: now) { return FiledDate(time: wallTime(d, in: zone), source: .fileModified) }
    return FiledDate(time: wallTime(now, in: zone), source: .importTime)
}

// MARK: Folders

struct CameraRule: Codable, Equatable {
    /// Matches when the camera's name ("RICOH GR III") contains this, ignoring case.
    var match: String
    /// Folder template, e.g. "{YYYY}/GRIII/{MM}".
    var folder: String

    init(match: String, folder: String) {
        self.match = match
        self.folder = folder
    }
}

struct FolderRules: Codable, Equatable {
    var defaultFolder: String = "{YYYY}/{MM}{DD}"
    var cameras: [CameraRule] = [CameraRule(match: "GR III", folder: "{YYYY}/GRIII/{MM}")]

    init() {}

    init(defaultFolder: String, cameras: [CameraRule]) {
        self.defaultFolder = defaultFolder
        self.cameras = cameras
    }

    /// The library folder for a photo: the first camera rule that matches, else the default.
    func folder(camera: String?, date: WallTime) -> String {
        let name = (camera ?? "").lowercased()
        for rule in cameras {
            let m = rule.match.trimmingCharacters(in: .whitespaces).lowercased()
            if !m.isEmpty, name.contains(m), let f = expandFolder(rule.folder, date: date) {
                return f
            }
        }
        return expandFolder(defaultFolder, date: date) ?? expandFolder("{YYYY}/{MM}{DD}", date: date)!
    }
}

private let folderTokens = ["YYYY", "YY", "MM", "DD"]

/// Why a folder template can't be used, or nil when it can.
func folderTemplateProblem(_ template: String) -> String? {
    let t = template.trimmingCharacters(in: .whitespaces)
    if t.isEmpty { return "Enter a folder, for example {YYYY}/{MM}{DD}." }
    if t.hasPrefix("/") || t.hasPrefix("~") { return "The folder is inside the library, so it can't start with / or ~." }
    var rest = Substring(t)
    while let open = rest.firstIndex(of: "{") {
        guard let close = rest[open...].firstIndex(of: "}") else { return "A { has no matching }." }
        let token = String(rest[rest.index(after: open)..<close])
        if !folderTokens.contains(token) { return "{\(token)} isn't known. Use {YYYY}, {YY}, {MM} or {DD}." }
        rest = rest[rest.index(after: close)...]
    }
    if rest.contains("}") { return "A } has no matching {." }
    for part in t.split(separator: "/", omittingEmptySubsequences: false) {
        if part == "." || part == ".." { return "The folder can't contain . or .. steps." }
        if part.isEmpty { return "The folder has an empty step (two slashes, or a slash at the end)." }
    }
    return nil
}

/// "{YYYY}/GRIII/{MM}" for 14 April 2019 is "2019/GRIII/04". Nil when the template is unusable.
func expandFolder(_ template: String, date: WallTime) -> String? {
    guard folderTemplateProblem(template) == nil else { return nil }
    var out = template.trimmingCharacters(in: .whitespaces)
    out = out.replacingOccurrences(of: "{YYYY}", with: String(format: "%04d", date.year))
    out = out.replacingOccurrences(of: "{YY}", with: String(format: "%02d", date.year % 100))
    out = out.replacingOccurrences(of: "{MM}", with: String(format: "%02d", date.month))
    out = out.replacingOccurrences(of: "{DD}", with: String(format: "%02d", date.day))
    let parts = out.split(separator: "/").map { safeName(String($0)) }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: "/")
}

/// A name every share accepts: none of \ : * ? " < > | or control characters, and no
/// trailing dot or space (Windows and SMB refuse those).
func safeName(_ s: String) -> String {
    let bad = Set("\\:*?\"<>|")
    var out = String(s.unicodeScalars.map { u -> Character in
        (u.value < 32 || u.value == 127 || bad.contains(Character(u))) ? "_" : Character(u)
    })
    while let last = out.last, last == "." || last == " " { out.removeLast() }
    while let first = out.first, first == " " { out.removeFirst() }
    return out
}
