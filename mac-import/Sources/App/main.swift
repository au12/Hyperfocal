// Hyperfocal Import: files RAW photos from a card into the library by the date they
// were taken, sends JPEGs to Immich, and opens photos from Hyperfocal in your editor
// (Open in). Opened normally it is an app with a window; started for a link from
// Hyperfocal it works unseen; with one of the commands below it is a command-line tool
// (see --help).

import AppKit

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = Array(CommandLine.arguments.dropFirst())

// What the launch agent runs when a volume is mounted: open the app if a camera card has
// just gone in with photos to import. --dry-run: say what it would do, and do nothing.
if arguments.first == "--inserted" {
    if arguments.contains("--dry-run") {
        let decisions = InsertAgent.decide(remember: false).map { d -> [String: Any] in
            ["path": d.volume.path, "name": d.volume.name, "opens": d.opens, "why": d.why]
        }
        if let data = try? JSONSerialization.data(withJSONObject: decisions, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
        exit(0)
    }
    exit(InsertAgent.cardInserted())
}

// Opened as an app: no arguments, the app's own two options, or what the system passes
// along (-psn…, -NS…, -Apple…). Anything else is the command line, which answers an
// unknown option with a message instead of opening a window.
func opensWindow(_ arguments: [String]) -> Bool {
    guard let first = arguments.first else { return true }
    return first == "--card" || first == "--settings" || first == "--held" || first.hasPrefix("-psn") || first.hasPrefix("-NS") || first.hasPrefix("-Apple")
}

if !opensWindow(arguments) {
    exit(runCommandLine(arguments))
}

var card: String? = nil
if let i = arguments.firstIndex(of: "--card"), i + 1 < arguments.count {
    card = arguments[i + 1]
}

var settingsPane: Int? = nil
if let i = arguments.firstIndex(of: "--settings") {
    settingsPane = i + 1 < arguments.count ? Int(arguments[i + 1]) ?? 0 : 0
}

let app = NSApplication.shared
let delegate = AppDelegate(card: card, settingsPane: settingsPane, showsHeld: arguments.contains("--held"))
app.delegate = delegate
// The app is a background item by its Info.plist, so that a link from Hyperfocal (Open
// in) can start it without a window or a Dock icon. Asked for a window, it is an
// ordinary app from the start; with no arguments the delegate decides once it knows
// whether a link or a person started it.
if card != nil || settingsPane != nil || arguments.contains("--held") {
    app.setActivationPolicy(.regular)
}
app.run()
