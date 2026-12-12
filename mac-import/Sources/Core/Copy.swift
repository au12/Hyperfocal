// The one way a photo reaches the library: copied under a hidden temporary name, read
// back and compared by SHA-256, and only then given its real name. Nothing that exists
// is ever replaced.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum CopyPhase {
    /// Reading the card.
    case read
    /// Writing to the destination (the bytes count as copied).
    case write
    /// Reading the copy back from the destination.
    case verify
}

/// Called as a copy goes: bytes moved in that phase and how long they took. Throwing stops the copy.
typealias CopyTick = (_ bytes: Int, _ phase: CopyPhase, _ seconds: Double) throws -> Void

struct CopyResult {
    var path: String
    var sha256: String
    var size: Int64
    /// Proven by the server's own checksum of the copy, not by reading it back.
    var checkedOnServer = false
}

/// A server beside the library that can hash a copy where it lies (Hyperfocal, when it
/// is new enough), so that the copy needn't be read back over the network to be proven.
/// It can only ever say yes: when it can't say, or says something else, the copy is
/// read back as it would be without it.
struct CopyChecker {
    /// Asked once, before the first copy, with the library folder as this Mac has it:
    /// finds out whether the server sees that folder and can hash copies in it. Nil when
    /// it can; otherwise why it can't, as a sentence for the log.
    var prepare: (_ library: String) -> String?
    /// The server's SHA-256 of the file at this path inside the library, when it has a
    /// file of exactly this size there; nil when it can't say. Called for several copies
    /// at once, and watched while it waits like any request (see HTTPWatch).
    var sha256: (_ path: String, _ size: Int64, _ watch: @escaping (Int64) -> HTTPWatch) -> String?
    /// New connections for what comes next: this Mac slept.
    var renew: () -> Void = {}

    init(
        prepare: @escaping (String) -> String?, sha256: @escaping (String, Int64, @escaping (Int64) -> HTTPWatch) -> String?,
        renew: @escaping () -> Void = {}
    ) {
        self.prepare = prepare
        self.sha256 = sha256
        self.renew = renew
    }
}

private let copyChunk = 4 * 1024 * 1024

/// What a copy times, when several run at once: reading the card, and what the
/// destination was busy with (taking the bytes, putting them on its disk, giving them
/// back to be checked, and `server`: any of those three).
struct CopyClocks {
    var card: BusyClock? = nil
    var server: BusyClock? = nil
    var write: BusyClock? = nil
    var store: BusyClock? = nil
    var readBack: BusyClock? = nil
    /// Waiting for the server's own checksum of a copy.
    var check: BusyClock? = nil

    init(
        card: BusyClock? = nil, server: BusyClock? = nil, write: BusyClock? = nil, store: BusyClock? = nil, readBack: BusyClock? = nil,
        check: BusyClock? = nil
    ) {
        self.card = card
        self.server = server
        self.write = write
        self.store = store
        self.readBack = readBack
        self.check = check
    }
}

/// Page-aligned memory, so reads and writes that skip the file cache can go straight through.
private final class AlignedBuffer {
    let pointer: UnsafeMutableRawPointer
    let size: Int
    init(size: Int) {
        self.size = size
        pointer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
    }
    deinit { pointer.deallocate() }
}

func randomHex(_ count: Int) -> String {
    let digits = Array("0123456789abcdef")
    return String((0..<count).map { _ in digits[Int.random(in: 0..<16)] })
}

/// The hidden name a copy has until it is verified: a dot, the photo's name, eight hex
/// digits, `.hfpart`. Hyperfocal's scanner skips dot files, and its server hashes only
/// files named like this for the app (`server/src/import.rs`). Never `._…`: a file that
/// starts that way is a Mac's companion file to another, which file servers hide or
/// refuse (Samba's `fruit`), and a Canon set to Adobe RGB names its photos `_MG_0001`.
func partialName(for name: String) -> String {
    ".\(name.hasPrefix("_") ? "hf" : "")\(name).\(randomHex(8)).hfpart"
}

func isPartialName(_ name: String) -> Bool {
    name.hasPrefix(".") && name.hasSuffix(".hfpart")
}

/// Tells the system not to keep this file's data in memory, so that reading a copy back
/// really asks the disk or the server for it (Mac only; elsewhere it does nothing).
private func skipFileCache(_ fd: Int32) {
    #if canImport(Darwin)
    _ = fcntl(fd, F_NOCACHE, 1)
    #endif
}

private func readSome(_ fd: Int32, _ p: UnsafeMutableRawPointer, _ count: Int) -> Int {
    while true {
        let n = read(fd, p, count)
        if n < 0 && errno == EINTR { continue }
        return n
    }
}

/// SHA-256 and size of a file, read without the file cache. `clocks` count the time the
/// reads take (the server's, when the file is a copy being read back).
func hashFile(
    _ path: String, kind: ImportError.Kind, phase: CopyPhase = .verify, clocks: [BusyClock] = [], tick: CopyTick = { _, _, _ in }
) throws -> (sha256: String, size: Int64) {
    for c in clocks { c.enter() }
    let fd = open(path, O_RDONLY)
    let openError = errno
    for c in clocks { c.leave() }
    guard fd >= 0 else { throw ImportError.posix(kind, "Couldn't open", path, openError) }
    defer { close(fd) }
    skipFileCache(fd)
    let buf = AlignedBuffer(size: copyChunk)
    var hash = SHA256Stream()
    var total: Int64 = 0
    while true {
        let t0 = monotonicSeconds()
        for c in clocks { c.enter() }
        let n = readSome(fd, buf.pointer, buf.size)
        let readError = errno
        for c in clocks { c.leave() }
        if n < 0 { throw ImportError.posix(kind, "Couldn't read", path, readError) }
        if n == 0 { break }
        hash.update(UnsafeRawBufferPointer(start: buf.pointer, count: n))
        total += Int64(n)
        try tick(n, phase, monotonicSeconds() - t0)
    }
    return (hash.finish(), total)
}

/// Copies `source` into `directory` as `name` and proves the copy: the bytes read from
/// the source and the bytes read back from the destination must have the same SHA-256.
/// Fails rather than replace a file that is already there. Safe to run for several files
/// at once.
///
/// `confirm`: asked first, with where the copy is, its SHA-256 as it came off the card
/// and its size, whether the destination itself vouches for the copy (a server that
/// hashed it where it lies and got the same). Only when it says no is the copy read back.
func copyVerified(
    source: String, sourceStat: FileStat, toDirectory directory: String, name: String, clocks: CopyClocks = CopyClocks(),
    confirm: ((_ copy: String, _ sha256: String, _ size: Int64) -> Bool)? = nil, tick: CopyTick
) throws -> CopyResult {
    let final = joinPath(directory, name)
    let partial = joinPath(directory, partialName(for: name))

    let src = open(source, O_RDONLY)
    guard src >= 0 else { throw ImportError.posix(.source, "Couldn't open", source) }
    defer { close(src) }

    clocks.server?.enter()
    let dst = open(partial, O_WRONLY | O_CREAT | O_EXCL, 0o666)
    let createError = errno
    clocks.server?.leave()
    guard dst >= 0 else { throw ImportError.posix(.destination, "Couldn't create a file in", directory, createError) }
    var dstOpen = true
    var done = false
    defer {
        if dstOpen { close(dst) }
        if !done { unlink(partial) }
    }
    skipFileCache(dst)

    let buf = AlignedBuffer(size: copyChunk)
    var hash = SHA256Stream()
    var total: Int64 = 0
    while true {
        let t0 = monotonicSeconds()
        clocks.card?.enter()
        let n = readSome(src, buf.pointer, buf.size)
        let readError = errno
        clocks.card?.leave()
        if n < 0 { throw ImportError.posix(.source, "Couldn't read", source, readError) }
        if n == 0 { break }
        let t1 = monotonicSeconds()
        hash.update(UnsafeRawBufferPointer(start: buf.pointer, count: n))
        try tick(0, .read, t1 - t0)
        let t2 = monotonicSeconds()
        var off = 0
        var failed: Int32 = 0
        clocks.server?.enter()
        clocks.write?.enter()
        while off < n {
            let w = write(dst, buf.pointer + off, n - off)
            if w < 0 {
                if errno == EINTR { continue }
                failed = errno
                break
            }
            off += w
        }
        clocks.write?.leave()
        clocks.server?.leave()
        if failed != 0 { throw ImportError.posix(.destination, "Couldn't write", final, failed) }
        total += Int64(n)
        if total > sourceStat.size {
            throw ImportError(kind: .source, message: "\(name) grew on the card while it was being copied.")
        }
        try tick(n, .write, monotonicSeconds() - t2)
    }
    // The server is asked to put the file on its disk before the copy is read back.
    let t3 = monotonicSeconds()
    clocks.server?.enter()
    clocks.store?.enter()
    var finishError: Int32 = 0
    if fsync(dst) != 0 && errno != EINVAL && errno != ENOTSUP { finishError = errno }
    dstOpen = false
    if close(dst) != 0 && finishError == 0 { finishError = errno }
    clocks.store?.leave()
    clocks.server?.leave()
    if finishError != 0 { throw ImportError.posix(.destination, "Couldn't finish writing", final, finishError) }
    try tick(0, .write, monotonicSeconds() - t3)
    let sum = hash.finish()

    guard total == sourceStat.size else {
        throw ImportError(kind: .source, message: "\(name) came off the card short: \(total) of \(sourceStat.size) bytes.")
    }
    if let now = fileStat(source), now.size != sourceStat.size || now.mtimeNanos != sourceStat.mtimeNanos {
        throw ImportError(kind: .source, message: "\(name) changed on the card while it was being copied.")
    }

    var vouched = false
    if let confirm = confirm {
        try tick(0, .verify, 0)
        // (Not the server's clock: no bytes move while it hashes, so the wait says
        // nothing about how fast it takes them.)
        clocks.check?.enter()
        vouched = confirm(partial, sum, total)
        clocks.check?.leave()
    }
    if !vouched {
        let back = try hashFile(partial, kind: .destination, clocks: [clocks.server, clocks.readBack].compactMap { $0 }, tick: tick)
        guard back.size == total, back.sha256 == sum else {
            throw ImportError(kind: .verify, message: "The copy of \(name) didn't match the original when it was read back.")
        }
    }

    if fileExists(final) {
        throw ImportError(kind: .destination, message: "\(final) appeared while its copy was being made; nothing was replaced.", code: EEXIST)
    }
    if rename(partial, final) != 0 {
        throw ImportError.posix(.destination, "Couldn't name the copy", final)
    }
    done = true

    // The copy keeps the original's dates. A share that refuses that still has the photo.
    try? FileManager.default.setAttributes([.modificationDate: sourceStat.modified], ofItemAtPath: final)
    if let created = sourceStat.created {
        try? FileManager.default.setAttributes([.creationDate: created], ofItemAtPath: final)
    }
    return CopyResult(path: final, sha256: sum, size: total, checkedOnServer: vouched)
}

/// Whether two files of the same size begin and end with the same 64 KB. A RAW file's
/// start holds its capture time, serial numbers and preview, so two different photos
/// never pass, and it costs a fraction of a second where a full comparison costs the file.
func sameHeadAndTail(_ a: String, _ b: String, size: Int64) -> Bool {
    guard let fa = FileBytes(path: a), let fb = FileBytes(path: b), fa.length == UInt64(size), fb.length == UInt64(size) else { return false }
    let window: Int64 = 64 * 1024
    let head = Int(min(size, window))
    guard let ha = fa.bytes(at: 0, count: head), let hb = fb.bytes(at: 0, count: head), ha == hb else { return false }
    if size > window {
        let tail = Int(min(window, size - window))
        let at = UInt64(size - Int64(tail))
        guard let ta = fa.bytes(at: at, count: tail), let tb = fb.bytes(at: at, count: tail), ta == tb else { return false }
    }
    return true
}

/// Reads a whole file (a JPEG on its way to Immich) and its SHA-1. `card` counts the
/// time the reading takes.
func readWhole(_ path: String, limit: Int64 = 1_073_741_824, card: BusyClock? = nil) throws -> (data: Data, sha1: String) {
    guard let st = fileStat(path), st.isFile else { throw ImportError.posix(.source, "Couldn't open", path) }
    guard st.size <= limit else {
        throw ImportError(kind: .source, message: "\((path as NSString).lastPathComponent) is too large to upload (\(formatBytes(st.size))).")
    }
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { throw ImportError.posix(.source, "Couldn't open", path) }
    defer { close(fd) }
    var data = Data(count: Int(st.size))
    var got = 0
    let want = Int(st.size)
    var failed = false
    var readError: Int32 = 0
    card?.enter()
    data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
        while got < want {
            let n = readSome(fd, p.baseAddress! + got, want - got)
            if n <= 0 {
                failed = n < 0
                readError = errno
                break
            }
            got += n
        }
    }
    card?.leave()
    if failed { throw ImportError.posix(.source, "Couldn't read", path, readError) }
    guard got == want else {
        throw ImportError(kind: .source, message: "\((path as NSString).lastPathComponent) came off the card short.")
    }
    return (data, sha1Hex(data))
}
