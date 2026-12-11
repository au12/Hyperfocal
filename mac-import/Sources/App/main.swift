// Hyperfocal Import: files RAW photos from a card into the library by the date they
// were taken, and sends JPEGs to Immich. Opened normally it is an app with a window;
// with one of the commands below it is a command-line tool (see --help).

import AppKit

setvbuf(stdout, nil, _IOLBF, 0)

let arguments = Array(CommandLine.arguments.dropFirst())

// What the launch agent runs when a volume is mounted: open the app if it is a camera card.
if arguments.first == "--inserted" {
    exit(InsertAgent.cardInserted())
}

// Opened as an app: no arguments, the app's own two options, or what the system passes
// along (-psn…, -NS…, -Apple…). Anything else is the command line, which answers an
// unknown option with a message instead of opening a window.
func opensWindow(_ arguments: [String]) -> Bool {
    guard let first = arguments.first else { return true }
    return first == "--card" || first == "--settings" || first.hasPrefix("-psn") || first.hasPrefix("-NS") || first.hasPrefix("-Apple")
}

if !opensWindow(arguments) {
    exit(runCommandLine(arguments))
}

var card: String? = nil
if let i = arguments.firstIndex(of: "--card"), i + 1 < arguments.count {
    card = arguments[i + 1]
}

var settingsTab: Int? = nil
if let i = arguments.firstIndex(of: "--settings") {
    settingsTab = i + 1 < arguments.count ? Int(arguments[i + 1]) ?? 0 : 0
}

let app = NSApplication.shared
let delegate = AppDelegate(card: card, settingsTab: settingsTab)
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
