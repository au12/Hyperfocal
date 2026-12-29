// Which build of the app is the newest: GitHub's rolling `import-latest` pre-release,
// which mac-import.yml updates in place on every build ("Hyperfocal Import 1.1.N for Mac
// (latest build)", with HyperfocalImport.pkg). The app's side (download, signature check,
// install) is in App/Updater.swift.

import Foundation

let latestBuildAPI = URL(string: "https://api.github.com/repos/au12/Hyperfocal/releases/tags/import-latest")!
let updatePackageName = "HyperfocalImport.pkg"
/// Only packages from this repository's releases are fetched.
let updateDownloadPrefix = "https://github.com/au12/Hyperfocal/releases/download/"

struct AvailableBuild: Equatable {
    let version: String
    let package: URL
    /// The package's size as GitHub gives it (0 when not given).
    let size: Int64
}

enum UpdateCheckError: Error, Equatable, CustomStringConvertible {
    case unreadable
    case noVersion
    case noPackage
    case packageNotReady
    case foreignPackage(String)

    var description: String {
        switch self {
        case .unreadable: return "GitHub's answer about the newest build couldn't be read."
        case .noVersion: return "The newest build on GitHub doesn't say its version."
        case .noPackage: return "The newest build on GitHub has no \(updatePackageName)."
        case .packageNotReady: return "The newest build is still being uploaded. Try again in a minute."
        case .foreignPackage(let url): return "The newest build's package isn't on Hyperfocal's releases (\(url))."
        }
    }
}

/// The first version-looking run of digits and dots in a release title ("Hyperfocal Import
/// 1.1.31 for Mac (latest build)" → "1.1.31").
func versionInTitle(_ title: String) -> String? {
    guard let r = title.range(of: #"\d+(\.\d+)+"#, options: .regularExpression) else { return nil }
    return String(title[r])
}

/// Reads GitHub's answer for the `import-latest` release.
func parseLatestBuild(_ data: Data) throws -> AvailableBuild {
    guard let json = try? JSONSerialization.jsonObject(with: data), let release = json as? [String: Any] else {
        throw UpdateCheckError.unreadable
    }
    guard let title = release["name"] as? String, let version = versionInTitle(title) else { throw UpdateCheckError.noVersion }
    let assets = release["assets"] as? [[String: Any]] ?? []
    guard let asset = assets.first(where: { ($0["name"] as? String) == updatePackageName }) else { throw UpdateCheckError.noPackage }
    // `--clobber` replaces an asset by deleting it and uploading again: "starter" until done.
    if let state = asset["state"] as? String, state != "uploaded" { throw UpdateCheckError.packageNotReady }
    guard let link = asset["browser_download_url"] as? String else { throw UpdateCheckError.noPackage }
    guard link.hasPrefix(updateDownloadPrefix), !link.contains(".."), let url = URL(string: link) else {
        throw UpdateCheckError.foreignPackage(link)
    }
    let size = (asset["size"] as? NSNumber)?.int64Value ?? 0
    return AvailableBuild(version: version, package: url, size: size)
}

/// Whether `candidate` is a later version than `current`, part by part ("1.1.31" > "1.1.9",
/// "1.2" > "1.1.40", "1.1" == "1.1.0"). A current version that isn't numbers and dots (a
/// development build says "dev") is older than any release.
func isNewerVersion(_ candidate: String, than current: String) -> Bool {
    func parts(_ v: String) -> [Int]? {
        let p = v.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return p.isEmpty || p.contains(where: { $0 == nil }) ? nil : p.map { $0! }
    }
    guard let new = parts(candidate) else { return false }
    guard let old = parts(current) else { return true }
    for i in 0..<max(new.count, old.count) {
        let a = i < new.count ? new[i] : 0
        let b = i < old.count ? old[i] : 0
        if a != b { return a > b }
    }
    return false
}
