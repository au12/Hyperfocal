// The command-line tool without the Mac parts (no share mounting, no keychain): what
// check.sh runs when it isn't on a Mac. Built by test.sh.

import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let home = NSHomeDirectory()
let platform = ToolPlatform(
    version: "dev", home: home, stateFolder: joinPath(home, ".hyperfocal-import"),
    library: { settings in
        let path = settings.expectedLibraryPath
        guard isDirectory(path) else { throw ImportError(kind: .destination, message: "The library folder \(path) isn't there.") }
        return path
    },
    immichKey: { nil }, hyperfocalPassword: { nil })
exit(runTool(Array(CommandLine.arguments.dropFirst()), platform: platform) { print($0) })
