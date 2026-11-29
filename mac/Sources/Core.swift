// Hyperfocal Opener: the parts that need no AppKit (link parsing, path checks, picking
// an app by name), kept apart so mac/test.sh can test them on their own.
//
// A link from Hyperfocal (web/src/lib/openin.svelte.ts):
//
//   hyperfocal://open?v=1&root=/Volumes/Photo/Library&app=DxO%20PhotoLab&p=2019/Trip/IMG_1.CR3&p=…
//   hyperfocal://reveal?v=1&root=/Volumes/Photo/Library&p=2019/Trip/IMG_1.CR3
//   hyperfocal://reveal?v=1&root=/Volumes/Photo/Library          (the folder itself)
//
// `root` is where this Mac mounts the library, `p` a photo's path inside it.

import Foundation

enum OpenerAction: String {
    case open, reveal
}

struct OpenerRequest: Equatable {
    let action: OpenerAction
    /// The library folder as sent: `~` expanded, `.` and `..` folded, no trailing slash.
    let root: String
    /// The editor (open only): an app name, a bundle identifier, or a path to an .app.
    let app: String?
    /// Library-relative paths, already checked by `safeComponents` and joined with `/`.
    let paths: [String]
}

enum OpenerError: Error, Equatable, CustomStringConvertible {
    case notOurLink
    case unknownAction(String)
    case newerLink(String)
    case missingRoot
    case relativeRoot(String)
    case missingApp
    case badPath(String)
    case tooMany(Int)
    case rootMissing(String)
    case notMounted(volume: String, root: String)
    case notAFolder(String)
    case tooBroad(String)
    case appNotFound(String)
    case declined

    /// The case's name, for --check and tests.
    var kind: String {
        switch self {
        case .notOurLink: return "notOurLink"
        case .unknownAction: return "unknownAction"
        case .newerLink: return "newerLink"
        case .missingRoot: return "missingRoot"
        case .relativeRoot: return "relativeRoot"
        case .missingApp: return "missingApp"
        case .badPath: return "badPath"
        case .tooMany: return "tooMany"
        case .rootMissing: return "rootMissing"
        case .notMounted: return "notMounted"
        case .notAFolder: return "notAFolder"
        case .tooBroad: return "tooBroad"
        case .appNotFound: return "appNotFound"
        case .declined: return "declined"
        }
    }

    var description: String {
        switch self {
        case .notOurLink: return "This isn’t a Hyperfocal link."
        case .unknownAction(let a): return "Hyperfocal asked for “\(a)”, which this version of Hyperfocal Opener doesn’t know. Update the opener (see Settings → Open in, in Hyperfocal)."
        case .newerLink(let v): return "This link is from a newer Hyperfocal (version \(v)). Update Hyperfocal Opener (see Settings → Open in, in Hyperfocal)."
        case .missingRoot: return "The link has no library folder. Set this computer’s library folder in Hyperfocal (Settings → Open in)."
        case .relativeRoot(let r): return "“\(r)” isn’t a full path. In Hyperfocal, set the library folder to a path starting with / (Settings → Open in), for example /Volumes/Photo/Library."
        case .missingApp: return "The link names no app to open the photos in. Add an editor in Hyperfocal (Settings → Open in)."
        case .badPath(let p): return "Refused a path that leaves the library folder: \(p)"
        case .tooMany(let n): return "The link asks for \(n) photos; the opener takes at most \(maxPaths) at a time."
        case .rootMissing(let r): return "“\(r)” isn’t there. Is the library share mounted, and is the folder in Hyperfocal’s Settings → Open in right?"
        case .notMounted(let v, let r): return "The share “\(v)” isn’t mounted, so “\(r)” isn’t there. Connect to it in Finder (Go ▸ Connect to Server…) and try again."
        case .notAFolder(let r): return "“\(r)” is a file, not a folder. Set the library folder in Hyperfocal (Settings → Open in)."
        case .tooBroad(let r): return "“\(r)” is too broad a folder to allow. Set the library folder itself in Hyperfocal (Settings → Open in), for example /Volumes/Photo/Library."
        case .appNotFound(let a): return "No app named “\(a)” was found in Applications. Check the editor’s name in Hyperfocal (Settings → Open in): it should match the app’s name in Applications, with or without its version number."
        case .declined: return "Not allowed."
        }
    }
}

/// Photos one link may carry (Hyperfocal sends at most 200).
let maxPaths = 500

/// Folds a library folder: `~` expanded, `.`/`..` and repeated slashes removed, no
/// trailing slash. Nil when it isn't absolute.
func normalizedRoot(_ raw: String, home: String) -> String? {
    var r = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if r == "~" { r = home } else if r.hasPrefix("~/") { r = home + r.dropFirst(1) }
    guard r.hasPrefix("/") else { return nil }
    var out: [Substring] = []
    for c in r.split(separator: "/", omittingEmptySubsequences: true) {
        if c == "." { continue }
        if c == ".." { _ = out.popLast(); continue }
        out.append(c)
    }
    return "/" + out.joined(separator: "/")
}

/// A library-relative path split into its parts, or nil when it is empty, absolute, or
/// would step out of the library (`..`), or holds a NUL. `.` and empty parts are dropped.
func safeComponents(_ rel: String) -> [String]? {
    if rel.isEmpty || rel.hasPrefix("/") || rel.contains("\0") { return nil }
    var out: [String] = []
    for c in rel.split(separator: "/", omittingEmptySubsequences: true) {
        if c == "." { continue }
        if c == ".." { return nil }
        out.append(String(c))
    }
    return out.isEmpty ? nil : out
}

/// Reads a link. Checks its form only: whether the folder exists, the app is there and
/// the user allowed both is up to the caller.
func parseRequest(_ url: URL, home: String) throws -> OpenerRequest {
    guard url.scheme?.lowercased() == "hyperfocal",
          let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { throw OpenerError.notOurLink }
    let name = (comps.host ?? "").lowercased()
    guard let action = OpenerAction(rawValue: name) else { throw OpenerError.unknownAction(name) }
    var v: String?
    var root: String?
    var app: String?
    var paths: [String] = []
    for q in comps.queryItems ?? [] {
        let value = q.value ?? ""
        switch q.name {
        case "v": v = value
        case "root": root = value
        case "app": app = value.trimmingCharacters(in: .whitespacesAndNewlines)
        case "p":
            guard let parts = safeComponents(value) else { throw OpenerError.badPath(value) }
            paths.append(parts.joined(separator: "/"))
        default: break // unknown parameters from a newer Hyperfocal are ignored
        }
    }
    if let v, let n = Int(v), n > 1 { throw OpenerError.newerLink(v) }
    guard let rawRoot = root, !rawRoot.trimmingCharacters(in: .whitespaces).isEmpty else { throw OpenerError.missingRoot }
    guard let r = normalizedRoot(rawRoot, home: home) else { throw OpenerError.relativeRoot(rawRoot) }
    if action == .open {
        guard let a = app, !a.isEmpty else { throw OpenerError.missingApp }
        guard !paths.isEmpty else { throw OpenerError.badPath("(no photos)") }
    }
    if paths.count > maxPaths { throw OpenerError.tooMany(paths.count) }
    return OpenerRequest(action: action, root: r, app: action == .open ? app : nil, paths: paths)
}

/// Folders too broad to allow as a library: the disk, the top system folders, the
/// folders that hold every volume or every user, and the home folder itself.
func isTooBroad(_ resolved: String, home: String) -> Bool {
    let broad: Set<String> = [
        "/", "/Users", "/Volumes", "/System", "/Library", "/Applications", "/Network", "/cores", "/dev",
        "/private", "/private/var", "/private/tmp", "/private/etc", "/var", "/tmp", "/etc", "/bin", "/sbin", "/usr", "/opt",
    ]
    return broad.contains(resolved) || resolved == home
}

/// `path` lies inside `root` (both canonical, no trailing slash).
func isInside(_ path: String, root: String) -> Bool {
    root == "/" ? (path.hasPrefix("/") && path != "/") : path.hasPrefix(root + "/")
}

/// For a root under /Volumes that isn't there: the volume's name when the volume itself
/// is missing (the share isn't mounted).
func unmountedVolume(_ root: String, exists: (String) -> Bool) -> String? {
    let parts = root.split(separator: "/")
    guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
    let vol = "/Volumes/\(parts[1])"
    return exists(vol) ? nil : String(parts[1])
}

/// File types the opener hands to an editor: RAW formats, the usual image formats and
/// layered files. Anything else is refused (a link can't open a script or an app).
let imageExtensions: Set<String> = [
    // RAW
    "3fr", "ari", "arw", "bay", "braw", "cap", "cr2", "cr3", "crw", "dcr", "dcs", "dng", "drf", "eip", "erf", "fff",
    "gpr", "iiq", "k25", "kdc", "mdc", "mef", "mos", "mrw", "nef", "nrw", "orf", "ori", "pef", "ptx", "pxn", "raf",
    "raw", "rw2", "rwl", "rwz", "sr2", "srf", "srw", "x3f",
    // Rendered and layered
    "jpg", "jpeg", "jpe", "jxl", "png", "tif", "tiff", "heic", "heif", "hif", "avif", "webp", "gif", "bmp", "psd", "psb",
    "afphoto", "xcf", "exr", "hdr",
]

func isImage(_ path: String) -> Bool {
    guard let dot = path.lastIndex(of: "."), dot != path.startIndex else { return false }
    let name = path[path.index(after: dot)...]
    if name.contains("/") { return false }
    return imageExtensions.contains(name.lowercased())
}

// MARK: - Picking an app

struct AppCandidate: Equatable {
    /// The bundle's name without `.app` (`DxO PhotoLab 8`).
    let name: String
    /// CFBundleShortVersionString, or "".
    let version: String
    let path: String
}

/// A query that is a bundle identifier (`com.adobe.Photoshop`) rather than a name.
func looksLikeBundleID(_ s: String) -> Bool {
    !s.contains(" ") && !s.contains("/") && s.split(separator: ".").count >= 3
}

/// The numbers in a version-ish string, for comparing (`8.10.1` → [8, 10, 1]).
func versionNumbers(_ s: String) -> [Int] {
    var out: [Int] = []
    var cur = ""
    for ch in s {
        if ch.isASCII && ch.isNumber { cur.append(ch) } else if !cur.isEmpty { out.append(Int(cur) ?? 0); cur = "" }
    }
    if !cur.isEmpty { out.append(Int(cur) ?? 0) }
    return out
}

/// `a` is an older version than `b`.
func olderVersion(_ a: [Int], _ b: [Int]) -> Bool {
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
        if x != y { return x < y }
    }
    return false
}

/// The app a name means. An exact name wins (the newest version if several share it);
/// else the name followed by a version number (`DxO PhotoLab` → `DxO PhotoLab 8`,
/// `Adobe Photoshop` → `Adobe Photoshop 2026`), newest first. `Adobe Lightroom` doesn't
/// match `Adobe Lightroom Classic`: a different app, not a version.
func pickApp(_ query: String, from apps: [AppCandidate]) -> AppCandidate? {
    var q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if q.lowercased().hasSuffix(".app") { q = String(q.dropLast(4)) }
    let lq = q.lowercased()
    guard !lq.isEmpty else { return nil }
    func newest(_ list: [AppCandidate]) -> AppCandidate? {
        list.max { a, b in
            let na = versionNumbers(String(a.name.dropFirst(q.count))), nb = versionNumbers(String(b.name.dropFirst(q.count)))
            if na != nb { return olderVersion(na, nb) }
            return olderVersion(versionNumbers(a.version), versionNumbers(b.version))
        }
    }
    let exact = apps.filter { $0.name.lowercased() == lq }
    if !exact.isEmpty { return newest(exact) }
    let versioned = apps.filter { a in
        let n = a.name.lowercased()
        guard n.hasPrefix(lq + " ") else { return false }
        var rest = n.dropFirst(lq.count + 1)
        if rest.hasPrefix("v") { rest = rest.dropFirst() }
        return rest.first?.isNumber == true
    }
    return newest(versioned)
}
