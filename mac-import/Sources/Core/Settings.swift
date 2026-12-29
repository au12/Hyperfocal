// What the user sets up once: where the library is, how photos are filed, and the two
// servers' addresses. Kept as a small JSON file; passwords and keys are not in it.

import Foundation

struct Settings: Codable, Equatable {
    // Library on a share: the app mounts smb://[user@]server/share when it isn't mounted
    // and files photos under <mount>/<folder>.
    var server = ""
    var share = ""
    var user = ""
    /// Folder inside the share that holds the year folders ("Library"); empty when the share itself does.
    var folder = ""
    /// The library folder as this Mac sees it ("/Volumes/Photo/Library"). Used as is when no server is set.
    var libraryPath = ""

    var rules = FolderRules()
    /// Copy a RAW photo's sidecars (.xmp, .dop) with it.
    var copySidecars = true
    /// Hyperfocal's reject folder (HYPERFOCAL_REJECT_DIR).
    var rejectFolder = "_Rejected"

    var immichURL = ""
    var hyperfocalURL = ""
    /// Mark a picture as a favorite in Immich when it was rated in the camera with at
    /// least this many stars (1 to 5).
    var favoriteFromStars = false
    var favoriteStars = 1
    /// And when it was protected in the camera, whatever its stars.
    var favoriteProtected = false

    /// What a card's import does by itself: send everything, hold the RAW photos on this
    /// Mac, or hold everything. (The preview has a button for each.)
    var holdByDefault = HoldMode.none
    /// Send held photos when the server can be reached, without being told to.
    var sendHeldByItself = true
    /// Offer that for one import when the server is slow or can't be reached.
    var offerHold = true
    /// Where held photos wait. Empty: ~/Pictures/Hyperfocal Import.
    var holdFolder = ""
    /// The server counts as slow below this many megabytes a second…
    var slowMBPerSecond = 5.0
    /// …when more than this many minutes of the import would still be left…
    var slowMinutesLeft = 5.0
    /// …judged once this many seconds have gone into talking to it.
    var slowAfterSeconds = 15.0

    /// How many RAW files are copied to the library at once, and how many pictures are
    /// sent to Immich at once (1 to 8 each).
    var parallelCopies = 3
    var parallelUploads = 4
    /// Let Hyperfocal (when its address is set and it is new enough) check each copy
    /// where it lies, instead of reading every copy back over the network.
    var checkOnServer = true

    /// After an import, ask whether to delete the imported photos from the card (the answer defaults to No).
    var askDelete = true
    var ejectWhenDone = true
    /// Start importing as soon as a card is read, without the click.
    var autoImport = false

    init() {}

    // Decoding takes whatever is there and keeps the defaults for the rest, so a file
    // written by an older or newer version still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: key)) ?? fallback }
        server = get(.server, server)
        share = get(.share, share)
        user = get(.user, user)
        folder = get(.folder, folder)
        libraryPath = get(.libraryPath, libraryPath)
        rules = get(.rules, rules)
        copySidecars = get(.copySidecars, copySidecars)
        rejectFolder = get(.rejectFolder, rejectFolder)
        immichURL = get(.immichURL, immichURL)
        hyperfocalURL = get(.hyperfocalURL, hyperfocalURL)
        favoriteFromStars = get(.favoriteFromStars, favoriteFromStars)
        favoriteProtected = get(.favoriteProtected, favoriteProtected)
        favoriteStars = min(max(get(.favoriteStars, favoriteStars), 1), 5)
        holdByDefault = get(.holdByDefault, holdByDefault)
        sendHeldByItself = get(.sendHeldByItself, sendHeldByItself)
        // Until 1.1.38 this was a switch, "Always import to this Mac first".
        if !c.contains(.holdByDefault), let old = try? decoder.container(keyedBy: OldKeys.self),
            (try? old.decodeIfPresent(Bool.self, forKey: .holdAlways)) == true
        {
            holdByDefault = .all
        }
        offerHold = get(.offerHold, offerHold)
        holdFolder = get(.holdFolder, holdFolder)
        slowMBPerSecond = get(.slowMBPerSecond, slowMBPerSecond)
        slowMinutesLeft = get(.slowMinutesLeft, slowMinutesLeft)
        slowAfterSeconds = get(.slowAfterSeconds, slowAfterSeconds)
        parallelCopies = get(.parallelCopies, parallelCopies)
        parallelUploads = get(.parallelUploads, parallelUploads)
        checkOnServer = get(.checkOnServer, checkOnServer)
        askDelete = get(.askDelete, askDelete)
        ejectWhenDone = get(.ejectWhenDone, ejectWhenDone)
        autoImport = get(.autoImport, autoImport)
    }

    private enum OldKeys: String, CodingKey {
        case holdAlways
    }

    /// What makes a picture a favorite in Immich.
    var favorites: FavoriteRule {
        FavoriteRule(stars: favoriteFromStars ? min(max(favoriteStars, 1), 5) : nil, protected: favoriteProtected)
    }

    /// Whether the library is on a share this app should mount.
    var usesShare: Bool { !server.trimmed.isEmpty && !share.trimmed.isEmpty }

    /// Whether enough is set to file photos at all.
    var hasLibrary: Bool { usesShare || !libraryPath.trimmed.isEmpty }

    /// smb://[user@]server/share, or nil when no share is set.
    var shareURL: String? {
        guard usesShare else { return nil }
        return smbURL(server: server.trimmed, share: share.trimmed, user: user.trimmed)
    }

    /// Where the library is expected: the folder that was set, or the usual mount point of the share.
    var expectedLibraryPath: String {
        let set = libraryPath.trimmed
        if !set.isEmpty { return set.count > 1 && set.hasSuffix("/") ? String(set.dropLast()) : set }
        guard usesShare else { return "" }
        return joinPath("/Volumes/" + share.trimmed, cleanSubfolder(folder))
    }

    /// Where the share itself is expected to be mounted ("/Volumes/Photo"): the library's
    /// folder without the folder inside the share. Empty when no share is set.
    var expectedSharePoint: String {
        guard usesShare else { return "" }
        let library = expectedLibraryPath
        let sub = cleanSubfolder(folder)
        if !sub.isEmpty, library.hasSuffix("/" + sub) { return String(library.dropLast(sub.count + 1)) }
        return library
    }

    /// Whether connecting the library's share would bring this folder back: it is where
    /// the share is mounted, or inside it. (Open in asks before giving up on a folder.)
    func shareHolds(_ path: String) -> Bool {
        let point = expectedSharePoint
        guard point.count > 1 else { return false }
        return path == point || path.hasPrefix(point + "/")
    }

    /// Where this Mac's library may be inside Hyperfocal's photo folder, most likely
    /// first: the same folder (""); or, when Hyperfocal looks at a folder above the
    /// library, the rest of the way down to it: the folder inside the share, whole and
    /// from each of its steps, and with the share's name in front. (A library given as a
    /// folder under /Volumes counts the same way.)
    var placesInHyperfocal: [String] {
        var volume = ""
        var steps: [String] = []
        if usesShare {
            volume = share.trimmed
            steps = cleanSubfolder(folder).split(separator: "/").map(String.init)
        } else {
            let parts = libraryPath.trimmed.split(separator: "/").map(String.init)
            if parts.count >= 2, parts[0] == "Volumes" {
                volume = parts[1]
                steps = Array(parts.dropFirst(2))
            }
        }
        var places = [""]
        for i in steps.indices {
            places.append(steps[i...].joined(separator: "/"))
        }
        if !volume.isEmpty { places.append(([volume] + steps).joined(separator: "/")) }
        var seen: Set<String> = []
        return Array(places.filter { seen.insert($0).inserted }.prefix(8))
    }

    /// The engine's options as these settings have them.
    func engineOptions(home: String) -> EngineOptions {
        var o = EngineOptions(holdFolder: resolvedHoldFolder(home: home))
        o.rejectFolder = rejectFolder
        o.hold = holdByDefault
        o.offerHold = offerHold
        o.immichExpected = !immichURL.trimmed.isEmpty
        o.favorites = favorites
        o.slowBytesPerSecond = max(slowMBPerSecond, 0) * 1_000_000
        o.slowMinSecondsLeft = max(slowMinutesLeft, 0) * 60
        o.slowAfterSeconds = max(slowAfterSeconds, 0)
        o.parallelCopies = min(max(parallelCopies, 1), 8)
        o.parallelUploads = min(max(parallelUploads, 1), 8)
        o.checkOnServer = checkOnServer
        o.placesInHyperfocal = placesInHyperfocal
        return o
    }

    func resolvedHoldFolder(home: String) -> String {
        let set = holdFolder.trimmed
        if set.isEmpty { return joinPath(home, "Pictures/Hyperfocal Import") }
        if set.hasPrefix("~/") { return joinPath(home, String(set.dropFirst(2))) }
        return set
    }

    static func load(from path: String) -> Settings {
        guard let data = FileManager.default.contents(atPath: path), let s = try? JSONDecoder().decode(Settings.self, from: data) else {
            return Settings()
        }
        return s
    }

    func save(to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(self)
        try makeDirectories((path as NSString).deletingLastPathComponent, kind: .setup)
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// "Library/" and "/Library" are both "Library"; "." and ".." steps are dropped.
func cleanSubfolder(_ s: String) -> String {
    s.split(separator: "/").map(String.init).filter { !$0.isEmpty && $0 != "." && $0 != ".." }.joined(separator: "/")
}

// MARK: Share addresses

private let urlPart = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

/// smb://[user@]server/share, with anything unusual percent-encoded.
func smbURL(server: String, share: String, user: String) -> String {
    let host = server.contains(":") && !server.hasPrefix("[") && server.filter({ $0 == ":" }).count > 1 ? "[\(server)]" : server
    let u = user.isEmpty ? "" : (user.addingPercentEncoding(withAllowedCharacters: urlPart) ?? user) + "@"
    let s = share.addingPercentEncoding(withAllowedCharacters: urlPart) ?? share
    return "smb://\(u)\(host)/\(s)"
}

struct ShareSource: Equatable {
    var user: String
    var server: String
    var share: String
}

/// What a mounted share says it is: "//adam@10.0.10.5/Photo" (statfs's f_mntfromname;
/// spaces and the like arrive percent-encoded) as its parts.
func parseShareSource(_ from: String) -> ShareSource? {
    guard from.hasPrefix("//") else { return nil }
    let rest = from.dropFirst(2)
    guard let slash = rest.firstIndex(of: "/") else { return nil }
    var authority = String(rest[..<slash])
    let share = String(rest[rest.index(after: slash)...])
    guard !authority.isEmpty, !share.isEmpty else { return nil }
    var user = ""
    if let at = authority.lastIndex(of: "@") {
        user = String(authority[..<at])
        authority = String(authority[authority.index(after: at)...])
    }
    // "DOMAIN;user" and "user:password" forms: keep the user.
    if let semi = user.lastIndex(of: ";") { user = String(user[user.index(after: semi)...]) }
    if let colon = user.firstIndex(of: ":") { user = String(user[..<colon]) }
    let firstStep = share.split(separator: "/").first.map(String.init) ?? share
    return ShareSource(
        user: user.removingPercentEncoding ?? user, server: authority.removingPercentEncoding ?? authority,
        share: firstStep.removingPercentEncoding ?? firstStep)
}

/// Whether a mounted share is the one that was set up. Names compare without case; the
/// Bonjour form "tower._smb._tcp.local" and "tower.local" both count as "tower".
func sameServer(_ a: String, _ b: String) -> Bool {
    func short(_ s: String) -> String {
        var t = s.lowercased()
        for suffix in ["._smb._tcp.local", ".local"] where t.hasSuffix(suffix) { t.removeLast(suffix.count) }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }
    return short(a) == short(b)
}
