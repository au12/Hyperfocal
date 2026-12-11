// Runs an import: RAW files into the library (or onto this Mac when the server is
// being held), pictures to Immich, then a nudge to Hyperfocal. One file at a time, on
// whatever thread calls run(); the app calls it off the main thread.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum Outcome: String, Codable {
    /// Copied to the library and verified.
    case imported
    /// Uploaded to Immich.
    case uploaded
    /// Already in the library, or already in Immich.
    case present
    /// Already imported, and since rejected in Hyperfocal.
    case rejected
    /// Imported before and no longer where it was put: left alone.
    case gone
    /// Verified on this Mac, waiting for the server.
    case held
    /// A video or another kind of file: left on the card.
    case ignored
    case failed
    /// Not reached, because the import was stopped.
    case skipped
}

struct ItemResult: Equatable {
    var outcome: Outcome
    /// Where it is (a path inside the library, "Immich", a path on this Mac), or what went wrong.
    var detail: String
    /// Proven to be where it belongs, so it may be deleted from the card.
    var verified: Bool
}

struct ImportProgress {
    /// "Copying", "Checking the copy of", "Uploading", "Holding".
    var activity: String
    var name: String
    /// Position among the files that have work to do, from 1 (0 of 0 before that is known).
    var index: Int
    var count: Int
    var fraction: Double
    var bytesPerSecond: Double?
    var secondsLeft: Double?
    var holding: Bool
}

enum UnreachableChoice {
    case hold
    case retry
    case stop
}

struct EngineHooks {
    /// Makes sure the library is there (mounting its share if need be) and returns its folder.
    var library: () throws -> String
    var progress: (ImportProgress) -> Void = { _ in }
    var finished: (_ index: Int, _ result: ItemResult) -> Void = { _, _ in }
    var log: (String) -> Void = { _ in }
    /// The server is slow. True: hold the rest of this import on this Mac.
    var slowServer: (_ bytesPerSecond: Double, _ secondsLeft: Double) -> Bool = { _, _ in false }
    /// The library or Immich can't be reached.
    var unreachable: (_ what: String, _ why: String, _ canHold: Bool) -> UnreachableChoice = { _, _, _ in .stop }
    var isCancelled: () -> Bool = { false }

    init(library: @escaping () throws -> String) {
        self.library = library
    }
}

struct EngineOptions {
    var rejectFolder = "_Rejected"
    /// Where photos wait when the server is being held.
    var holdFolder: String
    var holdAlways = false
    /// Whether holding may be offered when the server is slow or unreachable.
    var offerHold = true
    /// Import again what was imported before and is no longer where it was put.
    var includeGone = false
    /// Whether pictures are meant to go to Immich at all. False (no Immich address set):
    /// they are left on the card instead of counting as failures.
    var immichExpected = true
    /// Below this the server counts as slow…
    var slowBytesPerSecond = 5_000_000.0
    /// …once this much time has gone into talking to it…
    var slowAfterSeconds = 15.0
    /// …and this much of the import would still be left.
    var slowMinSecondsLeft = 300.0
    var zone = TimeZone.current

    init(holdFolder: String) {
        self.holdFolder = holdFolder
    }
}

struct ImportSummary {
    var results: [ItemResult]
    var counts: [Outcome: Int]
    /// Card files proven to be where they belong.
    var deletable: [SourceFile]
    var failures: [(name: String, why: String)]
    /// Library folders that got new photos, with how many.
    var folders: [(folder: String, count: Int)]
    var bytes: Int64
    var seconds: Double
    var stopped: Bool
    /// Why Hyperfocal wasn't told (nil when it was, or isn't set up, or had nothing to hear).
    var rescanProblem: String?
    var rescanAsked: Bool
    /// Why the import stopped early, when a server couldn't be reached.
    var problem: String?

    func count(_ o: Outcome) -> Int { counts[o] ?? 0 }
}

/// Speed over a recent stretch, from running totals.
private struct SpeedWindow {
    private var samples: [(t: Double, v: Double)] = []
    let span: Double
    let minimum: Double

    init(span: Double, minimum: Double) {
        self.span = span
        self.minimum = minimum
    }

    mutating func add(_ t: Double, _ total: Double) {
        samples.append((t, total))
        while samples.count > 2, let first = samples.first, t - first.t > span { samples.removeFirst() }
    }

    var rate: Double? {
        guard let a = samples.first, let b = samples.last, b.t - a.t >= max(minimum, 1e-6) else { return nil }
        return (b.v - a.v) / (b.t - a.t)
    }
}

final class ImportEngine {
    private let items: [Item]
    private var options: EngineOptions
    private let ledger: Ledger
    private let immich: ImmichClient?
    private let hyperfocal: HyperfocalClient?
    private let hooks: EngineHooks

    private var results: [ItemResult?]
    private var holding: Bool
    private var stopped = false
    private var stopReason: String?
    private var root: String?
    private var rootDevice: UInt64?
    private var index: LibraryIndex?

    // Progress: each file has an amount of work (bytes to move: a library copy is written
    // and read back, so twice its size; an upload once).
    private var work: [Int64]
    private var workTotal: Int64 = 0
    private var workDone: Int64 = 0
    private var currentWork: Int64 = 0
    private var currentPlanned: Int64 = 0
    private var position = 0
    private var workCount = 0
    private var lastEmit = 0.0
    private var transferred: Int64 = 0
    private var displaySpeed = SpeedWindow(span: 20, minimum: 2)
    private var workSpeed = SpeedWindow(span: 45, minimum: 4)

    // The server's own speed: bytes against the time spent writing to it and reading back.
    private var serverBytes: Int64 = 0
    private var serverSeconds = 0.0
    private var serverSpeed: SpeedWindow
    private var askedSlow = false

    private var newFolders: [String: Int] = [:]

    init(items: [Item], options: EngineOptions, ledger: Ledger, immich: ImmichClient?, hyperfocal: HyperfocalClient?, hooks: EngineHooks) {
        self.items = items
        self.options = options
        self.ledger = ledger
        self.immich = immich
        self.hyperfocal = hyperfocal
        self.hooks = hooks
        self.results = Array(repeating: nil, count: items.count)
        self.work = Array(repeating: 0, count: items.count)
        self.holding = options.holdAlways
        self.serverSpeed = SpeedWindow(span: max(options.slowAfterSeconds * 2, 30), minimum: options.slowAfterSeconds)
    }

    private var cancelled: Bool { stopped || hooks.isCancelled() }

    // MARK: Run

    func run() -> ImportSummary {
        let began = monotonicSeconds()
        let raws = items.indices.filter { if case .library = items[$0].route { return true } else { return false } }
        let pictures = items.indices.filter { items[$0].route == .immich }
        for i in items.indices where items[i].route == .ignored {
            finish(i, ItemResult(outcome: .ignored, detail: "left on the card", verified: false))
        }

        if !raws.isEmpty && !holding {
            _ = acquireLibrary()
        }
        estimateWork(raws: raws, pictures: pictures)

        if !raws.isEmpty && !cancelled {
            if let problem = spaceProblem(raws) {
                for i in raws { finish(i, ItemResult(outcome: .failed, detail: problem, verified: false)) }
            } else {
                for i in raws {
                    if cancelled { break }
                    begin(i)
                    finish(i, importRAW(i))
                }
            }
        }
        if !pictures.isEmpty && !cancelled {
            importPictures(pictures)
        }
        for i in items.indices where results[i] == nil {
            finish(i, ItemResult(outcome: .skipped, detail: "not reached: the import was stopped", verified: false))
        }

        hooks.progress(
            ImportProgress(
                activity: "Finishing", name: "", index: max(workCount, 1), count: max(workCount, 1), fraction: 1, bytesPerSecond: nil, secondsLeft: nil,
                holding: holding))

        var rescanProblem: String? = nil
        var rescanAsked = false
        if let hf = hyperfocal, !newFolders.isEmpty {
            do {
                try hf.requestRescan()
                rescanAsked = true
                hooks.log("Hyperfocal was asked to look for the new photos.")
            } catch {
                rescanProblem = "\(error)"
                hooks.log("Hyperfocal wasn't told about the new photos: \(error)")
            }
        }

        let final = results.map { $0 ?? ItemResult(outcome: .skipped, detail: "", verified: false) }
        var counts: [Outcome: Int] = [:]
        var deletable: [SourceFile] = []
        var failures: [(name: String, why: String)] = []
        for (i, r) in final.enumerated() {
            counts[r.outcome, default: 0] += 1
            if r.verified && items[i].held == nil { deletable.append(items[i].file) }
            if r.outcome == .failed { failures.append((items[i].file.name, r.detail)) }
        }
        return ImportSummary(
            results: final, counts: counts, deletable: deletable, failures: failures,
            folders: newFolders.sorted { $0.key < $1.key }.map { (folder: $0.key, count: $0.value) }, bytes: transferred,
            seconds: monotonicSeconds() - began, stopped: cancelled, rescanProblem: rescanProblem, rescanAsked: rescanAsked, problem: stopReason)
    }

    // MARK: Bookkeeping

    private func finish(_ i: Int, _ r: ItemResult) {
        results[i] = r
        workDone += work[i]
        currentWork = 0
        currentPlanned = 0
        switch r.outcome {
        case .ignored: break
        case .failed: hooks.log("FAILED \(items[i].file.rel): \(r.detail)")
        default: hooks.log("\(r.outcome.rawValue) \(items[i].file.rel) -> \(r.detail)\(r.verified ? " (verified)" : "")")
        }
        hooks.finished(i, r)
    }

    private func begin(_ i: Int) {
        currentWork = 0
        currentPlanned = work[i]
        if work[i] > 0 { position += 1 }
    }

    private func emit(_ activity: String, _ item: Item, force: Bool = false) {
        let now = monotonicSeconds()
        guard force || now - lastEmit >= 0.1 else { return }
        lastEmit = now
        let done = workDone + min(currentWork, max(currentPlanned, 0))
        displaySpeed.add(now, Double(transferred))
        workSpeed.add(now, Double(done))
        var left: Double? = nil
        if let rate = workSpeed.rate, rate > 1 { left = Double(max(workTotal - done, 0)) / rate }
        hooks.progress(
            ImportProgress(
                activity: activity, name: item.file.name, index: max(position, 1), count: max(workCount, 1),
                fraction: workTotal > 0 ? min(1, Double(done) / Double(workTotal)) : 1, bytesPerSecond: displaySpeed.rate, secondsLeft: left,
                holding: holding))
    }

    /// Works out how much there is to do, so the progress bar and the time left mean something.
    private func estimateWork(raws: [Int], pictures: [Int]) {
        for i in raws {
            let item = items[i]
            guard case .library(let folder) = item.route else { continue }
            if holding || index == nil {
                let known = item.held == nil ? ledger.record(kind: LedgerRecord.library, key: item.key) : nil
                work[i] = known == nil ? item.file.size * 2 : 0
            } else if let index = index {
                if case .new = index.standing(of: item, folder: folder, ledger: ledger, includeGone: options.includeGone) {
                    work[i] = item.file.size * 2
                }
            }
        }
        // The estimate read the folders as they are; start the import itself with a fresh look.
        if let root = root { index = LibraryIndex(root: root, rejectFolder: options.rejectFolder) }
        for i in pictures {
            let item = items[i]
            let known = item.held == nil ? ledger.record(kind: LedgerRecord.immich, key: item.key) : nil
            if known != nil { continue }
            // Held: copied and read back on this Mac. Uploaded: sent once. No Immich set up: nothing to do.
            if immich == nil && !options.immichExpected { continue }
            work[i] = holding ? item.file.size * 2 : (immich == nil ? 0 : item.file.size)
        }
        workTotal = work.reduce(0, +)
        workCount = work.filter { $0 > 0 }.count
    }

    private func spaceProblem(_ raws: [Int]) -> String? {
        let needed = raws.reduce(Int64(0)) { $0 + work[$1] / 2 }
        guard needed > 0 else { return nil }
        let target: String
        let what: String
        if holding {
            do { try makeDirectories(options.holdFolder) } catch { return "\(error)" }
            target = options.holdFolder
            what = "on this Mac"
        } else if let root = root {
            target = root
            what = "in the library"
        } else {
            return nil
        }
        guard let free = freeSpace(at: target) else { return nil }
        if free < needed + 64_000_000 {
            return "Not enough room \(what): \(formatBytes(needed)) to copy, \(formatBytes(free)) free."
        }
        return nil
    }

    // MARK: Reaching the servers

    /// Gets the library folder, asking what to do when it can't be reached. False: stop.
    private func acquireLibrary() -> Bool {
        hooks.progress(
            ImportProgress(activity: "Connecting to the library", name: "", index: 0, count: 0, fraction: 0, bytesPerSecond: nil, secondsLeft: nil, holding: false))
        do {
            try connectLibrary()
            hooks.log("Library: \(root ?? "")")
            return true
        } catch {
            hooks.log("The library can't be reached: \(error)")
            return ask("The library", "\(error)", canHold: options.offerHold) { try self.connectLibrary() }
        }
    }

    /// Asks for the library (mounting its share if need be) and notes which device it is
    /// on, so a share that later drops is noticed before anything is written.
    private func connectLibrary() throws {
        let r = try hooks.library()
        guard isDirectory(r), let device = deviceID(r) else {
            throw ImportError(kind: .destination, message: "The library folder \(r) isn't there.", code: ENOENT)
        }
        root = r
        rootDevice = device
        index = LibraryIndex(root: r, rejectFolder: options.rejectFolder)
    }

    /// Before each copy: the library must still be the folder, on the device, it was.
    private func checkLibrary() throws {
        guard let root = root, isDirectory(root), let device = deviceID(root) else {
            throw ImportError(kind: .destination, message: "The library is no longer there.", code: ENOENT)
        }
        if let was = rootDevice, was != device {
            throw ImportError(kind: .destination, message: "The library's share is no longer mounted at \(root).", code: ENXIO)
        }
    }

    /// Asks what to do about a server that can't be reached. True: carry on (holding, or
    /// connected again). False: stop.
    private func ask(_ what: String, _ why: String, canHold: Bool, reconnect: () throws -> Void) -> Bool {
        var reason = why
        while true {
            if cancelled { return false }
            switch hooks.unreachable(what, reason, canHold) {
            case .hold:
                guard canHold else { continue }
                holding = true
                hooks.log("Holding on this Mac: \(what.lowercased()) can't be reached.")
                return true
            case .retry:
                do {
                    try reconnect()
                    return true
                } catch {
                    reason = "\(error)"
                }
            case .stop:
                stopped = true
                stopReason = "\(what) couldn't be reached: \(reason)"
                return false
            }
        }
    }

    private func noteServer(_ bytes: Int, _ seconds: Double) {
        serverBytes += Int64(bytes)
        serverSeconds += seconds
        serverSpeed.add(serverSeconds, Double(serverBytes))
    }

    /// The server's speed and the time left, when it is slow enough to offer holding.
    private func slowOffer() -> (rate: Double, left: Double)? {
        guard options.offerHold, !askedSlow, !holding, serverBytes >= 8_000_000, let rate = serverSpeed.rate, rate < options.slowBytesPerSecond
        else { return nil }
        let done = workDone + min(currentWork, currentPlanned)
        let overall = workSpeed.rate ?? rate
        let left = Double(max(workTotal - done, 0)) / max(overall, 1)
        return left > options.slowMinSecondsLeft ? (rate, left) : nil
    }

    private func serverTick(_ item: Item) -> CopyTick {
        return { bytes, phase, seconds in
            if self.cancelled { throw ImportError(kind: .cancelled, message: "Stopped.") }
            switch phase {
            case .read:
                return
            case .write:
                self.noteServer(bytes, seconds)
                self.transferred += Int64(bytes)
                self.currentWork += Int64(bytes)
            case .verify:
                self.noteServer(bytes, seconds)
                self.currentWork += Int64(bytes)
            }
            self.emit(phase == .verify ? "Checking the copy of" : "Copying", item)
            if item.held == nil, let offer = self.slowOffer() {
                self.askedSlow = true
                self.hooks.log(String(format: "The server is slow: %.1f MB/s, %@ left.", offer.rate / 1e6, formatDuration(offer.left)))
                if self.hooks.slowServer(offer.rate, offer.left) {
                    throw ImportError(kind: .switchToHold, message: "Holding the rest on this Mac.")
                }
            }
        }
    }

    private func localTick(_ item: Item) -> CopyTick {
        return { bytes, phase, _ in
            if self.cancelled { throw ImportError(kind: .cancelled, message: "Stopped.") }
            if phase == .read { return }
            if phase == .write { self.transferred += Int64(bytes) }
            self.currentWork += Int64(bytes)
            self.emit("Holding", item)
        }
    }

    // MARK: RAW files

    private func sourceStat(_ f: SourceFile) -> FileStat {
        FileStat(size: f.size, isDirectory: false, isFile: true, isLink: false, modified: f.modified, created: f.created, mtimeNanos: f.mtimeNanos)
    }

    private func record(_ item: Item, kind: String, state: String) -> LedgerRecord {
        LedgerRecord(
            key: item.key, kind: kind, state: state, name: item.file.name, size: item.file.size, dest: nil, hold: nil, sha256: nil, sha1: nil,
            asset: nil, at: Date().timeIntervalSince1970, filed: item.filed.time.exif, filedBy: item.filed.source.rawValue,
            modified: item.file.modified.timeIntervalSince1970)
    }

    private func failed(_ why: String) -> ItemResult { ItemResult(outcome: .failed, detail: why, verified: false) }
    private var skipped: ItemResult { ItemResult(outcome: .skipped, detail: "not reached: the import was stopped", verified: false) }

    private func importRAW(_ i: Int) -> ItemResult {
        let item = items[i]
        guard case .library(let folder) = item.route else { return failed("not a library file") }
        var verifyRetried = false
        var connectionRetried = false
        while true {
            if cancelled { return skipped }
            if holding { return hold(item, kind: LedgerRecord.library, folder: folder) }
            guard let index = index, let root = root else { return failed("The library isn't available.") }
            switch index.standing(of: item, folder: folder, ledger: ledger, includeGone: options.includeGone) {
            case .present(let path, let known):
                if item.held != nil { return settleDeliveredDuplicate(item, at: path) }
                return ItemResult(outcome: .present, detail: path, verified: known)
            case .rejected(let path, let known):
                return ItemResult(outcome: .rejected, detail: path, verified: known)
            case .gone(let path):
                return ItemResult(outcome: .gone, detail: path, verified: false)
            case .held(let path):
                return ItemResult(outcome: .held, detail: path, verified: false)
            case .new(let name):
                do {
                    currentWork = 0
                    try checkLibrary()
                    let dir = joinPath(root, folder)
                    try makeDirectories(dir, inside: root)
                    emit("Copying", item, force: true)
                    let copy = try copyVerified(source: item.file.path, sourceStat: sourceStat(item.file), toDirectory: dir, name: name, tick: serverTick(item))
                    index.noteAdded(folder: folder, name: name)
                    let dest = joinPath(folder, name)
                    var r = record(item, kind: LedgerRecord.library, state: LedgerRecord.imported)
                    r.dest = dest
                    r.sha256 = copy.sha256
                    try ledger.put(r)
                    if item.held != nil { removeHeldCopy(item) }
                    newFolders[folder, default: 0] += 1
                    return ItemResult(outcome: .imported, detail: dest, verified: true)
                } catch let e as ImportError {
                    switch e.kind {
                    case .cancelled:
                        return skipped
                    case .switchToHold:
                        holding = true
                        continue
                    case .verify where !verifyRetried:
                        verifyRetried = true
                        hooks.log("\(e.message) Copying it again.")
                        continue
                    case .destination where e.looksLikeLostConnection:
                        hooks.log("Trouble writing \(name): \(e.message)")
                        do {
                            try connectLibrary()
                            if connectionRetried { return failed(e.message) }
                            connectionRetried = true
                            continue
                        } catch {
                            let carryOn = ask("The library", "\(error)", canHold: options.offerHold && item.held == nil) { try self.connectLibrary() }
                            if carryOn { continue }
                            return skipped
                        }
                    default:
                        return failed(e.message)
                    }
                } catch {
                    return failed("\(error)")
                }
            }
        }
    }

    /// A held photo whose file is already in the library: it is settled only when the
    /// library's file is proven to be the same, bit for bit.
    private func settleDeliveredDuplicate(_ item: Item, at path: String) -> ItemResult {
        guard let root = root, let want = item.held?.sha256 else { return failed("The held copy has no checksum to compare.") }
        do {
            let there = try hashFile(joinPath(root, path), kind: .destination)
            guard there.sha256 == want else {
                return failed("A different file named \((path as NSString).lastPathComponent) is in the library; the held copy stays on this Mac.")
            }
            var r = record(item, kind: LedgerRecord.library, state: LedgerRecord.imported)
            r.dest = path
            r.sha256 = want
            try ledger.put(r)
            removeHeldCopy(item)
            return ItemResult(outcome: .present, detail: path, verified: true)
        } catch {
            return failed("\(error)")
        }
    }

    // MARK: Holding on this Mac

    /// Copies a photo to the holding folder (verified like any copy) and notes that it is waiting.
    private func hold(_ item: Item, kind: String, folder: String) -> ItemResult {
        if let r = ledger.record(kind: kind, key: item.key) {
            if r.state == LedgerRecord.held, let path = r.hold, fileExists(path) {
                return ItemResult(outcome: .held, detail: path, verified: false)
            }
            if r.state == LedgerRecord.imported && !options.includeGone {
                return ItemResult(outcome: .present, detail: r.dest ?? "Immich", verified: false)
            }
        }
        let dir = joinPath(options.holdFolder, folder)
        do {
            try makeDirectories(dir)
            var r = record(item, kind: kind, state: LedgerRecord.held)
            if kind == LedgerRecord.library { r.dest = joinPath(folder, item.file.name) }
            let (stem, ext) = splitName(item.file.name)
            for n in 1..<10_000 {
                let name = n == 1 ? item.file.name : (ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)")
                let path = joinPath(dir, name)
                if let st = fileStat(path) {
                    // Already held (an import that was stopped before it was written down)?
                    guard st.isFile, st.size == item.file.size, sameHeadAndTail(item.file.path, path, size: st.size) else { continue }
                    r.hold = path
                    r.sha256 = try hashFile(path, kind: .destination).sha256
                    try ledger.put(r)
                    return ItemResult(outcome: .held, detail: path, verified: false)
                }
                currentWork = 0
                emit("Holding", item, force: true)
                let copy = try copyVerified(source: item.file.path, sourceStat: sourceStat(item.file), toDirectory: dir, name: name, tick: localTick(item))
                r.hold = copy.path
                r.sha256 = copy.sha256
                try ledger.put(r)
                return ItemResult(outcome: .held, detail: copy.path, verified: false)
            }
            return failed("Couldn't find a free name in \(dir).")
        } catch let e as ImportError {
            return e.kind == .cancelled ? skipped : failed(e.message)
        } catch {
            return failed("\(error)")
        }
    }

    /// Removes a delivered photo's copy from the holding folder, and the folders that leaves empty.
    private func removeHeldCopy(_ item: Item) {
        unlink(item.file.path)
        var dir = (item.file.path as NSString).deletingLastPathComponent
        let stop = options.holdFolder
        while dir.count > stop.count, dir.hasPrefix(stop), (listDirectory(dir) ?? ["x"]).filter({ $0 != ".DS_Store" }).isEmpty {
            unlink(joinPath(dir, ".DS_Store"))
            if rmdir(dir) != 0 { break }
            dir = (dir as NSString).deletingLastPathComponent
        }
    }

    // MARK: Pictures to Immich

    private func importPictures(_ indices: [Int]) {
        guard let immich = immich else {
            for i in indices {
                if !options.immichExpected && items[i].held == nil {
                    finish(i, ItemResult(outcome: .ignored, detail: "left on the card: Immich isn't set up", verified: false))
                } else if holding {
                    begin(i)
                    finish(i, hold(items[i], kind: LedgerRecord.immich, folder: "Immich"))
                } else {
                    finish(i, failed("Immich isn't set up: add its address and an API key in Settings."))
                }
            }
            return
        }
        var unconfirmed: [(index: Int, sha1: String, asset: String)] = []
        var refused: String? = nil

        func confirm() {
            guard !unconfirmed.isEmpty else { return }
            let batch = unconfirmed
            unconfirmed = []
            do {
                let found = try immich.check(batch.map { (id: String($0.index), sha1: $0.sha1) })
                for u in batch {
                    let item = items[u.index]
                    if found[String(u.index)]?.exists == true {
                        var r = record(item, kind: LedgerRecord.immich, state: LedgerRecord.imported)
                        r.sha1 = u.sha1
                        r.asset = u.asset
                        do {
                            try ledger.put(r)
                            if item.held != nil { removeHeldCopy(item) }
                            finish(u.index, ItemResult(outcome: .uploaded, detail: "Immich", verified: true))
                        } catch {
                            finish(u.index, failed("\(error)"))
                        }
                    } else {
                        finish(u.index, failed("Immich took the upload but doesn't list the file; it will be sent again next time."))
                    }
                }
            } catch {
                for u in batch {
                    finish(u.index, ItemResult(outcome: .uploaded, detail: "Immich (not confirmed: \(error))", verified: false))
                }
            }
        }

        for i in indices {
            if cancelled { break }
            let item = items[i]
            begin(i)
            if item.held == nil, let r = ledger.record(kind: LedgerRecord.immich, key: item.key) {
                if r.state == LedgerRecord.imported && !options.includeGone {
                    finish(i, ItemResult(outcome: .present, detail: "Immich", verified: true))
                    continue
                }
                if r.state == LedgerRecord.held, let path = r.hold, fileExists(path) {
                    finish(i, ItemResult(outcome: .held, detail: path, verified: false))
                    continue
                }
            }
            if let refused = refused {
                finish(i, failed(refused))
                continue
            }
            var done = false
            while !done && !cancelled {
                if holding {
                    finish(i, hold(item, kind: LedgerRecord.immich, folder: "Immich"))
                    break
                }
                do {
                    emit("Uploading", item, force: true)
                    let (data, sha1) = try readWhole(item.file.path)
                    if let before = fileStat(item.file.path), before.size != item.file.size || before.mtimeNanos != item.file.mtimeNanos {
                        throw ImportError(kind: .source, message: "\(item.file.name) changed on the card since it was read.")
                    }
                    let check = try immich.check([(id: "x", sha1: sha1)])["x"]
                    if let c = check, c.exists {
                        var r = record(item, kind: LedgerRecord.immich, state: LedgerRecord.imported)
                        r.sha1 = sha1
                        r.asset = c.asset
                        try ledger.put(r)
                        if item.held != nil { removeHeldCopy(item) }
                        // (In Immich's trash it still counts: Immich would refuse it as a duplicate, and trashing it there was the user's call.)
                        finish(i, ItemResult(outcome: .present, detail: c.trashed ? "Immich (in its trash)" : "Immich", verified: true))
                    } else if let c = check, c.unsupported {
                        finish(i, failed("Immich doesn't take this kind of file."))
                    } else {
                        let t0 = monotonicSeconds()
                        let up = try immich.upload(
                            name: item.file.name, data: data, sha1: sha1, created: date(item.filed.time, in: options.zone), modified: item.file.modified)
                        noteServer(data.count, monotonicSeconds() - t0)
                        transferred += Int64(data.count)
                        currentWork = Int64(data.count)
                        emit("Uploading", item, force: true)
                        // Counted now; reported once Immich confirms it holds the file.
                        workDone += work[i]
                        work[i] = 0
                        currentWork = 0
                        unconfirmed.append((i, sha1, up.asset))
                        if unconfirmed.count >= 40 { confirm() }
                        if item.held == nil, let offer = slowOffer() {
                            askedSlow = true
                            hooks.log(String(format: "Immich is slow: %.1f MB/s, %@ left.", offer.rate / 1e6, formatDuration(offer.left)))
                            if hooks.slowServer(offer.rate, offer.left) { holding = true }
                        }
                    }
                    done = true
                } catch let e as ImportError {
                    if e.kind == .cancelled { break }
                    if e.kind == .immich && e.code == -1 {
                        hooks.log(e.message)
                        let carryOn = ask("Immich", e.message, canHold: options.offerHold && item.held == nil) { try immich.ping() }
                        if !carryOn { break }
                    } else if e.kind == .immich && (e.code == 401 || e.code == 403) {
                        refused = e.message
                        finish(i, failed(e.message))
                        done = true
                    } else {
                        finish(i, failed(e.message))
                        done = true
                    }
                } catch {
                    finish(i, failed("\(error)"))
                    done = true
                }
            }
        }
        confirm()
    }
}

// MARK: Delivering what was held

/// The photos held on this Mac, as items an engine can deliver. A held copy that has
/// disappeared is dropped from the history, so its card would import afresh.
func deliveryItems(ledger: Ledger, zone: TimeZone = .current, log: (String) -> Void = { _ in }) -> [Item] {
    var out: [Item] = []
    for r in ledger.held {
        guard let path = r.hold, let st = fileStat(path), st.isFile else {
            log("The held copy of \(r.name) is gone; forgetting it.")
            try? ledger.forget(kind: r.kind, key: r.key)
            continue
        }
        let filed = FiledDate(
            time: r.filed.flatMap { WallTime(exif: $0) } ?? wallTime(st.modified, in: zone), source: r.filedBy.flatMap { DateSource(rawValue: $0) } ?? .fileModified)
        let route: Route
        if r.kind == LedgerRecord.library, let dest = r.dest {
            route = .library(folder: (dest as NSString).deletingLastPathComponent)
        } else if r.kind == LedgerRecord.immich {
            route = .immich
        } else {
            continue
        }
        let file = SourceFile(
            path: path, rel: path, name: r.name, size: st.size, created: st.created,
            modified: r.modified.map { Date(timeIntervalSince1970: $0) } ?? st.modified, mtimeNanos: st.mtimeNanos, kind: r.kind == LedgerRecord.library ? .raw : .picture)
        out.append(Item(file: file, meta: PhotoMeta(), filed: filed, route: route, key: r.key, held: r))
    }
    return out
}
