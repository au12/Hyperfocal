// The command line: the same import the window runs, for scripts and for the checks in
// check.sh. It prints JSON. `Hyperfocal Import --help` lists it.

import Foundation

/// What differs between the Mac app and a plain build: how the library is reached and
/// where secrets are kept.
struct ToolPlatform {
    var version: String
    var home: String
    /// Where settings.json and the import history live.
    var stateFolder: String
    /// Returns the library folder for these settings, mounting its share when needed.
    var library: (Settings) throws -> String
    var immichKey: () -> String?
    var hyperfocalPassword: () -> String?
}

func settingsPath(_ stateFolder: String) -> String { joinPath(stateFolder, "settings.json") }
func ledgerPath(_ stateFolder: String) -> String { joinPath(stateFolder, "imported.jsonl") }

let toolHelp = """
    Hyperfocal Import: files RAW photos from a card into the library and sends JPEGs to Immich.

    With no arguments the app opens. From Terminal:

      --plan SOURCE        Show where every file on SOURCE (a card or a folder) would go. Changes nothing.
      --import SOURCE      Import SOURCE.
      --deliver            Send the photos held on this Mac to the server.
      --immich-check       Try Immich's address and API key, as the app's Test does.
      --hyperfocal-check   Try Hyperfocal's address and password, and whether it can check copies in the library, as the app's Test does.
      --version

    Options (the settings made in the app apply unless given here):
      --library FOLDER     File into this folder as it is (no share is mounted).
      --immich URL         Immich's address. Its key: --immich-key KEY, or HFIMPORT_IMMICH_KEY.
      --hyperfocal URL     Hyperfocal's address: it checks each copy on the server and is asked for a rescan.
                           Its password: --hyperfocal-password, or HFIMPORT_HYPERFOCAL_PASSWORD.
      --hyperfocal-folder FOLDER
                           Where the library is inside Hyperfocal's photo folder, when Hyperfocal looks at a folder above it.
      --read-back          Read every copy back over the network, even when Hyperfocal could check it on the server.
      --no-sidecars        Leave RAW photos' sidecars (.xmp, .dop) behind instead of copying them with their photos.
      --favorites STARS    Pictures rated in the camera with at least this many stars (1 to 5) become favorites in Immich. 0: none do.
      --favorite-protected Pictures protected in the camera become favorites in Immich.
      --hold               Hold everything on this Mac, to deliver later.
      --hold-raw           Upload the pictures now, and hold the RAW photos on this Mac.
      --hold-if-unreachable, --hold-if-slow, --hold-raw-if-slow
                           Hold what is left (or only the RAW photos) when a server can't be reached, or is slow.
      --hold-folder FOLDER Where held photos wait.
      --copies N, --uploads N
                           How many RAW files are copied, and pictures uploaded, at once (1 to 8).
      --include-gone       Import again what was imported before and is no longer where it was put.
      --delete             After importing, delete from SOURCE the photos that were verified. Videos and anything not imported stay.
      --state FOLDER       Keep settings and the import history here.
    """

private func jsonString(_ object: Any) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self)
}

private func describe(_ p: Planned) -> (String, String) {
    switch p {
    case .copy(let dest): return ("copy", dest)
    case .unchecked(let dest): return ("unchecked", dest)
    case .upload: return ("upload", "Immich")
    case .present(let path): return ("present", path)
    case .rejected(let path): return ("rejected", path)
    case .gone(let path): return ("gone", path)
    case .held(let path): return ("held", path)
    case .ignored: return ("ignored", "")
    }
}

func runTool(_ arguments: [String], platform: ToolPlatform, environment: [String: String] = ProcessInfo.processInfo.environment, print out: (String) -> Void) -> Int32 {
    var args = arguments
    var command = ""
    var source = ""
    var options: [String: String] = [:]
    var flags: Set<String> = []
    let valued: Set<String> = [
        "--library", "--immich", "--immich-key", "--hyperfocal", "--hyperfocal-password", "--hold-folder", "--state", "--slow-rate", "--slow-after",
        "--slow-left", "--now", "--zone", "--copies", "--uploads", "--reconnect", "--asleep-file", "--hyperfocal-folder", "--favorites",
    ]
    let plain: Set<String> = ["--hold", "--hold-raw", "--hold-if-unreachable", "--hold-if-slow", "--hold-raw-if-slow", "--include-gone", "--delete", "--read-back", "--no-sidecars", "--favorite-protected"]
    while !args.isEmpty {
        let a = args.removeFirst()
        switch a {
        case "--help", "-h":
            out(toolHelp)
            return 0
        case "--version":
            out(platform.version)
            return 0
        case "--plan", "--import":
            guard !args.isEmpty else {
                out("\(a) needs a card or a folder.")
                return 2
            }
            command = a
            source = args.removeFirst()
        case "--deliver", "--immich-check", "--hyperfocal-check":
            command = a
        default:
            if valued.contains(a) {
                guard !args.isEmpty else {
                    out("\(a) needs a value.")
                    return 2
                }
                options[a] = args.removeFirst()
            } else if plain.contains(a) {
                flags.insert(a)
            } else {
                out("Unknown option \(a). Try --help.")
                return 2
            }
        }
    }
    guard !command.isEmpty else {
        out(toolHelp)
        return 2
    }

    let state = options["--state"] ?? platform.stateFolder
    var settings = Settings.load(from: settingsPath(state))
    if let folder = options["--library"] {
        settings.server = ""
        settings.share = ""
        settings.libraryPath = folder
    }
    if let u = options["--immich"] { settings.immichURL = u }
    if let u = options["--hyperfocal"] { settings.hyperfocalURL = u }
    if let f = options["--hold-folder"] { settings.holdFolder = f }
    if flags.contains("--hold-raw") { settings.holdByDefault = .raw }
    if flags.contains("--hold") { settings.holdByDefault = .all }
    if flags.contains("--no-sidecars") { settings.copySidecars = false }
    if flags.contains("--favorite-protected") { settings.favoriteProtected = true }
    if let v = options["--favorites"] {
        guard let stars = Int(v), (0...5).contains(stars) else {
            out("--favorites needs a number of stars from 1 to 5, or 0 for none.")
            return 2
        }
        settings.favoriteFromStars = stars > 0
        settings.favoriteStars = max(stars, 1)
    }
    let zone = options["--zone"].flatMap { TimeZone(identifier: $0) } ?? .current
    let now = options["--now"].flatMap { Double($0) }.map { Date(timeIntervalSince1970: $0) } ?? Date()
    let ledger = Ledger(path: ledgerPath(state))
    var logLines: [String] = []

    func library() throws -> String {
        guard settings.hasLibrary else {
            throw ImportError(kind: .setup, message: "No library is set. Use --library FOLDER, or set it up in the app.")
        }
        return try platform.library(settings)
    }

    func makeImmich() -> ImmichClient? {
        let key = options["--immich-key"] ?? environment["HFIMPORT_IMMICH_KEY"] ?? platform.immichKey() ?? ""
        guard !settings.immichURL.trimmed.isEmpty, !key.isEmpty else { return nil }
        return ImmichClient(url: settings.immichURL, key: key)
    }

    func makeHyperfocal() -> HyperfocalClient? {
        guard !settings.hyperfocalURL.trimmed.isEmpty else { return nil }
        let password = options["--hyperfocal-password"] ?? environment["HFIMPORT_HYPERFOCAL_PASSWORD"] ?? platform.hyperfocalPassword() ?? ""
        return HyperfocalClient(url: settings.hyperfocalURL, password: password)
    }

    func engineOptions() -> EngineOptions {
        var o = settings.engineOptions(home: platform.home)
        o.offerHold = !flags.isDisjoint(with: ["--hold-if-unreachable", "--hold-if-slow", "--hold-raw-if-slow"])
        o.includeGone = flags.contains("--include-gone")
        o.zone = zone
        if let v = options["--slow-rate"].flatMap({ Double($0) }) { o.slowBytesPerSecond = v }
        if let v = options["--slow-after"].flatMap({ Double($0) }) { o.slowAfterSeconds = v }
        if let v = options["--slow-left"].flatMap({ Double($0) }) { o.slowMinSecondsLeft = v }
        if let v = options["--copies"].flatMap({ Int($0) }) { o.parallelCopies = min(max(v, 1), 8) }
        if let v = options["--uploads"].flatMap({ Int($0) }) { o.parallelUploads = min(max(v, 1), 8) }
        if flags.contains("--read-back") { o.checkOnServer = false }
        if let inside = options["--hyperfocal-folder"] {
            let place = cleanSubfolder(inside)
            o.placesInHyperfocal = [place] + o.placesInHyperfocal.filter { $0 != place }
        }
        // For the checks: how long a server that dropped is tried again before the answer
        // (stop, or hold) is taken, and a file that says how long this computer has slept,
        // so that a check can put it to sleep and wake it without doing so.
        if let v = options["--reconnect"].flatMap({ Double($0) }) {
            o.reconnectSeconds = v
            o.reconnectAfterWakeSeconds = v
        }
        if let file = options["--asleep-file"] {
            o.asleep = { (try? String(contentsOfFile: file, encoding: .utf8)).flatMap { Double($0.trimmed) } ?? 0 }
        }
        return o
    }

    func hooks() -> EngineHooks {
        var h = EngineHooks(library: library)
        h.log = { logLines.append($0) }
        h.slowServer = { _ in flags.contains("--hold-if-slow") ? .all : (flags.contains("--hold-raw-if-slow") ? .raw : .none) }
        // (Without Immich the RAW photos still go to the library.)
        h.unreachable = { what, _, canHold in canHold && flags.contains("--hold-if-unreachable") ? .hold : (what == theImmich ? .skip : .stop) }
        return h
    }

    func report(_ items: [Item], _ summary: ImportSummary, extra: [String: Any] = [:]) -> String {
        var counts: [String: Int] = [:]
        for (k, v) in summary.counts { counts[k.rawValue] = v }
        var object: [String: Any] = [
            "results": zip(items, summary.results).map { item, r in
                ["rel": item.file.rel, "name": item.file.name, "outcome": r.outcome.rawValue, "detail": r.detail, "verified": r.verified, "favorite": r.favorite] as [String: Any]
            },
            "counts": counts,
            "folders": Dictionary(uniqueKeysWithValues: summary.folders.map { ($0.folder, $0.count) }),
            "stopped": summary.stopped,
            "rescanAsked": summary.rescanAsked,
            "log": logLines,
        ]
        if let p = summary.problem { object["problem"] = p }
        if let s = summary.speeds { object["speeds"] = s }
        object["checkedOnServer"] = summary.checkedOnServer
        object["readBack"] = summary.readBack
        object["sidecars"] = summary.sidecars
        object["favorites"] = summary.favorites
        if let p = summary.rescanProblem { object["rescanProblem"] = p }
        for (k, v) in extra { object[k] = v }
        return jsonString(object)
    }

    switch command {
    case "--plan", "--import":
        let scan: (listing: SourceListing, items: [Item])
        do {
            scan = try scanSource(root: source, rules: settings.rules, now: now, zone: zone, sidecars: settings.copySidecars)
        } catch {
            out(jsonString(["error": "\(error)"]))
            return 1
        }
        if command == "--plan" {
            var root: String? = nil
            var libraryNote = ""
            if settings.holdByDefault == .none {
                do { root = try library() } catch { libraryNote = "\(error)" }
            }
            let plan = planImport(
                items: scan.items, libraryRoot: root, rejectFolder: settings.rejectFolder, ledger: ledger, includeGone: flags.contains("--include-gone"),
                immichSetUp: !settings.immichURL.trimmed.isEmpty)
            var counts: [String: Int] = [:]
            let files: [[String: Any]] = zip(scan.items, plan).map { item, p in
                var (what, detail) = describe(p)
                if p == .ignored && item.file.kind == .picture { detail = "Immich isn't set up" }
                counts[what, default: 0] += 1
                var folder = ""
                if case .library(let f) = item.route { folder = f }
                return [
                    "rel": item.file.rel, "name": item.file.name, "kind": item.file.kind.rawValue, "size": item.file.size, "camera": item.meta.camera ?? "",
                    "filed": item.filed.time.exif, "filedBy": item.filed.source.rawValue, "folder": folder, "plan": what, "detail": detail,
                    "sidecars": item.sidecars.map { $0.name }, "stars": item.stars ?? 0, "protected": item.protected,
                    "favorite": p == .upload && item.isFavorite(by: settings.favorites),
                ]
            }
            var object: [String: Any] = ["source": scan.listing.root, "scanned": scan.listing.scanned, "files": files, "counts": counts]
            if let root = root { object["library"] = root }
            if !libraryNote.isEmpty { object["libraryProblem"] = libraryNote }
            if !scan.listing.unreadable.isEmpty { object["unreadable"] = scan.listing.unreadable }
            out(jsonString(object))
            return 0
        }
        let engine = ImportEngine(items: scan.items, options: engineOptions(), ledger: ledger, immich: makeImmich(), hyperfocal: makeHyperfocal(), hooks: hooks())
        let summary = engine.run()
        var extra: [String: Any] = [:]
        if flags.contains("--delete") {
            let d = deleteFromCard(summary.deletable)
            let cars = deleteFromCard(summary.deletableSidecars)
            extra["deleted"] = d.deleted
            extra["deletedSidecars"] = cars.deleted
            extra["notDeleted"] = d.failed.map { ["name": $0.name, "why": $0.why] }
        }
        out(report(scan.items, summary, extra: extra))
        return summary.stopped || summary.problem != nil || summary.count(.failed) > 0 ? 1 : 0

    case "--immich-check":
        // What the app's Test button for Immich does.
        guard !settings.immichURL.trimmed.isEmpty else {
            out(jsonString(["ok": false, "error": "No Immich address is set. Use --immich URL, or set it up in the app."]))
            return 1
        }
        guard let client = makeImmich() else {
            let why = normalizeServerURL(settings.immichURL) == nil ? "That isn't an address." : "No API key is set. Use --immich-key KEY or HFIMPORT_IMMICH_KEY, or enter it in the app."
            out(jsonString(["ok": false, "error": why]))
            return 1
        }
        do {
            var object: [String: Any] = ["ok": true, "address": client.base]
            if let version = try client.verifyAccess() { object["version"] = version }
            out(jsonString(object))
            return 0
        } catch {
            out(jsonString(["ok": false, "error": "\(error)"]))
            return 1
        }

    case "--hyperfocal-check":
        // What the app's Test button for Hyperfocal does.
        guard !settings.hyperfocalURL.trimmed.isEmpty else {
            out(jsonString(["ok": false, "error": "No Hyperfocal address is set. Use --hyperfocal URL, or set it up in the app."]))
            return 1
        }
        guard let client = makeHyperfocal() else {
            out(jsonString(["ok": false, "error": "That isn't an address."]))
            return 1
        }
        do {
            let o = engineOptions()
            let looks = o.checkOnServer && settings.hasLibrary
            let found = try client.report(checkCopies: looks, library: looks ? try? library() : nil, places: o.placesInHyperfocal)
            var object: [String: Any] = ["ok": true, "address": client.base, "version": found.version, "said": found.sentence]
            if let checks = found.checksCopies { object["checksCopies"] = checks }
            if let why = found.why { object["why"] = why }
            out(jsonString(object))
            return 0
        } catch {
            out(jsonString(["ok": false, "error": "\(error)"]))
            return 1
        }

    default:  // --deliver
        let items = deliveryItems(ledger: ledger, zone: zone, sidecars: settings.copySidecars) { logLines.append($0) }
        var o = engineOptions()
        o.hold = .none
        o.offerHold = false
        let engine = ImportEngine(items: items, options: o, ledger: ledger, immich: makeImmich(), hyperfocal: makeHyperfocal(), hooks: hooks())
        let summary = engine.run()
        out(report(items, summary, extra: ["stillHeld": ledger.held.count]))
        return summary.stopped || summary.problem != nil || summary.count(.failed) > 0 ? 1 : 0
    }
}
