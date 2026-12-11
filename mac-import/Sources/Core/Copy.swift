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
}

private let copyChunk = 4 * 1024 * 1024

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

/// The hidden name a copy has until it is verified. Hyperfocal's scanner skips dot files.
func partialName(for name: String) -> String {
    ".\(name).\(randomHex(8)).hfpart"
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

/// SHA-256 and size of a file, read without the file cache.
func hashFile(_ path: String, kind: ImportError.Kind, phase: CopyPhase = .verify, tick: CopyTick = { _, _, _ in }) throws -> (sha256: String, size: Int64) {
    let fd = open(path, O_RDONLY)
    guard fd >= 0 else { throw ImportError.posix(kind, "Couldn't open", path) }
    defer { close(fd) }
    skipFileCache(fd)
    let buf = AlignedBuffer(size: copyChunk)
    var hash = SHA256Stream()
    var total: Int64 = 0
    while true {
        let t0 = monotonicSeconds()
        let n = readSome(fd, buf.pointer, buf.size)
        if n < 0 { throw ImportError.posix(kind, "Couldn't read", path) }
        if n == 0 { break }
        hash.update(UnsafeRawBufferPointer(start: buf.pointer, count: n))
        total += Int64(n)
        try tick(n, phase, monotonicSeconds() - t0)
    }
    return (hash.finish(), total)
}

/// Copies `source` into `directory` as `name` and proves the copy: the bytes read from
/// the source and the bytes read back from the destination must have the same SHA-256.
/// Fails rather than replace a file that is already there.
func copyVerified(source: String, sourceStat: FileStat, toDirectory directory: String, name: String, tick: CopyTick) throws -> CopyResult {
    let final = joinPath(directory, name)
    let partial = joinPath(directory, partialName(for: name))

    let src = open(source, O_RDONLY)
    guard src >= 0 else { throw ImportError.posix(.source, "Couldn't open", source) }
    defer { close(src) }

    let dst = open(partial, O_WRONLY | O_CREAT | O_EXCL, 0o666)
    guard dst >= 0 else { throw ImportError.posix(.destination, "Couldn't create a file in", directory) }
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
        let n = readSome(src, buf.pointer, buf.size)
        if n < 0 { throw ImportError.posix(.source, "Couldn't read", source) }
        if n == 0 { break }
        let t1 = monotonicSeconds()
        hash.update(UnsafeRawBufferPointer(start: buf.pointer, count: n))
        try tick(0, .read, t1 - t0)
        var off = 0
        while off < n {
            let w = write(dst, buf.pointer + off, n - off)
            if w < 0 {
                if errno == EINTR { continue }
                throw ImportError.posix(.destination, "Couldn't write", final)
            }
            off += w
        }
        total += Int64(n)
        if total > sourceStat.size {
            throw ImportError(kind: .source, message: "\(name) grew on the card while it was being copied.")
        }
        try tick(n, .write, monotonicSeconds() - t1)
    }
    let t2 = monotonicSeconds()
    if fsync(dst) != 0 && errno != EINVAL && errno != ENOTSUP {
        throw ImportError.posix(.destination, "Couldn't finish writing", final)
    }
    dstOpen = false
    if close(dst) != 0 {
        throw ImportError.posix(.destination, "Couldn't finish writing", final)
    }
    try tick(0, .write, monotonicSeconds() - t2)
    let sum = hash.finish()

    guard total == sourceStat.size else {
        throw ImportError(kind: .source, message: "\(name) came off the card short: \(total) of \(sourceStat.size) bytes.")
    }
    if let now = fileStat(source), now.size != sourceStat.size || now.mtimeNanos != sourceStat.mtimeNanos {
        throw ImportError(kind: .source, message: "\(name) changed on the card while it was being copied.")
    }

    let back = try hashFile(partial, kind: .destination, tick: tick)
    guard back.size == total, back.sha256 == sum else {
        throw ImportError(kind: .verify, message: "The copy of \(name) didn't match the original when it was read back.")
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
    return CopyResult(path: final, sha256: sum, size: total)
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

/// Reads a whole file (a JPEG on its way to Immich) and its SHA-1.
func readWhole(_ path: String, limit: Int64 = 1_073_741_824) throws -> (data: Data, sha1: String) {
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
    data.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
        while got < want {
            let n = readSome(fd, p.baseAddress! + got, want - got)
            if n <= 0 {
                failed = n < 0
                break
            }
            got += n
        }
    }
    if failed { throw ImportError.posix(.source, "Couldn't read", path) }
    guard got == want else {
        throw ImportError(kind: .source, message: "\((path as NSString).lastPathComponent) came off the card short.")
    }
    return (data, sha1Hex(data))
}
