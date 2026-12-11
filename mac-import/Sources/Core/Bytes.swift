// Random access to bytes: a file read in blocks, or a window into another source.
// Foundation only, so it also builds and tests off the Mac.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

protocol ByteSource: AnyObject {
    var length: UInt64 { get }
    /// Exactly `count` bytes at `offset`, or nil when they aren't all there.
    func bytes(at offset: UInt64, count: Int) -> [UInt8]?
}

extension ByteSource {
    func u8(_ o: UInt64) -> UInt8? { bytes(at: o, count: 1)?.first }

    func u16(_ o: UInt64, little: Bool) -> UInt16? {
        guard let b = bytes(at: o, count: 2) else { return nil }
        return little ? UInt16(b[0]) | UInt16(b[1]) << 8 : UInt16(b[1]) | UInt16(b[0]) << 8
    }

    func u32(_ o: UInt64, little: Bool) -> UInt32? {
        guard let b = bytes(at: o, count: 4) else { return nil }
        return readU32(b, 0, little: little)
    }

    func u64be(_ o: UInt64) -> UInt64? {
        guard let b = bytes(at: o, count: 8) else { return nil }
        return b.reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
    }

    func ascii(_ o: UInt64, count: Int) -> String? {
        guard let b = bytes(at: o, count: count) else { return nil }
        return String(bytes: b, encoding: .isoLatin1)
    }
}

func readU16(_ b: [UInt8], _ i: Int, little: Bool) -> UInt16 {
    little ? UInt16(b[i]) | UInt16(b[i + 1]) << 8 : UInt16(b[i + 1]) | UInt16(b[i]) << 8
}

func readU32(_ b: [UInt8], _ i: Int, little: Bool) -> UInt32 {
    little
        ? UInt32(b[i]) | UInt32(b[i + 1]) << 8 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 24
        : UInt32(b[i + 3]) | UInt32(b[i + 2]) << 8 | UInt32(b[i + 1]) << 16 | UInt32(b[i]) << 24
}

/// Bytes in memory.
final class MemoryBytes: ByteSource {
    let data: [UInt8]
    init(_ data: [UInt8]) { self.data = data }
    var length: UInt64 { UInt64(data.count) }
    func bytes(at offset: UInt64, count: Int) -> [UInt8]? {
        guard count >= 0, offset <= UInt64(data.count), UInt64(count) <= UInt64(data.count) - offset else { return nil }
        let s = Int(offset)
        return Array(data[s..<s + count])
    }
}

/// A window into another source (the TIFF inside a JPEG's APP1 or a CR3's CMT box).
final class SliceBytes: ByteSource {
    let base: ByteSource
    let start: UInt64
    let length: UInt64
    init?(_ base: ByteSource, start: UInt64, length: UInt64) {
        guard start <= base.length, length <= base.length - start else { return nil }
        self.base = base
        self.start = start
        self.length = length
    }
    func bytes(at offset: UInt64, count: Int) -> [UInt8]? {
        guard count >= 0, offset <= length, UInt64(count) <= length - offset else { return nil }
        return base.bytes(at: start + offset, count: count)
    }
}

/// A file read on demand in 64 KB blocks. A photo's metadata is a few small reads near
/// the start, so a card of a thousand photos is read in seconds, not minutes.
final class FileBytes: ByteSource {
    private let fd: Int32
    let length: UInt64
    private var blocks: [UInt64: [UInt8]] = [:]
    private var order: [UInt64] = []
    private static let blockSize = 64 * 1024
    private static let maxBlocks = 48

    init?(path: String) {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= 0 else {
            close(fd)
            return nil
        }
        self.fd = fd
        self.length = UInt64(st.st_size)
    }

    deinit { close(fd) }

    private func block(_ index: UInt64) -> [UInt8]? {
        if let b = blocks[index] { return b }
        let start = index * UInt64(FileBytes.blockSize)
        guard start < length else { return nil }
        let want = Int(min(UInt64(FileBytes.blockSize), length - start))
        var buf = [UInt8](repeating: 0, count: want)
        var got = 0
        while got < want {
            let n = buf.withUnsafeMutableBytes { p in pread(fd, p.baseAddress! + got, want - got, off_t(start) + off_t(got)) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return nil }
            got += n
        }
        if order.count >= FileBytes.maxBlocks {
            blocks[order.removeFirst()] = nil
        }
        blocks[index] = buf
        order.append(index)
        return buf
    }

    func bytes(at offset: UInt64, count: Int) -> [UInt8]? {
        guard count >= 0, offset <= length, UInt64(count) <= length - offset else { return nil }
        if count == 0 { return [] }
        var out = [UInt8]()
        out.reserveCapacity(count)
        var pos = offset
        var left = count
        let bs = UInt64(FileBytes.blockSize)
        while left > 0 {
            guard let b = block(pos / bs) else { return nil }
            let inBlock = Int(pos % bs)
            let take = min(left, b.count - inBlock)
            guard take > 0 else { return nil }
            out.append(contentsOf: b[inBlock..<inBlock + take])
            pos += UInt64(take)
            left -= take
        }
        return out
    }
}
