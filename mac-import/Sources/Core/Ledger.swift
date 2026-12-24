// What this Mac has imported, and what it is holding for later. One JSON object per
// line, appended and flushed as each photo is finished, so a crash or a pulled plug
// loses nothing that was done. The last line for a photo wins.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct LedgerRecord: Codable, Equatable {
    /// Identifies the photo on the card: lower-case name, size and the date it was filed by.
    var key: String
    /// "library" or "immich".
    var kind: String
    /// "imported" (verified where it belongs) or "held" (verified on this Mac, waiting for the server).
    var state: String
    var name: String
    var size: Int64
    /// Library: the path inside the library, e.g. "2026/1210/IMG_0001.CR3".
    var dest: String?
    /// Held: where the copy on this Mac is.
    var hold: String?
    var sha256: String?
    var sha1: String?
    /// Immich's id for the asset.
    var asset: String?
    /// When this line was written, in seconds since 1970.
    var at: Double
    /// The capture time it was filed under, in EXIF form, and where that came from.
    var filed: String?
    var filedBy: String?
    /// The original file's modification time (kept for a held picture's upload).
    var modified: Double?
    /// A held picture's stars, which may be its RAW file's: they decide when it is
    /// delivered whether it becomes a favorite in Immich.
    var stars: Int? = nil
    /// The same for a held picture that was protected in the camera.
    var protected: Bool? = nil

    static let library = "library"
    static let immich = "immich"
    static let imported = "imported"
    static let held = "held"
}

final class Ledger {
    let path: String
    private var records: [String: LedgerRecord] = [:]
    private var lines = 0
    private let lock = NSLock()

    /// An empty ledger that is never written (dry runs and tests).
    init() {
        path = ""
    }

    /// `readOnly`: only looks (the background item that decides whether a card opens the
    /// app does, while the app itself may be writing): never tidies the file.
    init(path: String, readOnly: Bool = false) {
        self.path = path
        load(tidy: !readOnly)
    }

    private static func slot(_ kind: String, _ key: String) -> String { kind + "\u{1}" + key }

    private func load(tidy: Bool) {
        guard let data = FileManager.default.contents(atPath: path) else { return }
        let decoder = JSONDecoder()
        for line in data.split(separator: 0x0A) where !line.isEmpty {
            lines += 1
            guard let r = try? decoder.decode(LedgerRecord.self, from: Data(line)) else { continue }
            if r.state == "forgotten" {
                records[Ledger.slot(r.kind, r.key)] = nil
            } else {
                records[Ledger.slot(r.kind, r.key)] = r
            }
        }
        // Superseded lines pile up over the years; rewrite when most of the file is history.
        if tidy && lines > records.count * 2 + 200 {
            try? rewrite()
        }
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return records.count
    }

    func record(kind: String, key: String) -> LedgerRecord? {
        lock.lock()
        defer { lock.unlock() }
        return records[Ledger.slot(kind, key)]
    }

    /// Everything waiting on this Mac for the server, oldest first.
    var held: [LedgerRecord] {
        lock.lock()
        defer { lock.unlock() }
        return records.values.filter { $0.state == LedgerRecord.held }.sorted { ($0.at, $0.name) < ($1.at, $1.name) }
    }

    func put(_ r: LedgerRecord) throws {
        lock.lock()
        defer { lock.unlock() }
        records[Ledger.slot(r.kind, r.key)] = r
        try append(r)
    }

    /// Drops a record (a held copy that no longer exists, for example).
    func forget(kind: String, key: String) throws {
        lock.lock()
        defer { lock.unlock() }
        guard var r = records.removeValue(forKey: Ledger.slot(kind, key)) else { return }
        r.state = "forgotten"
        try append(r)
    }

    /// Forgets what was imported. What is held for delivery is kept: those photos exist only here.
    func forgetImported() throws {
        lock.lock()
        defer { lock.unlock() }
        records = records.filter { $0.value.state == LedgerRecord.held }
        try rewrite()
    }

    private func append(_ r: LedgerRecord) throws {
        guard !path.isEmpty else { return }
        var line = try JSONEncoder().encode(r)
        line.append(0x0A)
        try makeDirectories((path as NSString).deletingLastPathComponent, kind: .setup)
        let fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { throw ImportError.posix(.setup, "Couldn't open the import history", path) }
        defer { close(fd) }
        let ok = line.withUnsafeBytes { p -> Bool in
            var off = 0
            while off < p.count {
                let n = write(fd, p.baseAddress! + off, p.count - off)
                if n < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                off += n
            }
            return true
        }
        guard ok else { throw ImportError.posix(.setup, "Couldn't write the import history", path) }
        _ = fsync(fd)
        lines += 1
    }

    private func rewrite() throws {
        guard !path.isEmpty else { return }
        let encoder = JSONEncoder()
        var out = Data()
        for r in records.values.sorted(by: { ($0.at, $0.key) < ($1.at, $1.key) }) {
            out.append(try encoder.encode(r))
            out.append(0x0A)
        }
        try makeDirectories((path as NSString).deletingLastPathComponent, kind: .setup)
        let tmp = path + ".new"
        guard FileManager.default.createFile(atPath: tmp, contents: out, attributes: [.posixPermissions: 0o600]) else {
            throw ImportError(kind: .setup, message: "Couldn't write the import history at \(path).")
        }
        if rename(tmp, path) != 0 {
            throw ImportError.posix(.setup, "Couldn't write the import history", path)
        }
        lines = records.count
    }
}
