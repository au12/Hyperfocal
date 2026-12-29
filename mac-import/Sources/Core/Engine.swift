// Runs an import: pictures to Immich first, since they are small and wanted soonest, then
// RAW files into the library, then a nudge to Hyperfocal. Either kind can be held on this
// Mac instead, to be sent later: everything, or only the RAW files.
//
// Several files move at once (a few copies to the library, a few uploads to Immich),
// because one file at a time leaves the network idle while the card is read, while the
// server puts a file on its disk, and while Immich files a picture. What a file goes
// through is unchanged: every copy is proven to be the original, by its SHA-256, before
// it counts: by Hyperfocal on the server, which hashes the copy where it lies, when it
// is set up and can; and otherwise, as ever, by reading the copy back over the network.
// The app calls run() off the main thread.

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
    /// Uploaded to Immich as a favorite, for its stars or for being protected.
    var favorite = false
}

/// What is kept on this Mac instead of going to the server.
enum HoldMode: String, Codable, CaseIterable {
    /// Nothing: pictures go to Immich, RAW files to the library.
    case none
    /// Pictures go to Immich now; RAW files wait here.
    case raw
    /// Everything waits here.
    case all
}

/// What an import is busy with. Pictures come first.
enum ImportStage {
    case pictures
    case raws
    case finishing
}

/// How far one kind of file is.
struct StageCount: Equatable {
    var done = 0
    /// Files with work to do; the others (already there) aren't counted.
    var total = 0
    /// They are kept on this Mac instead of being sent.
    var held = false
}

struct ImportProgress {
    /// "Copying", "Checking the copy of", "Uploading", "Holding"; or, with no name, what
    /// the import is waiting for ("Reconnecting to Immich").
    var activity: String
    /// The file that was begun last, of those in hand.
    var name: String
    /// Position among the files that have work to do, from 1 (0 of 0 before that is known).
    var index: Int
    var count: Int
    var fraction: Double
    var bytesPerSecond: Double?
    var secondsLeft: Double?
    var holding: Bool
    /// How many files are in hand at this moment.
    var atOnce: Int = 1
    var stage: ImportStage = .raws
    var pictures = StageCount()
    var raws = StageCount()
}

/// The server is slow, and holding is worth offering.
struct SlowServer {
    var bytesPerSecond: Double
    var secondsLeft: Double
    /// Files that would still go to the server.
    var picturesLeft: Int
    var rawsLeft: Int

    /// What can be held, best first. Only RAW, while pictures are still going up, is the
    /// first choice: they are most of the bytes, and the pictures are wanted soonest.
    var choices: [HoldMode] {
        if rawsLeft > 0 { return picturesLeft > 0 ? [.raw, .all] : [.raw] }
        return picturesLeft > 0 ? [.all] : []
    }
}

enum UnreachableChoice {
    /// Hold what was meant for this server.
    case hold
    /// Immich only: leave the pictures on the card and carry on with the RAW files.
    case skip
    case retry
    case stop
}

/// What the engine asks of whoever runs it. Never two of these at once, but not always
/// from the thread that called run(); `slowServer` alone may be waiting for its answer
/// while the others are called.
struct EngineHooks {
    /// Makes sure the library is there (mounting its share if need be) and returns its folder.
    var library: () throws -> String
    /// The same without showing anything (no password window), for trying again unasked:
    /// after a drop, and while the question about an unreachable library is up.
    var probeLibrary: (() throws -> String)? = nil
    var progress: (ImportProgress) -> Void = { _ in }
    var finished: (_ index: Int, _ result: ItemResult) -> Void = { _, _ in }
    var log: (String) -> Void = { _ in }
    /// The server is slow: what to hold on this Mac from here on.
    var slowServer: (SlowServer) -> HoldMode = { _ in .none }
    /// The library or Immich can't be reached.
    var unreachable: (_ what: String, _ why: String, _ canHold: Bool) -> UnreachableChoice = { _, _, _ in .stop }
    /// The server answers again while that question is still up: take the question away.
    /// (Whatever `unreachable` then returns is ignored.)
    var withdraw: () -> Void = {}
    var isCancelled: () -> Bool = { false }
    /// A server beside the library that hashes a copy where it lies, in place of
    /// Hyperfocal itself (see CopyChecker; for tests). Unlike the hooks above it is used
    /// by several threads at once.
    var checker: CopyChecker? = nil

    init(library: @escaping () throws -> String) {
        self.library = library
    }
}

struct EngineOptions {
    var rejectFolder = "_Rejected"
    /// Where photos wait when the server is being held.
    var holdFolder: String
    var hold = HoldMode.none
    /// Whether holding may be offered when the server is slow or unreachable.
    var offerHold = true
    /// Import again what was imported before and is no longer where it was put.
    var includeGone = false
    /// Whether pictures are meant to go to Immich at all. False (no Immich address set):
    /// they are left on the card instead of counting as failures.
    var immichExpected = true
    /// Which pictures become favorites in Immich. None do unless this says so.
    var favorites = FavoriteRule()
    /// Below this the server counts as slow…
    var slowBytesPerSecond = 5_000_000.0
    /// …once this much time has gone into talking to it…
    var slowAfterSeconds = 15.0
    /// …and this much of the import would still be left.
    var slowMinSecondsLeft = 300.0
    var zone = TimeZone.current

    /// How many RAW files are copied to the library at once…
    var parallelCopies = 3
    /// …and how many pictures are sent to Immich at once.
    var parallelUploads = 4
    /// A server that was answering and no longer does is tried again for this long
    /// before anyone is asked…
    var reconnectSeconds = 15.0
    /// …and for this long when this Mac has just woken, when the network needs a moment…
    var reconnectAfterWakeSeconds = 45.0
    /// …every so often.
    var retryEverySeconds = 2.0
    /// While the question about an unreachable server is up, the server is tried again
    /// this often, and the question is withdrawn when it answers. 0: never.
    var recheckSeconds = 8.0
    /// How long this Mac has been asleep in all (see secondsAsleep): a jump is a sleep.
    var asleep: () -> Double = secondsAsleep
    /// Let Hyperfocal (when the engine is given one that can) check each copy where it
    /// lies, in place of reading every copy back over the network.
    var checkOnServer = true
    /// Where this Mac's library may be inside Hyperfocal's photo folder, most likely
    /// first ("": they are the same folder).
    var placesInHyperfocal = [""]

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
    /// How fast it went ("5.6 GB to the library at 29 MB/s · 2.1 GB to Immich at 45 MB/s"),
    /// when enough was moved to say.
    var speeds: String? = nil
    /// How the copies in the library were proven: by the server's own checksum, or by
    /// reading them back.
    var checkedOnServer = 0
    var readBack = 0
    /// Sidecars (.xmp, .dop) copied into the library with their photos.
    var sidecars = 0
    /// The card's sidecars whose photo and copy are proven to be in the library: they may
    /// be deleted from the card with it.
    var deletableSidecars: [SourceFile] = []
    /// Pictures uploaded to Immich as favorites.
    var favorites = 0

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

let theLibrary = "The library"
let theImmich = "Immich"

/// A server's name inside a sentence: "the library", "Immich".
private func inSentence(_ what: String) -> String { what == theLibrary ? "the library" : what }

/// What a RAW file needs next.
private enum Step {
    case done(ItemResult)
    /// Another file in hand has to be finished first (the same photo, or the same name).
    case wait
    case hold
    /// A held photo whose file is already in the library: compare the two.
    case compare(path: String, root: String)
    case copy(root: String, device: UInt64?, name: String, epoch: Int, wake: Int)
}

/// A name in the library taken by a copy that is under way.
private struct Reservation {
    var folder: String
    var name: String
    var source: String
}

/// An upload Immich has yet to confirm it holds.
private struct Unconfirmed {
    var index: Int
    var sha1: String
    var asset: String
}

/// What became of a picture that was sent.
private enum Sent {
    case present(asset: String?, trashed: Bool, sha1: String)
    case unsupported
    case uploaded(asset: String, sha1: String, bytes: Int64)
}

final class ImportEngine {
    private let items: [Item]
    private var options: EngineOptions
    private let ledger: Ledger
    private let immich: ImmichClient?
    private let hyperfocal: HyperfocalClient?
    private let hooks: EngineHooks
    /// The server that can check copies where they lie, when there is one to ask.
    private let checker: CopyChecker?

    /// Files move on several threads at once. Everything below is read and changed only
    /// with this lock held, and the hooks are called with it held (so never two at a
    /// time), except `slowServer`, whose question may stay up while the other files
    /// carry on. It is not held while a file's bytes move; it is held while a server is
    /// being reconnected or asked about, so that one thread does that for all of them.
    private let lock = NSRecursiveLock()
    /// Copies onto this Mac's own disk go one at a time: there the card is the limit.
    private let holdLock = NSLock()

    private var results: [ItemResult?]
    private var holdRAW: Bool
    private var holdPictures: Bool
    /// Holding was chosen because Immich can't be reached: if the library can't be
    /// either, the RAW files are held without asking again.
    private var holdIfAway = false
    /// Why the pictures were left on the card, when Immich couldn't be reached.
    private var picturesSkipped: String?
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
    /// The files in hand, in the order they were begun; how far each is; what is being done with it.
    private var inHand: [Int] = []
    private var moved: [Int: Int64] = [:]
    private var doing: [Int: String] = [:]
    private var position = 0
    private var workCount = 0
    private var stage = ImportStage.pictures
    private var pictureCount = StageCount()
    private var rawCount = StageCount()
    /// Files with work to do that haven't been counted as done.
    private var toCount: Set<Int> = []
    private var lastEmit = 0.0
    /// The furthest the bar has been: it waits rather than go back when there turns out
    /// to be more to do (copies that have to be read back after all).
    private var furthest = 0.0
    private var transferred: Int64 = 0
    private var displaySpeed = SpeedWindow(span: 20, minimum: 2)
    private var workSpeed = SpeedWindow(span: 45, minimum: 4)

    // The server's own speed: bytes against the time something was being written to it or
    // read back from it (counted once, however many files were at it).
    private var serverBytes: Int64 = 0
    private var serverSpeed: SpeedWindow
    private var askedSlow = false
    private let cardClock = BusyClock()
    private let serverClock = BusyClock()
    private let writeClock = BusyClock()
    private let storeClock = BusyClock()
    private let readBackClock = BusyClock()

    // Names and photos in hand, so that two files never go for one name.
    private var reserved: [Int: Reservation] = [:]
    private var namesInHand: Set<String> = []
    private var keysInHand: Set<String> = []

    // Connections. A file notes the number when it sets out; if the number has moved on
    // by the time it fails, another thread has already reconnected, and it just tries again.
    private var libraryEpoch = 0
    private var immichEpoch = 0
    /// Servers that answered during this import.
    private var reached: Set<String> = []
    /// Time spent reconnecting or waiting for an answer to a question, which is nobody's speed.
    private var paused = 0.0

    // Sleep.
    private var asleepSeen = 0.0
    private var wakeEpoch = 0
    private var lastWake: Double? = nil
    /// The wake that Immich's connections were last renewed for.
    private var sessionWake = 0

    // Pictures.
    private var unconfirmed: [Unconfirmed] = []
    private var refused: String? = nil
    /// Pictures are read whole before they are sent: this much is in memory right now.
    private var bytesInMemory: Int64 = 0
    private let memoryBudget: Int64 = 256_000_000

    // Checking copies on the server (hooks.checker): whether this import does, how many
    // copies it proved, how many in a row it couldn't, and the time spent asking.
    private var serverChecks = false
    private var checkedOnServer = 0
    private var readBackFiles = 0
    private var checkMisses = 0
    private let checkClock = BusyClock()

    // What the log says about speed afterwards.
    private var cardBytes: Int64 = 0
    private var libraryBytes: Int64 = 0
    private var libraryFiles = 0
    private var librarySeconds = 0.0
    private var writtenBytes: Int64 = 0
    private var readBackBytes: Int64 = 0
    private var immichBytes: Int64 = 0
    private var immichFiles = 0
    private var immichSeconds = 0.0

    private var newFolders: [String: Int] = [:]

    // Sidecars: those copied into the library, by item.
    private var carsDone: [Int: [SourceFile]] = [:]
    private var sidecarsCopied = 0

    init(items: [Item], options: EngineOptions, ledger: Ledger, immich: ImmichClient?, hyperfocal: HyperfocalClient?, hooks: EngineHooks) {
        self.items = items
        self.options = options
        self.ledger = ledger
        self.immich = immich
        self.hyperfocal = hyperfocal
        self.hooks = hooks
        self.checker = options.checkOnServer ? hooks.checker ?? hyperfocal?.copyChecker(places: options.placesInHyperfocal) : nil
        self.results = Array(repeating: nil, count: items.count)
        self.work = Array(repeating: 0, count: items.count)
        self.holdRAW = options.hold != .none
        self.holdPictures = options.hold == .all
        self.serverSpeed = SpeedWindow(span: max(options.slowAfterSeconds * 2, 30), minimum: options.slowAfterSeconds)
    }

    private var cancelled: Bool { stopped || hooks.isCancelled() }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    // MARK: Run

    func run() -> ImportSummary {
        let began = monotonicSeconds()
        asleepSeen = options.asleep()
        let raws = items.indices.filter { if case .library = items[$0].route { return true } else { return false } }
        let pictures = items.indices.filter { items[$0].route == .immich }
        for i in items.indices where items[i].route == .ignored {
            finish(i, ItemResult(outcome: .ignored, detail: "left on the card", verified: false))
        }

        estimateWork(raws: raws, pictures: pictures)

        // Pictures first: they are small, and wanted in Immich soonest. The library isn't
        // even connected until they are done.
        if !pictures.isEmpty && !cancelled {
            let start = (monotonicSeconds(), paused)
            if holdPictures, let problem = spaceProblem(pictures, onThisMac: true) {
                for i in pictures { finish(i, failed(problem)) }
            } else {
                importPictures(pictures)
            }
            immichSeconds = (monotonicSeconds() - start.0) - (paused - start.1)
            if let why = picturesSkipped {
                for i in pictures where results[i] == nil {
                    finish(i, ItemResult(outcome: .skipped, detail: "left on the card: \(why)", verified: false))
                }
            }
        }
        if !raws.isEmpty && !cancelled {
            stage = .raws
            if !holdRAW { _ = acquireLibrary() }
            if !holdRAW, !cancelled, let root = root, let checker = checker {
                // Hyperfocal sits beside the library: when it can hash a copy where it lies,
                // the copy needn't cross the network a second time to be proven.
                if let why = checker.prepare(root) {
                    hooks.log("\(why) Each copy is read back over the network instead.")
                } else {
                    serverChecks = true
                    hooks.log("Hyperfocal checks each copy where it lies, on the server: copies aren't read back over the network.")
                }
            }
            if !cancelled {
                estimateRAW(raws)
                if let problem = spaceProblem(raws, onThisMac: holdRAW) {
                    for i in raws { finish(i, failed(problem)) }
                } else {
                    let start = (monotonicSeconds(), paused)
                    each(raws, atOnce: holdRAW ? 1 : options.parallelCopies) { self.importRAW($0) }
                    librarySeconds = (monotonicSeconds() - start.0) - (paused - start.1)
                }
            }
        }
        for i in items.indices where results[i] == nil {
            finish(i, ItemResult(outcome: .skipped, detail: "not reached: the import was stopped", verified: false))
        }

        stage = .finishing
        var last = progressNow("Finishing")
        last.index = last.count
        last.fraction = 1
        hooks.progress(last)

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
        let speeds = speedReport()
        let favorites = results.filter { $0?.favorite == true }.count
        if favorites > 0 {
            hooks.log("\(plural(favorites, "picture")) uploaded as \(favorites == 1 ? "a favorite" : "favorites") in Immich (\(options.favorites.words)).")
        }
        if sidecarsCopied > 0 { hooks.log("\(plural(sidecarsCopied, "sidecar")) (.xmp, .dop) copied with \(sidecarsCopied == 1 ? "its photo" : "their photos").") }

        let final = results.map { $0 ?? ItemResult(outcome: .skipped, detail: "", verified: false) }
        var counts: [Outcome: Int] = [:]
        var deletable: [SourceFile] = []
        var failures: [(name: String, why: String)] = []
        var deletableCars: [SourceFile] = []
        for (i, r) in final.enumerated() {
            counts[r.outcome, default: 0] += 1
            if r.verified && items[i].held == nil {
                deletable.append(items[i].file)
                deletableCars += carsDone[i] ?? []
            }
            if r.outcome == .failed { failures.append((items[i].file.name, r.detail)) }
        }
        return ImportSummary(
            results: final, counts: counts, deletable: deletable, failures: failures,
            folders: newFolders.sorted { $0.key < $1.key }.map { (folder: $0.key, count: $0.value) }, bytes: transferred,
            seconds: monotonicSeconds() - began, stopped: cancelled, rescanProblem: rescanProblem, rescanAsked: rescanAsked, problem: stopReason ?? picturesSkipped,
            speeds: speeds, checkedOnServer: checkedOnServer, readBack: readBackFiles, sidecars: sidecarsCopied, deletableSidecars: deletableCars,
            favorites: favorites)
    }

    /// Runs `body` for each of these files, up to `atOnce` at a time: on this thread and
    /// on as many more as that takes. Files not begun when the import is stopped are left.
    private func each(_ indices: [Int], atOnce: Int, _ body: @escaping (Int) -> Void) {
        var next = 0
        let take: () -> Int? = {
            self.locked {
                guard next < indices.count, !self.cancelled else { return nil }
                next += 1
                return indices[next - 1]
            }
        }
        let group = DispatchGroup()
        for _ in 0..<max(0, min(atOnce, indices.count) - 1) {
            group.enter()
            let thread = Thread {
                while let i = take() { pooled { body(i) } }
                group.leave()
            }
            thread.qualityOfService = .userInitiated
            thread.start()
        }
        while let i = take() { pooled { body(i) } }
        group.wait()
    }

    // MARK: Bookkeeping

    private func finish(_ i: Int, _ r: ItemResult) {
        results[i] = r
        workDone += work[i]
        if r.outcome != .skipped { countDone(i) }
        drop(i)
        switch r.outcome {
        case .ignored: break
        case .failed: hooks.log("FAILED \(items[i].file.rel): \(r.detail)")
        default: hooks.log("\(r.outcome.rawValue) \(items[i].file.rel) -> \(r.detail)\(r.verified ? " (verified)" : "")")
        }
        hooks.finished(i, r)
    }

    /// finish, from a thread that doesn't hold the lock.
    private func settle(_ i: Int, _ r: ItemResult) {
        locked { finish(i, r) }
    }

    /// One more of its kind is done. Each file counts once.
    private func countDone(_ i: Int) {
        guard toCount.remove(i) != nil else { return }
        if items[i].route == .immich { pictureCount.done += 1 } else { rawCount.done += 1 }
    }

    /// Where the import stands, for the hooks: with no file's name until one is filled in.
    private func progressNow(_ activity: String) -> ImportProgress {
        pictureCount.held = holdPictures
        rawCount.held = holdRAW
        return ImportProgress(
            activity: activity, name: "", index: max(position, 1), count: max(workCount, 1), fraction: fraction(doneSoFar), bytesPerSecond: nil,
            secondsLeft: nil, holding: stage == .pictures ? holdPictures : holdRAW, atOnce: 0, stage: stage, pictures: pictureCount, raws: rawCount)
    }

    private func begin(_ i: Int) {
        if work[i] > 0 { position += 1 }
    }

    /// A file's bytes start moving (again, when it is being tried a second time).
    private func start(_ i: Int, _ what: String) {
        if !inHand.contains(i) { inHand.append(i) }
        moved[i] = 0
        doing[i] = what
        emit(force: true)
    }

    private func drop(_ i: Int) {
        if let at = inHand.firstIndex(of: i) { inHand.remove(at: at) }
        moved[i] = nil
        doing[i] = nil
    }

    private var doneSoFar: Int64 {
        var done = workDone
        for i in inHand { done += min(moved[i] ?? 0, work[i]) }
        return done
    }

    /// How far along the import is, from 0 to 1.
    private func fraction(_ done: Int64) -> Double {
        furthest = max(furthest, workTotal > 0 ? min(1, Double(done) / Double(workTotal)) : 1)
        return furthest
    }

    private func emit(force: Bool = false) {
        let now = monotonicSeconds()
        guard let shown = inHand.last, force || now - lastEmit >= 0.1 else { return }
        lastEmit = now
        let done = doneSoFar
        displaySpeed.add(now, Double(transferred))
        workSpeed.add(now, Double(done))
        var left: Double? = nil
        if let rate = workSpeed.rate, rate > 1 { left = Double(max(workTotal - done, 0)) / rate }
        var p = progressNow(doing[shown] ?? "Copying")
        p.name = items[shown].file.name
        p.bytesPerSecond = displaySpeed.rate
        p.secondsLeft = left
        p.atOnce = inHand.count
        hooks.progress(p)
    }

    /// Says what the import is waiting for, in place of a file's name.
    private func note(_ activity: String) {
        hooks.progress(progressNow(activity))
    }

    /// After a wait that had nothing to do with speed, the speeds start afresh.
    private func restartSpeeds() {
        displaySpeed = SpeedWindow(span: 20, minimum: 2)
        workSpeed = SpeedWindow(span: 45, minimum: 4)
    }

    /// Works out how much there is to do, so the progress bar and the time left mean
    /// something. For RAW files this is a first guess, from the history alone: the library
    /// is looked at when their turn comes (estimateRAW).
    private func estimateWork(raws: [Int], pictures: [Int]) {
        for i in pictures {
            let item = items[i]
            let known = item.held == nil ? ledger.record(kind: LedgerRecord.immich, key: item.key) : nil
            if known != nil { continue }
            // Held: copied and read back on this Mac. Uploaded: sent once. No Immich set up: nothing to do.
            if immich == nil && !options.immichExpected { continue }
            work[i] = holdPictures ? item.file.size * 2 : (immich == nil ? 0 : item.file.size)
        }
        serverChecks = checker != nil && !holdRAW
        estimateRAW(raws)
        serverChecks = false
        toCount.formUnion(pictures.filter { work[$0] > 0 })
        pictureCount.total = toCount.filter { items[$0].route == .immich }.count
        workTotal = work.reduce(0, +)
        workCount = work.filter { $0 > 0 }.count
    }

    /// How much there is to do for the RAW files: again, once the library is connected (or
    /// they turned out to be held), in place of the guess made before.
    private func estimateRAW(_ raws: [Int]) {
        // A copy is written and read back: twice its size. Checked on the server, it is
        // only written. (Held on this Mac, it is read back from this Mac's own disk.)
        let passes: Int64 = serverChecks && !holdRAW ? 1 : 2
        for i in raws {
            let item = items[i]
            guard case .library(let folder) = item.route else { continue }
            let before = work[i]
            work[i] = 0
            if holdRAW || index == nil {
                let known = item.held == nil ? ledger.record(kind: LedgerRecord.library, key: item.key) : nil
                work[i] = known == nil ? item.file.size * passes : 0
            } else if let index = index {
                if case .new = index.standing(of: item, folder: folder, ledger: ledger, includeGone: options.includeGone) {
                    work[i] = item.file.size * passes
                }
            }
            workTotal += work[i] - before
            workCount += (work[i] > 0 ? 1 : 0) - (before > 0 ? 1 : 0)
            if work[i] > 0 { toCount.insert(i) } else { toCount.remove(i) }
        }
        rawCount.total = raws.filter { work[$0] > 0 }.count
        // The estimate read the folders as they are; start the import itself with a fresh look.
        if let root = root { index = LibraryIndex(root: root, rejectFolder: options.rejectFolder) }
    }

    private func spaceProblem(_ indices: [Int], onThisMac: Bool) -> String? {
        let needed = indices.reduce(Int64(0)) { $0 + (work[$1] > 0 ? items[$1].file.size : 0) }
        guard needed > 0 else { return nil }
        let target: String
        let what: String
        if onThisMac {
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

    /// How fast the import went, for the log (in full) and the summary (in short).
    private func speedReport() -> String? {
        var log: [String] = []
        var short: [String] = []
        let card = cardClock.seconds
        if cardBytes >= 4_000_000, card > 0.01 {
            log.append("the card was read at \(formatRate(cardBytes, card))")
        }
        if libraryBytes >= 4_000_000, librarySeconds > 0.01 {
            let write = writeClock.seconds
            let back = readBackClock.seconds
            var parts: [String] = []
            if write > 0.01 { parts.append("written at \(formatRate(writtenBytes, write))") }
            parts.append("the server took \(String(format: "%.0f", storeClock.seconds)) s to put them on its disk")
            if checkedOnServer > 0 {
                let took = checkClock.seconds
                parts.append("Hyperfocal checked \(checkedOnServer) where they lie in \(String(format: took < 10 ? "%.1f" : "%.0f", took)) s")
            }
            if readBackFiles > 0 {
                let rate = back > 0.01 ? " at \(formatRate(readBackBytes, back))" : ""
                if checkedOnServer > 0 {
                    parts.append("\(readBackFiles) read back\(rate)")
                } else if !rate.isEmpty {
                    parts.append("read back\(rate)")
                }
            }
            log.append(
                "\(plural(libraryFiles, "RAW file")), \(formatBytes(libraryBytes)), reached the library at \(formatRate(libraryBytes, librarySeconds)), up to \(options.parallelCopies) at a time (\(parts.joined(separator: ", ")))"
            )
            short.append(
                "\(formatBytes(libraryBytes)) to the library at \(formatRate(libraryBytes, librarySeconds))\(checkedOnServer > 0 && readBackFiles == 0 ? ", checked by Hyperfocal" : "")"
            )
        }
        if immichBytes >= 4_000_000, immichSeconds > 0.01 {
            log.append(
                "\(plural(immichFiles, "picture")), \(formatBytes(immichBytes)), reached Immich at \(formatRate(immichBytes, immichSeconds)), up to \(options.parallelUploads) at a time"
            )
            short.append("\(formatBytes(immichBytes)) to Immich at \(formatRate(immichBytes, immichSeconds))")
        }
        if !log.isEmpty { hooks.log("Speeds: " + log.joined(separator: "; ") + ".") }
        return short.isEmpty ? nil : short.joined(separator: " · ")
    }

    // MARK: Sleep

    /// Whether this Mac slept since the last look. If it did, whatever was on the network
    /// then is gone, whether or not anything has said so yet.
    @discardableResult
    private func noticeSleep() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = options.asleep()
        let slept = now - asleepSeen
        guard slept >= 2 else { return false }
        asleepSeen = now
        wakeEpoch += 1
        lastWake = monotonicSeconds()
        hooks.log("This Mac slept (\(slept < 60 ? "\(Int(slept.rounded())) seconds" : formatDuration(slept))). Picking the import up where it was.")
        restartSpeeds()
        checker?.renew()
        return true
    }

    private var wokeLately: Bool {
        guard let at = lastWake else { return false }
        return monotonicSeconds() - at < 120
    }

    // MARK: Reaching the servers

    /// Gets the library folder, asking what to do when it can't be reached. False: stop.
    private func acquireLibrary() -> Bool {
        note("Connecting to the library")
        do {
            // (With Immich away and its pictures held, not worth a password window.)
            try connectLibrary(quietly: holdIfAway)
            hooks.log("Library: \(root ?? "")")
            return true
        } catch {
            hooks.log("The library can't be reached: \(error)")
            if holdIfAway {
                holdRAW = true
                hooks.log("Holding the RAW photos on this Mac as well.")
                return true
            }
            return ask(theLibrary, "\(error)", canHold: options.offerHold, reconnect: { try self.connectLibrary() }, quietly: quietLibrary)
        }
    }

    /// Asks for the library (mounting its share if need be) and notes which device it is
    /// on, so a share that later drops is noticed before anything is written.
    /// `quietly`: without showing anything, when there is a way to.
    private func connectLibrary(quietly: Bool = false) throws {
        lock.lock()
        defer { lock.unlock() }
        let r = try (quietly ? (hooks.probeLibrary ?? hooks.library) : hooks.library)()
        guard isDirectory(r), let device = deviceID(r) else {
            throw ImportError(kind: .destination, message: "The library folder \(r) isn't there.", code: ENOENT)
        }
        root = r
        rootDevice = device
        let fresh = LibraryIndex(root: r, rejectFolder: options.rejectFolder)
        // Names taken by copies that are under way stay taken.
        for held in reserved.values { fresh.noteAdded(folder: held.folder, name: held.name, plannedFrom: held.source) }
        index = fresh
        reached.insert(theLibrary)
    }

    /// The quiet way to the library, for trying again while a question is up; nil when
    /// there is none (then the question simply waits for its answer).
    private var quietLibrary: (() throws -> Void)? {
        hooks.probeLibrary == nil ? nil : { try self.connectLibrary(quietly: true) }
    }

    /// Before each copy: the library must still be the folder, on the device, it was.
    private func checkLibrary(_ root: String, _ was: UInt64?) throws {
        guard isDirectory(root), let device = deviceID(root) else {
            throw ImportError(kind: .destination, message: "The library is no longer there.", code: ENOENT)
        }
        if let was = was, was != device {
            throw ImportError(kind: .destination, message: "The library's share is no longer mounted at \(root).", code: ENXIO)
        }
    }

    /// A server that was answering a moment ago: tries it again for a little while before
    /// anyone is asked, and for longer when this Mac has just woken, when the network
    /// needs a moment to come back. True: it answers again. `why` ends as the last reason.
    private func awaitServer(_ what: String, why: inout String, _ probe: () throws -> Void) -> Bool {
        lock.lock()
        let entered = monotonicSeconds()
        defer {
            paused += monotonicSeconds() - entered
            restartSpeeds()
            lock.unlock()
        }
        var began = monotonicSeconds()
        var said = false
        while true {
            if noticeSleep() { began = monotonicSeconds() }
            if cancelled { return false }
            let patience = wokeLately ? options.reconnectAfterWakeSeconds : (reached.contains(what) ? options.reconnectSeconds : 0)
            if monotonicSeconds() - began >= patience { return false }
            if !said {
                said = true
                hooks.log("\(what) isn't answering (\(why)) Trying again for up to \(Int(patience)) seconds.")
                note("Reconnecting to \(inSentence(what))")
            }
            // A short wait between tries, cut short by Stop.
            let until = monotonicSeconds() + options.retryEverySeconds
            while monotonicSeconds() < until {
                if cancelled { return false }
                Thread.sleep(forTimeInterval: min(0.1, max(options.retryEverySeconds, 0.001)))
            }
            do {
                try probe()
                hooks.log("\(what) answers again.")
                return true
            } catch {
                why = "\(error)"
            }
        }
    }

    /// Asks what to do about a server that can't be reached. True: carry on (holding, or
    /// connected again). False: stop. With `quietly`, the server is tried again every few
    /// seconds while the question is up, and the question is taken back when it answers.
    private func ask(_ what: String, _ why: String, canHold: Bool, reconnect: () throws -> Void, quietly: (() throws -> Void)? = nil) -> Bool {
        lock.lock()
        let entered = monotonicSeconds()
        defer {
            paused += monotonicSeconds() - entered
            restartSpeeds()
            lock.unlock()
        }
        var reason = why
        while true {
            if cancelled { return false }
            switch question(what, reason, canHold, quietly) {
            case .none:
                return false
            case .some(.hold):
                guard canHold else { continue }
                if what == theLibrary {
                    holdRAW = true
                } else {
                    holdPictures = true
                    holdIfAway = true
                }
                hooks.log("Holding on this Mac: \(inSentence(what)) can't be reached.")
                return true
            case .some(.retry):
                do {
                    try reconnect()
                    return true
                } catch {
                    reason = "\(error)"
                }
            case .some(.skip) where what == theImmich:
                picturesSkipped = "Immich couldn't be reached: \(reason)"
                hooks.log("Leaving the pictures on the card: Immich can't be reached.")
                return false
            case .some(.stop), .some(.skip):
                stopped = true
                stopReason = "\(what) couldn't be reached: \(reason)"
                return false
            }
        }
    }

    /// Puts the question and waits for the answer. When there is a quiet way to try the
    /// server, it is tried every few seconds meanwhile; once it answers, the question is
    /// withdrawn and that counts as "try again". Nil: the import was stopped meanwhile.
    private func question(_ what: String, _ why: String, _ canHold: Bool, _ quietly: (() throws -> Void)?) -> UnreachableChoice? {
        guard let quietly = quietly, options.recheckSeconds > 0 else { return hooks.unreachable(what, why, canHold) }
        final class Answer: @unchecked Sendable {
            var choice = UnreachableChoice.stop
            let given = DispatchSemaphore(value: 0)
        }
        let answer = Answer()
        let unreachable = hooks.unreachable
        let shown = "\(why)\n\n\(what) is tried again every few seconds, and the import carries on by itself when it answers."
        Thread.detachNewThread {
            answer.choice = unreachable(what, shown, canHold)
            answer.given.signal()
        }
        while true {
            if answer.given.wait(timeout: .now() + options.recheckSeconds) == .success { return answer.choice }
            if cancelled {
                hooks.withdraw()
                return nil
            }
            noticeSleep()
            guard (try? quietly()) != nil else { continue }
            // It answers again. An answer given in this very moment still stands.
            if answer.given.wait(timeout: .now()) == .success { return answer.choice }
            hooks.log("\(what) answers again: carrying on without waiting for an answer.")
            hooks.withdraw()
            return .retry
        }
    }

    private func noteServer(_ bytes: Int) {
        serverBytes += Int64(bytes)
        serverSpeed.add(serverClock.seconds, Double(serverBytes))
    }

    /// What to say about the server when it is slow enough to offer holding. The time left
    /// counts only what is still to go to a server, not what is held here anyway.
    private func slowOffer() -> SlowServer? {
        guard options.offerHold, !askedSlow, serverBytes >= 8_000_000, let rate = serverSpeed.rate, rate < options.slowBytesPerSecond else { return nil }
        var offer = SlowServer(bytesPerSecond: rate, secondsLeft: 0, picturesLeft: 0, rawsLeft: 0)
        var left: Int64 = 0
        for i in items.indices where results[i] == nil && work[i] > 0 {
            let picture = items[i].route == .immich
            if picture ? holdPictures : holdRAW { continue }
            left += max(work[i] - (moved[i] ?? 0), 0)
            if picture { offer.picturesLeft += 1 } else { offer.rawsLeft += 1 }
        }
        offer.secondsLeft = Double(left) / max(workSpeed.rate ?? rate, 1)
        return offer.secondsLeft > options.slowMinSecondsLeft && !offer.choices.isEmpty ? offer : nil
    }

    /// Asks, without the lock: the other files carry on while the question is up.
    private func offerHolding(_ offer: SlowServer) {
        let choice = hooks.slowServer(offer)
        locked {
            switch choice {
            case .none: return
            case .raw: holdRAW = true
            case .all:
                holdRAW = true
                holdPictures = true
            }
            hooks.log(choice == .all ? "Holding the rest on this Mac." : "Holding the RAW photos on this Mac.")
        }
    }

    private func serverTick(_ i: Int, _ item: Item) -> CopyTick {
        return { bytes, phase, _ in
            var offer: SlowServer? = nil
            try self.locked {
                self.noticeSleep()
                if self.cancelled { throw ImportError(kind: .cancelled, message: "Stopped.") }
                // Another file's slow server, or a server that went away, turned this import to holding.
                if self.holdRAW { throw ImportError(kind: .switchToHold, message: "Holding the rest on this Mac.") }
                switch phase {
                case .read:
                    return
                case .write:
                    self.noteServer(bytes)
                    self.transferred += Int64(bytes)
                    self.cardBytes += Int64(bytes)
                    self.writtenBytes += Int64(bytes)
                    self.moved[i, default: 0] += Int64(bytes)
                case .verify:
                    self.noteServer(bytes)
                    self.readBackBytes += Int64(bytes)
                    self.moved[i, default: 0] += Int64(bytes)
                }
                self.doing[i] = phase == .verify ? "Checking the copy of" : "Copying"
                // (At once when the check begins: a copy the server checks has no bytes to report meanwhile.)
                self.emit(force: phase == .verify && bytes == 0)
                if item.held == nil, let found = self.slowOffer() {
                    self.askedSlow = true
                    self.hooks.log(String(format: "The server is slow: %.1f MB/s, %@ left.", found.bytesPerSecond / 1e6, formatDuration(found.secondsLeft)))
                    offer = found
                }
            }
            if let offer = offer {
                self.offerHolding(offer)
                if self.locked({ !self.holdRAW }) { return }
                throw ImportError(kind: .switchToHold, message: "Holding the rest on this Mac.")
            }
        }
    }

    private func localTick(_ i: Int) -> CopyTick {
        return { bytes, phase, _ in
            try self.locked {
                if self.cancelled { throw ImportError(kind: .cancelled, message: "Stopped.") }
                if phase == .read { return }
                if phase == .write {
                    self.transferred += Int64(bytes)
                    self.cardBytes += Int64(bytes)
                }
                self.moved[i, default: 0] += Int64(bytes)
                self.emit()
            }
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

    /// Decides what a RAW file needs next, and takes its name in the library when it is
    /// to be copied. Call with the lock held.
    private func nextStep(_ i: Int, _ item: Item, _ folder: String) -> Step {
        noticeSleep()
        if cancelled { return .done(skipped) }
        if holdRAW { return .hold }
        guard let index = index, let root = root else { return .done(failed("The library isn't available.")) }
        // The same photo twice on one card: the second waits to see how the first one ends.
        if keysInHand.contains(item.key) { return .wait }
        switch index.standing(of: item, folder: folder, ledger: ledger, includeGone: options.includeGone) {
        case .present(let path, let known):
            // "Already there" as a copy that is still being made: wait until it is.
            if namesInHand.contains(path.lowercased()) { return .wait }
            if item.held != nil { return .compare(path: path, root: root) }
            return .done(ItemResult(outcome: .present, detail: path, verified: known))
        case .rejected(let path, let known):
            return .done(ItemResult(outcome: .rejected, detail: path, verified: known))
        case .gone(let path):
            return .done(ItemResult(outcome: .gone, detail: path, verified: false))
        case .held(let path):
            return .done(ItemResult(outcome: .held, detail: path, verified: false))
        case .new(let name):
            index.noteAdded(folder: folder, name: name, plannedFrom: item.file.path)
            reserved[i] = Reservation(folder: folder, name: name, source: item.file.path)
            namesInHand.insert(joinPath(folder, name).lowercased())
            keysInHand.insert(item.key)
            start(i, "Copying")
            return .copy(root: root, device: rootDevice, name: name, epoch: libraryEpoch, wake: wakeEpoch)
        }
    }

    /// Gives up the name a copy had taken (the copy is finished, or failed). Call with the lock held.
    private func release(_ i: Int, _ item: Item) {
        if let r = reserved.removeValue(forKey: i) { namesInHand.remove(joinPath(r.folder, r.name).lowercased()) }
        keysInHand.remove(item.key)
    }

    private func importRAW(_ i: Int) {
        let item = items[i]
        guard case .library(let folder) = item.route else {
            settle(i, failed("not a library file"))
            return
        }
        locked { begin(i) }
        var verifyRetried = false
        var dropped = 0
        while true {
            switch locked({ nextStep(i, item, folder) }) {
            case .done(let result):
                settle(i, result)
                return
            case .wait:
                Thread.sleep(forTimeInterval: 0.02)
            case .hold:
                settle(i, hold(i, item, kind: LedgerRecord.library, folder: folder))
                return
            case .compare(let path, let root):
                settle(i, settleDeliveredDuplicate(item, root: root, at: path))
                return
            case .copy(let root, let device, let name, let epoch, let wake):
                do {
                    try checkLibrary(root, device)
                    let dir = joinPath(root, folder)
                    try makeDirectories(dir, inside: root)
                    // Checked on the server when it can be, read back when it can't.
                    let asks: Bool = locked {
                        if !serverChecks { planReadBack(i) }
                        return serverChecks
                    }
                    let vouch: ((String, String, Int64) -> Bool)? =
                        asks ? { copy, sha256, size in self.checkOnServer(i, item, root: root, copy: copy, sha256: sha256, size: size) } : nil
                    let copy = try copyVerified(
                        source: item.file.path, sourceStat: sourceStat(item.file), toDirectory: dir, name: name,
                        clocks: CopyClocks(
                            card: cardClock, server: serverClock, write: writeClock, store: storeClock, readBack: readBackClock, check: checkClock),
                        confirm: vouch, tick: serverTick(i, item))
                    let cars = copySidecars(item, toDirectory: dir, copyName: name)
                    let result: ItemResult = locked {
                        release(i, item)
                        index?.noteAdded(folder: folder, name: name)
                        reached.insert(theLibrary)
                        carsDone[i] = cars
                        sidecarsCopied += cars.count
                        if copy.checkedOnServer { checkedOnServer += 1 } else { readBackFiles += 1 }
                        let dest = joinPath(folder, name)
                        var r = record(item, kind: LedgerRecord.library, state: LedgerRecord.imported)
                        r.dest = dest
                        r.sha256 = copy.sha256
                        do { try ledger.put(r) } catch { return failed("\(error)") }
                        if item.held != nil { removeHeldCopy(item, sidecars: cars) }
                        newFolders[folder, default: 0] += 1
                        libraryBytes += copy.size
                        libraryFiles += 1
                        return ItemResult(outcome: .imported, detail: dest, verified: true)
                    }
                    settle(i, result)
                    return
                } catch let e as ImportError {
                    locked {
                        release(i, item)
                        // The name is free again, unless what stopped the copy is a file that now has it.
                        if e.kind == .destination && e.code == EEXIST {
                            index?.noteAdded(folder: folder, name: name)
                        } else {
                            index?.noteRemoved(folder: folder, name: name)
                        }
                        moved[i] = 0
                    }
                    switch e.kind {
                    case .cancelled:
                        settle(i, skipped)
                        return
                    case .switchToHold:
                        continue
                    case .verify where !verifyRetried:
                        verifyRetried = true
                        locked { hooks.log("\(e.message) Copying it again.") }
                    // (Whatever the share says went wrong with a copy that this Mac slept through, the sleep is why.)
                    case .destination where e.looksLikeLostConnection || (e.code != EEXIST && locked({ noticeSleep(); return wakeEpoch != wake })):
                        if let result = recoverLibrary(item, name: name, error: e, epoch: epoch, wake: wake, dropped: &dropped) {
                            settle(i, result)
                            return
                        }
                    default:
                        settle(i, failed(e.message))
                        return
                    }
                } catch {
                    locked {
                        release(i, item)
                        index?.noteRemoved(folder: folder, name: name)
                        moved[i] = 0
                    }
                    settle(i, failed("\(error)"))
                    return
                }
            }
        }
    }

    /// A copy that was planned as written only (checked on the server) is read back
    /// after all: that much more to do. Call with the lock held.
    private func planReadBack(_ i: Int) {
        let size = items[i].file.size
        guard work[i] == size else { return }
        work[i] += size
        workTotal += size
    }

    /// Asks the server beside the library for its own checksum of a copy that was just
    /// written. True: it is the original's, and the copy needn't be read back. False:
    /// read it back (the server can't say, or says something else, and reading back
    /// settles which). After three in a row that it couldn't vouch for, it isn't asked
    /// again in this import.
    private func checkOnServer(_ i: Int, _ item: Item, root: String, copy: String, sha256: String, size: Int64) -> Bool {
        let base = root.hasSuffix("/") ? root : root + "/"
        // The wake this request sets out after: a sleep from here on cuts it off.
        let wake: Int? = locked {
            noticeSleep()
            return serverChecks && !cancelled && copy.hasPrefix(base) ? wakeEpoch : nil
        }
        guard let wake = wake, let checker = checker else {
            locked { planReadBack(i) }
            return false
        }
        let said = checker.sha256(String(copy.dropFirst(base.count)), size, watching(wake, stoppable: true))
        return locked {
            if said == sha256 {
                checkMisses = 0
                return true
            }
            planReadBack(i)
            noticeSleep()
            // Stopped, or cut off by this Mac going to sleep: that says nothing about the server.
            if cancelled || wakeEpoch != wake { return false }
            if let said = said {
                hooks.log(
                    "Hyperfocal's checksum of the copy of \(item.file.name) isn't the original's (\(said.prefix(12))… where \(sha256.prefix(12))… was expected). Reading the copy back to see."
                )
            } else {
                hooks.log("Hyperfocal couldn't check the copy of \(item.file.name). Reading it back instead.")
            }
            checkMisses += 1
            if checkMisses >= 3 && serverChecks {
                serverChecks = false
                hooks.log("Hyperfocal couldn't vouch for \(checkMisses) copies in a row. The rest of this import is read back over the network instead.")
                // The copies not begun yet are written and read back, as without it.
                for j in items.indices where results[j] == nil && !inHand.contains(j) {
                    if case .library = items[j].route { planReadBack(j) }
                }
            }
            return false
        }
    }

    /// The share dropped under a copy. Connects it again: without a word when it comes
    /// back at once or within a little while, asking when it doesn't. One thread does
    /// this for all of them; the others wait here and then try their own file again.
    /// Returns nil to try the file again, or what became of it.
    private func recoverLibrary(_ item: Item, name: String, error e: ImportError, epoch: Int, wake: Int, dropped: inout Int) -> ItemResult? {
        lock.lock()
        defer { lock.unlock() }
        hooks.log("Trouble writing \(name): \(e.message)")
        noticeSleep()
        if cancelled { return skipped }
        // A copy cut off by this Mac going to sleep says nothing against the share.
        if wakeEpoch != wake { dropped = 0 }
        if libraryEpoch == epoch {
            // Nobody has connected it again since this copy began.
            do {
                try connectLibrary()
            } catch {
                var reason = "\(error)"
                if !awaitServer(theLibrary, why: &reason, { try self.connectLibrary(quietly: true) }) {
                    let carryOn = ask(
                        theLibrary, reason, canHold: options.offerHold && item.held == nil, reconnect: { try self.connectLibrary() }, quietly: quietLibrary)
                    if !carryOn { return skipped }
                    libraryEpoch += 1
                    return nil
                }
            }
            libraryEpoch += 1
        }
        // Connected, and writing failed all the same: once more, and then it is this file's failure.
        if dropped >= 1 { return failed(e.message) }
        dropped += 1
        return nil
    }

    /// A held photo whose file is already in the library: it is settled only when the
    /// library's file is proven to be the same, bit for bit.
    private func settleDeliveredDuplicate(_ item: Item, root: String, at path: String) -> ItemResult {
        guard let want = item.held?.sha256 else { return failed("The held copy has no checksum to compare.") }
        do {
            let there = try hashFile(joinPath(root, path), kind: .destination, clocks: [serverClock])
            guard there.sha256 == want else {
                return failed("A different file named \((path as NSString).lastPathComponent) is in the library; the held copy stays on this Mac.")
            }
            var r = record(item, kind: LedgerRecord.library, state: LedgerRecord.imported)
            r.dest = path
            r.sha256 = want
            try ledger.put(r)
            let full = joinPath(root, path)
            let cars = copySidecars(item, toDirectory: (full as NSString).deletingLastPathComponent, copyName: (full as NSString).lastPathComponent)
            locked { sidecarsCopied += cars.count }
            removeHeldCopy(item, sidecars: cars)
            return ItemResult(outcome: .present, detail: path, verified: true)
        } catch {
            return failed("\(error)")
        }
    }

    // MARK: Holding on this Mac

    /// Copies a photo to the holding folder (verified like any copy) and notes that it is
    /// waiting. One at a time, whichever thread gets here.
    private func hold(_ i: Int, _ item: Item, kind: String, folder: String) -> ItemResult {
        holdLock.lock()
        defer { holdLock.unlock() }
        if locked({ cancelled }) { return skipped }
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
            if kind == LedgerRecord.immich {
                r.stars = item.stars
                r.protected = item.protected
            }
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
                    _ = copySidecars(item, toDirectory: dir, copyName: name)
                    return ItemResult(outcome: .held, detail: path, verified: false)
                }
                locked { start(i, "Holding") }
                let copy = try copyVerified(
                    source: item.file.path, sourceStat: sourceStat(item.file), toDirectory: dir, name: name, clocks: CopyClocks(card: cardClock),
                    tick: localTick(i))
                r.hold = copy.path
                r.sha256 = copy.sha256
                try ledger.put(r)
                _ = copySidecars(item, toDirectory: dir, copyName: name)
                return ItemResult(outcome: .held, detail: copy.path, verified: false)
            }
            return failed("Couldn't find a free name in \(dir).")
        } catch let e as ImportError {
            return e.kind == .cancelled ? skipped : failed(e.message)
        } catch {
            return failed("\(error)")
        }
    }

    /// Copies a photo's sidecars next to its copy, named after it (see sidecarName). A
    /// file that is already there is left as it is. Returns the sidecars that were copied.
    /// Never fails the photo: a sidecar that can't be copied is noted in the log.
    private func copySidecars(_ item: Item, toDirectory dir: String, copyName: String) -> [SourceFile] {
        guard !item.sidecars.isEmpty else { return [] }
        let photo = (item.file.path as NSString).lastPathComponent
        var copied: [SourceFile] = []
        for car in item.sidecars {
            let target = sidecarName(car.name, photo: photo, copy: copyName)
            if fileExists(joinPath(dir, target)) {
                locked { hooks.log("\(target) is already beside \(copyName); the sidecar \(car.name) wasn't copied over it.") }
                continue
            }
            do {
                _ = try copyVerified(source: car.path, sourceStat: sourceStat(car), toDirectory: dir, name: target) { _, _, _ in }
                copied.append(car)
            } catch {
                locked { hooks.log("The sidecar \(car.name) of \(item.file.name) wasn't copied: \(error)") }
            }
        }
        return copied
    }

    /// Removes a delivered photo's copy from the holding folder (with the sidecars that
    /// went with it), and the folders that leaves empty.
    private func removeHeldCopy(_ item: Item, sidecars: [SourceFile] = []) {
        unlink(item.file.path)
        for car in sidecars { unlink(car.path) }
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
                } else if holdPictures {
                    begin(i)
                    settle(i, hold(i, items[i], kind: LedgerRecord.immich, folder: "Immich"))
                } else {
                    finish(i, failed("Immich isn't set up: add its address and an API key in Settings."))
                }
            }
            return
        }
        if !holdPictures && indices.contains(where: { work[$0] > 0 }) { greet(immich) }
        each(indices, atOnce: holdPictures ? 1 : options.parallelUploads) { self.uploadPicture($0, immich) }
        confirm(immich, locked {
            let rest = unconfirmed
            unconfirmed = []
            return rest
        })
    }

    /// Finds out in a few seconds whether Immich is there at all, rather than after the
    /// first upload has waited its time out.
    private func greet(_ immich: ImmichClient) {
        locked { note("Connecting to Immich") }
        do {
            try immich.ping(timeout: 8)
            locked { _ = reached.insert(theImmich) }
        } catch let e as ImportError where e.kind == .immich && e.code < 0 {
            hooks.log("Immich can't be reached: \(e.message)")
            _ = restoreImmich(immich, why: e.message, canHold: options.offerHold && fromCard)
        } catch {
            // It answers, though not to this: the uploads will tell.
        }
    }

    /// Whether these files come off a card (and so can be held), not out of the holding folder.
    private var fromCard: Bool { items.first?.held == nil }

    private func uploadPicture(_ i: Int, _ immich: ImmichClient) {
        let item = items[i]
        let known: ItemResult? = locked {
            begin(i)
            if item.held == nil, let r = ledger.record(kind: LedgerRecord.immich, key: item.key) {
                if r.state == LedgerRecord.imported && !options.includeGone {
                    return ItemResult(outcome: .present, detail: "Immich", verified: true)
                }
                if r.state == LedgerRecord.held, let path = r.hold, fileExists(path) {
                    return ItemResult(outcome: .held, detail: path, verified: false)
                }
            }
            return nil
        }
        if let known = known {
            settle(i, known)
            return
        }
        let canHold = options.offerHold && item.held == nil
        var failures = 0
        while true {
            // nil: stopped. Otherwise what to do, and (to send) the connection and wake numbers it sets out under.
            let go: (result: ItemResult?, hold: Bool, epoch: Int, wake: Int)? = locked {
                noticeSleep()
                if cancelled || picturesSkipped != nil { return nil }
                if let refused = refused { return (failed(refused), false, 0, 0) }
                if holdPictures { return (nil, true, 0, 0) }
                // After a sleep, before anything more is sent: new connections, once Immich answers.
                if sessionWake != wakeEpoch {
                    if !restoreImmich(immich, why: "This Mac was asleep.", canHold: canHold) { return nil }
                    if holdPictures { return (nil, true, 0, 0) }
                }
                start(i, "Uploading")
                return (nil, false, immichEpoch, wakeEpoch)
            }
            guard let go = go else { return }
            if let result = go.result {
                settle(i, result)
                return
            }
            if go.hold {
                settle(i, hold(i, item, kind: LedgerRecord.immich, folder: "Immich"))
                return
            }
            do {
                switch try send(i, item, to: immich, wake: go.wake) {
                case .present(let asset, let trashed, let sha1):
                    settle(
                        i,
                        locked {
                            var r = record(item, kind: LedgerRecord.immich, state: LedgerRecord.imported)
                            r.sha1 = sha1
                            r.asset = asset
                            do { try ledger.put(r) } catch { return failed("\(error)") }
                            if item.held != nil { removeHeldCopy(item) }
                            // (In Immich's trash it still counts: Immich would refuse it as a duplicate, and trashing it there was the user's call.)
                            return ItemResult(outcome: .present, detail: trashed ? "Immich (in its trash)" : "Immich", verified: true)
                        })
                case .unsupported:
                    settle(i, failed("Immich doesn't take this kind of file."))
                case .uploaded(let asset, let sha1, let bytes):
                    var batch: [Unconfirmed] = []
                    var offer: SlowServer? = nil
                    locked {
                        let before = moved[i] ?? 0
                        if bytes > before { transferred += bytes - before }
                        moved[i] = bytes
                        noteServer(Int(bytes))
                        immichBytes += bytes
                        immichFiles += 1
                        emit(force: true)
                        // Counted now; reported once Immich confirms it holds the file.
                        workDone += work[i]
                        work[i] = 0
                        countDone(i)
                        drop(i)
                        unconfirmed.append(Unconfirmed(index: i, sha1: sha1, asset: asset))
                        // (A few at a time, so the list of files keeps up with what is done.)
                        if unconfirmed.count >= 10 {
                            batch = unconfirmed
                            unconfirmed = []
                        }
                        if item.held == nil, let found = slowOffer() {
                            askedSlow = true
                            hooks.log(String(format: "Immich is slow: %.1f MB/s, %@ left.", found.bytesPerSecond / 1e6, formatDuration(found.secondsLeft)))
                            offer = found
                        }
                    }
                    confirm(immich, batch)
                    if let offer = offer { offerHolding(offer) }
                }
                return
            } catch let e as ImportError {
                locked { moved[i] = 0 }
                if e.kind == .cancelled { return }
                if e.kind == .immich && e.code < 0 {
                    // Immich didn't answer, or the connection was cut: get it back and send this picture again.
                    let carryOn: Bool = locked {
                        noticeSleep()
                        if cancelled || picturesSkipped != nil { return false }
                        hooks.log("\(item.file.name): \(e.message)")
                        // A request cut off by this Mac going to sleep says nothing against Immich.
                        if wakeEpoch != go.wake { failures = 0 } else { failures += 1 }
                        if failures > 3 {
                            // It answers, and yet this upload keeps failing: no more quiet tries.
                            return ask(theImmich, e.message, canHold: canHold, reconnect: { try immich.ping() })
                        }
                        // Restored by another thread since this try set out: just send again.
                        if immichEpoch != go.epoch { return true }
                        return restoreImmich(immich, why: e.message, canHold: canHold)
                    }
                    if carryOn { continue }
                    return
                }
                if e.kind == .immich && (e.code == 401 || e.code == 403) {
                    locked { refused = e.message }
                }
                settle(i, failed(e.message))
                return
            } catch {
                locked { moved[i] = 0 }
                settle(i, failed("\(error)"))
                return
            }
        }
    }

    /// Reads a picture off the card, asks Immich whether it has it, and uploads it when it doesn't.
    private func send(_ i: Int, _ item: Item, to immich: ImmichClient, wake: Int) throws -> Sent {
        try takeRoom(item.file.size)
        defer { locked { bytesInMemory -= item.file.size } }
        let (data, sha1) = try readWhole(item.file.path, card: cardClock)
        if let now = fileStat(item.file.path), now.size != item.file.size || now.mtimeNanos != item.file.mtimeNanos {
            throw ImportError(kind: .source, message: "\(item.file.name) changed on the card since it was read.")
        }
        let size = Int64(data.count)
        let check = try immich.check([(id: "x", sha1: sha1)], watch: watching(wake, stoppable: true))["x"]
        locked {
            reached.insert(theImmich)
            cardBytes += size
        }
        if let c = check, c.exists { return .present(asset: c.asset, trashed: c.trashed, sha1: sha1) }
        if let c = check, c.unsupported { return .unsupported }
        serverClock.enter()
        defer { serverClock.leave() }
        let up = try immich.upload(
            name: item.file.name, data: data, sha1: sha1, created: date(item.filed.time, in: options.zone), modified: item.file.modified,
            favorite: item.isFavorite(by: options.favorites)
        ) { sent in
            self.locked {
                self.noticeSleep()
                if self.cancelled { return .stop }
                if self.wakeEpoch != wake { return .cut }
                let now = min(max(sent, 0), size)
                let before = self.moved[i] ?? 0
                if now > before {
                    self.transferred += now - before
                    self.moved[i] = now
                }
                self.emit()
                return .carryOn
            }
        }
        return .uploaded(asset: up.asset, sha1: sha1, bytes: size)
    }

    /// Waits until a picture of this size fits in memory beside the ones being sent. (One
    /// that is larger than the whole budget goes alone.)
    private func takeRoom(_ size: Int64) throws {
        while true {
            let fits: Bool = try locked {
                if cancelled { throw ImportError(kind: .cancelled, message: "Stopped.") }
                guard bytesInMemory == 0 || bytesInMemory + size <= memoryBudget else { return false }
                bytesInMemory += size
                return true
            }
            if fits { return }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /// What a request is watched for while it waits: Stop (when it may be stopped), and
    /// this Mac having slept since it set out, which leaves it on a dead connection.
    private func watching(_ wake: Int, stoppable: Bool) -> (Int64) -> HTTPWatch {
        return { _ in
            self.locked {
                self.noticeSleep()
                if stoppable && self.cancelled { return .stop }
                return self.wakeEpoch != wake ? .cut : .carryOn
            }
        }
    }

    /// Gets Immich back after a request failed or this Mac slept: new connections, then
    /// quiet tries for a while, then (when `mayAsk`) the question. False: not back
    /// (stopped, or not asked). Holding may have been chosen instead: check `holdPictures`.
    private func restoreImmich(_ immich: ImmichClient, why: String, canHold: Bool, mayAsk: Bool = true) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        sessionWake = wakeEpoch
        // The connections kept open so far may be dead without anything having said so.
        immich.http.renew()
        let probe = { try immich.ping(timeout: 5) }
        var reason = why
        var back = false
        do {
            try probe()
            back = true
        } catch {
            reason = "\(error)"
        }
        if !back { back = awaitServer(theImmich, why: &reason, probe) }
        if !back {
            guard mayAsk, ask(theImmich, reason, canHold: canHold, reconnect: { try immich.ping() }, quietly: probe) else { return false }
        }
        immichEpoch += 1
        return true
    }

    /// Asks Immich whether it holds each of these uploads, by checksum: only then do they count.
    private func confirm(_ immich: ImmichClient, _ batch: [Unconfirmed]) {
        guard !batch.isEmpty else { return }
        var found: [String: ImmichCheck]? = nil
        var problem = ""
        for attempt in 0..<2 {
            let wake: Int = locked {
                noticeSleep()
                if sessionWake != wakeEpoch { _ = restoreImmich(immich, why: "This Mac was asleep.", canHold: false, mayAsk: false) }
                return wakeEpoch
            }
            do {
                // (Not stopped by Stop: what was uploaded is still worth confirming.)
                found = try immich.check(batch.map { (id: String($0.index), sha1: $0.sha1) }, watch: watching(wake, stoppable: false))
                break
            } catch let e as ImportError where e.kind == .immich && e.code < 0 && attempt == 0 {
                problem = e.message
                if !restoreImmich(immich, why: e.message, canHold: false, mayAsk: false) { break }
            } catch {
                problem = "\(error)"
                break
            }
        }
        locked {
            for u in batch {
                let item = items[u.index]
                let favorite = item.isFavorite(by: options.favorites)
                guard let found = found else {
                    finish(u.index, ItemResult(outcome: .uploaded, detail: "Immich (not confirmed: \(problem))", verified: false, favorite: favorite))
                    continue
                }
                if found[String(u.index)]?.exists == true {
                    var r = record(item, kind: LedgerRecord.immich, state: LedgerRecord.imported)
                    r.sha1 = u.sha1
                    r.asset = u.asset
                    do {
                        try ledger.put(r)
                        if item.held != nil { removeHeldCopy(item) }
                        finish(u.index, ItemResult(outcome: .uploaded, detail: "Immich", verified: true, favorite: favorite))
                    } catch {
                        finish(u.index, failed("\(error)"))
                    }
                } else {
                    finish(u.index, failed("Immich took the upload but doesn't list the file; it will be sent again next time."))
                }
            }
        }
    }
}

// MARK: Delivering what was held

/// The photos held on this Mac, as items an engine can deliver. A held copy that has
/// disappeared is dropped from the history, so its card would import afresh.
/// `sidecars`: a held RAW file's sidecars beside it are delivered with it.
func deliveryItems(ledger: Ledger, zone: TimeZone = .current, sidecars: Bool = false, log: (String) -> Void = { _ in }) -> [Item] {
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
        var item = Item(file: file, meta: PhotoMeta(), filed: filed, route: route, key: r.key, held: r)
        // (Held by a version that didn't note the stars: the picture's own.)
        if file.kind == .picture {
            item.stars = r.stars ?? MetadataReader.read(path: path).rating
            item.protected = r.protected ?? false
        }
        if sidecars && file.kind == .raw { item.sidecars = sidecarsBeside(path) }
        out.append(item)
    }
    return out
}
