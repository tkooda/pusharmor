import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// JSON writer for request bodies (signed as sent).
public indirect enum JOut: Sendable {
    case str(String)
    case int(Int64)
    case bool(Bool)
    case null
    case obj([(String, JOut)])
    case arr([JOut])

    public var text: String {
        switch self {
        case .str(let s): return StrictJSON.quote(s)
        case .int(let i): return String(i)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .obj(let m): return "{" + m.map { StrictJSON.quote($0.0) + ":" + $0.1.text }.joined(separator: ",") + "}"
        case .arr(let a): return "[" + a.map { $0.text }.joined(separator: ",") + "]"
        }
    }

    public var data: Data { Data(text.utf8) }

    /// {"$id": "$message", ..}
    public static func messages(_ m: [PeerId: String]) -> JOut {
        .obj(m.sorted { $0.key.text < $1.key.text }.map { ($0.key.text, .str($0.value)) })
    }
}

public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]   // lowercased names
    public var body: Data
    public init(status: Int, headers: [String: String], body: Data) {
        self.status = status
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        self.body = body
    }
}

public protocol HTTPTransport: Sendable {
    func perform(method: String, url: URL, headers: [String: String], body: Data, timeout: Double) async throws -> HTTPResponse
}

/// Send progress for a screen that shows it, set only for the duration of that send (task-local, so
/// no other call reports into it). `step` gets 25 (encrypted), 50 (request going out), 75 (request
/// sent), 100 (reply in); `retry` gets the number of the next try (2 or 3) before the wait for it.
public enum SendProgress {
    public static let encrypted = 25

    /// A file send's bar while the file is encrypted: from 0 to encrypted by the bytes read of `total`.
    public static func encryptStep(read: Int64, total: Int64) -> Int { bytePercent(read, total) * encrypted / 100 }

    /// `done` of `total` bytes as a percent, 0 to 100.
    public static func bytePercent(_ done: Int64, _ total: Int64) -> Int {
        total <= 0 ? 0 : Int(min(max(done, 0), total) * 100 / total)
    }
    @TaskLocal public static var step: (@Sendable (Int) -> Void)? = nil
    @TaskLocal public static var retry: (@Sendable (Int) -> Void)? = nil
}

#if !canImport(FoundationNetworking)
/// Reports 75 once the whole request body is sent.
final class BodySentDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let step: @Sendable (Int) -> Void
    init(_ step: @escaping @Sendable (Int) -> Void) { self.step = step }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64,
                    totalBytesExpectedToSend: Int64) {
        if totalBytesSent >= totalBytesExpectedToSend { step(75) }
    }
}
#endif

public struct URLSessionTransport: HTTPTransport {
    public init() {}
    public func perform(method: String, url: URL, headers: [String: String], body: Data, timeout: Double) async throws -> HTTPResponse {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if !body.isEmpty || method != "GET" { req.httpBody = body }
        #if canImport(FoundationNetworking)
        let (data, resp) = try await URLSession.shared.data(for: req)
        #else
        let (data, resp) = try await URLSession.shared.data(for: req, delegate: SendProgress.step.map { BodySentDelegate($0) })
        #endif
        guard let h = resp as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        var hs: [String: String] = [:]
        for (k, v) in h.allHeaderFields { hs[String(describing: k)] = String(describing: v) }
        return HTTPResponse(status: h.statusCode, headers: hs, body: data)
    }
}

/// A Worker reply.
public struct APIReply: Sendable {
    public let status: Int
    public let body: Data
    public let json: JSONValue?
    public var ok: Bool { (200 ..< 300).contains(status) }
    public var error: String? { json?["error"]?.stringValue }
    /// Clamped to 0...604800 (7 days) so a bad relay reply cannot trap a sleep or a clock sum.
    /// The wait hint: the Retry-After header only (whole seconds); the JSON body is not read for it.
    public var retryAfter: Int? { headerRetry.map { min(max($0, 0), APIReply.maxWait) } }
    public static let maxWait = 604800
    let headerRetry: Int?

    /// A Retry-After header value in whole seconds; nil when absent, zero, or not a plain integer
    /// (an HTTP date is not used): no hint, so the caller uses its own delay.
    public static func parseRetryHeader(_ s: String?) -> Int? {
        guard let t = s?.trimmingCharacters(in: .whitespaces), !t.isEmpty,
              t.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        let n = Int(t) ?? Int.max
        return n > 0 ? n : nil
    }
    /// The largest legal Worker reply is GET /v1/peers: at most 256 devices, each under 1500
    /// chars with a name entry of at most 1024 (MAX_NAME_ENTRY), plus "removed", stored under
    /// RM_JSON_MAX (32000 chars): under 420000 bytes in all. A body over this cap (1 MiB) is
    /// not parsed (json nil), like any other malformed reply.
    public static let maxBody = 1048576
    public init(status: Int, body: Data, retryAfterHeader: String? = nil) {
        self.status = status
        self.body = body
        self.headerRetry = APIReply.parseRetryHeader(retryAfterHeader)
        self.json = body.count <= APIReply.maxBody ? try? StrictJSON.parse(body) : nil
    }
}

public enum APIOutcome: Sendable {
    case reply(APIReply)          // any HTTP reply after the retry policy ran
    case network                  // no reply after the retry policy ran
    case keysUnusable             // the request could not be signed: nothing was sent

    public var reply: APIReply? {
        if case .reply(let r) = self { return r }
        return nil
    }
    public var isKeysUnusable: Bool {
        if case .keysUnusable = self { return true }
        return false
    }
    public var isClockSkew: Bool { reply?.status == 401 && reply?.error == "clock skew" }
}

/// The Worker's wait hint per call path (any method), kept in defaults (the App Group ones, so the app and
/// the extensions share it, and a later run sees it): no call to that path goes out before it ends.
public enum RetryHold {
    static func key(_ method: String, _ path: String) -> String {
        let p = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        return "retry_hold:" + p
    }

    /// Seconds left of the hint for this path, nil when none.
    public static func remaining(_ d: UserDefaults, method: String, path: String, nowMs: Int64) -> Int? {
        let k = key(method, path)
        let until = d.integer(forKey: k)
        if until == 0 { return nil }
        if Int64(until) <= nowMs {
            d.removeObject(forKey: k)
            return nil
        }
        return Int((Int64(until) - nowMs + 999) / 1000)
    }

    /// Keeps the hint of a reply of any status (status 0 = no reply), from its Retry-After header.
    public static func noteReply(_ d: UserDefaults, method: String, path: String, status: Int, body: Data?, header: String?,
                                 nowMs: Int64) {
        guard status != 0 else { return }
        if let w = APIReply(status: status, body: body ?? Data(), retryAfterHeader: header).retryAfter {
            note(d, method: method, path: path, seconds: w, nowMs: nowMs)
        }
    }

    /// Keeps a hint of `seconds` from now; a later end already kept stays.
    public static func note(_ d: UserDefaults, method: String, path: String, seconds: Int, nowMs: Int64) {
        guard seconds > 0 else { return }
        let k = key(method, path)
        let until = nowMs + Int64(min(seconds, APIReply.maxWait)) * 1000
        if Int64(d.integer(forKey: k)) < until { d.set(Int(until), forKey: k) }
    }
}

/// Retries. A 5xx reply or a network error: up to 3 tries in all, 1 s then 3 s apart.
/// A 429: up to 3 retries, backoff about 0.5 s, 1.5 s, 3 s, 8 s total budget; Retry-After
/// honored when it fits the budget.
public enum RetryPolicy {
    public static let delays: [Double] = [0.5, 1.5, 3.0]
    public static let budget: Double = 8
    public static let serverDelays: [Double] = [1, 3]

    /// Delay before the next try, or nil to stop. status nil = network error.
    public static func delay(retriesDone: Int, status: Int?, retryAfter: Int?, elapsed: Double) -> Double? {
        if status != 429 {
            if let s = status, !(500 ... 599).contains(s) { return nil }
            guard retriesDone < serverDelays.count else { return nil }
            // a wait hint on a 5xx: wait exactly the hint; one past the budget stops the loop (the hold keeps it)
            if let ra = retryAfter { return elapsed + Double(ra) <= budget ? Double(ra) : nil }
            return serverDelays[retriesDone]
        }
        guard retriesDone < delays.count else { return nil }
        var d = delays[retriesDone]
        if let ra = retryAfter { d = Double(ra) }
        return elapsed + d <= budget ? d : nil
    }
}

/// Background retries (the user is not waiting): the first retry at once, then 5 s, 10 s, 20 s,
/// ... doubling, at most 1 hour apart. A positive Retry-After still overrides the wait.
public enum BackgroundRetry {
    public static let first: Int64 = 5
    public static let cap: Int64 = 3600

    /// The wait (s) before retry number `n` (0 = the first retry) of one failure run.
    public static func wait(_ n: Int) -> Int64 {
        n <= 0 ? 0 : min(first << Int64(min(n - 1, 20)), cap)
    }
}

/// the app version that got HTTP 426, kept so the update screen shows on every launch
/// of that version; a mark left by another version is cleared.
public enum UpdateGate {
    public static let key = "update_required"

    public static func mark(_ d: UserDefaults, version: String) { d.set(version, forKey: key) }

    public static func required(_ d: UserDefaults, version: String) -> Bool {
        guard let seen = d.string(forKey: key) else { return false }
        if seen == version { return true }
        d.removeObject(forKey: key)
        return false
    }
}

/// The Worker API client: PA-Sig signing, PA-Epoch offset (unix seconds), retry policy.
public final class APIClient: @unchecked Sendable {
    public static let defaultBase = URL(string: "https://api.pusharmor.com")!
    /// "ios/<CFBundleShortVersionString>", sent as PA-Client on every request.
    public static let defaultClient = "ios/" + ((Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0")
    /// Posted (any thread) when the Worker answers 426: this app version is too old.
    public static let upgradeRequired = Notification.Name("PushArmorUpgradeRequired")
    let base: URL
    let client: String
    let transport: HTTPTransport
    let clockMs: @Sendable () -> Int64
    let sleep: @Sendable (Double) async -> Void
    private let lock = NSLock()
    private var _offset: Int64
    /// Where the Worker's wait hints are kept (nil: not kept).
    let holds: UserDefaults?
    public var onOffset: (@Sendable (Int64) -> Void)?

    public init(base: URL = APIClient.defaultBase, transport: HTTPTransport = URLSessionTransport(), offsetS: Int64 = 0,
                client: String = APIClient.defaultClient, holds: UserDefaults? = nil,
                clockMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) },
                sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.base = base
        self.client = client
        self.transport = transport
        self.holds = holds
        self._offset = APIClient.clampOffset(offsetS)
        self.clockMs = clockMs
        self.sleep = sleep
    }

    /// Worker clock minus local clock, in seconds.
    public var offsetS: Int64 {
        lock.lock(); defer { lock.unlock() }
        return _offset
    }

    func setOffset(_ o: Int64) {
        let o = APIClient.clampOffset(o)
        lock.lock()
        _offset = o
        lock.unlock()
        onOffset?(o)
    }

    /// PA-Epoch values taken as real: 1...9999999999 unix seconds (up to 10 digits, as the
    /// web extension and CLI accept). Any other value is ignored, so a bad reply cannot store
    /// an offset that overflows. A device clock far off (even 1970) still fits.
    static let maxEpochS: Int64 = 9_999_999_999

    /// Bounds an offset (also one read back from the DB) so offset * 1000 cannot overflow.
    static func clampOffset(_ o: Int64) -> Int64 { min(max(o, -maxEpochS), maxEpochS) }

    /// Estimate of Worker time in ms (PA-Time stays ms).
    public var workerNowMs: Int64 {
        let (t, over) = clockMs().addingReportingOverflow(offsetS * 1000)
        return over ? clockMs() : t
    }

    public enum Auth {
        case none
        /// PA-Time + PA-Sig; PA-ID when the id is given.
        case signed(PASigner, PeerId?)
        /// DELETE /v1/file/<id>: PA-ID, PA-Time, PA-Sig over the PA-FILE1 bytes of this file id.
        case fileDelete(PASigner, PeerId, String)
    }

    /// One call. `path` is the full signed path, starting with /v1. `retry` false = one try.
    public func call(_ method: String, _ path: String, body: Data = Data(), auth: Auth, retry: Bool = true,
                     timeout: Double = 15) async -> APIOutcome {
        let start = clockMs()
        // the Worker asked for a wait on this path and it has not ended: no call goes out
        if let d = holds, let w = RetryHold.remaining(d, method: method, path: path, nowMs: start) {
            return .reply(APIReply(status: 429, body: Data("{\"error\":\"rate limited\"}".utf8),
                                      retryAfterHeader: String(w)))
        }
        var retries = 0
        while true {
            var headers = ["Content-Type": "application/json", "PA-Client": client]
            if case .signed(let signer, let id) = auth {
                // a signing fault sends nothing: an unsigned request would only be refused
                guard let h = try? RequestSigning.headers(signer: signer, peerId: id, method: method, path: path,
                                                          timeMs: workerNowMs, body: body) else { return .keysUnusable }
                headers.merge(h) { $1 }
            }
            if case .fileDelete(let signer, let id, let fileId) = auth {
                guard let h = try? FileSig.deleteHeaders(signer: signer, peerId: id, timeMs: workerNowMs, id: fileId) else {
                    return .keysUnusable
                }
                headers.merge(h) { $1 }
            }
            var status: Int? = nil
            var reply: APIReply? = nil
            SendProgress.step?(50)
            do {
                let r = try await transport.perform(method: method, url: URL(string: path, relativeTo: base)!.absoluteURL,
                                                    headers: headers, body: body, timeout: timeout)
                if let e = r.headers["pa-epoch"], let sec = Int64(e), (1 ... APIClient.maxEpochS).contains(sec) {
                    setOffset(sec - clockMs() / 1000)
                }
                if r.status == 426 { NotificationCenter.default.post(name: APIClient.upgradeRequired, object: self) }
                reply = APIReply(status: r.status, body: r.body, retryAfterHeader: r.headers["retry-after"])
                status = r.status
                if let d = holds, let w = reply?.retryAfter {
                    RetryHold.note(d, method: method, path: path, seconds: w, nowMs: clockMs())
                }
                SendProgress.step?(100)
            } catch {
                status = nil
            }
            let elapsed = Double(clockMs() - start) / 1000
            guard retry, let d = RetryPolicy.delay(retriesDone: retries, status: status, retryAfter: reply?.retryAfter,
                                                   elapsed: elapsed) else {
                return reply.map { .reply($0) } ?? .network
            }
            retries += 1
            // a 5xx or network failure: the next try's number, as the Android client shows it
            if status != 429 { SendProgress.retry?(retries + 1) }
            await sleep(d)
        }
    }
}
