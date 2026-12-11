// Cards and other removable volumes, and opening the app when one is inserted.

import AppKit
import Foundation

struct CardVolume: Identifiable, Equatable {
    var path: String
    var name: String
    var capacity: Int64
    /// Has a DCIM folder: a camera wrote to it.
    var isCard: Bool
    var readOnly: Bool

    var id: String { path }
}

enum Volumes {
    /// Removable, ejectable and external volumes, camera cards first.
    static func list() -> [CardVolume] {
        let keys: [URLResourceKey] = [
            .volumeNameKey, .volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsRootFileSystemKey,
            .volumeTotalCapacityKey, .volumeIsReadOnlyKey,
        ]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var out: [CardVolume] = []
        for url in urls {
            guard let v = try? url.resourceValues(forKeys: Set(keys)) else { continue }
            guard v.volumeIsLocal == true, v.volumeIsRootFileSystem != true else { continue }
            guard v.volumeIsRemovable == true || v.volumeIsEjectable == true || v.volumeIsInternal == false else { continue }
            let path = url.path
            guard path.hasPrefix("/Volumes/") else { continue }
            let isCard = (listDirectory(path) ?? []).contains { $0.lowercased() == "dcim" }
            out.append(
                CardVolume(
                    path: path, name: v.volumeName ?? url.lastPathComponent, capacity: Int64(v.volumeTotalCapacity ?? 0), isCard: isCard,
                    readOnly: v.volumeIsReadOnly == true))
        }
        return out.sorted { a, b in
            if a.isCard != b.isCard { return a.isCard }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    static func eject(_ path: String) throws {
        try NSWorkspace.shared.unmountAndEjectDevice(at: URL(fileURLWithPath: path))
    }
}

/// "Open when a card is inserted": a launch agent that the system starts whenever a
/// volume is mounted. It runs this app's own program with --inserted, which looks for a
/// camera card and opens the app if there is one. Nothing stays running in between.
enum InsertAgent {
    static let label = "com.au12.hyperfocal-import.inserted"
    static var plistPath: String { AppPaths.home + "/Library/LaunchAgents/\(label).plist" }

    static var isInstalled: Bool { fileExists(plistPath) }

    private static var program: String { Bundle.main.executablePath ?? CommandLine.arguments[0] }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return -1
        }
    }

    /// Turns the agent on or off. Returns what went wrong, or nil.
    static func set(_ on: Bool) -> String? {
        let domain = "gui/\(getuid())"
        launchctl(["bootout", "\(domain)/\(label)"])
        guard on else {
            try? FileManager.default.removeItem(atPath: plistPath)
            return nil
        }
        let plist: [String: Any] = ["Label": label, "ProgramArguments": [program, "--inserted"], "StartOnMount": true, "ProcessType": "Background"]
        do {
            try FileManager.default.createDirectory(atPath: (plistPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: plistPath), options: .atomic)
        } catch {
            return "Couldn't write \(plistPath): \(error.localizedDescription)"
        }
        let status = launchctl(["bootstrap", domain, plistPath])
        return status == 0 ? nil : "The system didn't accept the background item (launchctl said \(status))."
    }

    /// Keeps the agent pointing at this copy of the app after it has been moved or updated.
    static func refresh() {
        guard isInstalled, let data = FileManager.default.contents(atPath: plistPath),
              let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String]
        else { return }
        if arguments.first != program { _ = set(true) }
    }

    /// What the agent runs: if a camera card is mounted and the app isn't open, open it on that card.
    static func cardInserted() -> Int32 {
        guard let card = Volumes.list().first(where: { $0.isCard }) else { return 0 }
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app") else { return 0 }
        let mine = Bundle.main.bundleIdentifier ?? "com.au12.hyperfocal-import"
        let me = ProcessInfo.processInfo.processIdentifier
        if NSRunningApplication.runningApplications(withBundleIdentifier: mine).contains(where: { $0.processIdentifier != me }) { return 0 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", bundle, "--args", "--card", card.path]
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus
        } catch {
            return 1
        }
    }
}
