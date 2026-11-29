import XCTest
@testable import PushArmorCore

final class APITests: XCTestCase {
    final class Recorder: @unchecked Sendable {
        var sleeps: [Double] = []
    }

    func client(_ w: FakeWorker, _ rec: Recorder) -> APIClient {
        APIClient(base: URL(string: "https://api.test")!, transport: w, clockMs: { 1761300000000 }, sleep: { rec.sleeps.append($0) })
    }

    func testRetryOn429HonorsRetryAfterAnd503Backoff() async {
        let w = FakeWorker(), rec = Recorder()
        let api = client(w, rec)
        w.script("POST", "/v1/auth/email", 429, "{\"error\":\"rate limited\"}", retryAfter: "2")
        w.script("POST", "/v1/auth/email", 503, "{\"error\":\"unavailable\"}")
        w.script("POST", "/v1/auth/email", 200, "{\"request_token\":\"rt\"}")
        let r = await AuthClient(api: api).emailStart(email: "A@B.com", signPub: SoftwareSigner().publicKey, purpose: .register, turnstile: "t")
        XCTAssertEqual(r, .requestToken("rt"))
        XCTAssertEqual(rec.sleeps, [2, 3])
    }

    /// an extreme Retry-After is clamped to 0...604800 before any sleep or clock sum.
    func testExtremeRetryAfterIsClamped() async {
        func ra(_ v: String) -> Int? { APIReply(status: 429, body: Data("{}".utf8), retryAfterHeader: v).retryAfter }
        XCTAssertNil(ra("-5"))
        XCTAssertNil(ra("0"))
        XCTAssertNil(ra("00"))
        XCTAssertNil(ra("abc"))
        XCTAssertNil(ra(""))
        XCTAssertNil(APIReply.parseRetryHeader("0"))
        XCTAssertEqual(APIReply.parseRetryHeader("1"), 1)
        XCTAssertEqual(ra("9223372036854775807"), 604800)
        XCTAssertEqual(ra("99999999999999999999999"), 604800)
        XCTAssertNil(ra("Wed, 21 Oct 2026 07:28:00 GMT"))
        XCTAssertEqual(ra(" 7 "), 7)
        XCTAssertEqual(ra("3600"), 3600)
        XCTAssertEqual(ra("259200"), 259200)   // 3 days in full
        XCTAssertEqual(ra("864000"), 604800)   // 10 days clamps to 7
        // a 5xx with a hint longer than the budget is not retried early
        XCTAssertNil(RetryPolicy.delay(retriesDone: 0, status: 503, retryAfter: 60, elapsed: 0))
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 0, status: 503, retryAfter: 5, elapsed: 0), 5)
        // a 5xx hint shorter than the local delay is waited exactly, not the local 3 s
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 1, status: 503, retryAfter: 1, elapsed: 0), 1)
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 0, status: 503, retryAfter: 0, elapsed: 0), 0)
        XCTAssertNil(RetryPolicy.delay(retriesDone: 0, status: 429, retryAfter: 259200, elapsed: 0))
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 0, status: 429, retryAfter: ra("0"), elapsed: 0), 0.5)
        let w = FakeWorker(), rec = Recorder()
        let api = client(w, rec)
        w.script("POST", "/v1/auth/email", 429, "{\"error\":\"rate limited\"}", retryAfter: "0")
        w.script("POST", "/v1/auth/email", 200, "{\"request_token\":\"rt\"}")
        let r = await AuthClient(api: api).emailStart(email: "a@b.com", signPub: SoftwareSigner().publicKey, purpose: .register, turnstile: "t")
        XCTAssertEqual(r, .requestToken("rt"))
        XCTAssertEqual(rec.sleeps, [0.5])
        w.script("POST", "/v1/auth/email", 429, "{\"error\":\"rate limited\"}", retryAfter: "9223372036854775807")
        let r2 = await AuthClient(api: api).emailStart(email: "a@b.com", signPub: SoftwareSigner().publicKey, purpose: .register, turnstile: "t")
        XCTAssertEqual(r2, .rateLimited(604800))
        XCTAssertEqual(rec.sleeps, [0.5])
    }

    /// a body over the largest legal reply size is not parsed; one at the cap is.
    func testReplyBodyOverTheCapIsNotParsed() {
        func body(_ n: Int) -> Data { Data(("{\"a\":\"" + String(repeating: "x", count: n - 8) + "\"}").utf8) }
        XCTAssertEqual(body(APIReply.maxBody).count, APIReply.maxBody)
        XCTAssertNotNil(APIReply(status: 200, body: body(APIReply.maxBody)).json)
        let r = APIReply(status: 200, body: body(APIReply.maxBody + 1))
        XCTAssertNil(r.json)
        XCTAssertFalse(Core.fetchOk(.reply(r)))
    }

    /// a 5xx reply or a network error: 3 tries in all, 1 s then 3 s apart, then the last result.
    func testServerErrorRetriedThreeTries() async {
        let w = FakeWorker(), rec = Recorder()
        let api = client(w, rec)
        for _ in 0 ..< 3 { w.script("POST", "/v1/auth/email", 502, "{\"error\":\"email send failed\"}") }
        let r = await AuthClient(api: api).emailStart(email: "a@b.com", signPub: SoftwareSigner().publicKey, purpose: .register, turnstile: "t")
        XCTAssertEqual(r, .emailSendFailed)
        XCTAssertEqual(w.count("POST", "/v1/auth/email"), 3)
        XCTAssertEqual(rec.sleeps, [1, 3])
        // a 500 then a good reply: one retry
        w.script("POST", "/v1/auth/email", 500, "{}")
        w.script("POST", "/v1/auth/email", 200, "{\"request_token\":\"rt\"}")
        let r2 = await AuthClient(api: api).emailStart(email: "a@b.com", signPub: SoftwareSigner().publicKey, purpose: .register, turnstile: "t")
        XCTAssertEqual(r2, .requestToken("rt"))
        XCTAssertEqual(rec.sleeps, [1, 3, 1])
        // no reply at all: 3 tries, then network
        rec.sleeps = []
        w.offline = true
        let out = await api.call("GET", "/v1/x", auth: .none)
        guard case .network = out else { return XCTFail("expected network, got \(out)") }
        XCTAssertEqual(rec.sleeps, [1, 3])
    }

    /// Apple sign-in with a single-use authorization code is sent once: no retry on 5xx.
    func testAppleTokenWithCodeIsNotRetried() async {
        let w = FakeWorker(), rec = Recorder()
        let api = client(w, rec)
        for _ in 0 ..< 3 { w.script("POST", "/v1/auth/apple/token", 503, "{\"error\":\"unavailable\"}") }
        _ = await AuthClient(api: api).appleToken(idToken: "i", signPub: SoftwareSigner().publicKey, purpose: .deleteAccount, code: "c")
        XCTAssertEqual(w.count("POST", "/v1/auth/apple/token"), 1)
        XCTAssertEqual(rec.sleeps, [])
        // with no code it is retried like any other call: 503, 503, then the 401 of an unscripted call
        _ = await AuthClient(api: api).appleToken(idToken: "i", signPub: SoftwareSigner().publicKey, purpose: .register, code: "c")
        XCTAssertEqual(w.count("POST", "/v1/auth/apple/token"), 4)
        XCTAssertEqual(rec.sleeps, [1, 3])
    }

    func testNoRetryOnLongRetryAfter() async {
        let w = FakeWorker(), rec = Recorder()
        let api = client(w, rec)
        w.script("POST", "/v1/auth/email", 429, "{\"error\":\"rate limited\"}", retryAfter: "60")
        let r2 = await AuthClient(api: api).emailStart(email: "a@b.com", signPub: SoftwareSigner().publicKey, purpose: .register, turnstile: "t")
        XCTAssertEqual(r2, .rateLimited(60))
        XCTAssertEqual(rec.sleeps, [])
        // a non-ASCII address is refused before sending
        let r3 = await AuthClient(api: api).emailStart(email: "b\u{00f6}b@x.com", signPub: SoftwareSigner().publicKey, purpose: .register, turnstile: "t")
        XCTAssertEqual(r3, .badEmail)
    }

    func testOffsetResyncedFromEveryReply() async {
        let w = FakeWorker(), rec = Recorder()
        w.epoch = 1761300000 + 7
        let api = client(w, rec)
        _ = await api.call("GET", "/v1/x", auth: .none)
        XCTAssertEqual(api.offsetS, 7)
        XCTAssertEqual(api.workerNowMs, 1761300007000)
        // PA-Epoch is unix seconds; a clock ahead gives a negative offset
        w.epoch = 1761300000 - 400
        _ = await api.call("GET", "/v1/x", auth: .none)
        XCTAssertEqual(api.offsetS, -400)
    }

    /// an out-of-range PA-Epoch is ignored and a bad stored offset is clamped, so a
    /// later signed call cannot trap on overflow. A device clock reset to 1970 still syncs.
    func testExtremeEpochIgnoredAndOffsetClamped() async {
        let w = FakeWorker(), rec = Recorder()
        let api = client(w, rec)
        let signer = SoftwareSigner()
        for e in [Int64.max, Int64.min, 0, -5, 10_000_000_000] {
            w.epoch = e
            _ = await api.call("GET", "/v1/x", auth: .none)
            XCTAssertEqual(api.offsetS, 0)
            _ = await api.call("GET", "/v1/x", auth: .signed(signer, nil))
            XCTAssertNotNil(w.lastHeaders["PA-Time"])
        }
        w.epoch = 9_999_999_999
        _ = await api.call("GET", "/v1/x", auth: .none)
        XCTAssertEqual(api.offsetS, 9_999_999_999 - 1761300000)
        // phone clock at 1970: the real Worker time is accepted
        let old = APIClient(base: URL(string: "https://api.test")!, transport: w, clockMs: { 1000 }, sleep: { _ in })
        w.epoch = 1761300000
        _ = await old.call("GET", "/v1/x", auth: .none)
        XCTAssertEqual(old.offsetS, 1761300000 - 1)
        XCTAssertEqual(old.workerNowMs, 1761300000000)
        // an offset already stored by an older build is clamped on load
        for o in [Int64.max, Int64.min] {
            let bad = APIClient(base: URL(string: "https://api.test")!, transport: w, offsetS: o,
                                clockMs: { 1761300000000 }, sleep: { _ in })
            XCTAssertEqual(abs(bad.offsetS), 9_999_999_999)
            _ = bad.workerNowMs
        }
    }

    /// every request carries PA-Client; a 426 reply posts upgradeRequired once and is not retried.
    func testClientHeaderAnd426() async {
        let w = FakeWorker(), rec = Recorder()
        let api = APIClient(base: URL(string: "https://api.test")!, transport: w, client: "ios/1.2.3",
                            clockMs: { 1761300000000 }, sleep: { rec.sleeps.append($0) })
        _ = await api.call("GET", "/v1/x", auth: .none)
        XCTAssertEqual(w.lastHeaders["PA-Client"], "ios/1.2.3")
        XCTAssertTrue(APIClient.defaultClient.hasPrefix("ios/"))
        // matched in the handler: on Linux, Foundation boxes a non-NSObject object, so an
        // object: filter never matches there
        let posted = expectation(forNotification: APIClient.upgradeRequired, object: nil) { ($0.object as? APIClient) === api }
        w.script("POST", "/v1/send", 426, "{\"error\":\"upgrade required\"}")
        let r = await api.call("POST", "/v1/send", auth: .none)
        XCTAssertEqual(r.reply?.status, 426)
        XCTAssertEqual(w.count("POST", "/v1/send"), 1)
        XCTAssertEqual(rec.sleeps, [])
        await fulfillment(of: [posted], timeout: 1)
    }

    /// a version marked by a 426 stays marked on every check; another version clears it.
    func testUpdateGateKeepsTheMarkUntilTheVersionChanges() throws {
        let d = try XCTUnwrap(UserDefaults(suiteName: "UpdateGateTests"))
        d.removeObject(forKey: UpdateGate.key)
        XCTAssertFalse(UpdateGate.required(d, version: "0.0.19"))
        UpdateGate.mark(d, version: "0.0.19")
        XCTAssertTrue(UpdateGate.required(d, version: "0.0.19"))
        XCTAssertTrue(UpdateGate.required(d, version: "0.0.19"))
        XCTAssertFalse(UpdateGate.required(d, version: "0.0.20"))
        XCTAssertNil(d.string(forKey: UpdateGate.key))
    }

    struct FailingSigner: PASigner {
        struct Fault: Error {}
        var publicKey: Data { SoftwareSigner().publicKey }
        func sign(_ data: Data) throws -> Data { throw Fault() }
    }

    /// a signing fault sends nothing and reports unusable keys, never an unsigned request.
    func testSigningFailureSendsNothing() async {
        let w = FakeWorker(), rec = Recorder()
        let api = client(w, rec)
        let out = await api.call("GET", "/v1/peers", auth: .signed(FailingSigner(), nil))
        XCTAssertTrue(out.isKeysUnusable)
        XCTAssertNil(out.reply)
        XCTAssertTrue(w.calls.isEmpty)
        XCTAssertEqual(rec.sleeps, [])
        XCTAssertEqual(ErrorCopy.text(.prepareLogin, .keysUnusable),
                       "Unable to start the login.\nThis device's security keys cannot be used right now. Restart the device and try again.")
        XCTAssertEqual(Core.failText(out, .remove("Laptop")),
                       "Unable to remove \"Laptop\".\nThis device's security keys cannot be used right now. Restart the device and try again.")
    }
}
