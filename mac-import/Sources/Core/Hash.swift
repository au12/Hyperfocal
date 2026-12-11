// SHA-256 (to prove a copy matches its original) and SHA-1 (what Immich identifies a
// file by). CryptoKit does the work on a Mac; the plain Swift versions below are what
// runs elsewhere, and the tests hold both to the same published vectors.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

func hexString(_ bytes: [UInt8]) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var out = [UInt8]()
    out.reserveCapacity(bytes.count * 2)
    for b in bytes {
        out.append(digits[Int(b >> 4)])
        out.append(digits[Int(b & 15)])
    }
    return String(decoding: out, as: UTF8.self)
}

// MARK: The hashes the app uses

struct SHA256Stream {
    #if canImport(CryptoKit)
    private var h = CryptoKit.SHA256()
    #else
    private var h = PureSHA256()
    #endif

    init() {}

    mutating func update(_ p: UnsafeRawBufferPointer) {
        #if canImport(CryptoKit)
        h.update(bufferPointer: p)
        #else
        h.update(p)
        #endif
    }

    mutating func finish() -> String {
        #if canImport(CryptoKit)
        return hexString(Array(h.finalize()))
        #else
        return hexString(h.finish())
        #endif
    }
}

struct SHA1Stream {
    #if canImport(CryptoKit)
    private var h = CryptoKit.Insecure.SHA1()
    #else
    private var h = PureSHA1()
    #endif

    init() {}

    mutating func update(_ p: UnsafeRawBufferPointer) {
        #if canImport(CryptoKit)
        h.update(bufferPointer: p)
        #else
        h.update(p)
        #endif
    }

    mutating func finish() -> String {
        #if canImport(CryptoKit)
        return hexString(Array(h.finalize()))
        #else
        return hexString(h.finish())
        #endif
    }
}

func sha1Hex(_ data: Data) -> String {
    var h = SHA1Stream()
    data.withUnsafeBytes { h.update($0) }
    return h.finish()
}

func sha256Hex(_ data: Data) -> String {
    var h = SHA256Stream()
    data.withUnsafeBytes { h.update($0) }
    return h.finish()
}

// MARK: Plain Swift implementations

/// Gathers input into 64-byte blocks for the two hashes below.
private struct BlockBuffer {
    var pending = [UInt8]()
    var total: UInt64 = 0

    mutating func feed(_ p: UnsafeRawBufferPointer, _ block: (UnsafeRawBufferPointer) -> Void) {
        total &+= UInt64(p.count)
        var input = p
        if !pending.isEmpty {
            let need = 64 - pending.count
            let take = min(need, input.count)
            pending.append(contentsOf: input.prefix(take))
            input = UnsafeRawBufferPointer(rebasing: input.dropFirst(take))
            if pending.count == 64 {
                pending.withUnsafeBytes { block($0) }
                pending.removeAll(keepingCapacity: true)
            }
        }
        var offset = 0
        while input.count - offset >= 64 {
            block(UnsafeRawBufferPointer(rebasing: input[offset..<offset + 64]))
            offset += 64
        }
        if offset < input.count {
            pending.append(contentsOf: input[offset...])
        }
    }

    /// The final padding: 0x80, zeros, then the bit length as 64 bits, big-endian.
    mutating func pad(_ block: (UnsafeRawBufferPointer) -> Void) {
        let bits = total &* 8
        var tail = pending
        tail.append(0x80)
        while tail.count % 64 != 56 { tail.append(0) }
        for i in (0..<8).reversed() { tail.append(UInt8(truncatingIfNeeded: bits >> (UInt64(i) * 8))) }
        tail.withUnsafeBytes { all in
            var o = 0
            while o < all.count {
                block(UnsafeRawBufferPointer(rebasing: all[o..<o + 64]))
                o += 64
            }
        }
        pending.removeAll()
    }
}

@inline(__always) private func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { x << n | x >> (32 - n) }
@inline(__always) private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { x >> n | x << (32 - n) }

@inline(__always) private func bigEndianWord(_ p: UnsafeRawBufferPointer, _ i: Int) -> UInt32 {
    UInt32(p[i * 4]) << 24 | UInt32(p[i * 4 + 1]) << 16 | UInt32(p[i * 4 + 2]) << 8 | UInt32(p[i * 4 + 3])
}

private func bigEndianBytes(_ words: [UInt32]) -> [UInt8] {
    var out = [UInt8]()
    out.reserveCapacity(words.count * 4)
    for w in words {
        out.append(UInt8(truncatingIfNeeded: w >> 24))
        out.append(UInt8(truncatingIfNeeded: w >> 16))
        out.append(UInt8(truncatingIfNeeded: w >> 8))
        out.append(UInt8(truncatingIfNeeded: w))
    }
    return out
}

struct PureSHA256 {
    private var state: [UInt32] = [0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a, 0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19]
    private var buffer = BlockBuffer()
    private var w = [UInt32](repeating: 0, count: 64)

    private static let k: [UInt32] = [
        0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
        0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
        0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
        0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
        0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
        0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
        0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
        0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
    ]

    init() {}

    private mutating func compress(_ p: UnsafeRawBufferPointer) {
        for i in 0..<16 { w[i] = bigEndianWord(p, i) }
        for i in 16..<64 {
            let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
            let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
        }
        var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4], f = state[5], g = state[6], h = state[7]
        for i in 0..<64 {
            let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
            let ch = (e & f) ^ (~e & g)
            let t1 = h &+ s1 &+ ch &+ PureSHA256.k[i] &+ w[i]
            let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
            let maj = (a & b) ^ (a & c) ^ (b & c)
            let t2 = s0 &+ maj
            h = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
        state[5] &+= f
        state[6] &+= g
        state[7] &+= h
    }

    mutating func update(_ p: UnsafeRawBufferPointer) {
        var buf = buffer
        buffer = BlockBuffer()
        buf.feed(p) { self.compress($0) }
        buffer = buf
    }

    mutating func finish() -> [UInt8] {
        var buf = buffer
        buffer = BlockBuffer()
        buf.pad { self.compress($0) }
        return bigEndianBytes(state)
    }
}

struct PureSHA1 {
    private var state: [UInt32] = [0x6745_2301, 0xefcd_ab89, 0x98ba_dcfe, 0x1032_5476, 0xc3d2_e1f0]
    private var buffer = BlockBuffer()
    private var w = [UInt32](repeating: 0, count: 80)

    init() {}

    private mutating func compress(_ p: UnsafeRawBufferPointer) {
        for i in 0..<16 { w[i] = bigEndianWord(p, i) }
        for i in 16..<80 { w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1) }
        var a = state[0], b = state[1], c = state[2], d = state[3], e = state[4]
        for i in 0..<80 {
            let f: UInt32
            let k: UInt32
            switch i {
            case 0..<20:
                f = (b & c) | (~b & d)
                k = 0x5a82_7999
            case 20..<40:
                f = b ^ c ^ d
                k = 0x6ed9_eba1
            case 40..<60:
                f = (b & c) | (b & d) | (c & d)
                k = 0x8f1b_bcdc
            default:
                f = b ^ c ^ d
                k = 0xca62_c1d6
            }
            let t = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
            e = d
            d = c
            c = rotl(b, 30)
            b = a
            a = t
        }
        state[0] &+= a
        state[1] &+= b
        state[2] &+= c
        state[3] &+= d
        state[4] &+= e
    }

    mutating func update(_ p: UnsafeRawBufferPointer) {
        var buf = buffer
        buffer = BlockBuffer()
        buf.feed(p) { self.compress($0) }
        buffer = buf
    }

    mutating func finish() -> [UInt8] {
        var buf = buffer
        buffer = BlockBuffer()
        buf.pad { self.compress($0) }
        return bigEndianBytes(state)
    }
}
