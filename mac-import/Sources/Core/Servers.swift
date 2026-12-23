// The two servers besides the share: Immich (the pictures go there through its API)
// and Hyperfocal (asked to check each copy where it lies, and to look for the new
// photos when an import is done).

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct HTTPResponse {
    var status: Int
    var body: Data
    var setCookie: String?

    var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }

    /// The server's own words for an error, when it sent any.
    var message: String? {
        if let m = json?["message"] as? String { return m }
        if let m = json?["message"] as? [String] { return m.joined(separator: "; ") }
        if let m = json?["error"] as? String { return m }
        return nil
    }
}

/// What the one waiting for a request wants, asked about ten times a second.
enum HTTPWatch {
    case carryOn
    /// Stop was pressed.
    case stop
    /// The connection can't be trusted any more (this Mac slept): cut it, to send again.
    case cut
}

enum HTTPFailure: Error {
    /// Cancelled: Stop.
    case stopped
    /// Cut by the one waiting for it, to be sent again.
    case cut
    case network(URLError)
}

/// Requests that wait for their answer, any number at a time. Never call from the main thread.
final class HTTP {
    private let configuration: URLSessionConfiguration
    private var session: URLSession
    private let lock = NSLock()
    private var inFlight: [Int: URLSessionTask] = [:]
    private var lastID = 0

    /// `idle`: how long a request may go without any data moving before it is given up.
    init(idle: TimeInterval = 60, connections: Int = 6) {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = idle
        c.timeoutIntervalForResource = 6 * 3600
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = connections
        configuration = c
        session = URLSession(configuration: c)
    }

    /// Stops every request in flight (the Stop button during a long upload).
    func cancel() {
        lock.lock()
        let tasks = Array(inFlight.values)
        lock.unlock()
        for task in tasks { task.cancel() }
    }

    /// Later requests open new connections. The ones kept open so far may be dead
    /// without anything having said so (after this Mac slept), and a request sent down
    /// one of those waits out its whole time limit.
    func renew() {
        lock.lock()
        let old = session
        session = URLSession(configuration: configuration)
        lock.unlock()
        old.finishTasksAndInvalidate()
    }

    /// Sends a request and waits for the answer. `watch` is asked about ten times a
    /// second, with the bytes of the body sent so far, whether to carry on.
    func send(_ request: URLRequest, upload body: Data? = nil, watch: ((_ sent: Int64) -> HTTPWatch)? = nil) -> Result<HTTPResponse, HTTPFailure> {
        final class Box: @unchecked Sendable { var value: Result<HTTPResponse, URLError> = .failure(URLError(.unknown)) }
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let handler: @Sendable (Data?, URLResponse?, Error?) -> Void = { data, response, error in
            if let http = response as? HTTPURLResponse, error == nil {
                box.value = .success(HTTPResponse(status: http.statusCode, body: data ?? Data(), setCookie: http.value(forHTTPHeaderField: "Set-Cookie")))
            } else {
                box.value = .failure((error as? URLError) ?? URLError(.badServerResponse))
            }
            done.signal()
        }
        lock.lock()
        let task: URLSessionTask
        if let body = body {
            task = session.uploadTask(with: request, from: body, completionHandler: handler)
        } else {
            task = session.dataTask(with: request, completionHandler: handler)
        }
        lastID += 1
        let id = lastID
        inFlight[id] = task
        lock.unlock()
        task.resume()

        var verdict = HTTPWatch.carryOn
        if let watch = watch {
            while done.wait(timeout: .now() + .milliseconds(100)) == .timedOut {
                verdict = watch(task.countOfBytesSent)
                if verdict != .carryOn {
                    task.cancel()
                    done.wait()
                    break
                }
            }
        } else {
            done.wait()
        }
        lock.lock()
        inFlight[id] = nil
        lock.unlock()

        switch (verdict, box.value) {
        case (.stop, _): return .failure(.stopped)
        case (.cut, _): return .failure(.cut)
        case (_, .success(let response)): return .success(response)
        case (_, .failure(let e)): return .failure(e.code == .cancelled ? .stopped : .network(e))
        }
    }
}

/// "10.0.10.5:2283/" and "https://photos.example.com/api" both become a clean base
/// address without a trailing slash or "/api". Nil when it isn't an address.
func normalizeServerURL(_ text: String) -> String? {
    var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty { return nil }
    if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") { s = "http://" + s }
    while s.hasSuffix("/") { s.removeLast() }
    if s.lowercased().hasSuffix("/api") { s.removeLast(4) }
    while s.hasSuffix("/") { s.removeLast() }
    guard let u = URL(string: s), let host = u.host, !host.isEmpty else { return nil }
    return s
}

private func describe(_ e: URLError, _ server: String, _ base: String) -> String {
    let host = URL(string: base)?.host ?? base
    switch e.code {
    case .cancelled: return "Stopped."
    case .timedOut: return "\(server) at \(host) didn't answer in time."
    case .cannotFindHost, .dnsLookupFailed: return "\(server)'s address \(host) wasn't found."
    case .cannotConnectToHost, .networkConnectionLost, .notConnectedToInternet: return "Couldn't reach \(server) at \(host)."
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
        return "\(server) at \(host) couldn't be reached securely (its certificate wasn't accepted)."
    default: return "Couldn't reach \(server) at \(host): \(e.localizedDescription)"
    }
}

// MARK: Immich

struct ImmichCheck: Equatable {
    /// Immich already has a file with this content.
    var exists: Bool
    var asset: String?
    /// …and it is in Immich's trash.
    var trashed: Bool
    /// Immich doesn't take this kind of file.
    var unsupported: Bool
}

final class ImmichClient {
    let base: String
    private let key: String
    let http: HTTP

    init?(url: String, key: String) {
        guard let base = normalizeServerURL(url) else { return nil }
        self.base = base
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // A minute without a byte moving in either direction and a request is given up
        // (and sent again): long enough for a thin link, short enough for a dead one.
        self.http = HTTP(idle: 60, connections: 8)
    }

    private func request(_ method: String, _ path: String, timeout: TimeInterval? = nil) -> URLRequest {
        var r = URLRequest(url: URL(string: base + "/api/" + path)!)
        r.httpMethod = method
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let timeout = timeout { r.timeoutInterval = timeout }
        return r
    }

    private func fail(_ r: HTTPResponse, _ doing: String) -> ImportError {
        switch r.status {
        case 200..<300:
            // "Fine", but not with what Immich says when it is: the answer was cut off on
            // its way (a Mac passes on a short answer without complaint), or something
            // else answered at this address. Either way it is not known how it went, as
            // when Immich doesn't answer at all, and asking again will tell.
            return ImportError(
                kind: .immich, message: "Immich's answer couldn't be read when it was asked to \(doing): it was cut off, or something else answered at \(base).",
                code: ImmichClient.notReached)
        case 401: return ImportError(kind: .immich, message: "Immich refused the API key.", code: 401)
        case 403: return ImportError(kind: .immich, message: "The Immich API key isn't allowed to \(doing). It needs the asset.upload permission.", code: 403)
        case 502, 503, 504:
            // What a proxy in front of Immich says while Immich restarts: not there right now, as if it hadn't answered.
            return ImportError(kind: .immich, message: "Immich isn't answering at the moment (status \(r.status)).", code: ImmichClient.notReached)
        default:
            let said = r.message.map { ": \($0)" } ?? ""
            return ImportError(kind: .immich, message: "Immich answered \(r.status) when asked to \(doing)\(said)", code: Int32(r.status))
        }
    }

    /// Codes of an ImportError of kind .immich, below zero when Immich didn't answer at all
    /// (as opposed to it answering with an error): not reached, or the request was cut
    /// on purpose because the connection couldn't be trusted (see HTTPWatch.cut).
    static let notReached: Int32 = -1
    static let cut: Int32 = -2

    private func send(_ r: URLRequest, upload: Data? = nil, watch: ((Int64) -> HTTPWatch)? = nil) throws -> HTTPResponse {
        switch http.send(r, upload: upload, watch: watch) {
        case .success(let response): return response
        case .failure(.stopped): throw ImportError(kind: .cancelled, message: "Stopped.")
        case .failure(.cut): throw ImportError(kind: .immich, message: "The connection to Immich was cut off when this Mac went to sleep.", code: ImmichClient.cut)
        case .failure(.network(let e)): throw ImportError(kind: .immich, message: describe(e, "Immich", base), code: ImmichClient.notReached)
        }
    }

    /// Is this an Immich server, and is it up? `timeout`: how long to wait for it, when
    /// that should be shorter than usual.
    func ping(timeout: TimeInterval? = nil) throws {
        let r = try send(request("GET", "server/ping", timeout: timeout))
        guard r.status == 200, (r.json?["res"] as? String) == "pong" else {
            throw ImportError(kind: .immich, message: "\(base) answered, but not like an Immich server (status \(r.status)).", code: Int32(r.status))
        }
    }

    /// Asks Immich which of these files (by SHA-1) it already has. Needs only the upload permission.
    /// Nothing to ask is never sent: Immich's query can't take an empty list (`checksum in ()`) and
    /// answers 500 "Failed to check bulk upload".
    func check(_ files: [(id: String, sha1: String)], watch: ((Int64) -> HTTPWatch)? = nil) throws -> [String: ImmichCheck] {
        var out: [String: ImmichCheck] = [:]
        guard !files.isEmpty else { return out }
        var start = 0
        repeat {
            let batch = Array(files[start..<min(start + 500, files.count)])
            var r = request("POST", "assets/bulk-upload-check")
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body = try JSONSerialization.data(withJSONObject: ["assets": batch.map { ["id": $0.id, "checksum": $0.sha1] }])
            let resp = try send(r, upload: body, watch: watch)
            guard resp.status == 200, let results = resp.json?["results"] as? [[String: Any]] else { throw fail(resp, "check for duplicates") }
            for x in results {
                guard let id = x["id"] as? String else { continue }
                let reject = (x["action"] as? String) == "reject"
                let reason = x["reason"] as? String
                out[id] = ImmichCheck(
                    exists: reject && reason == "duplicate", asset: x["assetId"] as? String, trashed: (x["isTrashed"] as? Bool) ?? false,
                    unsupported: reject && reason == "unsupported-format")
            }
            start += 500
        } while start < files.count
        return out
    }

    /// Immich's version ("3.2.1"), when it says. Anyone may ask.
    func version() -> String? {
        guard let r = try? send(request("GET", "server/version")), r.status == 200, let j = r.json,
            let major = j["major"] as? Int, let minor = j["minor"] as? Int, let patch = j["patch"] as? Int
        else { return nil }
        return "\(major).\(minor).\(patch)"
    }

    /// Checks the address and the key in one go, and returns Immich's version when it says.
    /// The key is tried with the question an import asks before each upload, which needs
    /// the same permission as the upload itself: does Immich have a file with this
    /// checksum? The checksum is one no file has. (The question has to hold something:
    /// see `check`.)
    @discardableResult
    func verifyAccess() throws -> String? {
        try ping()
        let probe = "hyperfocal-import-test"
        let answer = try check([(id: probe, sha1: randomHex(40))])
        guard answer[probe] != nil else {
            throw ImportError(kind: .immich, message: "Immich answered the check for duplicates, but not about the file it was asked about.", code: 200)
        }
        return version()
    }

    private static let stamp: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let stampLock = NSLock()

    /// A date as Immich reads it. (One formatter, used by several uploads at once.)
    private static func stamped(_ date: Date) -> String {
        stampLock.lock()
        defer { stampLock.unlock() }
        return stamp.string(from: date)
    }

    static func multipart(boundary: String, fields: [(String, String)], fileField: String, fileName: String, file: Data) -> Data {
        var body = Data()
        func add(_ s: String) { body.append(contentsOf: Array(s.utf8)) }
        for (name, value) in fields {
            add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n")
        }
        let safe = fileName.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
        add("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(safe)\"\r\nContent-Type: application/octet-stream\r\n\r\n")
        body.append(file)
        add("\r\n--\(boundary)--\r\n")
        return body
    }

    /// Uploads one file. Returns Immich's id for it and whether Immich already had it.
    /// `favorite`: it is a favorite from the start (which takes no more than the permission
    /// to upload; changing it later would).
    /// `watch` hears how much of it has been sent, about ten times a second.
    func upload(
        name: String, data: Data, sha1: String, created: Date, modified: Date, favorite: Bool = false, watch: ((Int64) -> HTTPWatch)? = nil
    ) throws -> (asset: String, duplicate: Bool) {
        // Immich before 4.0 requires the two device fields; 4.0 dropped them and ignores them.
        func attempt(deviceFields: Bool) throws -> HTTPResponse {
            let boundary = "hyperfocal-import-" + randomHex(24)
            var fields: [(String, String)] = []
            if deviceFields {
                fields.append(("deviceAssetId", "\(name)-\(data.count)".replacingOccurrences(of: " ", with: "")))
                fields.append(("deviceId", "Hyperfocal Import"))
            }
            fields.append(("fileCreatedAt", ImmichClient.stamped(created)))
            fields.append(("fileModifiedAt", ImmichClient.stamped(modified)))
            if favorite { fields.append(("isFavorite", "true")) }
            var r = request("POST", "assets")
            r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            r.setValue(sha1, forHTTPHeaderField: "x-immich-checksum")
            return try send(r, upload: ImmichClient.multipart(boundary: boundary, fields: fields, fileField: "assetData", fileName: name, file: data), watch: watch)
        }
        var resp = try attempt(deviceFields: true)
        if resp.status == 400, let m = resp.message?.lowercased(), m.contains("device") || m.contains("unrecognized") {
            resp = try attempt(deviceFields: false)
        }
        guard resp.status == 200 || resp.status == 201, let id = resp.json?["id"] as? String else { throw fail(resp, "upload \(name)") }
        return (id, (resp.json?["status"] as? String) == "duplicate")
    }
}

// MARK: Hyperfocal

/// What a look at Hyperfocal found (the Test in Settings).
struct HyperfocalReport {
    var version: String
    /// Whether it checks the copies made in the library where they lie. Nil: not looked
    /// at (that is turned off, or the library isn't connected).
    var checksCopies: Bool? = nil
    /// Why it doesn't, or why that isn't known.
    var why: String? = nil

    var sentence: String {
        let answers = "Hyperfocal \(version) answers."
        switch checksCopies {
        case true?: return answers + " It sees the library, so it checks each copy on the server and photos cross the network once."
        case false?: return answers + " \(why ?? "") Copies are read back over the network instead."
        case nil: return why.map { answers + " " + $0 } ?? answers
        }
    }
}

final class HyperfocalClient {
    let base: String
    private let password: String
    private let http = HTTP(idle: 30, connections: 8)
    private let lock = NSLock()
    /// The session cookie, once signed in.
    private var session: String?
    /// Where this Mac's library is inside Hyperfocal's photo folder, once that is known
    /// ("" when they are the same folder).
    private var libraryPlace: String?

    /// What `/api/status` lists under `features` when Hyperfocal can hash a copy where it lies.
    static let checksCopiesFeature = "import-checksum"

    init?(url: String, password: String) {
        guard let base = normalizeServerURL(url) else { return nil }
        self.base = base
        self.password = password
    }

    private func send(
        _ method: String, _ path: String, json: [String: Any]? = nil, cookie: String? = nil, timeout: TimeInterval? = nil,
        watch: ((Int64) -> HTTPWatch)? = nil
    ) throws -> HTTPResponse {
        var r = URLRequest(url: URL(string: base + "/api/" + path)!)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let cookie = cookie { r.setValue(cookie, forHTTPHeaderField: "Cookie") }
        if let timeout = timeout { r.timeoutInterval = timeout }
        var body: Data? = nil
        if let json = json {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            body = try JSONSerialization.data(withJSONObject: json)
        }
        switch http.send(r, upload: body, watch: watch) {
        case .success(let response): return response
        case .failure(.network(let e)): throw ImportError(kind: .hyperfocal, message: describe(e, "Hyperfocal", base), code: -1)
        case .failure: throw ImportError(kind: .hyperfocal, message: "Stopped.", code: -1)
        }
    }

    private var currentSession: String? {
        lock.lock()
        defer { lock.unlock() }
        return session
    }

    /// Signs in and returns the session cookie to send along (kept for what follows).
    private func login(timeout: TimeInterval? = nil) throws -> String {
        guard !password.isEmpty else {
            throw ImportError(kind: .hyperfocal, message: "Hyperfocal asks for its password. Enter it in Settings.", code: 401)
        }
        let r = try send("POST", "login", json: ["password": password], timeout: timeout)
        guard r.status == 200 else {
            throw ImportError(kind: .hyperfocal, message: r.status == 401 ? "Hyperfocal refused the password." : "Hyperfocal answered \(r.status) at sign-in.", code: Int32(r.status))
        }
        guard let cookie = r.setCookie?.split(separator: ";").first.map(String.init), cookie.hasPrefix("hf_session=") else {
            throw ImportError(kind: .hyperfocal, message: "Hyperfocal accepted the password but sent no session.", code: 0)
        }
        lock.lock()
        session = cookie
        lock.unlock()
        return cookie
    }

    /// Sends with the session when there is one, and signs in first (once) when
    /// Hyperfocal asks for that.
    private func call(
        _ method: String, _ path: String, json: [String: Any]? = nil, timeout: TimeInterval? = nil, watch: ((Int64) -> HTTPWatch)? = nil
    ) throws -> HTTPResponse {
        let r = try send(method, path, json: json, cookie: currentSession, timeout: timeout, watch: watch)
        guard r.status == 401 else { return r }
        return try send(method, path, json: json, cookie: try login(timeout: timeout), timeout: timeout, watch: watch)
    }

    /// What Hyperfocal says about itself, signed in when it has a password.
    private func status(timeout: TimeInterval? = nil) throws -> [String: Any] {
        func ask() throws -> [String: Any] {
            let r = try send("GET", "status", cookie: currentSession, timeout: timeout)
            guard r.status == 200, let j = r.json, j["version"] is String else {
                throw ImportError(kind: .hyperfocal, message: "\(base) answered, but not like Hyperfocal (status \(r.status)).", code: Int32(r.status))
            }
            return j
        }
        let first = try ask()
        guard (first["logged_in"] as? Bool) == false else { return first }
        _ = try login(timeout: timeout)
        return try ask()
    }

    /// Hyperfocal's version, after checking that the password (when it has one) works.
    func version() throws -> String {
        (try status()["version"] as? String) ?? ""
    }

    /// Asks Hyperfocal to look for new folders and photos now instead of at its next scheduled scan.
    func requestRescan() throws {
        let r = try call("POST", "rescan", json: [:])
        guard r.status == 200 else {
            let said = r.message.map { ": \($0)" } ?? ""
            throw ImportError(kind: .hyperfocal, message: "Hyperfocal answered \(r.status) when asked to rescan\(said)", code: Int32(r.status))
        }
    }

    // MARK: Checking copies where they lie

    /// Hyperfocal's SHA-256 of the copy in progress at this path inside its photo
    /// folder, when it has a file of exactly this size there; nil when it hasn't. Throws
    /// when it can't be asked.
    func checksum(path: String, size: Int64, timeout: TimeInterval? = nil, watch: ((Int64) -> HTTPWatch)? = nil) throws -> String? {
        // Long enough for a server that reads a large file off a slow disk.
        let patience = timeout ?? min(600, 20 + Double(size) / 20e6)
        let r = try call("POST", "import/checksum", json: ["path": path, "size": size], timeout: patience, watch: watch)
        switch r.status {
        case 200:
            guard let j = r.json, let sha = j["sha256"] as? String, sha.count == 64, let there = j["size"] as? NSNumber, there.int64Value == size
            else { return nil }
            return sha.lowercased()
        case 404, 409:
            return nil
        default:
            let said = r.message.map { ": \($0)" } ?? ""
            throw ImportError(kind: .hyperfocal, message: "Hyperfocal answered \(r.status) when asked for a copy's checksum\(said)", code: Int32(r.status))
        }
    }

    /// Finds out whether Hyperfocal can check copies made in this library folder, and
    /// where that folder is inside Hyperfocal's own photo folder: a small file is left
    /// in the library, Hyperfocal is asked for its checksum at each of the places it
    /// could be, and the file is taken away again. Nil when Hyperfocal sees it;
    /// otherwise why copies can't be checked there, as a sentence.
    func findLibrary(_ library: String, places: [String]) -> String? {
        let features: [String]
        do {
            features = (try status(timeout: 6)["features"] as? [String]) ?? []
        } catch {
            return "Hyperfocal couldn't be asked to check copies: \(error)"
        }
        guard features.contains(HyperfocalClient.checksCopiesFeature) else {
            return "This Hyperfocal doesn't check copies yet (a newer version does)."
        }
        // Left over from a look that was cut short, a day or more ago.
        for name in listDirectory(library) ?? [] where name.hasPrefix(".hyperfocal-import.") && isPartialName(name) {
            let path = joinPath(library, name)
            if let st = fileStat(path), st.isFile, st.modified.timeIntervalSinceNow < -86_400 { unlink(path) }
        }
        let name = ".hyperfocal-import.\(randomHex(8)).hfpart"
        let path = joinPath(library, name)
        let content = Array("Hyperfocal Import left this for a moment to see whether Hyperfocal looks at this folder. \(randomHex(32))\n".utf8)
        let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        guard fd >= 0 else {
            return "Hyperfocal couldn't be asked to check copies: nothing could be written in \(library) (\(String(cString: strerror(errno))))."
        }
        defer { unlink(path) }
        let written = content.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        _ = fsync(fd)
        guard close(fd) == 0, written == content.count else {
            return "Hyperfocal couldn't be asked to check copies: nothing could be written in \(library)."
        }
        let want = sha256Hex(Data(content))
        for place in places {
            do {
                if try checksum(path: joinPath(place, name), size: Int64(content.count), timeout: 10) == want {
                    lock.lock()
                    libraryPlace = place
                    lock.unlock()
                    return nil
                }
            } catch {
                return "Hyperfocal couldn't be asked to check copies: \(error)"
            }
        }
        return "Hyperfocal doesn't see the library folder \(library) (its own photo folder is another one, or it holds this one somewhere this app didn't look)."
    }

    /// What the Test for Hyperfocal finds: that it answers (and takes the password), and
    /// whether it can check the copies made in this library. `library`: the library
    /// folder as this Mac has it, nil when it isn't connected. Throws when Hyperfocal
    /// doesn't answer or refuses the password.
    func report(checkCopies: Bool, library: String?, places: [String]) throws -> HyperfocalReport {
        var report = HyperfocalReport(version: try version())
        guard checkCopies else { return report }
        guard let library = library else {
            report.why = "Whether it can check copies in the library shows once the library is connected."
            return report
        }
        report.why = findLibrary(library, places: places)
        report.checksCopies = report.why == nil
        return report
    }

    /// This Hyperfocal as the server that checks copies where they lie.
    /// `places`: where this Mac's library may be inside Hyperfocal's photo folder, most
    /// likely first ("" when they are the same folder).
    func copyChecker(places: [String] = [""]) -> CopyChecker {
        CopyChecker(
            prepare: { library in self.findLibrary(library, places: places) },
            sha256: { path, size, watch in
                self.lock.lock()
                let place = self.libraryPlace
                self.lock.unlock()
                guard let place = place else { return nil }
                return (try? self.checksum(path: joinPath(place, path), size: size, watch: watch)) ?? nil
            },
            renew: { self.http.renew() })
    }
}
