// Sidecars: the files an editor keeps next to a RAW photo (DxO PhotoLab's
// IMG_0001.CR3.dop, an XMP from Lightroom, Capture One, darktable or Excire). With the
// setting on (it is by default) they travel with their photo: into the library, renamed
// as the photo is (IMG_0001-2.CR3.dop when the photo became IMG_0001-2.CR3), into the
// holding folder and out of it again. A sidecar never replaces a file already there.

import Foundation

/// The names a sidecar of this photo may have, in lower case: `IMG_0001.CR3.xmp`,
/// `IMG_0001.CR3.dop` (DxO), `IMG_0001.xmp` (Lightroom, Capture One, Excire).
func sidecarCandidates(of photo: String) -> [String] {
    let lower = photo.lowercased()
    let stem = splitName(lower).stem
    return [lower + ".xmp", lower + ".dop", stem + ".xmp"]
}

/// The sidecars of each RAW file among these names (one folder's listing): for each
/// photo name, the sidecar names found, as they are spelled. A sidecar goes with one
/// photo only: `IMG_0001.xmp` beside both IMG_0001.CR3 and IMG_0001.DNG goes with the
/// first of them (the listing's order).
func sidecarsByPhoto(_ names: [String]) -> [String: [String]] {
    var byLower: [String: String] = [:]
    for n in names { byLower[n.lowercased()] = n }
    var taken: Set<String> = []
    var out: [String: [String]] = [:]
    for photo in names where fileKind(name: photo) == .raw {
        for candidate in sidecarCandidates(of: photo) {
            guard let actual = byLower[candidate], !taken.contains(candidate) else { continue }
            taken.insert(candidate)
            out[photo, default: []].append(actual)
        }
    }
    return out
}

/// What a sidecar is called next to the photo's copy: `photo` is the photo's name where
/// the sidecar was found, `copy` the name its copy got. `IMG_0001.CR3.dop` with the copy
/// `IMG_0001-2.CR3` is `IMG_0001-2.CR3.dop`; `IMG_0001.xmp` is `IMG_0001-2.xmp`. The
/// sidecar's own extension keeps its case.
func sidecarName(_ sidecar: String, photo: String, copy: String) -> String {
    let lower = sidecar.lowercased()
    if lower.hasPrefix(photo.lowercased() + ".") {
        return copy + String(sidecar.dropFirst(photo.count))
    }
    let stem = splitName(photo).stem
    if lower.hasPrefix(stem.lowercased() + ".") {
        return splitName(copy).stem + String(sidecar.dropFirst(stem.count))
    }
    return sidecar
}

/// The sidecars beside a photo file on disk (a held copy being delivered).
func sidecarsBeside(_ path: String) -> [SourceFile] {
    let dir = (path as NSString).deletingLastPathComponent
    let photo = (path as NSString).lastPathComponent
    guard let names = listDirectory(dir) else { return [] }
    let found = sidecarsByPhoto([photo] + names.filter { fileKind(name: $0) != .raw && !$0.hasPrefix(".") })[photo] ?? []
    return found.compactMap { name in
        let p = joinPath(dir, name)
        guard let st = fileStat(p), st.isFile else { return nil }
        return SourceFile(path: p, rel: p, name: name, size: st.size, created: st.created, modified: st.modified, mtimeNanos: st.mtimeNanos, kind: .other)
    }
}
