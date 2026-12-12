// Where a photo stands against the library: new, already there, rejected in Hyperfocal,
// or imported before and since moved. Decided from the import history first, and from
// the files themselves when the history doesn't know the photo.

import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

enum Standing: Equatable {
    /// Not in the library: copy it under this name (the card's own, or a "-2" name when
    /// a different photo already has that name).
    case new(name: String)
    /// Already in the library, at this path inside it. `known`: this Mac imported and verified it.
    case present(path: String, known: Bool)
    /// Already imported, and since moved to the reject folder.
    case rejected(path: String, known: Bool)
    /// Imported and verified before, and no longer where it was put.
    case gone(path: String)
    /// Verified on this Mac and waiting for the server.
    case held(path: String)
}

final class LibraryIndex {
    let root: String
    let rejectFolder: String
    /// Folder (absolute) to its files: lower-case name to the name as stored. Shares fold
    /// case, so IMG_1.CR3 and img_1.cr3 are one name.
    private var listings: [String: [String: String]] = [:]
    /// Names taken by copies that are planned but not made yet (previews), with the card
    /// file that will fill each.
    private var planned: [String: String] = [:]

    init(root: String, rejectFolder: String) {
        self.root = root
        self.rejectFolder = rejectFolder
    }

    private func names(in dir: String) -> [String: String] {
        if let known = listings[dir] { return known }
        var map: [String: String] = [:]
        for name in listDirectory(dir) ?? [] {
            if isPartialName(name) {
                // A copy that was interrupted, by this app: remove it once it is a day old.
                let path = joinPath(dir, name)
                if let st = fileStat(path), st.isFile, st.modified.timeIntervalSinceNow < -86_400 { unlink(path) }
                continue
            }
            map[name.lowercased()] = name
        }
        listings[dir] = map
        return map
    }

    /// The reject folder inside `dir`, as it is spelled there ("_Rejected", "_rejected").
    private func rejectName(in dir: String) -> String? {
        let all = names(in: dir)
        for want in [rejectFolder.lowercased(), "_rejected"] where !want.isEmpty {
            if let actual = all[want], isDirectory(joinPath(dir, actual)) { return actual }
        }
        return nil
    }

    /// Records a copy that now exists, or (with `source`) one that is only planned or
    /// still being made: its name is taken, and until it exists the card file stands in
    /// for it when another photo of that name is compared with it.
    func noteAdded(folder: String, name: String, plannedFrom source: String? = nil) {
        let dir = joinPath(root, folder)
        var map = names(in: dir)
        map[name.lowercased()] = name
        listings[dir] = map
        planned[joinPath(dir, name).lowercased()] = source
    }

    /// Takes back a name that was noted for a copy that didn't come about.
    func noteRemoved(folder: String, name: String) {
        let dir = joinPath(root, folder)
        planned[joinPath(dir, name).lowercased()] = nil
        guard var map = listings[dir], map[name.lowercased()] == name else { return }
        map[name.lowercased()] = nil
        listings[dir] = map
    }

    /// Whether the file at `path` in the library is this very photo.
    private func identical(_ item: Item, _ path: String) -> Bool {
        let other = planned[path.lowercased()] ?? path
        if other == item.file.path { return true }
        guard let st = fileStat(other), st.isFile, st.size == item.file.size else { return false }
        return sameHeadAndTail(item.file.path, other, size: item.file.size)
    }

    func standing(of item: Item, folder: String, ledger: Ledger, includeGone: Bool) -> Standing {
        if item.held == nil, let r = ledger.record(kind: LedgerRecord.library, key: item.key) {
            if r.state == LedgerRecord.held {
                if let hold = r.hold, fileExists(hold) { return .held(path: hold) }
            } else if let dest = r.dest {
                let dir = (dest as NSString).deletingLastPathComponent
                let name = (dest as NSString).lastPathComponent
                let abs = joinPath(root, dir)
                if let actual = names(in: abs)[name.lowercased()] {
                    return .present(path: joinPath(dir, actual), known: true)
                }
                if let rej = rejectName(in: abs), let actual = names(in: joinPath(abs, rej))[name.lowercased()] {
                    return .rejected(path: joinPath(joinPath(dir, rej), actual), known: true)
                }
                if !includeGone { return .gone(path: dest) }
            }
        }
        let dir = joinPath(root, folder)
        let here = names(in: dir)
        let rej = rejectName(in: dir)
        let rejected = rej.map { names(in: joinPath(dir, $0)) } ?? [:]
        let (stem, ext) = splitName(item.file.name)
        for n in 1..<10_000 {
            let candidate = n == 1 ? item.file.name : (ext.isEmpty ? "\(stem)-\(n)" : "\(stem)-\(n).\(ext)")
            let inFolder = here[candidate.lowercased()]
            let inRejects = rejected[candidate.lowercased()]
            if let actual = inFolder, identical(item, joinPath(dir, actual)) {
                return .present(path: joinPath(folder, actual), known: false)
            }
            if let actual = inRejects, let rej = rej, identical(item, joinPath(joinPath(dir, rej), actual)) {
                return .rejected(path: joinPath(joinPath(folder, rej), actual), known: false)
            }
            if inFolder == nil && inRejects == nil {
                return .new(name: candidate)
            }
        }
        return .new(name: ext.isEmpty ? "\(stem)-\(randomHex(6))" : "\(stem)-\(randomHex(6)).\(ext)")
    }
}

// MARK: Preview

/// What an import would do with one file, worked out without copying anything.
enum Planned: Equatable {
    /// Copy into the library at this path (inside the library).
    case copy(dest: String)
    /// Would be copied to this folder; the library couldn't be reached to check for duplicates.
    case unchecked(dest: String)
    /// Upload to Immich (Immich itself is asked about duplicates when importing).
    case upload
    case present(path: String)
    case rejected(path: String)
    case gone(path: String)
    case held(path: String)
    case ignored

    /// Whether the import has work to do for this file.
    var isWork: Bool {
        switch self {
        case .copy, .unchecked, .upload: return true
        default: return false
        }
    }
}

/// Plans every item against the library (pass nil when it can't be reached).
/// `immichSetUp` false: pictures have nowhere to go and stay on the card.
func planImport(items: [Item], libraryRoot: String?, rejectFolder: String, ledger: Ledger, includeGone: Bool, immichSetUp: Bool = true) -> [Planned] {
    let index = libraryRoot.map { LibraryIndex(root: $0, rejectFolder: rejectFolder) }
    return items.map { item in
        switch item.route {
        case .ignored:
            return .ignored
        case .immich:
            if let r = ledger.record(kind: LedgerRecord.immich, key: item.key) {
                if r.state == LedgerRecord.imported { return .present(path: "Immich") }
                if let hold = r.hold, fileExists(hold) { return .held(path: hold) }
            }
            return immichSetUp ? .upload : .ignored
        case .library(let folder):
            guard let index = index else {
                if let r = ledger.record(kind: LedgerRecord.library, key: item.key) {
                    if r.state == LedgerRecord.held, let hold = r.hold, fileExists(hold) { return .held(path: hold) }
                    if r.state == LedgerRecord.imported, let dest = r.dest, !includeGone { return .present(path: dest) }
                }
                return .unchecked(dest: joinPath(folder, item.file.name))
            }
            switch index.standing(of: item, folder: folder, ledger: ledger, includeGone: includeGone) {
            case .new(let name):
                index.noteAdded(folder: folder, name: name, plannedFrom: item.file.path)
                return .copy(dest: joinPath(folder, name))
            case .present(let path, _): return .present(path: path)
            case .rejected(let path, _): return .rejected(path: path)
            case .gone(let path): return .gone(path: path)
            case .held(let path): return .held(path: path)
            }
        }
    }
}
