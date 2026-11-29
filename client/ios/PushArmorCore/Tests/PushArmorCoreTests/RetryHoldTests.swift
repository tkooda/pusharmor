import XCTest
@testable import PushArmorCore

final class RetryHoldTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var ms: Int64 = 1761300000000
        var now: Int64 { lock.lock(); defer { lock.unlock() }; return ms }
        func advance(_ s: Int64) { lock.lock(); ms += s * 1000; lock.unlock() }
    }

    func defaults() throws -> UserDefaults {
        let d = try XCTUnwrap(UserDefaults(suiteName: "RetryHoldTests-" + UUID().uuidString))
        return d
    }

    func client(_ w: FakeWorker, _ c: Clock, _ d: UserDefaults?) -> APIClient {
        APIClient(base: URL(string: "https://api.test")!, transport: w, holds: d, clockMs: { c.now }, sleep: { _ in })
    }

    /// a 429 with Retry-After 600 keeps the path quiet until it ends, across clients (runs).
    func testHintBlocksTheSamePathUntilItEnds() async throws {
        let w = FakeWorker(), c = Clock(), d = try defaults()
        w.script("PATCH", "/v1/peers/x", 429, "{\"error\":\"rate limited\"}", retryAfter: "600")
        let first = await client(w, c, d).call("PATCH", "/v1/peers/x", auth: .none)
        XCTAssertEqual(first.reply?.status, 429)
        XCTAssertEqual(w.count("PATCH", "/v1/peers/x"), 1)
        // a later run (new client, same defaults): no call goes out, the reply is a 429 with the time left
        c.advance(100)
        let held = await client(w, c, d).call("PATCH", "/v1/peers/x", auth: .none)
        XCTAssertEqual(w.count("PATCH", "/v1/peers/x"), 1)
        XCTAssertEqual(held.reply?.status, 429)
        XCTAssertEqual(held.reply?.retryAfter, 500)
        // another path is not held
        _ = await client(w, c, d).call("GET", "/v1/peers", auth: .none)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 1)
        // after the hint the call goes out
        c.advance(500)
        _ = await client(w, c, d).call("PATCH", "/v1/peers/x", auth: .none)
        XCTAssertEqual(w.count("PATCH", "/v1/peers/x"), 2)
    }

    /// any non-2xx status keeps the hint, not only 429.
    func testHintOnAnyStatus() async throws {
        let w = FakeWorker(), c = Clock(), d = try defaults()
        w.script("GET", "/v1/peers", 503, "{}", retryAfter: "90")
        _ = await client(w, c, d).call("GET", "/v1/peers", auth: .none, retry: false)
        _ = await client(w, c, d).call("GET", "/v1/peers", auth: .none, retry: false)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 1)
    }

    /// a JSON retry_after alone is not a wait hint.
    func testJsonOnlyRetryAfterIsIgnored() async throws {
        let w = FakeWorker(), c = Clock(), d = try defaults()
        w.script("PATCH", "/v1/peers/x", 429, "{\"error\":\"rate limited\",\"retry_after\":600}")
        _ = await client(w, c, d).call("PATCH", "/v1/peers/x", auth: .none, retry: false)
        _ = await client(w, c, d).call("PATCH", "/v1/peers/x", auth: .none, retry: false)
        XCTAssertEqual(w.count("PATCH", "/v1/peers/x"), 2)
        XCTAssertNil(APIReply(status: 429, body: Data("{\"retry_after\":600}".utf8)).retryAfter)
    }

    /// the file host's reply keeps its hint under the file path.
    func testNoteReplyKeepsTheHeaderHint() throws {
        let d = try defaults()
        RetryHold.noteReply(d, method: "POST", path: "/v1/file", status: 429, body: Data("{\"retry_after\":900}".utf8), header: nil,
                            nowMs: 1000)
        XCTAssertNil(RetryHold.remaining(d, method: "POST", path: "/v1/file", nowMs: 1000))
        RetryHold.noteReply(d, method: "POST", path: "/v1/file", status: 429, body: nil, header: "120", nowMs: 1000)
        XCTAssertEqual(RetryHold.remaining(d, method: "POST", path: "/v1/file?a=b", nowMs: 1000), 120)
        XCTAssertNil(RetryHold.remaining(d, method: "POST", path: "/v1/file", nowMs: 121_000))
    }

    /// a 3-day hint is kept in full; a 10-day hint is kept as 7 days; a 5xx hint stops the in-call retries.
    func testLongHints() async throws {
        let w = FakeWorker(), c = Clock(), d = try defaults()
        w.script("GET", "/v1/peers", 503, "{}", retryAfter: "259200")
        _ = await client(w, c, d).call("GET", "/v1/peers", auth: .none)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 1)
        XCTAssertEqual(RetryHold.remaining(d, method: "GET", path: "/v1/peers", nowMs: c.now), 259200)
        w.script("GET", "/v1/other", 429, "{}", retryAfter: "864000")
        _ = await client(w, c, d).call("GET", "/v1/other", auth: .none)
        XCTAssertEqual(RetryHold.remaining(d, method: "GET", path: "/v1/other", nowMs: c.now), 604800)
    }

    /// a long wait names the local time it ends; a short one keeps the length.
    func testLongWaitNamesTheTime() {
        let now = Date(timeIntervalSince1970: 1761300000)
        let utc = TimeZone(identifier: "UTC")!
        let t = S.localTime(afterMs: 7_200_000, now: now, timeZone: utc)
        XCTAssertEqual(t, "Fri, Oct 24th @ 12:00 pm")
        XCTAssertTrue(ErrorCopy.Reason.rateLimited(waitMs: 7_200_000).line.hasPrefix("The relay server asked to wait. Try again after "))
        XCTAssertTrue(ErrorCopy.Reason.rateLimited(waitMs: 3_600_001).line.hasPrefix("The relay server asked to wait. Try again after "))
        XCTAssertEqual(ErrorCopy.Reason.rateLimited(waitMs: 3_600_000).line, "Too many tries. Try again in 60 minutes.")
        XCTAssertEqual(ErrorCopy.Reason.rateLimited(waitMs: 42_000).line, "Too many tries. Try again in 42 seconds.")
    }

    /// the end of a long wait reads as weekday, month, ordinal day, and 12-hour time.
    func testWaitEndReadsAsWeekdayMonthOrdinalDayAnd12HourTime() {
        let utc = TimeZone(identifier: "UTC")!
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        func at(_ d: Int, _ h: Int, _ m: Int) -> String {
            let now = cal.date(from: DateComponents(year: 2026, month: 12, day: d, hour: h, minute: m))!
            return S.localTime(afterMs: 0, now: now, calendar: cal, timeZone: utc)
        }
        for (d, suf) in [(1, "st"), (2, "nd"), (3, "rd"), (4, "th"), (11, "th"), (12, "th"), (13, "th"), (21, "st"), (22, "nd"), (23, "rd"), (31, "st")] {
            XCTAssertEqual(at(d, 9, 5).components(separatedBy: ", ")[1], "Dec \(d)\(suf) @ 9:05 am")
        }
        XCTAssertEqual(at(1, 12, 0), "Tue, Dec 1st @ 12:00 pm")
        XCTAssertEqual(at(2, 0, 0), "Wed, Dec 2nd @ 12:00 am")
        XCTAssertEqual(at(3, 23, 59), "Thu, Dec 3rd @ 11:59 pm")
        XCTAssertEqual(at(3, 7, 30), "Thu, Dec 3rd @ 7:30 am")
        let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 28, hour: 10))!
        XCTAssertEqual(S.localTime(afterMs: 172_800_000, now: now, calendar: cal, timeZone: utc), "Mon, Nov 30th @ 10:00 am")
    }

    /// a Retry-After on a 200 reply is kept, and holds the path for any method.
    func testHintOnSuccessHoldsEveryMethod() async throws {
        let w = FakeWorker(), c = Clock(), d = try defaults()
        w.script("GET", "/v1/peers", 200, "{}", retryAfter: "120")
        _ = await client(w, c, d).call("GET", "/v1/peers", auth: .none)
        let out = await client(w, c, d).call("POST", "/v1/peers?x=1", auth: .none)
        XCTAssertEqual(out.reply?.status, 429)
        XCTAssertEqual(w.count("POST", "/v1/peers"), 0)
    }
}
