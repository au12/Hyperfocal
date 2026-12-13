// Cards and other removable volumes, and opening the app when one is inserted.

import AppKit
import DiskArbitration
import Foundation
import IOKit

struct CardVolume: Identifiable, Equatable {
    var path: String
    var name: String
    var capacity: Int64
    /// Has a DCIM folder: a camera wrote to it.
    var isCard: Bool
    var readOnly: Bool
    /// The disk under it, e.g. "disk4s1"; nil for a volume with no disk of its own.
    var device: String? = nil
    /// A mounted disk image (a .dmg), not a card or a drive.
    var isDiskImage = false
    /// When macOS saw its disk appear (the card going in).
    var appeared: Date? = nil

    var id: String { path }

    /// A real card or drive: a disk of its own that isn't a disk image. The checks set
    /// HFIMPORT_DISK_IMAGES_AS_CARDS=1, since their cards are disk images.
    var isPhysical: Bool {
        device != nil && (!isDiskImage || ProcessInfo.processInfo.environment["HFIMPORT_DISK_IMAGES_AS_CARDS"] == "1")
    }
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
            let disk = DiskFacts.of(url)
            out.append(
                CardVolume(
                    path: path, name: v.volumeName ?? url.lastPathComponent, capacity: Int64(v.volumeTotalCapacity ?? 0), isCard: isCard,
                    readOnly: v.volumeIsReadOnly == true, device: disk.device, isDiskImage: disk.diskImage, appeared: disk.appeared))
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

/// What Disk Arbitration and the I/O registry say about the disk under a volume.
struct DiskFacts {
    var device: String?
    var diskImage = false
    var appeared: Date?

    static func of(_ url: URL) -> DiskFacts {
        guard let session = DASessionCreate(kCFAllocatorDefault),
            let disk = DADiskCreateFromVolumePath(kCFAllocatorDefault, session, url as CFURL),
            let bsd = DADiskGetBSDName(disk)
        else { return DiskFacts() }
        var facts = DiskFacts(device: String(cString: bsd))
        let d = (DADiskCopyDescription(disk) as NSDictionary?) as? [String: Any] ?? [:]
        // Keys by their values, which are stable: kDADiskDescriptionDeviceModelKey and so on.
        let model = d["DADeviceModel"] as? String ?? ""
        let proto = d["DADeviceProtocol"] as? String ?? ""
        facts.diskImage =
            model.localizedCaseInsensitiveContains("disk image") || proto.localizedCaseInsensitiveContains("disk image")
            || proto == "Virtual Interface" || underDiskImage(facts.device!)
        if let t = d["DAAppearanceTime"] as? Double { facts.appeared = Date(timeIntervalSinceReferenceDate: t) }
        return facts
    }

    /// Whether the disk sits on a disk image's driver, looking up the I/O registry from
    /// it. This also finds the APFS volume of a .dmg, whose own description may not say.
    private static func underDiskImage(_ bsd: String) -> Bool {
        guard let matching = IOBSDNameMatching(kIOMainPortDefault, 0, bsd) else { return false }
        var entry = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        var depth = 0
        while entry != 0 && depth < 64 {
            let name = (IOObjectCopyClass(entry)?.takeRetainedValue() as String?) ?? ""
            if name.contains("DiskImage") || name.hasPrefix("IOHDIX") {
                IOObjectRelease(entry)
                return true
            }
            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(entry, "IOService", &parent)
            IOObjectRelease(entry)
            guard status == KERN_SUCCESS else { return false }
            entry = parent
            depth += 1
        }
        if entry != 0 { IOObjectRelease(entry) }
        return false
    }
}

/// "Open when a card is inserted": a launch agent that the system starts whenever a
/// volume is mounted, any volume (a .dmg, a share, a backup disk). It runs this app's own
/// program with --inserted, which opens the app only for a camera card that has just gone
/// in and has photos on it that aren't imported yet. Nothing stays running in between.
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
        var plist: [String: Any] = ["Label": label, "ProgramArguments": [program, "--inserted"], "StartOnMount": true, "ProcessType": "Background"]
        // The checks' cards are disk images: an item they turn on has to count those.
        if let v = ProcessInfo.processInfo.environment["HFIMPORT_DISK_IMAGES_AS_CARDS"] {
            plist["EnvironmentVariables"] = ["HFIMPORT_DISK_IMAGES_AS_CARDS": v]
        }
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

    /// How long after its disk appeared a card still counts as just inserted. macOS
    /// starts the item for every mount, and a card left in the slot is still mounted when
    /// a .dmg is opened an hour later: that mount mustn't open the app on the old card.
    static let freshFor: TimeInterval = 120

    /// What the item would do about one volume, and why.
    struct Decision {
        var volume: CardVolume
        var opens: Bool
        var why: String
    }

    /// Cards the item has already looked at, so that two mounts close together (a card's
    /// two partitions, a .dmg just after) don't look twice.
    private static var seenPath: String { AppPaths.state + "/inserted-seen.json" }

    private static func seenKey(_ v: CardVolume) -> String {
        "\(v.device ?? v.path)@\(Int((v.appeared?.timeIntervalSinceReferenceDate ?? 0).rounded()))"
    }

    private static func loadSeen() -> [String: Double] {
        guard let data = FileManager.default.contents(atPath: seenPath),
            let seen = try? JSONDecoder().decode([String: Double].self, from: data)
        else { return [:] }
        return seen
    }

    private static func saveSeen(_ seen: [String: Double]) {
        try? FileManager.default.createDirectory(atPath: AppPaths.state, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(seen) { try? data.write(to: URL(fileURLWithPath: seenPath), options: .atomic) }
    }

    /// Decides, volume by volume. Looks at a card's photos only when everything else says
    /// it is a camera card that has just gone in.
    static func decide(now: Date = Date(), remember: Bool) -> [Decision] {
        var seen = loadSeen().filter { now.timeIntervalSinceReferenceDate - $0.value < 3600 }
        let settings = Settings.load(from: AppPaths.settings)
        var ledger: Ledger? = nil
        var out: [Decision] = []
        var opening = false
        for v in Volumes.list() {
            func no(_ why: String) { out.append(Decision(volume: v, opens: false, why: why)) }
            guard v.isCard else { no("no DCIM folder, so not a camera card"); continue }
            guard v.device != nil else { no("not a disk (a share or a virtual volume)"); continue }
            guard v.isPhysical else { no("a disk image, not a card"); continue }
            if let appeared = v.appeared, now.timeIntervalSince(appeared) > freshFor {
                no("in since \(appeared), not just inserted")
                continue
            }
            let key = seenKey(v)
            if seen[key] != nil { no("already looked at when it went in"); continue }
            if opening { no("another card is being opened"); continue }
            if ledger == nil { ledger = Ledger(path: AppPaths.ledger, readOnly: true) }
            let contents = cardContents(
                root: v.path, ledger: ledger!, picturesToo: !settings.immichURL.trimmed.isEmpty, deadline: Date(timeIntervalSinceNow: 20))
            seen[key] = now.timeIntervalSinceReferenceDate
            if let new = contents.firstNew {
                opening = true
                out.append(Decision(volume: v, opens: true, why: "\(contents.photos) photos, \(new) not imported yet"))
            } else if let unsure = contents.unsure {
                opening = true
                out.append(Decision(volume: v, opens: true, why: "\(unsure), so opening to be safe"))
            } else if contents.photos == 0 {
                no("no photos to import on it")
            } else {
                no("all \(contents.photos) photos on it are imported already")
            }
        }
        if remember { saveSeen(seen) }
        return out
    }

    /// What the agent runs: opens the app on a camera card that has just gone in with
    /// photos to import. A copy that is already running takes it from there: with its
    /// window open it sees the card itself, and one that was started unseen for a link
    /// from Hyperfocal opens its window.
    static func cardInserted() -> Int32 {
        let decisions = decide(remember: true)
        for d in decisions where d.volume.isCard {
            Log.shared.write("Card \(d.volume.name) mounted: \(d.opens ? "opening the app" : "not opening the app"), \(d.why).")
        }
        Log.shared.flush()
        guard let card = decisions.first(where: { $0.opens })?.volume else { return 0 }
        let bundle = Bundle.main.bundlePath
        guard bundle.hasSuffix(".app") else { return 0 }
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
