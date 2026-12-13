// The command line on a Mac: the core's commands (--plan, --import, --deliver), plus
// those that look at the Mac itself.
//
//   --volumes                         the cards and removable volumes the app sees
//   --library-check [--state FOLDER] [--no-ui]
//                                     connect the library as set up (mounting its share) and try writing to it
//   --open-on-insert on|off|status    the background item that opens the app when a card goes in
//   --inserted --dry-run              what that item would do about each mounted volume, and why
//   --check LINK [--state FOLDER]     what a hyperfocal:// link (Open in) would do; opens nothing
//   --apps [PHOTO]                    the apps Open in finds, and the names each answers to

import Foundation

func runCommandLine(_ arguments: [String]) -> Int32 {
    func emit(_ object: Any) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    if arguments.first == "--help" || arguments.first == "-h" {
        print(toolHelp)
        print(
            """

                On a Mac, also:
                  --volumes            The cards and removable volumes the app sees.
                  --library-check      Connect the library as set up (mounting its share), try writing to it, and how fast. --no-ui: never ask for a password.
                  --open-on-insert on|off|status
                                       The background item that opens the app when a card goes in.
                  --inserted --dry-run What that item would do about each mounted volume right now, and why.
                  --check LINK         What a hyperfocal:// link from Hyperfocal's Open in would do. Opens nothing.
                  --apps [PHOTO]       The apps Open in finds, and the names each answers to.
            """)
        return 0
    }

    if arguments.first == "--check" {
        guard arguments.count > 1 else {
            print("--check needs a hyperfocal:// link.")
            return 2
        }
        var state = AppPaths.state
        if let i = arguments.firstIndex(of: "--state"), i + 1 < arguments.count { state = arguments[i + 1] }
        return OpenIn.check(arguments[1], settings: Settings.load(from: settingsPath(state)))
    }

    if arguments.first == "--apps" {
        return OpenIn.listApps(arguments.count > 1 ? arguments[1] : nil)
    }

    if arguments.first == "--volumes" {
        emit(
            Volumes.list().map { v in
                [
                    "path": v.path, "name": v.name, "capacity": v.capacity, "card": v.isCard, "readOnly": v.readOnly, "device": v.device ?? NSNull(),
                    "diskImage": v.isDiskImage, "physical": v.isPhysical, "appeared": v.appeared.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                ] as [String: Any]
            })
        return 0
    }

    if arguments.first == "--open-on-insert" {
        let want = arguments.count > 1 ? arguments[1] : "status"
        var problem: String? = nil
        switch want {
        case "on": problem = InsertAgent.set(true)
        case "off": problem = InsertAgent.set(false)
        case "status": break
        default:
            print("Use --open-on-insert on, off or status.")
            return 2
        }
        var object: [String: Any] = ["on": InsertAgent.isInstalled, "item": InsertAgent.plistPath]
        if let problem = problem { object["error"] = problem }
        emit(object)
        return problem == nil ? 0 : 1
    }

    if arguments.first == "--library-check" {
        var state = AppPaths.state
        var ui = true
        var rest = Array(arguments.dropFirst())
        while !rest.isEmpty {
            let a = rest.removeFirst()
            if a == "--state", !rest.isEmpty {
                state = rest.removeFirst()
            } else if a == "--no-ui" {
                ui = false
            } else {
                print("Unknown option \(a).")
                return 2
            }
        }
        let settings = Settings.load(from: settingsPath(state))
        var notes: [String] = []
        do {
            let path = try LibraryMount.ensure(settings, allowUI: ui) { notes.append($0) }
            try LibraryMount.checkWritable(path)
            var object: [String: Any] = ["library": path, "writable": true, "notes": notes]
            if let rate = try? measureWriteSpeed(in: path) {
                object["writeMBps"] = (rate / 1e5).rounded() / 10
                if let advice = writeSpeedAdvice(bytesPerSecond: rate, mountedFrom: LibraryMount.mountedFrom(path)) { object["advice"] = advice }
            }
            if let v = LibraryMount.volume(of: path) {
                object["volume"] = ["type": v.type, "on": v.on, "from": v.from]
            }
            emit(object)
            return 0
        } catch {
            emit(["error": "\(error)", "notes": notes])
            return 1
        }
    }

    return runTool(arguments, platform: macPlatform()) { print($0) }
}
