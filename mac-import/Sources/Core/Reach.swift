// How the library's share is reached: by an address rather than a Bonjour name, and how
// fast photos can be written to it.
//
// Found on Adam's Mac on Dec 12 2026: the same share mounted as
// //adam@Tower._smb._tcp.local/Photo took writes at 7.5 MB/s, and mounted by the
// server's IP at 111 MB/s. Finder mounts by the Bonjour name when the server is picked
// in its sidebar, and the app used to copy that name into its settings.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Whether a server is named the Bonjour way: "Tower._smb._tcp.local" (a Bonjour
/// service, as Finder's sidebar mounts it) or "tower.local".
func isBonjourName(_ server: String) -> Bool {
    var s = server.trimmed.lowercased()
    if s.hasSuffix(".") { s.removeLast() }
    return s.hasSuffix(".local")
}

/// The host name behind a Bonjour name: "Tower._smb._tcp.local" is "Tower.local". Nil
/// when it isn't one.
func bonjourHost(_ server: String) -> String? {
    var s = server.trimmed
    if s.hasSuffix(".") { s.removeLast() }
    guard isBonjourName(s) else { return nil }
    for service in ["._smb._tcp.local", "._afpovertcp._tcp.local"] where s.lowercased().hasSuffix(service) {
        let name = String(s.dropLast(service.count))
        // A service name may have spaces ("My NAS"); a host name can't.
        return name.isEmpty || name.contains(" ") ? nil : name + ".local"
    }
    return s
}

/// Whether a server is given as an IP address (v4, or v6 with or without brackets).
func isIPAddress(_ server: String) -> Bool {
    var s = LibraryAddress.hostOnly(server.trimmed)
    if s.hasPrefix("[") && s.hasSuffix("]") { s = String(s.dropFirst().dropLast()) }
    var v4 = in_addr()
    var v6 = in6_addr()
    return inet_pton(AF_INET, s, &v4) == 1 || inet_pton(AF_INET6, s, &v6) == 1
}

enum LibraryAddress {
    /// "10.0.10.5:445" without its port.
    static func hostOnly(_ server: String) -> String {
        if server.hasPrefix("["), let end = server.firstIndex(of: "]") { return String(server[server.index(after: server.startIndex)..<end]) }
        // (An IPv6 address without brackets has several colons and no port.)
        guard server.filter({ $0 == ":" }).count == 1, let colon = server.firstIndex(of: ":") else { return server }
        return String(server[..<colon])
    }

    /// The IPv4 addresses a host name stands for (on a Mac this asks Bonjour too).
    static func ipv4(of host: String) -> [String] {
        var hints = addrinfo()
        hints.ai_family = AF_INET
        #if canImport(Darwin)
        hints.ai_socktype = SOCK_STREAM
        #else
        hints.ai_socktype = Int32(SOCK_STREAM.rawValue)
        #endif
        var list: UnsafeMutablePointer<addrinfo>? = nil
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return [] }
        defer { freeaddrinfo(list) }
        var out: [String] = []
        var p = list
        while let a = p {
            if let sa = a.pointee.ai_addr, a.pointee.ai_family == AF_INET {
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                if inet_ntop(AF_INET, &addr, &buf, socklen_t(buf.count)) != nil {
                    let text = String(cString: buf)
                    if !out.contains(text) { out.append(text) }
                }
            }
            p = a.pointee.ai_next
        }
        return out
    }

    /// Of these IPv4 addresses, the one where something answers on `port` first, within
    /// `timeout` seconds (a server can have several: its network, Docker's, a VPN's).
    static func firstToAnswer(_ addresses: [String], port: UInt16, timeout: Double = 2) -> String? {
        var socks: [(fd: Int32, address: String)] = []
        defer { for s in socks { close(s.fd) } }
        for a in addresses {
            #if canImport(Darwin)
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            #else
            let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
            #endif
            guard fd >= 0 else { continue }
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK)
            var sa = sockaddr_in()
            sa.sin_family = sa_family_t(AF_INET)
            sa.sin_port = port.bigEndian
            guard inet_pton(AF_INET, a, &sa.sin_addr) == 1 else {
                close(fd)
                continue
            }
            let r = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            if r == 0 { return a }
            if errno == EINPROGRESS { socks.append((fd, a)) } else { close(fd) }
        }
        let deadline = monotonicSeconds() + timeout
        while !socks.isEmpty {
            let left = deadline - monotonicSeconds()
            if left <= 0 { return nil }
            var fds = socks.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
            let n = poll(&fds, nfds_t(fds.count), Int32(left * 1000))
            if n <= 0 { return nil }
            var still: [(fd: Int32, address: String)] = []
            for (i, s) in socks.enumerated() {
                guard fds[i].revents != 0 else {
                    still.append(s)
                    continue
                }
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(s.fd, SOL_SOCKET, SO_ERROR, &err, &len)
                if err == 0 { return s.address }
                close(s.fd)
            }
            socks = still
        }
        return nil
    }

    /// The address to mount a share by, for a server given by its Bonjour name: the
    /// IPv4 address of the name's host that answers on the SMB port first. Nil when the
    /// name isn't a Bonjour name or no address of it answers.
    static func forBonjour(_ server: String, port: UInt16 = 445) -> String? {
        guard let host = bonjourHost(LibraryAddress.hostOnly(server)) else { return nil }
        return firstToAnswer(ipv4(of: host), port: port)
    }
}

// MARK: Write speed

/// Writes `bytes` (or what fits in `maxSeconds`) to a hidden file in a folder, the way
/// copies are written (past the file cache, then flushed), removes it, and returns the
/// speed in bytes a second.
func measureWriteSpeed(in folder: String, bytes: Int = 64 << 20, maxSeconds: Double = 8) throws -> Double {
    let path = joinPath(folder, ".hyperfocal-import-speed-\(randomHex(8))")
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
    guard fd >= 0 else { throw ImportError.posix(.destination, "Couldn't create a file in", folder) }
    defer { unlink(path) }
    #if canImport(Darwin)
    _ = fcntl(fd, F_NOCACHE, 1)
    #endif
    let chunk = 4 << 20
    let buf = UnsafeMutableRawPointer.allocate(byteCount: chunk, alignment: 16_384)
    defer { buf.deallocate() }
    // Not zeros: a share that compresses would make them look faster than photos.
    let words = buf.bindMemory(to: UInt64.self, capacity: chunk / 8)
    var x: UInt64 = 0x9E37_79B9_7F4A_7C15
    for i in 0..<(chunk / 8) {
        x ^= x << 13
        x ^= x >> 7
        x ^= x << 17
        words[i] = x
    }
    let start = monotonicSeconds()
    var written = 0
    var failure: Int32 = 0
    while written < bytes && monotonicSeconds() - start < maxSeconds {
        let n = write(fd, buf, chunk)
        if n < 0 {
            if errno == EINTR { continue }
            failure = errno
            break
        }
        written += n
    }
    if failure == 0 && fsync(fd) != 0 && errno != EINVAL && errno != ENOTSUP { failure = errno }
    if close(fd) != 0 && failure == 0 { failure = errno }
    if failure != 0 { throw ImportError.posix(.destination, "Couldn't write to", folder, failure) }
    return Double(written) / max(monotonicSeconds() - start, 1e-6)
}

/// What to say about a library's write speed, after the speed itself: nothing when it is
/// fine; how to fix it when the share is mounted by a Bonjour name; a hint otherwise.
/// `mountedFrom`: the server the share is mounted from, when it is a share.
func writeSpeedAdvice(bytesPerSecond: Double, mountedFrom server: String?) -> String? {
    guard bytesPerSecond < 20e6 else { return nil }
    if let server = server, isBonjourName(server) {
        return "That is slow, and the share is connected by its Bonjour name (\(server)). Connecting by the server's address is often much faster: put the address in Server above, and Test again."
    }
    if server != nil {
        return "That is slow for a share on your network. Is this Mac on Wi-Fi far from the router, or on a VPN?"
    }
    return nil
}
