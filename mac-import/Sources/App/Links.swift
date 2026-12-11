// Open in: opens photos from Hyperfocal in a Mac app, or shows them in Finder, straight
// from the library as this Mac mounts it.
//
// A web page can't start an app, so Hyperfocal (Settings → Open in) hands this app a
// hyperfocal:// link (see Core/OpenIn.swift), and the app does the rest:
//
//   1. reads the link and finds the library folder, connecting the library's share
//      first when it is the one set up in this app and has dropped;
//   2. finds the app on this Mac;
//   3. asks, the first time, whether that folder and that app may be used (any web page
//      can fire a hyperfocal:// link, so nothing opens without that yes);
//   4. checks every photo: inside the folder (after following symlinks), an image file,
//      and there;
//   5. opens them in the app, or shows them in Finder.
//
// Started for a link, the app shows no window and no Dock icon and quits on its own
// shortly after (AppDelegate). For tests:
//
//   HyperfocalImport --check 'hyperfocal://…'   prints what a link would do, as JSON
//   HyperfocalImport --apps [photo]              lists the apps it finds and their names

import AppKit
import SwiftUI

// MARK: - What the user allowed

/// The folders and apps the user said yes to, once each. Until December 2026 a separate
/// app, Hyperfocal Opener, asked and kept them; what it was allowed still counts.
enum Allowed {
    private static let own = UserDefaults.standard
    private static let openerDomain = "com.au12.hyperfocal-opener"
    private static let adoptedKey = "openerApprovalsAdopted"
    private static let rootsKey = "allowedRoots"
    private static let appsKey = "allowedApps"

    /// This app's list, with the Opener's until that has been taken over.
    private static func list(_ key: String) -> [String] {
        var out = own.stringArray(forKey: key) ?? []
        if !own.bool(forKey: adoptedKey), let theirs = own.persistentDomain(forName: openerDomain)?[key] as? [String] {
            for value in theirs where !out.contains(value) { out.append(value) }
        }
        return out
    }

    static var roots: [String] {
        get { list(rootsKey) }
        set { own.set(newValue, forKey: rootsKey) }
    }

    /// Apps by bundle identifier (their path when they have none).
    static var apps: [String] {
        get { list(appsKey) }
        set { own.set(newValue, forKey: appsKey) }
    }

    /// Takes over what Hyperfocal Opener was allowed, once, and drops the Opener's own record.
    static func adoptOpenerApprovals() {
        guard !own.bool(forKey: adoptedKey) else { return }
        let roots = list(rootsKey)
        let apps = list(appsKey)
        if !roots.isEmpty { own.set(roots, forKey: rootsKey) }
        if !apps.isEmpty { own.set(apps, forKey: appsKey) }
        own.set(true, forKey: adoptedKey)
        own.removePersistentDomain(forName: openerDomain)
    }

    static func forget() {
        adoptOpenerApprovals()
        own.removeObject(forKey: rootsKey)
        own.removeObject(forKey: appsKey)
    }
}

// MARK: - Folders, files and apps

struct OpenFiles {
    var ok: [URL] = []
    var missing: [String] = []
    var refused: [String] = []
}

struct ResolvedApp {
    let url: URL
    let name: String
    /// What an allowance is kept under: the bundle identifier, else the path.
    let key: String
}

enum OpenIn {
    static let scheme = "hyperfocal"

    static func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// The canonical path: symlinks followed, as the file system names it (realpath).
    static func canonical(_ path: String) -> String? {
        guard let c = realpath(path, nil) else { return nil }
        defer { free(c) }
        return String(cString: c)
    }

    /// The library folder, checked: there, a folder, not too broad. Canonical.
    static func resolveRoot(_ root: String) throws -> String {
        let home = AppPaths.home
        if !exists(root) {
            if let volume = unmountedVolume(root, exists: exists) { throw OpenerError.notMounted(volume: volume, root: root) }
            throw OpenerError.rootMissing(root)
        }
        guard isDirectory(root) else { throw OpenerError.notAFolder(root) }
        guard let c = canonical(root) else { throw OpenerError.rootMissing(root) }
        if isTooBroad(c, home: canonical(home) ?? home) || isTooBroad(root, home: home) { throw OpenerError.tooBroad(root) }
        return c
    }

    /// Each library path, checked: inside the (canonical) root after following symlinks, a
    /// regular image file, and there.
    static func resolveFiles(_ paths: [String], root: String) -> OpenFiles {
        var files = OpenFiles()
        for rel in paths {
            let joined = root == "/" ? "/" + rel : root + "/" + rel
            guard let c = canonical(joined) else {
                files.missing.append(rel)
                continue
            }
            guard isInside(c, root: root), isImage(c) else {
                files.refused.append(rel)
                continue
            }
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: c, isDirectory: &dir), !dir.boolValue else {
                files.refused.append(rel)
                continue
            }
            files.ok.append(URL(fileURLWithPath: c))
        }
        return files
    }

    /// The name Finder shows for an app.
    static func finderName(_ url: URL) -> String {
        let n = FileManager.default.displayName(atPath: url.path)
        return n.lowercased().hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    static func appInfo(_ url: URL) -> ResolvedApp? {
        guard let b = Bundle(url: url) else { return nil }
        let fileName = url.deletingPathExtension().lastPathComponent
        let name = (b.infoDictionary?["CFBundleDisplayName"] as? String) ?? (b.infoDictionary?["CFBundleName"] as? String) ?? fileName
        let finder = finderName(url)
        let shown = finder != fileName ? finder : (fileName.count >= name.count ? fileName : name)
        return ResolvedApp(url: url, name: shown, key: b.bundleIdentifier ?? url.path)
    }

    /// What a bundle at `path` goes by: its file name, the name Finder shows (which can
    /// differ: DxO's `DXOPhotoLab10.app` shows as “DxO PhotoLab 10”), its bundle names.
    static func candidate(_ path: String) -> AppCandidate {
        let url = URL(fileURLWithPath: path)
        let file = url.deletingPathExtension().lastPathComponent
        let info = Bundle(url: url)?.infoDictionary ?? [:]
        let finder = finderName(url)
        var aliases: [String] = []
        for n in [finder, info["CFBundleDisplayName"] as? String, info["CFBundleName"] as? String].compactMap({ $0 }) {
            let t = n.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty, t != file, !aliases.contains(t) { aliases.append(t) }
        }
        return AppCandidate(
            name: file, version: info["CFBundleShortVersionString"] as? String ?? "", path: path, aliases: aliases,
            bundleID: info["CFBundleIdentifier"] as? String ?? "")
    }

    /// The apps in the usual Applications folders, one folder deep (Adobe puts
    /// `Adobe Photoshop 2026.app` inside `Adobe Photoshop 2026/`), plus, given a photo, every
    /// app Launch Services knows can open it, wherever it is installed.
    static func installedApps(opening sample: URL? = nil) -> [AppCandidate] {
        let fm = FileManager.default
        let folders = [
            "/Applications", AppPaths.home + "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
            "/Applications/Setapp",
        ]
        var out: [AppCandidate] = []
        var seen = Set<String>()
        func add(_ path: String) {
            let path = (path as NSString).standardizingPath
            guard path.hasSuffix(".app"), !seen.contains(path) else { return }
            seen.insert(path)
            out.append(candidate(path))
        }
        for folder in folders {
            guard let items = try? fm.contentsOfDirectory(atPath: folder) else { continue }
            for item in items {
                let p = folder + "/" + item
                if item.hasSuffix(".app") {
                    add(p)
                    continue
                }
                guard isDirectory(p), let inner = try? fm.contentsOfDirectory(atPath: p) else { continue }
                for i in inner where i.hasSuffix(".app") { add(p + "/" + i) }
            }
        }
        // Launch Services rather than NSWorkspace, so this also runs off the main thread.
        if let sample = sample, let list = LSCopyApplicationURLsForURL(sample as CFURL, .all)?.takeRetainedValue() as? [URL] {
            for u in list { add(u.path) }
        }
        return out
    }

    /// An app by bundle identifier, through Launch Services.
    static func appURL(bundleID: String) -> URL? {
        guard let list = LSCopyApplicationURLsForBundleIdentifier(bundleID as CFString, nil)?.takeRetainedValue() as? [URL] else { return nil }
        return list.first
    }

    /// The editor a link names: a path to an .app, a bundle identifier, or a name (any name
    /// the app goes by, with or without its version). `sample` is one of the photos, so apps
    /// installed outside Applications that open it are found too.
    static func resolveApp(_ query: String, sample: URL? = nil) throws -> ResolvedApp {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.hasPrefix("/") && q.hasSuffix(".app") && isDirectory(q), let a = appInfo(URL(fileURLWithPath: q)) { return a }
        if looksLikeBundleID(q), let url = appURL(bundleID: q), let a = appInfo(url) { return a }
        let apps = installedApps(opening: sample)
        if let c = pickApp(q, from: apps), let a = appInfo(URL(fileURLWithPath: c.path)) { return a }
        throw OpenerError.appNotFound(q, near: similarApps(q, from: apps))
    }

    /// An allowed app's key (bundle identifier or path) as a name to show.
    static func shownName(forAllowed key: String) -> String {
        if key.hasPrefix("/") { return finderName(URL(fileURLWithPath: key)) }
        return appURL(bundleID: key).map(finderName) ?? key
    }

    static func listed(_ paths: [String]) -> String {
        let shown = paths.prefix(8).joined(separator: "\n")
        return paths.count > 8 ? shown + "\n…and \(paths.count - 8) more" : shown
    }

    private static func emit(_ object: Any) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            print(String(decoding: data, as: UTF8.self))
        }
    }

    /// `--apps [photo]`: every app Open in can find and the names it answers to, as JSON.
    static func listApps(_ sample: String?) -> Int32 {
        let list = installedApps(opening: sample.map { URL(fileURLWithPath: $0) }).map { a -> [String: Any] in
            ["name": a.name, "aliases": a.aliases, "bundleID": a.bundleID, "version": a.version, "path": a.path]
        }
        emit(list)
        return 0
    }

    /// `--check URL`: what the link would do, without asking, connecting or opening anything.
    static func check(_ link: String, settings: Settings) -> Int32 {
        var out: [String: Any] = ["version": appVersion]
        var code: Int32 = 0
        do {
            guard let url = URL(string: link) else { throw OpenerError.notOurLink }
            let request = try parseRequest(url, home: AppPaths.home)
            out["action"] = request.action.rawValue
            // Whether the library's share, as set up in this app, would be connected first.
            out["connects"] = settings.shareHolds(request.root)
            let root = try resolveRoot(request.root)
            out["root"] = root
            out["rootAllowed"] = Allowed.roots.contains(root)
            let files = resolveFiles(request.paths, root: root)
            if let query = request.app {
                let app = try resolveApp(query, sample: files.ok.first)
                out["app"] = ["name": app.name, "path": app.url.path, "key": app.key, "allowed": Allowed.apps.contains(app.key)] as [String: Any]
            }
            out["files"] = files.ok.map { $0.path }
            out["missing"] = files.missing
            out["refused"] = files.refused
        } catch {
            out["error"] = (error as? OpenerError)?.description ?? error.localizedDescription
            out["errorKind"] = (error as? OpenerError)?.kind ?? "other"
            code = 1
        }
        emit(out)
        return code
    }

    // MARK: Being the app that hyperfocal:// links go to

    /// The app the system hands hyperfocal:// links to now, if any.
    static func handler() -> URL? {
        guard let probe = URL(string: scheme + "://reveal") else { return nil }
        return NSWorkspace.shared.urlForApplication(toOpen: probe)
    }

    static var isHandler: Bool {
        guard let now = handler() else { return false }
        return now.standardizedFileURL.path == Bundle.main.bundleURL.standardizedFileURL.path
    }

    /// Makes this app the one hyperfocal:// links go to (another copy, or the Opener it
    /// replaced, may still be registered for them).
    static func claimLinks(_ then: (() -> Void)? = nil) {
        guard Bundle.main.bundlePath.hasSuffix(".app"), !isHandler else {
            then?()
            return
        }
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme) { _ in
            DispatchQueue.main.async { then?() }
        }
    }
}

// MARK: - Handling a link

/// "Connecting to the library…", shown only when connecting takes more than a moment.
private struct ConnectingView: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            Text(text).foregroundColor(Theme.text)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .frame(width: 320, height: 72)
        .background(Theme.shell)
    }
}

private final class ConnectingPanel {
    private var panel: NSPanel?
    private var pending: DispatchWorkItem?

    func show(after delay: Double, text: String) {
        hide()
        let item = DispatchWorkItem { [weak self] in self?.present(text) }
        pending = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    func hide() {
        pending?.cancel()
        pending = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func present(_ text: String) {
        let p = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 320, height: 72), styleMask: [.titled], backing: .buffered, defer: false)
        p.title = "Hyperfocal Import"
        p.isReleasedWhenClosed = false
        p.level = .floating
        p.contentView = NSHostingView(rootView: ConnectingView(text: text))
        p.center()
        p.orderFrontRegardless()
        panel = p
    }
}

/// Runs a block on the main thread from the run loop itself, not from the main dispatch
/// queue: an alert that waits for its answer inside a main-queue block would hold up
/// everything else queued there (an import's progress, a request to quit).
private func onMainRunLoop(_ block: @escaping () -> Void) {
    RunLoop.main.perform(inModes: [.common], block: block)
    CFRunLoopWakeUp(CFRunLoopGetMain())
}

/// Takes hyperfocal:// links: connects, asks, checks, opens. Everything a person sees
/// happens on the main thread; looking at the share happens off it, since a share whose
/// server has gone can take its time to answer.
final class LinkHandler {
    /// Called on the main thread once no link is in hand and its alerts are closed.
    var finished: (() -> Void)?
    private var inHand = 0
    private let waiting = ConnectingPanel()

    var isBusy: Bool { inHand > 0 }

    private func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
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

    private func done() {
        inHand -= 1
        if inHand <= 0 {
            inHand = 0
            finished?()
        }
    }

    private func report(_ error: Error) {
        if let e = error as? OpenerError {
            if e == .declined { return }  // The user said no: nothing more to say.
            Log.shared.write("Open in: \(e.kind).")
            alert("Hyperfocal Import couldn’t open that", e.description)
        } else {
            let text = (error as? ImportError)?.description ?? error.localizedDescription
            Log.shared.write("Open in: \(text)")
            alert("Hyperfocal Import couldn’t open that", text)
        }
    }

    func handle(_ url: URL) {
        inHand += 1
        let request: OpenerRequest
        do {
            request = try parseRequest(url, home: AppPaths.home)
        } catch {
            report(error)
            done()
            return
        }
        // A folder on the library's share: make sure the share is connected (and alive) first.
        let settings = Settings.load(from: AppPaths.settings)
        let onShare = settings.shareHolds(request.root)
        if onShare { waiting.show(after: 1.0, text: "Connecting to the library…") }
        DispatchQueue.global(qos: .userInitiated).async {
            var connectProblem: Error? = nil
            if onShare {
                do {
                    _ = try LibraryMount.ensure(settings, allowUI: true) { Log.shared.write($0) }
                } catch {
                    connectProblem = error
                }
            }
            let looked = Result(catching: { () throws -> (String, OpenFiles) in
                let root = try OpenIn.resolveRoot(request.root)
                return (root, OpenIn.resolveFiles(request.paths, root: root))
            })
            onMainRunLoop {
                self.waiting.hide()
                switch looked {
                case .success(let found):
                    do {
                        try self.open(request, root: found.0, files: found.1)
                    } catch {
                        self.report(error)
                    }
                case .failure(let error):
                    // The folder isn't there: when connecting failed, that is the reason to give.
                    self.report(connectProblem ?? error)
                }
                self.done()
            }
        }
    }

    /// Asks once per folder and per app. Throws `.declined` on No.
    private func ensureAllowed(root: String, app: ResolvedApp?) throws {
        let newRoot = !Allowed.roots.contains(root)
        let newApp = app.map { !Allowed.apps.contains($0.key) } ?? false
        guard newRoot || newApp else { return }
        let folder = (root as NSString).lastPathComponent
        let title: String
        if let app = app, newRoot && newApp {
            title = "Allow Hyperfocal to open photos in “\(folder)” with \(app.name)?"
        } else if let app = app, newApp {
            title = "Allow Hyperfocal to open photos with \(app.name)?"
        } else if app != nil {
            title = "Allow Hyperfocal to open photos in “\(folder)”?"
        } else {
            title = "Allow Hyperfocal to show photos in “\(folder)”?"
        }
        var lines = ["A Hyperfocal page asked to use:", ""]
        if newRoot { lines.append("Folder: \(root)") }
        if let app = app, newApp { lines.append("App: \(app.name) (\(app.url.path))") }
        lines += [
            "",
            "Allow this only if you just chose Open in or Show in Finder in Hyperfocal. You’re asked once for each folder and each app; only image files inside allowed folders are ever opened.",
        ]
        bringForward()
        let a = NSAlert()
        a.alertStyle = .informational
        a.messageText = title
        a.informativeText = lines.joined(separator: "\n")
        a.addButton(withTitle: "Allow")
        a.addButton(withTitle: "Don’t Allow")
        guard a.runModal() == .alertFirstButtonReturn else { throw OpenerError.declined }
        if newRoot { Allowed.roots = Allowed.roots + [root] }
        if let app = app, newApp { Allowed.apps = Allowed.apps + [app.key] }
    }

    private func open(_ request: OpenerRequest, root: String, files: OpenFiles) throws {
        let app = try request.app.map { try OpenIn.resolveApp($0, sample: files.ok.first) }
        try ensureAllowed(root: root, app: app)
        if request.paths.isEmpty {
            // The folder itself (Hyperfocal's Settings → Open in → Test).
            _ = NSWorkspace.shared.open(URL(fileURLWithPath: root, isDirectory: true))
            Log.shared.write("Open in: showed \(root) in Finder.")
            return
        }
        if !files.ok.isEmpty {
            switch request.action {
            case .reveal:
                NSWorkspace.shared.activateFileViewerSelecting(files.ok)
                Log.shared.write("Open in: showed \(plural(files.ok.count, "photo")) in Finder.")
            case .open:
                if let app = app {
                    let configuration = NSWorkspace.OpenConfiguration()
                    configuration.activates = true
                    configuration.promptsUserIfNeeded = true
                    let count = files.ok.count
                    inHand += 1
                    NSWorkspace.shared.open(files.ok, withApplicationAt: app.url, configuration: configuration) { _, error in
                        onMainRunLoop {
                            if let error = error {
                                Log.shared.write("Open in: \(app.name) didn't open the photos: \(error.localizedDescription)")
                                self.alert("\(app.name) didn’t open the photos", error.localizedDescription)
                            } else {
                                Log.shared.write("Open in: opened \(plural(count, "photo")) in \(app.name).")
                            }
                            self.done()
                        }
                    }
                }
            }
        }
        if !files.missing.isEmpty {
            alert(
                files.missing.count == 1 ? "A photo wasn’t found" : "\(files.missing.count) photos weren’t found",
                "Not in \(root) on this Mac:\n\n\(OpenIn.listed(files.missing))\n\nIs the right share mounted, and the library folder in Hyperfocal’s Settings → Open in right?")
        }
        if !files.refused.isEmpty {
            alert(
                files.refused.count == 1 ? "A file was refused" : "\(files.refused.count) files were refused",
                "Only image files inside the library folder are opened:\n\n\(OpenIn.listed(files.refused))")
        }
    }
}
