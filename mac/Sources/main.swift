// Hyperfocal Opener — opens photos from Hyperfocal in a Mac app, straight from the
// library share as this Mac mounts it.
//
// A web page can't start an app, so Hyperfocal (Settings → Open in) hands the opener a
// hyperfocal:// link (see Core.swift) and this app does the rest:
//
//   1. reads the link and finds the library folder and the app on this Mac;
//   2. asks, the first time, whether that folder and that app may be used (any web page
//      can fire a hyperfocal:// link, so nothing opens without that yes);
//   3. checks every photo: inside the folder (after following symlinks), an image file,
//      and there;
//   4. opens them in the app, or shows them in Finder.
//
// It has no window and no Dock icon, and quits on its own shortly after. Opened by hand,
// it shows what it is and what has been allowed. For tests:
//
//   HyperfocalOpener --check 'hyperfocal://…'   prints what a link would do, as JSON
//   HyperfocalOpener --apps [photo]              lists the apps it finds and their names

import AppKit

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
let home = NSHomeDirectory()

// MARK: - What the user allowed

enum Allowed {
    private static let d = UserDefaults.standard
    static var roots: [String] {
        get { d.stringArray(forKey: "allowedRoots") ?? [] }
        set { d.set(newValue, forKey: "allowedRoots") }
    }
    /// Apps by bundle identifier (their path when they have none).
    static var apps: [String] {
        get { d.stringArray(forKey: "allowedApps") ?? [] }
        set { d.set(newValue, forKey: "allowedApps") }
    }
    static func forget() {
        d.removeObject(forKey: "allowedRoots")
        d.removeObject(forKey: "allowedApps")
    }
}

// MARK: - The file system

func exists(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }

func isDirectory(_ p: String) -> Bool {
    var dir: ObjCBool = false
    return FileManager.default.fileExists(atPath: p, isDirectory: &dir) && dir.boolValue
}

/// The canonical path: symlinks followed, as the file system names it (realpath).
func canonical(_ p: String) -> String? {
    guard let c = realpath(p, nil) else { return nil }
    defer { free(c) }
    return String(cString: c)
}

/// The library folder, checked: there, a folder, not too broad. Canonical.
func resolveRoot(_ root: String) throws -> String {
    if !exists(root) {
        if let vol = unmountedVolume(root, exists: exists) { throw OpenerError.notMounted(volume: vol, root: root) }
        throw OpenerError.rootMissing(root)
    }
    guard isDirectory(root) else { throw OpenerError.notAFolder(root) }
    guard let c = canonical(root) else { throw OpenerError.rootMissing(root) }
    if isTooBroad(c, home: canonical(home) ?? home) || isTooBroad(root, home: home) { throw OpenerError.tooBroad(root) }
    return c
}

struct Files {
    var ok: [URL] = []
    var missing: [String] = []
    var refused: [String] = []
}

/// Each library path, checked: inside the (canonical) root after following symlinks, a
/// regular image file, and there.
func resolveFiles(_ rels: [String], root: String) -> Files {
    var f = Files()
    for rel in rels {
        let joined = root == "/" ? "/" + rel : root + "/" + rel
        guard let c = canonical(joined) else { f.missing.append(rel); continue }
        guard isInside(c, root: root), isImage(c) else { f.refused.append(rel); continue }
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: c, isDirectory: &dir), !dir.boolValue else { f.refused.append(rel); continue }
        f.ok.append(URL(fileURLWithPath: c))
    }
    return f
}

// MARK: - Finding the app

struct ResolvedApp {
    let url: URL
    let name: String
    /// What an allowance is kept under: the bundle identifier, else the path.
    let key: String
}

func appInfo(_ url: URL) -> ResolvedApp? {
    guard let b = Bundle(url: url) else { return nil }
    let name = (b.infoDictionary?["CFBundleDisplayName"] as? String)
        ?? (b.infoDictionary?["CFBundleName"] as? String)
        ?? url.deletingPathExtension().lastPathComponent
    let fileName = url.deletingPathExtension().lastPathComponent
    let finder = finderName(url)
    let shown = finder != fileName ? finder : (fileName.count >= name.count ? fileName : name)
    return ResolvedApp(url: url, name: shown, key: b.bundleIdentifier ?? url.path)
}

/// What a bundle at `path` goes by: its file name, the name Finder shows (which can
/// differ: DxO's `DXOPhotoLab10.app` shows as “DxO PhotoLab 10”), its bundle names.
func candidate(_ path: String) -> AppCandidate {
    let url = URL(fileURLWithPath: path)
    let file = url.deletingPathExtension().lastPathComponent
    let info = Bundle(url: url)?.infoDictionary ?? [:]
    var finder = FileManager.default.displayName(atPath: path)
    if finder.lowercased().hasSuffix(".app") { finder = String(finder.dropLast(4)) }
    var aliases: [String] = []
    for n in [finder, info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String].compactMap({ $0 }) {
        let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty, t != file, !aliases.contains(t) { aliases.append(t) }
    }
    return AppCandidate(name: file, version: info["CFBundleShortVersionString"] as? String ?? "", path: path,
                        aliases: aliases, bundleID: info["CFBundleIdentifier"] as? String ?? "")
}

/// The apps in the usual Applications folders, one folder deep (Adobe puts
/// `Adobe Photoshop 2026.app` inside `Adobe Photoshop 2026/`), plus, given a photo, every
/// app Launch Services knows can open it, wherever it is installed.
func installedApps(opening sample: URL? = nil) -> [AppCandidate] {
    let fm = FileManager.default
    let dirs = ["/Applications", home + "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities", "/Applications/Setapp"]
    var out: [AppCandidate] = []
    var seen = Set<String>()
    func add(_ path: String) {
        let path = (path as NSString).standardizingPath
        guard path.hasSuffix(".app"), !seen.contains(path) else { return }
        seen.insert(path)
        out.append(candidate(path))
    }
    for d in dirs {
        guard let items = try? fm.contentsOfDirectory(atPath: d) else { continue }
        for item in items {
            let p = d + "/" + item
            if item.hasSuffix(".app") { add(p); continue }
            guard isDirectory(p), let inner = try? fm.contentsOfDirectory(atPath: p) else { continue }
            for i in inner where i.hasSuffix(".app") { add(p + "/" + i) }
        }
    }
    // Launch Services rather than NSWorkspace, so this stays off the main actor (--check).
    if let sample, let list = LSCopyApplicationURLsForURL(sample as CFURL, .all)?.takeRetainedValue() as? [URL] {
        for u in list { add(u.path) }
    }
    return out
}

/// An app by bundle identifier, through Launch Services.
func appURL(bundleID: String) -> URL? {
    guard let list = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() as? [URL] else { return nil }
    return list.first
}

/// The name Finder shows for an app.
func finderName(_ url: URL) -> String {
    let n = FileManager.default.displayName(atPath: url.path)
    return n.lowercased().hasSuffix(".app") ? String(n.dropLast(4)) : n
}

/// The editor a link names: a path to an .app, a bundle identifier, or a name (any name
/// the app goes by, with or without its version). `sample` is one of the photos, so apps
/// installed outside Applications that open it are found too.
func resolveApp(_ query: String, sample: URL? = nil) throws -> ResolvedApp {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if q.hasPrefix("/") && q.hasSuffix(".app") && isDirectory(q), let a = appInfo(URL(fileURLWithPath: q)) { return a }
    if looksLikeBundleID(q), let url = appURL(bundleID: q), let a = appInfo(url) { return a }
    let apps = installedApps(opening: sample)
    if let c = pickApp(q, from: apps), let a = appInfo(URL(fileURLWithPath: c.path)) { return a }
    throw OpenerError.appNotFound(q, near: similarApps(q, from: apps))
}

/// `--apps [photo]`: every app the opener can find and the names it answers to, as JSON.
func listApps(_ sample: String?) -> Int32 {
    let list = installedApps(opening: sample.map { URL(fileURLWithPath: $0) }).map { a -> [String: Any] in
        ["name": a.name, "aliases": a.aliases, "bundleID": a.bundleID, "version": a.version, "path": a.path]
    }
    if let data = try? JSONSerialization.data(withJSONObject: list, options: [.prettyPrinted, .sortedKeys]) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write("\n".data(using: .utf8)!)
    }
    return 0
}

func listed(_ rels: [String]) -> String {
    let shown = rels.prefix(8).joined(separator: "\n")
    return rels.count > 8 ? shown + "\n…and \(rels.count - 8) more" : shown
}

/// `--check URL`: what the link would do, without asking or opening anything.
func check(_ link: String) -> Int32 {
    var out: [String: Any] = ["version": appVersion]
    var code: Int32 = 0
    do {
        guard let url = URL(string: link) else { throw OpenerError.notOurLink }
        let req = try parseRequest(url, home: home)
        out["action"] = req.action.rawValue
        let root = try resolveRoot(req.root)
        out["root"] = root
        out["rootAllowed"] = Allowed.roots.contains(root)
        let f = resolveFiles(req.paths, root: root)
        if let q = req.app {
            let app = try resolveApp(q, sample: f.ok.first)
            out["app"] = ["name": app.name, "path": app.url.path, "key": app.key, "allowed": Allowed.apps.contains(app.key)] as [String: Any]
        }
        out["files"] = f.ok.map(\.path)
        out["missing"] = f.missing
        out["refused"] = f.refused
    } catch {
        out["error"] = (error as? OpenerError)?.description ?? error.localizedDescription
        out["errorKind"] = (error as? OpenerError)?.kind ?? "other"
        code = 1
    }
    if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write("\n".data(using: .utf8)!)
    }
    return code
}

// MARK: - The app

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var handledLink = false
    private var quitTimer: Timer?
    private var aboutOpen = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before launch completes, so the link that launched the app arrives here too.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(getURL(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Opened by hand (no link within a moment): say what this is.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) { [self] in
            if !handledLink { showAbout() }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showAbout()
        return false
    }

    // MARK: Talking to the user

    private func bringForward() {
        if #available(macOS 14.0, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
    }

    private func alert(_ title: String, _ text: String, style: NSAlert.Style = .warning) {
        bringForward()
        let a = NSAlert()
        a.alertStyle = style
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    /// Asks once per folder and per app. Throws `.declined` on No.
    private func ensureAllowed(root: String, app: ResolvedApp?) throws {
        let newRoot = !Allowed.roots.contains(root)
        let newApp = app.map { !Allowed.apps.contains($0.key) } ?? false
        guard newRoot || newApp else { return }
        let folder = (root as NSString).lastPathComponent
        let title: String
        if let app, newRoot && newApp {
            title = "Allow Hyperfocal to open photos in “\(folder)” with \(app.name)?"
        } else if let app, newApp {
            title = "Allow Hyperfocal to open photos with \(app.name)?"
        } else if app != nil {
            title = "Allow Hyperfocal to open photos in “\(folder)”?"
        } else {
            title = "Allow Hyperfocal to show photos in “\(folder)”?"
        }
        var lines = ["A Hyperfocal page asked to use:", ""]
        if newRoot { lines.append("Folder: \(root)") }
        if let app, newApp { lines.append("App: \(app.name) (\(app.url.path))") }
        lines += ["", "Allow this only if you just chose Open in or Show in Finder in Hyperfocal. You’re asked once for each folder and each app; only image files inside allowed folders are ever opened."]
        bringForward()
        let a = NSAlert()
        a.alertStyle = .informational
        a.messageText = title
        a.informativeText = lines.joined(separator: "\n")
        a.addButton(withTitle: "Allow")
        a.addButton(withTitle: "Don’t Allow")
        guard a.runModal() == .alertFirstButtonReturn else { throw OpenerError.declined }
        if newRoot { Allowed.roots = Allowed.roots + [root] }
        if let app, newApp { Allowed.apps = Allowed.apps + [app.key] }
    }

    // MARK: Handling a link

    private func handle(_ url: URL) {
        do {
            let req = try parseRequest(url, home: home)
            let root = try resolveRoot(req.root)
            let files = resolveFiles(req.paths, root: root)
            let app = try req.app.map { try resolveApp($0, sample: files.ok.first) }
            try ensureAllowed(root: root, app: app)
            if req.paths.isEmpty {
                // Show the folder itself (Settings → Open in → Test).
                _ = NSWorkspace.shared.open(URL(fileURLWithPath: root, isDirectory: true))
                return
            }
            if !files.ok.isEmpty {
                switch req.action {
                case .reveal:
                    NSWorkspace.shared.activateFileViewerSelecting(files.ok)
                case .open:
                    guard let app else { break }
                    let cfg = NSWorkspace.OpenConfiguration()
                    cfg.activates = true
                    cfg.promptsUserIfNeeded = true
                    NSWorkspace.shared.open(files.ok, withApplicationAt: app.url, configuration: cfg) { _, err in
                        if let err {
                            DispatchQueue.main.async { self.alert("\(app.name) didn’t open the photos", err.localizedDescription) }
                        }
                    }
                }
            }
            if !files.missing.isEmpty {
                alert(files.missing.count == 1 ? "A photo wasn’t found" : "\(files.missing.count) photos weren’t found",
                      "Not in \(root) on this Mac:\n\n\(listed(files.missing))\n\nIs the right share mounted, and the library folder in Hyperfocal’s Settings → Open in right?")
            }
            if !files.refused.isEmpty {
                alert(files.refused.count == 1 ? "A file was refused" : "\(files.refused.count) files were refused",
                      "Only image files inside the library folder are opened:\n\n\(listed(files.refused))")
            }
        } catch OpenerError.declined {
            // The user said no: nothing more to say.
        } catch let e as OpenerError {
            alert("Hyperfocal Opener couldn’t open that", e.description)
        } catch {
            alert("Hyperfocal Opener couldn’t open that", error.localizedDescription)
        }
    }

    // MARK: Events

    @objc func getURL(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        handledLink = true
        quitTimer?.invalidate()
        if let s = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue, let url = URL(string: s) {
            handle(url)
        }
        scheduleQuit()
    }

    /// Quits a while after the last link (an open alert keeps it running).
    private func scheduleQuit() {
        quitTimer?.invalidate()
        quitTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            if self?.aboutOpen != true { NSApp.terminate(nil) }
        }
    }

    private func showAbout() {
        guard !aboutOpen else { return }
        aboutOpen = true
        defer {
            aboutOpen = false
            if handledLink { scheduleQuit() } else { NSApp.terminate(nil) }
        }
        let roots = Allowed.roots, apps = Allowed.apps
        var text = "Opens photos from Hyperfocal in your editor, or shows them in Finder, straight from your library share. Set it up in Hyperfocal: Settings → Open in. It runs only when Hyperfocal asks, and quits on its own."
        text += "\n\nAllowed folders:\n" + (roots.isEmpty ? "none yet" : roots.joined(separator: "\n"))
        text += "\n\nAllowed apps:\n" + (apps.isEmpty ? "none yet" : apps.map { k in
            appURL(bundleID: k).map(finderName) ?? k
        }.joined(separator: "\n"))
        bringForward()
        let a = NSAlert()
        a.alertStyle = .informational
        a.messageText = "Hyperfocal Opener \(appVersion) is installed"
        a.informativeText = text
        a.addButton(withTitle: "Done")
        if !roots.isEmpty || !apps.isEmpty { a.addButton(withTitle: "Forget Allowed Folders and Apps") }
        if a.runModal() == .alertSecondButtonReturn {
            Allowed.forget()
        }
    }
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--check"), i + 1 < args.count {
    exit(check(args[i + 1]))
}
if let i = args.firstIndex(of: "--apps") {
    exit(listApps(i + 1 < args.count ? args[i + 1] : nil))
}
if args.contains("--version") {
    print(appVersion)
    exit(0)
}

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
