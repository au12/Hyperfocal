// Small file-system helpers over POSIX, the same on a Mac and on Linux.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct ImportError: Error, CustomStringConvertible, Equatable {
    enum Kind: String {
        /// The card (or source folder) couldn't be read.
        case source
        /// The library (or the holding folder) couldn't be written.
        case destination
        /// The copy didn't match the original.
        case verify
        case cancelled
        /// Stop sending this file to the server: the rest is held on this Mac.
        case switchToHold
        case space
        case immich
        case hyperfocal
        case setup
    }

    var kind: Kind
    var message: String
    var code: Int32 = 0

    var description: String { message }

    static func posix(_ kind: Kind, _ what: String, _ path: String, _ err: Int32 = errno) -> ImportError {
        ImportError(kind: kind, message: "\(what) \(path): \(String(cString: strerror(err)))", code: err)
    }

    /// The share went away or the network dropped, as opposed to a full disk or a refused file.
    var looksLikeLostConnection: Bool {
        kind == .destination
            && [ENOTCONN, ETIMEDOUT, EHOSTDOWN, EHOSTUNREACH, ENETDOWN, ENETUNREACH, ECONNRESET, ECONNABORTED, EPIPE, ESTALE, ENXIO, EIO, ENODEV, ENOENT, EBADF]
            .contains(code)
    }
}

struct FileStat {
    var size: Int64
    var isDirectory: Bool
    var isFile: Bool
    var isLink: Bool
    var modified: Date
    var created: Date?
    /// Modification time to the nanosecond, to tell whether a file changed.
    var mtimeNanos: Int64
    /// Whether it is locked, which is how macOS shows a card's read-only mark: what
    /// cameras set on a photo that is protected in the camera.
    var locked = false
}

/// lstat: a symbolic link is reported as a link, never followed.
func fileStat(_ path: String) -> FileStat? {
    var st = stat()
    guard lstat(path, &st) == 0 else { return nil }
    let type = st.st_mode & S_IFMT
    #if canImport(Darwin)
    let msec = Int64(st.st_mtimespec.tv_sec)
    let mnsec = Int64(st.st_mtimespec.tv_nsec)
    let bsec = Int64(st.st_birthtimespec.tv_sec)
    let locked = st.st_flags & UInt32(UF_IMMUTABLE) != 0
    let created: Date? = bsec > 0 ? Date(timeIntervalSince1970: Double(bsec) + Double(st.st_birthtimespec.tv_nsec) / 1e9) : nil
    #else
    let msec = Int64(st.st_mtim.tv_sec)
    let mnsec = Int64(st.st_mtim.tv_nsec)
    let created: Date? = nil
    let locked = st.st_mode & 0o222 == 0  // how Linux shows the same mark
    #endif
    return FileStat(
        size: Int64(st.st_size), isDirectory: type == S_IFDIR, isFile: type == S_IFREG, isLink: type == S_IFLNK,
        modified: Date(timeIntervalSince1970: Double(msec) + Double(mnsec) / 1e9), created: created, mtimeNanos: msec * 1_000_000_000 + mnsec,
        locked: locked)
}

/// Locks or unlocks a file (see `FileStat.locked`). False when that can't be done.
@discardableResult
func setLocked(_ path: String, _ locked: Bool) -> Bool {
    var st = stat()
    guard lstat(path, &st) == 0 else { return false }
    #if canImport(Darwin)
    let flag = UInt32(UF_IMMUTABLE)
    return chflags(path, locked ? st.st_flags | flag : st.st_flags & ~flag) == 0
    #else
    return chmod(path, locked ? st.st_mode & 0o555 : st.st_mode | 0o200) == 0
    #endif
}

func isDirectory(_ path: String) -> Bool {
    var st = stat()
    return stat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
}

func fileExists(_ path: String) -> Bool {
    var st = stat()
    return lstat(path, &st) == 0
}

/// Names in a folder (no "." or ".."), or nil when it can't be read.
func listDirectory(_ path: String) -> [String]? {
    try? FileManager.default.contentsOfDirectory(atPath: path)
}

/// mkdir -p. Throws when a step exists as a file or can't be made.
func makeDirectories(_ path: String, kind: ImportError.Kind = .destination) throws {
    if isDirectory(path) { return }
    let parent = (path as NSString).deletingLastPathComponent
    if !parent.isEmpty && parent != path && !isDirectory(parent) {
        try makeDirectories(parent, kind: kind)
    }
    if mkdir(path, 0o777) != 0 && errno != EEXIST {
        throw ImportError.posix(kind, "Couldn't create the folder", path)
    }
    if !isDirectory(path) {
        throw ImportError(kind: kind, message: "Couldn't create the folder \(path): something else has that name.")
    }
}

/// mkdir -p for a folder inside `root`, which must already exist. A library whose share
/// has dropped is never recreated on this Mac's own disk under the same path.
func makeDirectories(_ path: String, inside root: String) throws {
    guard isDirectory(root) else {
        throw ImportError(kind: .destination, message: "The library at \(root) is no longer there.", code: ENOENT)
    }
    guard path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else {
        throw ImportError(kind: .destination, message: "\(path) is not inside the library.")
    }
    var current = root
    for step in path.dropFirst(root.count).split(separator: "/") {
        current = joinPath(current, String(step))
        if isDirectory(current) { continue }
        if mkdir(current, 0o777) != 0 && errno != EEXIST {
            throw ImportError.posix(.destination, "Couldn't create the folder", current)
        }
        if !isDirectory(current) {
            throw ImportError(kind: .destination, message: "Couldn't create the folder \(current): something else has that name.")
        }
    }
}

/// The device a path is on. A share that drops out from under its mount point changes this.
func deviceID(_ path: String) -> UInt64? {
    var st = stat()
    guard stat(path, &st) == 0 else { return nil }
    return UInt64(truncatingIfNeeded: st.st_dev)
}

/// Free bytes for this user on the volume holding `path`, or nil when it can't be told.
func freeSpace(at path: String) -> Int64? {
    var s = statvfs()
    guard statvfs(path, &s) == 0 else { return nil }
    let free = UInt64(s.f_bavail) &* UInt64(s.f_frsize)
    return free > UInt64(Int64.max) ? Int64.max : Int64(free)
}

func joinPath(_ a: String, _ b: String) -> String {
    if a.isEmpty { return b }
    if b.isEmpty { return a }
    return a.hasSuffix("/") ? a + b : a + "/" + b
}

/// Seconds on a clock that never jumps (for speeds and timeouts).
func monotonicSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1e9
}

/// How long this computer has been asleep since it started, in seconds. The clock behind
/// monotonicSeconds() stands still while it sleeps and the system's other one keeps
/// going, so the gap between the two grows by the length of every sleep: a jump in this
/// number means the computer slept, and whatever was on the network then is gone.
func secondsAsleep() -> Double {
    #if canImport(Darwin)
    let running = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
    let awake = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
    return running >= awake ? Double(running - awake) / 1e9 : 0
    #else
    var running = timespec()
    var awake = timespec()
    guard clock_gettime(CLOCK_BOOTTIME, &running) == 0, clock_gettime(CLOCK_MONOTONIC, &awake) == 0 else { return 0 }
    return max(0, Double(running.tv_sec - awake.tv_sec) + Double(running.tv_nsec - awake.tv_nsec) / 1e9)
    #endif
}

/// Runs `body` and lets go of what Apple's frameworks set aside while it ran. Without
/// it, a thread that works through a whole card in one go would keep hold of something
/// from every file until the end.
func pooled<T>(_ body: () throws -> T) rethrows -> T {
    #if canImport(ObjectiveC)
    return try autoreleasepool(invoking: body)
    #else
    return try body()
    #endif
}

/// Time during which at least one of several workers was busy with something (reading
/// the card, or talking to the server). Counted once however many are at it, so bytes
/// over these seconds is that thing's own speed, whatever else the import waited for.
final class BusyClock {
    private let lock = NSLock()
    private var active = 0
    private var since = 0.0
    private var total = 0.0

    func enter() {
        lock.lock()
        if active == 0 { since = monotonicSeconds() }
        active += 1
        lock.unlock()
    }

    func leave() {
        lock.lock()
        active -= 1
        if active == 0 { total += monotonicSeconds() - since }
        lock.unlock()
    }

    var seconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return active > 0 ? total + (monotonicSeconds() - since) : total
    }
}

/// "48 MB/s", "7.5 MB/s".
func formatRate(_ bytes: Int64, _ seconds: Double) -> String {
    let rate = seconds > 0 ? Double(bytes) / seconds / 1e6 : 0
    return String(format: rate >= 10 ? "%.0f MB/s" : "%.1f MB/s", rate)
}

/// "1.4 GB", "312 MB", "48 KB".
func formatBytes(_ n: Int64) -> String {
    let v = Double(max(n, 0))
    if v >= 1e9 { return String(format: v >= 1e10 ? "%.0f GB" : "%.1f GB", v / 1e9) }
    if v >= 1e6 { return String(format: v >= 1e7 ? "%.0f MB" : "%.1f MB", v / 1e6) }
    if v >= 1e3 { return String(format: "%.0f KB", v / 1e3) }
    return "\(Int(v)) bytes"
}

/// "about 3 h 20 min", "about 12 min", "under a minute".
func formatDuration(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "a while" }
    let s = Int(seconds.rounded())
    if s < 50 { return "under a minute" }
    let minutes = (s + 30) / 60
    if minutes < 60 { return "about \(minutes) min" }
    let h = minutes / 60
    let m = minutes % 60
    return m == 0 ? "about \(h) h" : "about \(h) h \(m) min"
}

func plural(_ n: Int, _ one: String, _ many: String? = nil) -> String {
    n == 1 ? "1 \(one)" : "\(n) \(many ?? one + "s")"
}

/// "1 star and up", "3 stars and up", "5 stars": the photos that many stars take in.
func starsAndUp(_ least: Int) -> String {
    least >= 5 ? "5 stars" : "\(plural(max(least, 1), "star")) and up"
}
