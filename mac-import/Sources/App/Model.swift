// The app's state: the chosen card, the preview, the running import and what waits on
// this Mac. Views read it; the work itself (reading, copying, uploading) happens on one
// background queue and reports back on the main thread.

import AppKit
import Network
import SwiftUI

struct FileRow: Identifiable {
    let id: Int
    let item: Item
    var planned: Planned
    var result: ItemResult?
}

enum Phase {
    case empty
    case reading
    case ready
    case importing
    case finished
}

/// One line of the preview: a library folder, Immich, or what stays on the card.
struct Destination: Identifiable {
    enum Kind {
        case folder
        case immich
        case holding
        case card
    }

    let id: String
    var kind: Kind
    var title: String
    /// Files the import will copy or upload here.
    var fresh = 0
    var bytes: Int64 = 0
    /// Files already here (or already rejected, or imported before).
    var existing = 0
    var note = ""
}

struct Overview {
    var destinations: [Destination] = []
    var toLibrary = 0
    var toImmich = 0
    var bytes: Int64 = 0
    var already = 0
    var rejected = 0
    var gone = 0
    var held = 0
    var videos = 0
    var others = 0
    var unchecked = 0
    /// Pictures with nowhere to go: Immich has no address.
    var unsent = 0
    var renamed = 0
    var byFileDate = 0
    var byImportDate = 0

    var work: Int { toLibrary + toImmich }
}

final class Flag {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ v: Bool) {
        lock.lock()
        value = v
        lock.unlock()
    }
}

final class Generation {
    private let lock = NSLock()
    private var value = 0

    var current: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

/// Progress changes ten times a second; it lives apart so only the progress bar redraws.
final class ProgressState: ObservableObject {
    @Published var value: ImportProgress? = nil
    /// Stop was pressed; the file in hand is being finished or dropped.
    @Published var stopping = false
}

final class AppModel: ObservableObject {
    // Set up once
    @Published var settings: Settings {
        didSet { if settings != oldValue { saveSoon() } }
    }
    @Published var immichKey: String {
        didSet { if immichKey != oldValue { saveSoon() } }
    }
    @Published var hyperfocalPassword: String {
        didSet { if hyperfocalPassword != oldValue { saveSoon() } }
    }
    @Published var openOnInsert: Bool
    @Published var tests: [String: String] = [:]
    @Published var testing: Set<String> = []

    // Where photos come from
    @Published var volumes: [CardVolume] = []
    @Published var source: String? = nil

    // The preview and the import
    @Published var phase: Phase = .empty
    @Published var readDone = 0
    @Published var readTotal = 0
    /// What the preview is waiting for once the card is read ("Checking the library…").
    @Published var readNote: String? = nil
    @Published var rows: [FileRow] = []
    @Published var overview = Overview()
    @Published var libraryNote: String? = nil
    @Published var libraryPath: String? = nil
    @Published var summary: ImportSummary? = nil
    @Published var deleted: Int? = nil
    @Published var notDeleted = 0
    @Published var ejected = false
    @Published var problem: String? = nil
    @Published var includeGone = false
    let progress = ProgressState()

    // Waiting on this Mac
    @Published var heldCount = 0
    @Published var delivering = false
    @Published var deliveryNote: String? = nil

    weak var window: NSWindow?
    /// Opens the settings window (set by the app delegate).
    var showSettings: (() -> Void)?
    /// Quit as soon as the import that is being stopped has stopped.
    var quitAfterStop = false

    private let work = DispatchQueue(label: "com.au12.hyperfocal-import.work", qos: .userInitiated)
    private let ledger = Ledger(path: AppPaths.ledger)
    private let stop = Flag()
    private let yieldDelivery = Flag()
    private let generation = Generation()
    private var saveItem: DispatchWorkItem?
    private var savedSecrets: (String, String)
    private var immichInFlight: ImmichClient?
    private var pendingResults: [(Int, ItemResult)] = []
    private let pendingLock = NSLock()
    private var flushScheduled = false
    private let monitor = NWPathMonitor()
    private var networkIsMetered = false
    private var waitForNetworkChange = false
    private var deliveryTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    /// While photos are moving this Mac doesn't go to sleep by itself (closing the lid
    /// still puts it to sleep), and the app isn't slowed down for being in the background.
    private var importActivity: NSObjectProtocol?
    private var deliveryActivity: NSObjectProtocol?
    /// The question about a server that can't be reached, while it is up.
    private var openQuestion: NSAlert?

    init() {
        settings = Settings.load(from: AppPaths.settings)
        // The keychain holds the two secrets; the environment can supply them for a scripted run.
        let environment = ProcessInfo.processInfo.environment
        let key = Keychain.get(Keychain.immichKey) ?? environment["HFIMPORT_IMMICH_KEY"] ?? ""
        let password = Keychain.get(Keychain.hyperfocalPassword) ?? environment["HFIMPORT_HYPERFOCAL_PASSWORD"] ?? ""
        immichKey = key
        hyperfocalPassword = password
        savedSecrets = (key, password)
        openOnInsert = InsertAgent.isInstalled
        heldCount = ledger.held.count
    }

    // MARK: Starting up

    func start(card: String?) {
        Log.shared.write("Hyperfocal Import \(appVersion) started.")
        InsertAgent.refresh()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.refreshVolumes(selectNew: name == NSWorkspace.didMountNotification)
                })
        }
        refreshVolumes(selectNew: false) { [weak self] in
            guard let self = self, self.source == nil else { return }
            if let card = card, isDirectory(card) {
                self.select(card, inserted: true)
            } else if let only = self.volumes.filter({ $0.isCard }).first, self.volumes.filter({ $0.isCard }).count == 1 {
                self.select(only.path, inserted: true)
            }
        }
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.networkIsMetered = path.isExpensive || path.isConstrained
                self.waitForNetworkChange = false
                if path.status == .satisfied {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.deliver(manual: false) }
                }
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        deliveryTimer = Timer.scheduledTimer(withTimeInterval: 900, repeats: true) { [weak self] _ in self?.deliver(manual: false) }
    }

    /// Opens a card handed over by a second launch (the launch agent, or `open --args --card`).
    func open(card: String) {
        guard phase != .importing, isDirectory(card) else { return }
        select(card, inserted: true)
    }

    // MARK: Settings

    private func saveSoon() {
        saveItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveNow() }
        saveItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    func saveNow() {
        saveItem?.cancel()
        saveItem = nil
        do {
            try settings.save(to: AppPaths.settings)
        } catch {
            Log.shared.write("Couldn't save the settings: \(error)")
        }
        if savedSecrets.0 != immichKey {
            if Keychain.set(Keychain.immichKey, immichKey) { savedSecrets.0 = immichKey }
        }
        if savedSecrets.1 != hyperfocalPassword {
            if Keychain.set(Keychain.hyperfocalPassword, hyperfocalPassword) { savedSecrets.1 = hyperfocalPassword }
        }
    }

    func setOpenOnInsert(_ on: Bool) {
        if let why = InsertAgent.set(on) {
            problem = why
        }
        openOnInsert = InsertAgent.isInstalled
    }

    /// Takes a folder the user picked as the library. When it is on a share, the share's
    /// server, name and user are read off the mount, so the app can mount it again later.
    func adoptLibrary(_ path: String) {
        var s = settings
        let clean = path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        s.libraryPath = clean
        if let v = LibraryMount.volume(of: clean), v.type == "smbfs", let from = parseShareSource(v.from) {
            s.server = from.server
            s.share = from.share
            s.user = from.user
            s.folder = clean == v.on ? "" : String(clean.dropFirst(v.on.count + 1))
        } else {
            s.server = ""
            s.share = ""
            s.user = ""
            s.folder = ""
        }
        settings = s
        tests["library"] = nil
        addressNote = nil
        // Finder mounts by the Bonjour name when the server is picked in its sidebar:
        // keep the address instead, which can be many times faster.
        if isBonjourName(s.server) { useServerAddress() }
    }

    /// What became of the last look for the server's address (shown under Server).
    @Published var addressNote: String? = nil

    /// Puts the server's address in place of its Bonjour name: the IPv4 address of the
    /// name's host where the server's SMB port answers first.
    func useServerAddress() {
        let name = settings.server.trimmed
        guard isBonjourName(name) else { return }
        addressNote = "Looking up the address of \(name)…"
        DispatchQueue.global(qos: .userInitiated).async {
            let address = LibraryAddress.forBonjour(name)
            DispatchQueue.main.async {
                guard self.settings.server.trimmed == name else { return }
                if let address = address {
                    self.settings.server = address
                    self.addressNote = "\(name) is at \(address): the share is connected by that address from now on."
                    Log.shared.write("The library's server \(name) is at \(address); using the address.")
                } else {
                    self.addressNote = "The address of \(name) couldn't be found. Enter it in Server (Unraid's web page shows it)."
                }
                self.tests["library"] = nil
            }
        }
    }

    func chooseLibraryFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder that holds your year folders."
        let current = settings.expectedLibraryPath
        panel.directoryURL = URL(fileURLWithPath: current.isEmpty || !isDirectory(current) ? "/Volumes" : current)
        if panel.runModal() == .OK, let url = panel.url {
            adoptLibrary(url.path)
        }
    }

    private func runTest(_ name: String, _ body: @escaping () throws -> String) {
        guard !testing.contains(name) else { return }
        saveNow()
        testing.insert(name)
        tests[name] = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result: String
            do {
                result = "✓ " + (try body())
            } catch {
                result = "✗ \(error)"
            }
            DispatchQueue.main.async {
                self.testing.remove(name)
                self.tests[name] = result
            }
        }
    }

    func testLibrary() {
        let settings = self.settings
        runTest("library") {
            let path = try LibraryMount.ensure(settings, allowUI: true) { Log.shared.write($0) }
            try LibraryMount.checkWritable(path)
            DispatchQueue.main.async { self.libraryPath = path }
            let rate = try measureWriteSpeed(in: path)
            let from = LibraryMount.mountedFrom(path)
            var said = "Connected at \(path), and photos are written there at \(formatRate(Int64(rate), 1))."
            if let advice = writeSpeedAdvice(bytesPerSecond: rate, mountedFrom: from) { said += " " + advice }
            Log.shared.write("Library test: \(said)\(from.map { " (mounted from \($0))" } ?? "")")
            return said
        }
    }

    func testImmich() {
        let url = settings.immichURL
        let key = immichKey
        runTest("immich") {
            guard let client = ImmichClient(url: url, key: key) else { throw ImportError(kind: .immich, message: "That isn't an address.") }
            guard !key.trimmed.isEmpty else { throw ImportError(kind: .immich, message: "Enter an API key.") }
            let version = try client.verifyAccess()
            Log.shared.write("Immich \(version ?? "(version not given)") at \(client.base) answers and accepts the key for uploads.")
            return "Immich\(version.map { " " + $0 } ?? "") answers and accepts the key for uploads."
        }
    }

    func testHyperfocal() {
        let settings = self.settings
        let password = hyperfocalPassword
        runTest("hyperfocal") {
            guard let client = HyperfocalClient(url: settings.hyperfocalURL, password: password) else {
                throw ImportError(kind: .hyperfocal, message: "That isn't an address.")
            }
            // Whether it can check copies where they lie is only known with the library
            // connected (as it is, or connected without asking for anything).
            let looks = settings.checkOnServer && settings.hasLibrary
            let library = looks ? try? LibraryMount.ensure(settings, allowUI: false, quick: true) : nil
            let said = try client.report(checkCopies: looks, library: library, places: settings.placesInHyperfocal).sentence
            Log.shared.write(said)
            return said
        }
    }

    func forgetHistory() {
        do {
            try ledger.forgetImported()
            Log.shared.write("The import history was cleared.")
            if phase == .ready { select(source) }
        } catch {
            problem = "\(error)"
        }
    }

    private func makeImmich() -> ImmichClient? {
        guard !settings.immichURL.trimmed.isEmpty, !immichKey.trimmed.isEmpty else { return nil }
        return ImmichClient(url: settings.immichURL, key: immichKey)
    }

    private func makeHyperfocal() -> HyperfocalClient? {
        guard !settings.hyperfocalURL.trimmed.isEmpty else { return nil }
        return HyperfocalClient(url: settings.hyperfocalURL, password: hyperfocalPassword)
    }

    var holdFolder: String { settings.resolvedHoldFolder(home: AppPaths.home) }

    // MARK: Cards

    func refreshVolumes(selectNew: Bool, then: (() -> Void)? = nil) {
        let before = Set(volumes.map { $0.path })
        let picturesToo = !settings.immichURL.trimmed.isEmpty
        let ledger = self.ledger
        DispatchQueue.global(qos: .userInitiated).async {
            let now = Volumes.list()
            // A card that has just gone in comes forward only when it has photos to import
            // (as with the background item): not for a .dmg, a backup disk or an empty card.
            var arrived: CardVolume? = nil
            if selectNew, let card = now.first(where: { $0.isCard && $0.isPhysical && !before.contains($0.path) }) {
                let contents = cardContents(root: card.path, ledger: ledger, picturesToo: picturesToo, deadline: Date(timeIntervalSinceNow: 20))
                Log.shared.write("Card \(card.name) mounted: \(contents.worthOpening ? "showing it" : "nothing to import on it, so not showing it").")
                if contents.worthOpening { arrived = card }
            }
            DispatchQueue.main.async {
                self.volumes = now
                if let s = self.source, s.hasPrefix("/Volumes/"), !now.contains(where: { $0.path == s }), !isDirectory(s) {
                    // The source was ejected or pulled.
                    if self.phase == .ready || self.phase == .reading {
                        self.select(nil)
                    } else if self.phase == .finished {
                        self.ejected = true
                    }
                }
                if self.phase != .importing, self.phase != .reading, let card = arrived {
                    self.select(card.path, inserted: true)
                    self.bringForward()
                }
                then?()
            }
        }
    }

    func bringForward() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func chooseFolder() {
        guard phase != .importing else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Read"
        panel.message = "Choose a card or a folder of photos to import."
        if panel.runModal() == .OK, let url = panel.url {
            select(url.path)
        }
    }

    var sourceName: String {
        guard let s = source else { return "" }
        return volumes.first { $0.path == s }?.name ?? (s as NSString).lastPathComponent
    }

    var sourceVolume: CardVolume? {
        guard let s = source else { return nil }
        return volumes.first { $0.path == s }
    }

    // MARK: Reading a card

    /// Reads a card (or folder) and works out the preview. `inserted`: it was just put in,
    /// so the import may start by itself when that is turned on.
    func select(_ path: String?, inserted: Bool = false) {
        guard phase != .importing else { return }
        let run = generation.next()
        source = path
        summary = nil
        deleted = nil
        notDeleted = 0
        ejected = false
        problem = nil
        progress.value = nil
        rows = []
        overview = Overview()
        libraryNote = nil
        guard let path = path else {
            phase = .empty
            return
        }
        phase = .reading
        readDone = 0
        readTotal = 0
        readNote = nil
        let settings = self.settings
        let includeGone = self.includeGone
        yieldDelivery.set(true)
        work.async {
            self.yieldDelivery.set(false)
            do {
                var last = 0.0
                let scan = try scanSource(
                    root: path, rules: settings.rules, sidecars: settings.copySidecars,
                    progress: { done, total in
                        let now = monotonicSeconds()
                        guard now - last > 0.1 || done == total else { return }
                        last = now
                        DispatchQueue.main.async {
                            guard run == self.generation.current else { return }
                            self.readDone = done
                            self.readTotal = total
                        }
                    }, isCancelled: { run != self.generation.current })
                var root: String? = nil
                var note: String? = nil
                if !settings.holdAlways {
                    DispatchQueue.main.async {
                        if run == self.generation.current { self.readNote = "Checking the library for photos already there…" }
                    }
                    do {
                        root = try LibraryMount.ensure(settings, allowUI: false, quick: true) { Log.shared.write($0) }
                    } catch {
                        note = "\(error)"
                    }
                }
                let plan = planImport(
                    items: scan.items, libraryRoot: root, rejectFolder: settings.rejectFolder, ledger: self.ledger, includeGone: includeGone,
                    immichSetUp: !settings.immichURL.trimmed.isEmpty)
                var rows: [FileRow] = []
                rows.reserveCapacity(plan.count)
                for (i, item) in scan.items.enumerated() {
                    rows.append(FileRow(id: i, item: item, planned: plan[i], result: nil))
                }
                let overview = AppModel.summarize(rows, holding: settings.holdAlways)
                Log.shared.write("Read \(path): \(scan.items.count) files, \(overview.toLibrary) for the library, \(overview.toImmich) for Immich.")
                DispatchQueue.main.async {
                    guard run == self.generation.current else { return }
                    self.rows = rows
                    self.overview = overview
                    self.libraryNote = note
                    if let root = root { self.libraryPath = root }
                    self.phase = .ready
                    if inserted && settings.autoImport && self.canImport {
                        self.startImport()
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard run == self.generation.current else { return }
                    self.phase = .empty
                    self.source = nil
                    if let e = error as? ImportError, e.kind == .cancelled { return }
                    self.problem = "\(error)"
                }
            }
        }
    }

    func readAgain() {
        if phase == .ready || phase == .finished || phase == .empty { select(source) }
    }

    static func summarize(_ rows: [FileRow], holding: Bool) -> Overview {
        var o = Overview()
        var order: [String] = []
        var byID: [String: Destination] = [:]
        func touch(_ id: String, _ kind: Destination.Kind, _ title: String, _ change: (inout Destination) -> Void) {
            if byID[id] == nil {
                byID[id] = Destination(id: id, kind: kind, title: title)
                order.append(id)
            }
            change(&byID[id]!)
        }
        for row in rows {
            let size = row.item.file.size
            switch row.planned {
            case .copy(let dest), .unchecked(let dest):
                let folder = (dest as NSString).deletingLastPathComponent
                touch("f:" + folder, .folder, folder) {
                    $0.fresh += 1
                    $0.bytes += size
                }
                o.toLibrary += 1
                o.bytes += size
                if case .unchecked = row.planned { o.unchecked += 1 }
                if (dest as NSString).lastPathComponent != row.item.file.name { o.renamed += 1 }
                if !row.item.filed.source.isExif {
                    if row.item.filed.source == .importTime { o.byImportDate += 1 } else { o.byFileDate += 1 }
                }
            case .upload:
                touch("immich", .immich, "Immich") {
                    $0.fresh += 1
                    $0.bytes += size
                }
                o.toImmich += 1
                o.bytes += size
            case .present(let path):
                o.already += 1
                if case .library = row.item.route {
                    let folder = (path as NSString).deletingLastPathComponent
                    touch("f:" + folder, .folder, folder) { $0.existing += 1 }
                } else {
                    touch("immich", .immich, "Immich") { $0.existing += 1 }
                }
            case .rejected(let path):
                o.rejected += 1
                let folder = ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
                touch("f:" + folder, .folder, folder) { $0.existing += 1 }
            case .gone(let path):
                o.gone += 1
                let folder = (path as NSString).deletingLastPathComponent
                touch("f:" + folder, .folder, folder) { $0.existing += 1 }
            case .held:
                o.held += 1
                touch("held", .holding, "Held on this Mac") { $0.existing += 1 }
            case .ignored:
                switch row.item.file.kind {
                case .video: o.videos += 1
                case .picture: o.unsent += 1
                default: o.others += 1
                }
                touch("card", .card, "Stays on the card") { $0.existing += 1 }
            }
        }
        // Folders in order, then Immich, then what waits, then what stays.
        func rank(_ d: Destination) -> Int {
            switch d.kind {
            case .folder: return 0
            case .immich: return 1
            case .holding: return 2
            case .card: return 3
            }
        }
        o.destinations = order.compactMap { byID[$0] }.sorted { a, b in
            rank(a) != rank(b) ? rank(a) < rank(b) : a.title.localizedStandardCompare(b.title) == .orderedAscending
        }
        for i in o.destinations.indices {
            var d = o.destinations[i]
            var parts: [String] = []
            switch d.kind {
            case .folder, .immich:
                if d.fresh > 0 { parts.append("\(d.fresh) new") }
                if d.existing > 0 { parts.append("\(d.existing) already there") }
            case .holding:
                parts.append(plural(d.existing, "photo") + " waiting for the server")
            case .card:
                var kinds: [String] = []
                if o.videos > 0 { kinds.append(plural(o.videos, "video")) }
                if o.unsent > 0 { kinds.append(plural(o.unsent, "picture")) }
                if o.others > 0 { kinds.append(plural(o.others, "other file")) }
                parts.append(kinds.joined(separator: ", "))
            }
            d.note = parts.joined(separator: " · ")
            o.destinations[i] = d
        }
        return o
    }

    // MARK: Importing

    /// Why the import can't start, or nil when it can.
    var blocker: String? {
        if phase != .ready { return "" }
        if overview.work == 0 { return "Nothing new to import." }
        if overview.toLibrary > 0 && !settings.hasLibrary && !settings.holdAlways {
            return "Choose your library in Settings first."
        }
        return nil
    }

    var canImport: Bool { blocker == nil }

    /// Things worth knowing before pressing Import.
    var cautions: [String] {
        var out: [String] = []
        if overview.unsent > 0 {
            out.append("Immich isn't set up, so \(plural(overview.unsent, "picture")) \(overview.unsent == 1 ? "stays" : "stay") on the card. Add its address and an API key in Settings.")
        } else if overview.toImmich > 0 && makeImmich() == nil && !settings.holdAlways {
            out.append("Immich has no API key yet, so \(plural(overview.toImmich, "picture")) can't be sent. Add one in Settings.")
        }
        if let note = libraryNote, overview.toLibrary > 0 {
            out.append("The library wasn't checked for photos already there: \(note) It is connected when you import.")
        }
        if settings.holdAlways && overview.work > 0 {
            out.append("Photos are held on this Mac and sent to the server later (Settings → General).")
        }
        if overview.renamed > 0 {
            out.append("\(plural(overview.renamed, "photo")) share a name with a different photo already in that folder and get a name ending in -2.")
        }
        if overview.byFileDate > 0 {
            out.append("\(plural(overview.byFileDate, "photo")) carry no capture date and are filed by the date of the file.")
        }
        if overview.byImportDate > 0 {
            out.append("\(plural(overview.byImportDate, "photo")) carry no usable date at all and are filed under today.")
        }
        return out
    }

    func startImport() {
        guard phase == .ready, canImport, let source = source else { return }
        saveNow()
        let items = rows.map { $0.item }
        let settings = self.settings
        phase = .importing
        summary = nil
        deleted = nil
        problem = nil
        ejected = false
        stop.set(false)
        progress.stopping = false
        let immich = makeImmich()
        let hyperfocal = makeHyperfocal()
        immichInFlight = immich
        var options = settings.engineOptions(home: AppPaths.home)
        options.includeGone = includeGone
        var hooks = EngineHooks(library: {
            let path = try LibraryMount.ensure(settings, allowUI: true) { Log.shared.write($0) }
            DispatchQueue.main.async { self.libraryPath = path }
            return path
        })
        // The quiet way, for trying again unasked: no password window, no line in the log for each try.
        hooks.probeLibrary = { try LibraryMount.ensure(settings, allowUI: false, quick: true) }
        hooks.log = { Log.shared.write($0) }
        hooks.isCancelled = { self.stop.isSet }
        hooks.progress = { p in DispatchQueue.main.async { self.progress.value = p } }
        hooks.finished = { i, r in self.queueResult(i, r) }
        hooks.slowServer = { rate, left in self.askSlow(rate, left) }
        hooks.unreachable = { what, why, canHold in self.askUnreachable(what, why, canHold) }
        hooks.withdraw = { self.withdrawQuestion() }
        if importActivity == nil {
            importActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Importing photos")
        }
        yieldDelivery.set(true)
        work.async {
            self.yieldDelivery.set(false)
            Log.shared.write(
                "Importing \(source): \(items.count) files, up to \(options.parallelCopies) copies and \(options.parallelUploads) uploads at a time.")
            let engine = ImportEngine(items: items, options: options, ledger: self.ledger, immich: immich, hyperfocal: hyperfocal, hooks: hooks)
            let summary = engine.run()
            let held = self.ledger.held.count
            Log.shared.write(
                "Import finished: \(summary.count(.imported)) imported, \(summary.count(.uploaded)) uploaded, \(summary.count(.present)) already there, \(summary.count(.held)) held, \(summary.count(.failed)) failed\(summary.stopped ? ", stopped" : "")."
            )
            DispatchQueue.main.async { self.finishImport(summary, source: source, held: held) }
        }
    }

    func stopImport() {
        guard phase == .importing else { return }
        stop.set(true)
        progress.stopping = true
        immichInFlight?.http.cancel()
    }

    private func queueResult(_ i: Int, _ r: ItemResult) {
        pendingLock.lock()
        pendingResults.append((i, r))
        let schedule = !flushScheduled
        flushScheduled = true
        pendingLock.unlock()
        if schedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.flushResults() }
        }
    }

    private func flushResults() {
        pendingLock.lock()
        let batch = pendingResults
        pendingResults = []
        flushScheduled = false
        pendingLock.unlock()
        guard !batch.isEmpty else { return }
        var copy = rows
        for (i, r) in batch where i < copy.count {
            copy[i].result = r
        }
        rows = copy
    }

    private func finishImport(_ summary: ImportSummary, source: String, held: Int) {
        flushResults()
        immichInFlight = nil
        if let activity = importActivity {
            ProcessInfo.processInfo.endActivity(activity)
            importActivity = nil
        }
        self.summary = summary
        heldCount = held
        phase = .finished
        progress.value = nil
        progress.stopping = false
        if quitAfterStop {
            NSApp.terminate(nil)
            return
        }
        if summary.count(.held) > 0 && !settings.holdAlways {
            // Held because the server was slow or away: don't push at it again until the network changes.
            waitForNetworkChange = true
        }
        NSApp.requestUserAttention(.informationalRequest)
        NSSound(named: NSSound.Name("Glass"))?.play()
        if settings.askDelete && !summary.deletable.isEmpty && !summary.stopped && sourceVolume?.readOnly != true {
            askDelete(summary, source: source)
        } else {
            ejectIfWanted(summary, source: source)
        }
    }

    // MARK: Questions

    private final class Answer {
        var response = NSApplication.ModalResponse.abort
        var given = false
    }

    /// Shows an alert on the window. Safe from any thread but the main one: it waits for the answer.
    /// `withdrawable`: this is the question withdrawQuestion() takes away.
    private func ask(timeout: Double? = nil, withdrawable: Bool = false, _ configure: @escaping (NSAlert) -> Void) -> NSApplication.ModalResponse {
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            let alert = NSAlert()
            configure(alert)
            self.bringForward()
            if withdrawable { self.openQuestion = alert }
            if let window = self.window, window.isVisible {
                alert.beginSheetModal(for: window) { response in
                    if self.openQuestion === alert { self.openQuestion = nil }
                    answer.response = response
                    answer.given = true
                    done.signal()
                }
                if let timeout = timeout {
                    DispatchQueue.main.asyncAfter(deadline: .now() + timeout) {
                        if !answer.given { window.endSheet(alert.window, returnCode: .abort) }
                    }
                }
            } else {
                answer.response = alert.runModal()
                if self.openQuestion === alert { self.openQuestion = nil }
                answer.given = true
                done.signal()
            }
        }
        done.wait()
        return answer.response
    }

    /// Takes away the question that is up: the server it was about answers again, and
    /// the import has already carried on.
    private func withdrawQuestion() {
        // Through the run loop, not the main queue: a question shown without the window
        // waits for its answer inside a block of that queue, and nothing else queued
        // there would run until it had one.
        RunLoop.main.perform(inModes: [.common]) {
            guard let alert = self.openQuestion else { return }
            self.openQuestion = nil
            if let parent = alert.window.sheetParent {
                parent.endSheet(alert.window, returnCode: .abort)
            } else {
                NSApp.abortModal()
            }
        }
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    private func askSlow(_ rate: Double, _ left: Double) -> Bool {
        // Unanswered for two minutes (nobody at the Mac), the import simply carries on.
        let response = ask(timeout: 120) { alert in
            alert.messageText = "The server is slow"
            alert.informativeText = String(
                format: "Photos are reaching it at %.1f MB per second, so this import has %@ to go.\n\nHold the rest on this Mac instead? They are copied and checked here now, and sent to the server later, when it can be reached.",
                rate / 1e6, formatDuration(left))
            alert.addButton(withTitle: "Hold on This Mac")
            alert.addButton(withTitle: "Keep Going")
        }
        return response == .alertFirstButtonReturn
    }

    private func askUnreachable(_ what: String, _ why: String, _ canHold: Bool) -> UnreachableChoice {
        let response = ask(withdrawable: true) { alert in
            alert.alertStyle = .warning
            alert.messageText = "\(what) can't be reached"
            alert.informativeText = canHold ? "\(why)\n\nYou can hold the photos on this Mac: they are copied and checked here now, and sent on later." : why
            alert.addButton(withTitle: "Try Again")
            if canHold { alert.addButton(withTitle: "Hold on This Mac") }
            alert.addButton(withTitle: "Stop")
        }
        if response == .alertFirstButtonReturn { return .retry }
        if canHold && response == .alertSecondButtonReturn { return .hold }
        return .stop
    }

    private func askDelete(_ summary: ImportSummary, source: String) {
        let name = sourceName
        let count = summary.deletable.count
        let cars = summary.deletableSidecars.count
        var staying: [String] = []
        if overview.videos > 0 { staying.append(plural(overview.videos, "video")) }
        let unverified = summary.results.filter { !$0.verified && $0.outcome != .ignored }.count
        if unverified > 0 { staying.append(plural(unverified, "photo") + " not confirmed on the server") }
        if overview.others > 0 { staying.append(plural(overview.others, "other file")) }
        let alert = NSAlert()
        alert.messageText = "Delete the \(plural(count, "imported photo")) from “\(name)”?"
        alert.informativeText =
            "Only photos that were copied and checked are deleted\(cars > 0 ? ", with the \(plural(cars, "sidecar")) copied with them" : "")."
            + (staying.isEmpty ? "" : " Staying on the card: \(staying.joined(separator: ", ")).")
        // The first button is the default: keeping is what Return does.
        alert.addButton(withTitle: "Keep on Card")
        let delete = alert.addButton(withTitle: "Delete from Card")
        delete.hasDestructiveAction = true
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertSecondButtonReturn else {
                self.ejectIfWanted(summary, source: source)
                return
            }
            // Ahead of any delivery of held photos that is under way.
            self.yieldDelivery.set(true)
            self.work.async {
                self.yieldDelivery.set(false)
                let result = deleteFromCard(summary.deletable)
                let carsGone = deleteFromCard(summary.deletableSidecars)
                Log.shared.write(
                    "Deleted \(result.deleted) imported photos\(carsGone.deleted > 0 ? " and \(plural(carsGone.deleted, "sidecar"))" : "") from \(source)."
                        + (result.failed.isEmpty ? "" : " Not deleted: " + result.failed.map { "\($0.name) (\($0.why))" }.joined(separator: ", ")))
                DispatchQueue.main.async {
                    self.deleted = result.deleted
                    self.notDeleted = result.failed.count
                    self.ejectIfWanted(summary, source: source)
                }
            }
        }
        bringForward()
        if let window = window, window.isVisible {
            alert.beginSheetModal(for: window, completionHandler: finish)
        } else {
            finish(alert.runModal())
        }
    }

    /// Asks again later (the Delete button on the summary).
    func offerDelete() {
        guard phase == .finished, deleted == nil, let summary = summary, let source = source, !summary.deletable.isEmpty else { return }
        askDelete(summary, source: source)
    }

    private func ejectIfWanted(_ summary: ImportSummary, source: String) {
        guard settings.ejectWhenDone, !summary.stopped, summary.count(.failed) == 0, volumes.contains(where: { $0.path == source }) else { return }
        eject()
    }

    func eject() {
        guard let source = source, phase != .importing, volumes.contains(where: { $0.path == source }) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try Volumes.eject(source)
                Log.shared.write("Ejected \(source).")
                DispatchQueue.main.async {
                    self.ejected = true
                    self.refreshVolumes(selectNew: false)
                }
            } catch {
                DispatchQueue.main.async { self.problem = "The card couldn't be ejected: \(error.localizedDescription)" }
            }
        }
    }

    func done() {
        guard phase == .finished else { return }
        if let s = source, isDirectory(s) {
            select(s)
        } else {
            select(nil)
        }
    }

    // MARK: Delivering what is held

    /// Sends held photos to the server. Not `manual`: it stays quiet when the server isn't
    /// there, and waits when the network is metered or was just found slow.
    func deliver(manual: Bool) {
        guard phase != .importing, phase != .reading, !delivering else { return }
        heldCount = ledger.held.count
        guard heldCount > 0 else {
            deliveryNote = nil
            return
        }
        if !manual && (networkIsMetered || waitForNetworkChange) { return }
        if manual { waitForNetworkChange = false }
        delivering = true
        deliveryNote = "Reaching the server…"
        if deliveryActivity == nil {
            deliveryActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Delivering held photos")
        }
        let settings = self.settings
        let immich = makeImmich()
        let hyperfocal = makeHyperfocal()
        var options = settings.engineOptions(home: AppPaths.home)
        options.holdAlways = false
        options.offerHold = false
        // A delivery that can't reach the server stops there and tries again another time.
        options.recheckSeconds = 0
        var unreachable: String? = nil
        var hooks = EngineHooks(library: { try LibraryMount.ensure(settings, allowUI: manual) { Log.shared.write($0) } })
        hooks.log = { Log.shared.write($0) }
        hooks.isCancelled = { self.yieldDelivery.isSet }
        hooks.progress = { p in
            DispatchQueue.main.async { if self.delivering { self.deliveryNote = "Delivering \(p.index) of \(p.count)…" } }
        }
        hooks.unreachable = { what, why, _ in
            unreachable = "\(what) can't be reached: \(why)"
            return .stop
        }
        work.async {
            let items = deliveryItems(ledger: self.ledger, sidecars: settings.copySidecars) { Log.shared.write($0) }
            Log.shared.write("Delivering \(items.count) held photos.")
            let summary = ImportEngine(items: items, options: options, ledger: self.ledger, immich: immich, hyperfocal: hyperfocal, hooks: hooks).run()
            let left = self.ledger.held.count
            let sent = summary.count(.imported) + summary.count(.uploaded) + summary.count(.present)
            Log.shared.write("Delivery: \(sent) delivered, \(left) still held\(unreachable.map { " (\($0))" } ?? "").")
            DispatchQueue.main.async {
                self.delivering = false
                if let activity = self.deliveryActivity {
                    ProcessInfo.processInfo.endActivity(activity)
                    self.deliveryActivity = nil
                }
                self.heldCount = left
                if left == 0 {
                    self.deliveryNote = sent > 0 ? "\(plural(sent, "held photo")) delivered." : nil
                } else if let unreachable = unreachable {
                    self.deliveryNote = manual ? unreachable : nil
                } else if let first = summary.failures.first {
                    self.deliveryNote = "\(first.name): \(first.why)"
                } else {
                    self.deliveryNote = nil
                }
            }
        }
    }

    func revealHeld() {
        let folder = holdFolder
        if isDirectory(folder) {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
        }
    }

    func revealLibrary(_ folder: String? = nil) {
        guard let root = libraryPath else { return }
        let path = folder.map { joinPath(root, $0) } ?? root
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: isDirectory(path) ? path : root)
    }

    func openLog() {
        Log.shared.flush()
        if fileExists(AppPaths.log) {
            NSWorkspace.shared.open(URL(fileURLWithPath: AppPaths.log))
        }
    }

    var isBusy: Bool { phase == .importing || delivering }
}
