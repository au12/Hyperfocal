// The Mac's side of things that the import core doesn't know: where the app keeps its
// files, the log, and the keychain.

import Foundation
import Security

enum AppPaths {
    static let home = NSHomeDirectory()
    /// Settings and the import history.
    static let state = home + "/Library/Application Support/Hyperfocal Import"
    static var settings: String { settingsPath(state) }
    static var ledger: String { ledgerPath(state) }
    static let logFolder = home + "/Library/Logs/Hyperfocal Import"
    static var log: String { logFolder + "/import.log" }
}

let appVersion: String = {
    let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    return v.isEmpty || v.hasPrefix("__") ? "dev" : v
}()

/// A plain text log of everything an import did: ~/Library/Logs/Hyperfocal Import/import.log.
final class Log {
    static let shared = Log()
    private let queue = DispatchQueue(label: "com.au12.hyperfocal-import.log")
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    func write(_ line: String) {
        let now = Date()
        queue.async {
            let path = AppPaths.log
            try? FileManager.default.createDirectory(atPath: AppPaths.logFolder, withIntermediateDirectories: true)
            if let st = fileStat(path), st.size > 4_000_000 {
                try? FileManager.default.removeItem(atPath: path + ".1")
                try? FileManager.default.moveItem(atPath: path, toPath: path + ".1")
            }
            let text = Data("\(self.stamp.string(from: now))  \(line)\n".utf8)
            if let handle = FileHandle(forWritingAtPath: path) {
                handle.seekToEndOfFile()
                handle.write(text)
                handle.closeFile()
            } else {
                FileManager.default.createFile(atPath: path, contents: text)
            }
        }
    }

    /// Waits for what has been logged so far to be on disk (before quitting).
    func flush() {
        queue.sync {}
    }
}

/// The Immich API key and Hyperfocal's password, in the login keychain.
enum Keychain {
    static let service = "com.au12.hyperfocal-import"
    static let immichKey = "immich-api-key"
    static let hyperfocalPassword = "hyperfocal-password"

    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// HFIMPORT_NO_KEYCHAIN=1 leaves the keychain alone (the checks set it, so that they
    /// neither see a real key nor wait on a locked keychain).
    static let disabled = ProcessInfo.processInfo.environment["HFIMPORT_NO_KEYCHAIN"] == "1"

    static func get(_ account: String) -> String? {
        if disabled { return nil }
        var q = query(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Stores a secret; an empty one removes it. False when the keychain refused.
    @discardableResult
    static func set(_ account: String, _ value: String) -> Bool {
        if disabled { return true }
        let q = query(account)
        if value.isEmpty {
            let status = SecItemDelete(q as CFDictionary)
            return status == errSecSuccess || status == errSecItemNotFound
        }
        let data = Data(value.utf8)
        let update = SecItemUpdate(q as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        if update != errSecItemNotFound { return false }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrLabel as String] = "Hyperfocal Import (\(account))"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// What the command line needs from the Mac: the library through LibraryMount, secrets from the keychain.
func macPlatform() -> ToolPlatform {
    ToolPlatform(
        version: appVersion, home: AppPaths.home, stateFolder: AppPaths.state,
        library: { settings in try LibraryMount.ensure(settings, allowUI: false) { line in FileHandle.standardError.write(Data((line + "\n").utf8)) } },
        immichKey: { Keychain.get(Keychain.immichKey) }, hyperfocalPassword: { Keychain.get(Keychain.hyperfocalPassword) })
}
