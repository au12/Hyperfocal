// Tests of Open in (Sources/Core/OpenIn.swift): reading a hyperfocal:// link, path
// checks, picking an app by name. Run with the other core tests by test.sh.

import Foundation

func openInTests() {
    func parse(_ s: String) -> Result<OpenerRequest, OpenerError> {
        do { return .success(try parseRequest(URL(string: s)!, home: "/Users/adam")) } catch let e as OpenerError { return .failure(e) } catch { fatalError("\(error)") }
    }

    func parsed(_ s: String) -> OpenerRequest? {
        if case .success(let r) = parse(s) { return r }
        return nil
    }

    func failed(_ s: String) -> OpenerError? {
        if case .failure(let e) = parse(s) { return e }
        return nil
    }

    section("open in: links")

    do {
        let r = parsed("hyperfocal://open?v=1&root=%2FVolumes%2FPhoto%2FLibrary&app=DxO%20PhotoLab&p=2019%2FTrip%2FIMG_1.CR3&p=2019%2FTrip%2FIMG%202%2B.CR3")
        expect(r?.action == .open, "open action")
        expect(r?.root == "/Volumes/Photo/Library", "root decoded: \(String(describing: r?.root))")
        expect(r?.app == "DxO PhotoLab", "app with a space (%20)")
        expect(r?.paths == ["2019/Trip/IMG_1.CR3", "2019/Trip/IMG 2+.CR3"], "paths, a literal + kept: \(String(describing: r?.paths))")
    }
    do {
        // The web app encodes with encodeURIComponent: '/' is %2F, but plain slashes must work too.
        let r = parsed("hyperfocal://reveal?v=1&root=/Volumes/Photo/Library/&p=a/b.NEF")
        expect(r?.action == .reveal && r?.root == "/Volumes/Photo/Library" && r?.paths == ["a/b.NEF"], "plain slashes, trailing slash on root")
        expect(r?.app == nil, "reveal carries no app")
    }
    expect(parsed("HYPERFOCAL://Reveal?root=/x/y")?.paths == [], "scheme and action case-insensitive; reveal without photos")
    expect(parsed("hyperfocal://reveal?root=~/Pictures/Lib")?.root == "/Users/adam/Pictures/Lib", "~ expanded")
    expect(parsed("hyperfocal://reveal?root=/Volumes/./Photo/../Photo//Library")?.root == "/Volumes/Photo/Library", "root folded")
    expect(parsed("hyperfocal://reveal?root=/a&p=./b//c.jpg")?.paths == ["b/c.jpg"], "path folded")
    expect(parsed("hyperfocal://reveal?root=/a&future=1&p=b.jpg") != nil, "unknown parameters ignored")

    expect(failed("https://example.com/open?root=/a") == .notOurLink, "other schemes refused")
    expect(failed("hyperfocal://delete?root=/a&p=b.jpg") == .unknownAction("delete"), "unknown action refused")
    expect(failed("hyperfocal://open?v=2&root=/a&app=X&p=b.jpg") == .newerLink("2"), "newer link version")
    expect(failed("hyperfocal://open?app=X&p=b.jpg") == .missingRoot, "no root")
    expect(failed("hyperfocal://open?root=Volumes/Photo&app=X&p=b.jpg") == .relativeRoot("Volumes/Photo"), "relative root")
    expect(failed("hyperfocal://open?root=/a&p=b.jpg") == .missingApp, "open without app")
    expect(failed("hyperfocal://open?root=/a&app=%20&p=b.jpg") == .missingApp, "blank app")
    expect(failed("hyperfocal://open?root=/a&app=X") == .badPath("(no photos)"), "open without photos")
    expect(failed("hyperfocal://open?root=/a&app=X&p=..%2F..%2Fetc%2Fpasswd") == .badPath("../../etc/passwd"), "dot-dot refused")
    expect(failed("hyperfocal://open?root=/a&app=X&p=b%2F..%2F..%2Fc.jpg") == .badPath("b/../../c.jpg"), "dot-dot in the middle refused")
    expect(failed("hyperfocal://open?root=/a&app=X&p=%2Fetc%2Fhosts") == .badPath("/etc/hosts"), "absolute path refused")
    expect(failed("hyperfocal://open?root=/a&app=X&p=") == .badPath(""), "empty path refused")
    if case .badPath = failed("hyperfocal://open?root=/a&app=X&p=a%00b.jpg") { expect(true, "NUL refused") } else { expect(false, "NUL refused") }
    do {
        let many = (0...maxPaths).map { "p=\($0).jpg" }.joined(separator: "&")
        expect(failed("hyperfocal://reveal?root=/a&" + many) == .tooMany(maxPaths + 1), "too many photos")
    }

    expect(OpenerError.notMounted(volume: "a", root: "b").kind == "notMounted" && OpenerError.declined.kind == "declined", "error kinds")

    section("open in: folders")

    expect(normalizedRoot("/", home: "/Users/adam") == "/", "root of the disk stays /")
    expect(normalizedRoot("/../..", home: "/Users/adam") == "/", "can't climb above /")
    expect(normalizedRoot("relative", home: "/Users/adam") == nil, "relative is nil")
    for broad in ["/", "/Volumes", "/Users", "/System", "/Users/adam", "/private/var", "/Applications"] {
        expect(isTooBroad(broad, home: "/Users/adam"), "\(broad) too broad")
    }
    for fine in ["/Volumes/Photo", "/Volumes/Photo/Library", "/Users/adam/Pictures", "/private/var/folders/x"] {
        expect(!isTooBroad(fine, home: "/Users/adam"), "\(fine) fine")
    }
    expect(isInside("/Volumes/Photo/Library/a.jpg", root: "/Volumes/Photo/Library"), "inside")
    expect(!isInside("/Volumes/Photo/Library2/a.jpg", root: "/Volumes/Photo/Library"), "a sibling with the same prefix is outside")
    expect(!isInside("/Volumes/Photo/Library", root: "/Volumes/Photo/Library"), "the root itself isn't a file inside")
    expect(isInside("/a.jpg", root: "/"), "inside /")
    expect(unmountedVolume("/Volumes/Photo/Library", exists: { _ in false }) == "Photo", "share not mounted")
    expect(unmountedVolume("/Volumes/Photo/Library", exists: { $0 == "/Volumes/Photo" }) == nil, "share mounted, folder missing")
    expect(unmountedVolume("/Users/adam/Lib", exists: { _ in false }) == nil, "not under /Volumes")

    section("open in: file types")

    for f in ["a/IMG_1.CR3", "b.cr2", "c.DNG", "d.NEF", "e.ARW", "f.RAF", "g.jpg", "h.JPEG", "i.heic", "j.tif", "k.psd", "l.rw2", "m.ORF"] {
        expect(isImage(f), "\(f) is an image")
    }
    for f in ["a.app", "b.sh", "c.command", "d.dop", "e.xmp", "f", ".jpg", "g.jpg/x", "h.CR3.dop", "i.pkg", "j.terminal"] {
        expect(!isImage(f), "\(f) refused")
    }

    section("open in: apps")

    let apps = [
        AppCandidate(name: "DxO PhotoLab 7", version: "7.9", path: "/Applications/DxO PhotoLab 7.app"),
        AppCandidate(name: "DxO PhotoLab 8", version: "8.2", path: "/Applications/DxO PhotoLab 8.app"),
        AppCandidate(name: "DxO PureRAW 4", version: "4.0", path: "/Applications/DxO PureRAW 4.app"),
        AppCandidate(name: "Adobe Photoshop 2025", version: "26.0", path: "/Applications/Adobe Photoshop 2025/Adobe Photoshop 2025.app"),
        AppCandidate(name: "Adobe Photoshop 2026", version: "27.1", path: "/Applications/Adobe Photoshop 2026/Adobe Photoshop 2026.app"),
        AppCandidate(name: "Adobe Lightroom Classic", version: "15.0", path: "/Applications/Adobe Lightroom Classic/Adobe Lightroom Classic.app"),
        AppCandidate(name: "Capture One", version: "16.5", path: "/Applications/Capture One.app"),
        AppCandidate(name: "Capture One 23", version: "16.0", path: "/Applications/Capture One 23.app"),
        AppCandidate(name: "Preview", version: "11.0", path: "/System/Applications/Preview.app"),
        AppCandidate(name: "Affinity Photo 2", version: "2.5", path: "/Applications/Affinity Photo 2.app"),
        AppCandidate(name: "Photomator", version: "3.4", path: "/Applications/Photomator.app"),
    ]
    expect(pickApp("DxO PhotoLab", from: apps)?.name == "DxO PhotoLab 8", "newest DxO PhotoLab")
    expect(pickApp("dxo photolab", from: apps)?.name == "DxO PhotoLab 8", "case-insensitive")
    expect(pickApp("DxO PhotoLab 7", from: apps)?.name == "DxO PhotoLab 7", "an exact version")
    expect(pickApp("DxO PhotoLab 7.app", from: apps)?.name == "DxO PhotoLab 7", ".app suffix")
    expect(pickApp("Adobe Photoshop", from: apps)?.name == "Adobe Photoshop 2026", "newest Photoshop by year")
    expect(pickApp("Adobe Lightroom", from: apps) == nil, "Lightroom isn't Lightroom Classic")
    expect(pickApp("Capture One", from: apps)?.name == "Capture One", "an exact name beats versions")
    expect(pickApp("Affinity Photo", from: apps)?.name == "Affinity Photo 2", "Affinity Photo → 2")
    expect(pickApp("Photo", from: apps) == nil, "no loose matches")
    expect(pickApp("DxO", from: apps) == nil, "a brand alone matches nothing")
    expect(pickApp("  ", from: apps) == nil, "blank")
    expect(pickApp("Preview", from: apps)?.path == "/System/Applications/Preview.app", "system app")

    // DxO installs `DXOPhotoLab10.app`, which Finder shows as “DxO PhotoLab 10” (Nov 2026:
    // only the file name was known, so no name the user could type matched).
    let dxo10 = AppCandidate(name: "DXOPhotoLab10", version: "10.3.1", path: "/Applications/DXOPhotoLab10.app",
                             aliases: ["DxO PhotoLab 10", "DXOPhotoLab10"], bundleID: "com.dxo.PhotoLab10")
    let withDxo = apps + [dxo10]
    expect(pickApp("DxO PhotoLab", from: withDxo)?.path == dxo10.path, "DxO PhotoLab → DXOPhotoLab10.app")
    expect(pickApp("DxO PhotoLab 10", from: withDxo)?.path == dxo10.path, "the Finder name with its version")
    expect(pickApp("DxO PhotoLab 10.app", from: withDxo)?.path == dxo10.path, "the Finder name with .app")
    expect(pickApp("DXOPhotoLab10.app", from: withDxo)?.path == dxo10.path, "the file name")
    expect(pickApp("dxophotolab", from: withDxo)?.path == dxo10.path, "no spaces")
    expect(pickApp("com.dxo.PhotoLab", from: withDxo)?.path == dxo10.path, "bundle id prefix + version")
    expect(pickApp("com.dxo.PhotoLab10", from: withDxo)?.path == dxo10.path, "exact bundle id")
    expect(pickApp("DxO PhotoLab 1", from: withDxo) == nil, "PhotoLab 1 isn't PhotoLab 10")
    expect(pickApp("DxO PhotoLab 7", from: withDxo)?.name == "DxO PhotoLab 7", "an older one by exact name")
    let finderOnly = AppCandidate(name: "XYZ", version: "1.0", path: "/Applications/XYZ.app", aliases: ["Pretty Editor"])
    expect(pickApp("Pretty Editor", from: [finderOnly])?.path == finderOnly.path, "Finder name only")
    expect(compactName(" Dx\u{00D3}-PhotoLab 10.app ") == "dxophotolab10", "compact name folds case, accents, punctuation")
    let near = similarApps("DxO PhotoLab", from: withDxo)
    expect(near.contains("DxO PhotoLab 10 (DXOPhotoLab10.app)") && near.contains("DxO PureRAW 4") && !near.contains("Preview"), "similar names for the error: \(near)")
    expect(similarApps("Zzz", from: withDxo).isEmpty, "nothing similar")
    expect(OpenerError.appNotFound("A", near: ["B"]).description.contains("B"), "the error lists similar apps")

    expect(looksLikeBundleID("com.dxo.PhotoLab8"), "bundle id")
    expect(!looksLikeBundleID("DxO PhotoLab"), "name isn't a bundle id")
    expect(!looksLikeBundleID("Photomator"), "single word isn't a bundle id")
    expect(versionNumbers("8.10.1") == [8, 10, 1] && olderVersion([8, 9], [8, 10]) && !olderVersion([8, 10], [8, 10]), "versions compare as numbers")
}
