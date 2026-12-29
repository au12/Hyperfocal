// Reads a card (or any folder): which files are on it, and for each photo when it was
// taken, by which camera, and so where it goes. Reading only.

import Foundation

struct SourceFile: Equatable {
    /// Absolute path on the card.
    let path: String
    /// Path inside the card, e.g. "DCIM/100CANON/IMG_0001.CR3".
    let rel: String
    let name: String
    let size: Int64
    let created: Date?
    let modified: Date
    let mtimeNanos: Int64
    let kind: FileKind
    /// Locked on the card: protected in the camera.
    var locked = false
}

enum Route: Equatable {
    /// A RAW file: into this folder of the library.
    case library(folder: String)
    /// A JPEG or HEIF: uploaded to Immich.
    case immich
    /// A video or anything else: left where it is.
    case ignored
}

struct Item {
    let file: SourceFile
    var meta: PhotoMeta
    var filed: FiledDate
    var route: Route
    /// What the import history knows this photo by.
    var key: String
    /// Set when this is a copy held on this Mac that is now being delivered.
    var held: LedgerRecord? = nil
    /// A RAW file's sidecars (.xmp, .dop) beside it, which go where it goes (see Sidecars.swift).
    var sidecars: [SourceFile] = []
    /// The stars it was given in the camera. For a picture shot together with a RAW file:
    /// its own, or the RAW file's when it has none.
    var stars: Int? = nil
    /// Protected in the camera, by itself or through its RAW file.
    var protected = false

    /// Whether it becomes a favorite in Immich.
    func isFavorite(by rule: FavoriteRule) -> Bool {
        guard route == .immich else { return false }
        if rule.protected && protected { return true }
        guard let least = rule.stars, let stars = stars else { return false }
        return stars >= max(least, 1)
    }
}

/// What makes a picture a favorite in Immich.
struct FavoriteRule: Equatable {
    /// At least this many stars given in the camera; nil: stars don't count.
    var stars: Int? = nil
    /// Being protected in the camera, whatever its stars.
    var protected = false

    var isOn: Bool { stars != nil || protected }

    /// "3 stars and up, or protected in the camera"
    var words: String {
        ((stars.map { [starsAndUp($0)] } ?? []) + (protected ? ["protected in the camera"] : [])).joined(separator: ", or ")
    }
}

struct SourceListing {
    /// The card or folder that was chosen.
    var root: String
    /// The folder that was walked: the card's DCIM folder when it has one.
    var scanned: String
    var files: [SourceFile]
    /// Folders that couldn't be read.
    var unreadable: [String]
}

/// Folders a card or a share keeps for itself.
private let skippedFolders: Set<String> = ["system volume information", "$recycle.bin", "lost.dir", "lost+found", "@eadir", "#recycle", "#snapshot"]

/// Lists the files on a source. A camera card keeps its stills under DCIM, so that is
/// all that is walked when it exists: other folders hold video clips and their thumbnails
/// (Sony's PRIVATE), which must not be mistaken for photos. Hidden files are skipped,
/// which includes the "._" twins a Mac leaves on a card.
func listSource(root: String, isCancelled: () -> Bool = { false }) throws -> SourceListing {
    let root = root.count > 1 && root.hasSuffix("/") ? String(root.dropLast()) : root
    guard isDirectory(root), let top = listDirectory(root) else {
        throw ImportError(kind: .source, message: "Couldn't read \(root).")
    }
    var start = root
    var prefix = ""
    if let dcim = top.first(where: { $0.lowercased() == "dcim" }), isDirectory(joinPath(root, dcim)) {
        start = joinPath(root, dcim)
        prefix = dcim
    }
    var files: [SourceFile] = []
    var unreadable: [String] = []
    var stack: [(String, String)] = [(start, prefix)]
    while let (dir, rel) = stack.popLast() {
        if isCancelled() { throw ImportError(kind: .cancelled, message: "Stopped.") }
        guard let names = listDirectory(dir) else {
            unreadable.append(rel.isEmpty ? "/" : rel)
            continue
        }
        for name in names {
            if name.hasPrefix(".") { continue }
            let path = joinPath(dir, name)
            guard let st = fileStat(path) else { continue }
            let childRel = rel.isEmpty ? name : rel + "/" + name
            if st.isDirectory {
                if !skippedFolders.contains(name.lowercased()) { stack.append((path, childRel)) }
            } else if st.isFile {
                files.append(
                    SourceFile(
                        path: path, rel: childRel, name: name, size: st.size, created: st.created, modified: st.modified,
                        mtimeNanos: st.mtimeNanos, kind: fileKind(name: name), locked: st.locked))
            }
        }
    }
    files.sort { a, b in
        let (x, y) = (a.rel.lowercased(), b.rel.lowercased())
        return x == y ? a.rel < b.rel : x < y
    }
    return SourceListing(root: root, scanned: start, files: files, unreadable: unreadable)
}

/// What the import history knows a photo by: its name, its size and the date it is filed
/// under. A photo filed by the date of the import has no date of its own to go by.
func ledgerKey(name: String, size: Int64, filed: FiledDate) -> String {
    let date = filed.source == .importTime ? "undated" : filed.time.exif
    return "\(name.lowercased())|\(size)|\(date)"
}

/// Reads every photo's capture time and camera and decides where each file goes.
/// `sidecars`: a RAW file's sidecars (.xmp, .dop) go with it, and aren't items of their
/// own; otherwise they are files left on the card like any other.
func scanSource(
    root: String, rules: FolderRules, now: Date = Date(), zone: TimeZone = .current, sidecars: Bool = false,
    progress: (_ done: Int, _ total: Int) -> Void = { _, _ in }, isCancelled: () -> Bool = { false }
) throws -> (listing: SourceListing, items: [Item]) {
    let listing = try listSource(root: root, isCancelled: isCancelled)
    let photos = listing.files.filter { $0.kind == .raw || $0.kind == .picture }.count
    // Each RAW file's sidecars, found folder by folder.
    var carsOf: [String: [SourceFile]] = [:]
    var isCar: Set<String> = []
    if sidecars {
        var byFolder: [String: [SourceFile]] = [:]
        for f in listing.files { byFolder[(f.path as NSString).deletingLastPathComponent, default: []].append(f) }
        for (_, files) in byFolder {
            let byName = Dictionary(files.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            for (photo, names) in sidecarsByPhoto(files.map { $0.name }) {
                guard let p = byName[photo] else { continue }
                let cars = names.compactMap { byName[$0] }
                carsOf[p.path] = cars
                for c in cars { isCar.insert(c.path) }
            }
        }
    }
    var items: [Item] = []
    items.reserveCapacity(listing.files.count)
    var done = 0
    for f in listing.files {
        if isCancelled() { throw ImportError(kind: .cancelled, message: "Stopped.") }
        if isCar.contains(f.path) { continue }
        var meta = PhotoMeta()
        if f.kind == .raw || f.kind == .picture {
            meta = MetadataReader.read(path: f.path)
            done += 1
            progress(done, photos)
        }
        let filed = filedDate(meta: meta, created: f.created, modified: f.modified, now: now, zone: zone)
        let route: Route
        switch f.kind {
        case .raw: route = .library(folder: rules.folder(camera: meta.camera, date: filed.time))
        case .picture: route = .immich
        case .video, .other: route = .ignored
        }
        var item = Item(file: f, meta: meta, filed: filed, route: route, key: ledgerKey(name: f.name, size: f.size, filed: filed))
        item.sidecars = carsOf[f.path] ?? []
        item.stars = meta.rating
        items.append(item)
    }
    shareMarks(&items)
    return (listing, items)
}

/// IMG_0001.CR3 and IMG_0001.JPG in one folder are one shot: a picture without stars of
/// its own takes its RAW file's, and protecting either protects both.
private func shareMarks(_ items: inout [Item]) {
    func shot(_ f: SourceFile) -> String {
        joinPath((f.path as NSString).deletingLastPathComponent, splitName(f.name).stem.lowercased())
    }
    var locked = Set<String>()
    for item in items where item.file.kind == .raw || item.file.kind == .picture {
        if item.file.locked { locked.insert(shot(item.file)) }
    }
    if !locked.isEmpty {
        for i in items.indices where items[i].file.kind == .raw || items[i].file.kind == .picture {
            items[i].protected = locked.contains(shot(items[i].file))
        }
    }
    var ofRAW: [String: Int] = [:]
    for item in items where item.file.kind == .raw {
        if let stars = item.stars, stars > 0 { ofRAW[shot(item.file)] = max(stars, ofRAW[shot(item.file)] ?? 0) }
    }
    guard !ofRAW.isEmpty else { return }
    for i in items.indices where items[i].file.kind == .picture && (items[i].stars ?? 0) == 0 {
        if let stars = ofRAW[shot(items[i].file)] { items[i].stars = stars }
    }
}

/// What a card holds for an import, looked at quickly: what decides whether inserting
/// it opens the app.
struct CardContents: Equatable {
    /// RAW files, and pictures when they have somewhere to go.
    var photos = 0
    /// Of those, the first one the import history doesn't know (looking stops there).
    var firstNew: String? = nil
    /// The card couldn't be read, or took too long to look through. Counts as having
    /// something: better to open than to leave photos on a card unseen.
    var unsure: String? = nil

    var worthOpening: Bool { firstNew != nil || unsure != nil }
}

/// Whether a card holds at least one photo that isn't imported yet. RAW files count;
/// pictures (JPEG, HEIF) count when there is an Immich to send them to. A photo the
/// history has imported, or holds on this Mac, doesn't. Reads only what it must: the
/// listing, and capture dates until the first photo the history doesn't know.
func cardContents(
    root: String, ledger: Ledger, picturesToo: Bool, deadline: Date = .distantFuture, now: Date = Date(), zone: TimeZone = .current
) -> CardContents {
    var out = CardContents()
    let listing: SourceListing
    do {
        listing = try listSource(root: root, isCancelled: { Date() > deadline })
    } catch {
        out.unsure = Date() > deadline ? "it took too long to look through" : "it couldn't be read"
        return out
    }
    let photos = listing.files.filter { $0.kind == .raw || (picturesToo && $0.kind == .picture) }
    out.photos = photos.count
    for f in photos {
        if Date() > deadline {
            out.unsure = "it took too long to look through"
            return out
        }
        let meta = MetadataReader.read(path: f.path)
        let filed = filedDate(meta: meta, created: f.created, modified: f.modified, now: now, zone: zone)
        let key = ledgerKey(name: f.name, size: f.size, filed: filed)
        let r = ledger.record(kind: f.kind == .raw ? LedgerRecord.library : LedgerRecord.immich, key: key)
        let known: Bool
        switch r?.state {
        case LedgerRecord.imported?: known = true
        case LedgerRecord.held?: known = r?.hold.map(fileExists) ?? false
        default: known = false
        }
        if !known {
            out.firstNew = f.rel
            return out
        }
    }
    return out
}

/// Deletes imported photos from the card, and only those: each must still be the file
/// that was imported (same size, same modification time). Returns how many went and
/// what couldn't be deleted.
func deleteFromCard(_ files: [SourceFile]) -> (deleted: Int, failed: [(name: String, why: String)]) {
    var deleted = 0
    var failed: [(name: String, why: String)] = []
    for f in files {
        guard let st = fileStat(f.path) else {
            failed.append((f.name, "it is no longer on the card"))
            continue
        }
        guard st.isFile, st.size == f.size, st.mtimeNanos == f.mtimeNanos else {
            failed.append((f.name, "it changed since it was imported"))
            continue
        }
        // A photo protected in the camera is locked, and can't be deleted until it isn't.
        if st.locked { setLocked(f.path, false) }
        do {
            try FileManager.default.removeItem(atPath: f.path)
            deleted += 1
        } catch {
            if st.locked { setLocked(f.path, true) }
            failed.append((f.name, error.localizedDescription))
        }
    }
    return (deleted, failed)
}
