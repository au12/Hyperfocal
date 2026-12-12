// Keeps the library reachable: finds the share when it is mounted, clears a mount that
// has gone dead, and mounts it again through the system (NetFS), which also owns the
// password: macOS asks for it once and keeps it in the keychain.

import Darwin
import Foundation
import NetFS

struct MountedVolume {
    /// "smbfs", "apfs", "msdos", "exfat"…
    var type: String
    /// Where it is mounted ("/Volumes/Photo").
    var on: String
    /// What is mounted ("//adam@10.0.10.5/Photo", "/dev/disk4s1").
    var from: String
}

private final class ResultBox<T> {
    var value: T?
}

/// A fixed-size C string field (statfs's names) as a String.
private func fieldText<T>(_ value: T) -> String {
    withUnsafeBytes(of: value) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
}

enum LibraryMount {
    // MARK: Looking

    /// Every mounted file system, without waiting on ones that don't answer.
    static func mounts() -> [MountedVolume] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return [] }
        // (Spelled with a type annotation: bare `statfs` in an expression is the function of that name.)
        var list: [statfs] = Array(repeating: statfs(), count: Int(count) + 8)
        let size = Int32(list.count * MemoryLayout<statfs>.stride)
        let got = list.withUnsafeMutableBufferPointer { getfsstat($0.baseAddress, size, MNT_NOWAIT) }
        guard got > 0 else { return [] }
        return list.prefix(Int(got)).map { MountedVolume(type: fieldText($0.f_fstypename), on: fieldText($0.f_mntonname), from: fieldText($0.f_mntfromname)) }
    }

    /// The mounted volume a path is on: the mount with the longest matching mount point.
    static func volume(of path: String) -> MountedVolume? {
        let p = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        return mounts().filter { p == $0.on || p.hasPrefix($0.on == "/" ? "/" : $0.on + "/") }.max { $0.on.count < $1.on.count }
    }

    /// Runs `work` on another thread and waits at most `seconds` for it. A share whose
    /// server has gone can make a simple look hang for minutes.
    static func within<T>(_ seconds: Double, _ work: @escaping () -> T) -> T? {
        let box = ResultBox<T>()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = work()
            done.signal()
        }
        return done.wait(timeout: .now() + seconds) == .success ? box.value : nil
    }

    /// Whether a folder is there and can be listed, decided within a few seconds.
    static func isAlive(_ path: String, timeout: Double = 6) -> Bool {
        within(timeout) { isDirectory(path) && listDirectory(path) != nil } ?? false
    }

    /// "10.0.10.5:445" without its port.
    static func hostOnly(_ server: String) -> String { LibraryAddress.hostOnly(server) }

    // MARK: Making sure the library is there

    /// Returns the library folder, mounting its share when it isn't mounted. Throws with
    /// the reason when the library can't be reached. `quick`: give up sooner (a preview
    /// shouldn't wait long for a server that isn't there; the import itself tries properly).
    static func ensure(_ settings: Settings, allowUI: Bool, quick: Bool = false, log: @escaping (String) -> Void = { _ in }) throws -> String {
        guard settings.hasLibrary else {
            throw ImportError(kind: .setup, message: "The library isn't set up yet. Choose it in Settings.")
        }
        let expected = settings.expectedLibraryPath
        if !settings.usesShare {
            guard isAlive(expected) else {
                throw ImportError(kind: .destination, message: "The library folder \(expected) isn't there. Is its disk connected?", code: ENOENT)
            }
            // A folder under /Volumes that isn't on a mounted volume is a leftover on this Mac's own disk.
            if expected.hasPrefix("/Volumes/"), let v = volume(of: expected), !v.on.hasPrefix("/Volumes/") {
                throw ImportError(kind: .destination, message: "\(expected) is not on a connected volume: its disk or share isn't mounted.", code: ENXIO)
            }
            return expected
        }

        let share = settings.share.trimmed
        let server = hostOnly(settings.server.trimmed)
        let sub = cleanSubfolder(settings.folder)
        // Mounted already? Either from this server, or at the expected place under another
        // name for it (Finder mounts by Bonjour name; the settings may hold the address).
        for v in mounts() where v.type == "smbfs" {
            guard let source = parseShareSource(v.from), source.share.lowercased() == share.lowercased() else { continue }
            let candidate = joinPath(v.on, sub)
            guard sameServer(hostOnly(source.server), server) || candidate == expected else { continue }
            if isAlive(candidate) {
                // Mounted by a Bonjour name while the settings give the server's address:
                // that was fifteen times slower on Adam's network. Connect it again by
                // address, unless something has a file open on it.
                guard isBonjourName(source.server), !isBonjourName(server), !server.isEmpty else { return candidate }
                if !gentlyUnmount(v.on) {
                    log("The share is connected by its Bonjour name (\(source.server)), which can be much slower than by address, and is in use, so it stays as it is.")
                    return candidate
                }
                log("The share was connected by its Bonjour name (\(source.server)). Connecting it again by its address, \(server).")
                break
            }
            log("The share at \(v.on) isn't answering. Disconnecting it to connect again.")
            unmount(v.on)
        }

        guard let address = settings.shareURL else {
            throw ImportError(kind: .setup, message: "The share isn't set up yet. Enter its server and name in Settings.")
        }
        let point = try mount(address, user: settings.user.trimmed, share: share, server: server, allowUI: allowUI, patience: quick ? 8 : 20, log: log)
        let library = joinPath(point, sub)
        guard isAlive(library, timeout: 15) else {
            let why = sub.isEmpty ? "it can't be read" : "it has no folder named \(sub)"
            throw ImportError(kind: .destination, message: "The share \(share) connected at \(point), but \(why).", code: ENOENT)
        }
        if let v = volume(of: library), v.type != "smbfs" {
            throw ImportError(kind: .destination, message: "\(library) is not on the share: nothing is mounted there.", code: ENXIO)
        }
        return library
    }

    /// Proves photos can be written: makes a small hidden file in the library and removes it again.
    static func checkWritable(_ library: String) throws {
        let path = joinPath(library, ".hyperfocal-import-check-\(randomHex(8))")
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        guard fd >= 0 else {
            let reason = errno == EACCES || errno == EPERM || errno == EROFS ? "this user may only read it" : String(cString: strerror(errno))
            throw ImportError(kind: .destination, message: "The library at \(library) can't be written to: \(reason).", code: errno)
        }
        var byte: UInt8 = 1
        let wrote = write(fd, &byte, 1)
        close(fd)
        unlink(path)
        if wrote != 1 {
            throw ImportError(kind: .destination, message: "The library at \(library) can't be written to.", code: EIO)
        }
    }

    // MARK: Mounting

    private static func describe(_ status: Int32, silent: Bool) -> String {
        switch status {
        case 0: return "connected"
        case EEXIST: return "already connected"
        case ENOENT: return "the server has no share by that name"
        case EPERM, EACCES, EAUTH, ENEEDAUTH:
            return silent ? "it needs a name and password" : "the name or password wasn't accepted"
        case ETIMEDOUT: return "the server didn't answer in time"
        case EHOSTUNREACH, EHOSTDOWN, ENETUNREACH, ENETDOWN: return "the server can't be reached on this network"
        case ECONNREFUSED: return "the server refused the connection (is file sharing on?)"
        case -128: return "it was cancelled"
        case -1: return "the server didn't answer in time"
        default: return status > 0 ? String(cString: strerror(status)) : "error \(status)"
        }
    }

    /// One try at mounting. Returns the system's status and where it mounted.
    private static func attempt(_ url: URL, user: String, ui: Bool, timeout: Double) -> (status: Int32, points: [String]) {
        let openOptions = NSMutableDictionary()
        openOptions.setObject((ui ? kNAUIOptionAllowUI : kNAUIOptionNoUI) as NSString, forKey: kNAUIOptionKey as NSString)
        if user.lowercased() == "guest" {
            openOptions.setObject(true as NSNumber, forKey: kNetFSUseGuestKey as NSString)
        }
        if ProcessInfo.processInfo.environment["HFIMPORT_ALLOW_LOOPBACK"] == "1" {
            // A share on this same Mac, which the system refuses by default (the checks use one).
            openOptions.setObject(true as NSNumber, forKey: kNetFSAllowLoopbackKey as NSString)
        }
        let mountOptions = NSMutableDictionary()
        // Soft: when the server goes away, reads and writes fail instead of hanging forever.
        mountOptions.setObject(true as NSNumber, forKey: kNetFSSoftMountKey as NSString)

        final class Outcome {
            var status: Int32 = -1
            var points: [String] = []
        }
        let outcome = Outcome()
        let done = DispatchSemaphore(value: 0)
        var request: AsyncRequestID? = nil
        let name: CFString? = user.isEmpty || user.lowercased() == "guest" ? nil : user as CFString
        let started = NetFSMountURLAsync(
            url as CFURL, nil, name, nil, openOptions as CFMutableDictionary, mountOptions as CFMutableDictionary, &request,
            DispatchQueue.global(qos: .userInitiated)
        ) { status, _, points in
            outcome.status = status
            if let points = points {
                outcome.points = (points as NSArray).compactMap { $0 as? String }
            }
            done.signal()
        }
        guard started == 0 else { return (started, []) }
        if done.wait(timeout: .now() + timeout) != .success {
            if let request = request { _ = NetFSMountURLCancel(request) }
            return (-1, [])
        }
        return (outcome.status, outcome.points)
    }

    private static func mount(
        _ address: String, user: String, share: String, server: String, allowUI: Bool, patience: Double, log: @escaping (String) -> Void
    ) throws -> String {
        guard let url = URL(string: address) else {
            throw ImportError(kind: .setup, message: "\(address) isn't a share address. Check the server and share in Settings.")
        }
        let shown = "\(share) on \(server)"
        // Quietly first: the keychain usually has the password. Only when the server asks
        // for one is the system's own name-and-password window shown.
        var (status, points) = attempt(url, user: user, ui: false, timeout: patience)
        log("Connecting \(shown): \(describe(status, silent: true)).")
        var silent = true
        if allowUI, [EPERM, EACCES, EAUTH, ENEEDAUTH].contains(status) || (status < 0 && status != -128 && status != -1) {
            (status, points) = attempt(url, user: user, ui: true, timeout: 600)
            silent = false
            log("Connecting \(shown) with the password window: \(describe(status, silent: false)).")
        }
        if status == 0 || status == EEXIST {
            if let point = points.first { return point }
            // "Already mounted" without saying where: look it up.
            for v in mounts() where v.type == "smbfs" {
                if let source = parseShareSource(v.from), source.share.lowercased() == share.lowercased(), sameServer(hostOnly(source.server), server) {
                    return v.on
                }
            }
        }
        throw ImportError(kind: .destination, message: "Couldn't connect \(shown): \(describe(status, silent: silent)).", code: status > 0 ? status : ENOTCONN)
    }

    /// Disconnects a share that answers, only if nothing has a file open on it. True when it was disconnected.
    static func gentlyUnmount(_ point: String) -> Bool {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<Bool>()
        FileManager.default.unmountVolume(at: URL(fileURLWithPath: point), options: [.withoutUI]) { error in
            box.value = error == nil
            done.signal()
        }
        return done.wait(timeout: .now() + 12) == .success && box.value == true
    }

    /// The server a library folder's share is mounted from ("Tower._smb._tcp.local"), when it is on a share.
    static func mountedFrom(_ path: String) -> String? {
        guard let v = volume(of: path), v.type == "smbfs" else { return nil }
        return parseShareSource(v.from)?.server
    }

    /// Disconnects a share that no longer answers, so it can be mounted afresh at the same place.
    static func unmount(_ point: String) {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<Bool>()
        FileManager.default.unmountVolume(at: URL(fileURLWithPath: point), options: [.withoutUI]) { error in
            box.value = error == nil
            done.signal()
        }
        if done.wait(timeout: .now() + 12) != .success || box.value != true {
            _ = Darwin.unmount(point, MNT_FORCE)
        }
    }
}
