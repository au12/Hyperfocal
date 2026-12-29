// Check for Updates: asks GitHub for the newest build (Core/Update.swift), and when it is
// newer than this one downloads its HyperfocalImport.pkg, checks that it is signed with
// this app's Developer ID and notarized, and installs it with macOS's `installer` (one
// administrator password prompt). The package's own scripts do the rest: its preinstall
// asks this copy to quit (SIGTERM, as install.sh does), and its last step opens the new one.

import AppKit
import Foundation
import Security

final class Updater: ObservableObject {
    static let shared = Updater()

    enum State: Equatable {
        case idle
        case checking
        case upToDate(String)
        case downloading(String)
        case verifying(String)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var state: State = .idle

    var busy: Bool {
        switch state {
        case .checking, .downloading, .verifying, .installing: return true
        default: return false
        }
    }

    /// The team whose Developer ID must have signed a package: this app's own, or (for a
    /// development build, which is signed ad hoc) the one CI signs releases with.
    static let releaseTeam = "XN45E4A76F"
    private lazy var team: String = Self.ownTeamID() ?? Self.releaseTeam

    private var reset: DispatchWorkItem?
    private let work = DispatchQueue(label: "com.au12.hyperfocal-import.update")

    private func set(_ s: State, clearAfter seconds: Double? = nil) {
        reset?.cancel()
        state = s
        guard let seconds = seconds else { return }
        let item = DispatchWorkItem { [weak self] in
            if self?.state == s { self?.state = .idle }
        }
        reset = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func fail(_ why: String) {
        Log.shared.write("Update: \(why)")
        set(.failed(why))
    }

    // MARK: Checking

    func checkAndInstall() {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !busy else { return }
        set(.checking)
        Log.shared.write("Checking for a newer Hyperfocal Import (this is \(appVersion)).")
        var request = URLRequest(url: latestBuildAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Hyperfocal-Import/\(appVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, response, error in
            DispatchQueue.main.async { self.checked(data, response, error) }
        }.resume()
    }

    private func checked(_ data: Data?, _ response: URLResponse?, _ error: Error?) {
        if let error = error {
            fail("GitHub couldn't be reached (\(error.localizedDescription)).")
            return
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let data = data else {
            fail(status == 403 || status == 429 ? "GitHub is turning checks away for now (too many from this network). Try again in a while." : "GitHub answered \(status).")
            return
        }
        let build: AvailableBuild
        do {
            build = try parseLatestBuild(data)
        } catch {
            fail("\(error)")
            return
        }
        guard isNewerVersion(build.version, than: appVersion) else {
            Log.shared.write("Update: up to date (the newest build is \(build.version)).")
            set(.upToDate(appVersion), clearAfter: 6)
            return
        }
        Log.shared.write("Update: \(build.version) is available; downloading \(build.package.absoluteString).")
        download(build)
    }

    // MARK: Downloading and checking the package

    private static var downloadFolder: URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches")
        return caches.appendingPathComponent("com.au12.hyperfocal-import/Updates", isDirectory: true)
    }

    private func download(_ build: AvailableBuild) {
        set(.downloading(build.version))
        var request = URLRequest(url: build.package, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Hyperfocal-Import/\(appVersion)", forHTTPHeaderField: "User-Agent")
        URLSession.shared.downloadTask(with: request) { temp, response, error in
            // The temporary file is gone once this returns: move it now.
            let result: Kept
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error = error {
                result = .failure("The download stopped (\(error.localizedDescription)).")
            } else if status != 200 || temp == nil {
                result = .failure("GitHub answered \(status) for the package.")
            } else {
                result = Self.keep(temp!, build: build)
            }
            DispatchQueue.main.async {
                switch result {
                case .failure(let why): self.fail(why)
                case .success(let pkg): self.verify(pkg, build: build)
                }
            }
        }.resume()
    }

    private enum Kept {
        case success(URL)
        case failure(String)
    }

    private static func keep(_ temp: URL, build: AvailableBuild) -> Kept {
        let fm = FileManager.default
        let folder = downloadFolder
        // Only the package being installed is kept: earlier ones go.
        try? fm.removeItem(at: folder)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let dest = folder.appendingPathComponent("HyperfocalImport-\(build.version).pkg")
            try fm.moveItem(at: temp, to: dest)
            let attributes = try? fm.attributesOfItem(atPath: dest.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? -1
            if build.size > 0 && size != build.size {
                return .failure("The package arrived with \(size) bytes, not the \(build.size) GitHub gives.")
            }
            return .success(dest)
        } catch {
            return .failure("The package couldn't be saved (\(error.localizedDescription)).")
        }
    }

    private func verify(_ pkg: URL, build: AvailableBuild) {
        set(.verifying(build.version))
        let team = self.team
        work.async {
            let problem = Self.signatureProblem(pkg.path, team: team)
            DispatchQueue.main.async {
                if let problem = problem {
                    self.fail(problem)
                } else {
                    Log.shared.write("Update: the package is signed by team \(team) and notarized.")
                    self.install(pkg, build: build)
                }
            }
        }
    }

    /// Why the package mustn't be installed, or nil: it has to be signed with a Developer ID
    /// Installer certificate of `team` and pass Gatekeeper (notarized) before root runs it.
    static func signatureProblem(_ path: String, team: String) -> String? {
        let sig = run("/usr/sbin/pkgutil", ["--check-signature", path])
        let lines = sig.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard sig.status == 0, lines.contains(where: { $0.hasPrefix("Status: signed by a developer certificate issued by Apple for distribution") }) else {
            return "The downloaded package isn't signed for distribution, so it wasn't installed."
        }
        guard let leaf = lines.first(where: { $0.hasPrefix("1. ") }), leaf.contains("Developer ID Installer:"), leaf.hasSuffix("(\(team))") else {
            return "The downloaded package is signed by someone else, so it wasn't installed."
        }
        let gate = run("/usr/sbin/spctl", ["--assess", "--type", "install", path])
        guard gate.status == 0 else {
            return "macOS's Gatekeeper refused the downloaded package (\(gate.output.trimmingCharacters(in: .whitespacesAndNewlines))), so it wasn't installed."
        }
        return nil
    }

    // MARK: Installing

    private func install(_ pkg: URL, build: AvailableBuild) {
        set(.installing(build.version))
        let command = "/usr/sbin/installer -pkg \(shellQuoted(pkg.path)) -target /"
        let script = "do shell script \(appleScriptQuoted(command)) with prompt \(appleScriptQuoted("Hyperfocal Import is updating itself to \(build.version).")) with administrator privileges"
        // Its own process, so it carries on when the package's preinstall quits this copy.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", script]
        let err = Pipe()
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        p.terminationHandler = { proc in
            let text = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            DispatchQueue.main.async { self.installed(status: proc.terminationStatus, message: text, build: build) }
        }
        do {
            try p.run()
            Log.shared.write("Update: installing \(build.version) (macOS asks for an administrator's password).")
        } catch {
            fail("The installer couldn't be started (\(error.localizedDescription)).")
        }
    }

    private func installed(status: Int32, message: String, build: AvailableBuild) {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if status != 0 {
            if text.contains("-128") {
                Log.shared.write("Update: cancelled at the password prompt.")
                set(.idle)
            } else {
                fail("The installer stopped: \(text.isEmpty ? "status \(status)" : text)")
            }
            return
        }
        // The package's preinstall normally quits this copy before this point. If it is
        // still running, the new copy is in /Applications: open that one and quit.
        Log.shared.write("Update: \(build.version) installed; opening it.")
        Log.shared.flush()
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        relaunch.arguments = ["-c", "while /bin/kill -0 \(getpid()) 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"/Applications/Hyperfocal Import.app\""]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    // MARK: Helpers

    private static func ownTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code = code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode = staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any]
        else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        do { try p.run() } catch { return (-1, "\(error)") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }
}

private func shellQuoted(_ s: String) -> String {
    "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

private func appleScriptQuoted(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}
