import XCTest
@testable import PushArmorCore

final class RulesTests: XCTestCase {
    func testReplayWindow() {
        var w = ReplayWindow()
        XCTAssertEqual(w.check(1), .accept)
        w.accept(1)
        XCTAssertEqual(w.check(1), .seen)
        w.accept(5)
        XCTAssertEqual(w.h, 5)
        XCTAssertEqual(w.check(3), .accept)   // out of order inside the window
        w.accept(3)
        XCTAssertEqual(w.check(3), .seen)
        XCTAssertEqual(w.check(1), .seen)
        XCTAssertEqual(w.check(2), .accept)
        w.accept(104)
        XCTAssertEqual(w.check(4), .tooOld)   // n <= h - 100
        XCTAssertEqual(w.check(5), .seen)     // h - 99, still tracked
        XCTAssertEqual(w.check(6), .accept)
        XCTAssertEqual(w.check(104), .seen)
        w.accept(300)                          // shift >= 100 clears
        XCTAssertEqual(w.check(201), .accept)
        XCTAssertEqual(w.check(200), .tooOld)
        XCTAssertEqual(w.check(300), .seen)
        let r = ReplayWindow(h: w.h, blob: w.blob)!
        XCTAssertEqual(r, w)
        XCTAssertEqual(w.blob.count, 13)
        XCTAssertNil(ReplayWindow(h: 1, blob: Data(count: 12)))
        // window of 0: n = 0 is never valid input (parser rejects); h = 0 accepts 1
        XCTAssertEqual(ReplayWindow().check(1), .accept)
    }

    func testReplayWindowBitShift() {
        var w = ReplayWindow()
        for n in [10, 8, 6] as [UInt64] { w.accept(n) }
        w.accept(12) // shift 2: bits 0,2,4 -> 2,4,6, then bit 0
        for n in [12, 10, 8, 6] as [UInt64] { XCTAssertEqual(w.check(n), .seen, "\(n)") }
        for n in [11, 9, 7, 5] as [UInt64] { XCTAssertEqual(w.check(n), .accept, "\(n)") }
        w.accept(111) // shift 99: only n = 12 (k = 11 -> 110? no: 12 -> k 99) stays
        XCTAssertEqual(w.check(12), .seen)
        XCTAssertEqual(w.check(11), .tooOld)
    }

    func testPhoneDetection() {
        for s in ["+1 555-123-4567", "(555) 123.4567", "tel:+15551234567", " 5551234 ", "\u{a0}+44 20 7946 0958\u{a0}"] {
            XCTAssertTrue(PhoneDetection.isPhone(s), s)
        }
        for s in ["2026-10-24", "10.0.0.1", "123456", "24.10.2026", "abc", "+1 555 123 4567 8901 234", "\u{0661}\u{0662}\u{0663}4567890"] {
            XCTAssertFalse(PhoneDetection.isPhone(s), s)
        }
    }

    func testSendDetection() {
        XCTAssertEqual(SendDetection.detect("tel:+1 555-123-4567"), .tel)
        XCTAssertEqual(SendDetection.detect("https://example.com/x"), .url)
        XCTAssertEqual(SendDetection.detect(" HTTP://Example.com "), .url)
        XCTAssertEqual(SendDetection.detect("+1 555-123-4567"), .tel)
        XCTAssertEqual(SendDetection.detect("hello"), .text)
        XCTAssertEqual(SendDetection.detect("ftp://example.com"), .text)
        XCTAssertEqual(SendDetection.detect("https://user:pw@example.com/"), .text)
        XCTAssertEqual(SendDetection.detect("see https://example.com"), .text)
        XCTAssertEqual(SendDetection.detect("2026-10-24"), .text)
    }

    func testSizeCap() {
        XCTAssertEqual(SizeCap.label("abc"), "(3 / 2000)")
        XCTAssertEqual(SizeCap.label(String(repeating: "a", count: 2001)), "Too long (2001 / 2000)")
        XCTAssertFalse(SizeCap.isWarning(String(repeating: "a", count: 1799)))
        XCTAssertTrue(SizeCap.isWarning(String(repeating: "a", count: 1800)))
    }

    func testCountdown() {
        XCTAssertEqual(Pairing.timeoutDays, 14)
        let t0: Int64 = 1_000_000
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0), "14 days")
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0 + 13 * 86400 - 1), "1 day")
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0 + 13 * 86400), "1 day")     // exactly 24 h left
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0 + 13 * 86400 + 1), "23 hours")
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0 + 14 * 86400 - 3600), "1 hour") // exactly 60 min
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0 + 14 * 86400 - 3599), "60 minutes")
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0 + 14 * 86400 - 3540), "59 minutes")
        XCTAssertEqual(Pairing.countdown(startedAt: t0, now: t0 + 14 * 86400 - 1), "1 minute")
        XCTAssertNil(Pairing.countdown(startedAt: t0, now: t0 + 14 * 86400))
        XCTAssertFalse(Pairing.isExpired(startedAt: t0, now: t0 + 13 * 86400))   // still valid at day 13
        XCTAssertTrue(Pairing.isExpired(startedAt: t0, now: t0 + 14 * 86400))
    }

    /// a start later than now (a clock that was set ahead) reads as a start now.
    func testCountdownFutureStart() {
        let t0: Int64 = 1_000_000
        let full = Pairing.countdown(startedAt: t0, now: t0)
        XCTAssertEqual(Pairing.countdown(startedAt: t0 + 365 * 86400, now: t0), full)
        XCTAssertFalse(Pairing.isExpired(startedAt: t0 + 365 * 86400, now: t0))
    }

    func testEmailCode() {
        XCTAssertEqual(EmailCode.clean("7kq-m9x"), "7KQM9X")
        XCTAssertEqual(EmailCode.clean("oIl u"), "011")
        XCTAssertEqual(EmailCode.submittable("7KQ M9X"), "7KQM9X")
        XCTAssertEqual(EmailCode.submittable("Your code:\n\n  7KQ-M9X\n\nNothing happens unless..."), "7KQM9X")
        XCTAssertNil(EmailCode.submittable("7KQM9"))
        XCTAssertEqual(EmailCode.submittable("7kqm9x"), "7KQM9X")
    }

    func testAPNsEnvironment() {
        XCTAssertEqual(APNsEnvironment.pushType(fileFound: false, env: nil, isSimulator: false), .apns)
        XCTAssertEqual(APNsEnvironment.pushType(fileFound: true, env: "production", isSimulator: false), .apns)
        XCTAssertEqual(APNsEnvironment.pushType(fileFound: true, env: "development", isSimulator: false), .apnsSandbox)
        XCTAssertEqual(APNsEnvironment.pushType(fileFound: false, env: nil, isSimulator: true), .apnsSandbox)
        XCTAssertEqual(APNsEnvironment.pushType(fileFound: true, env: nil, isSimulator: false), .apns)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict><key>Entitlements</key><dict><key>aps-environment</key><string>development</string></dict></dict></plist>
        """
        let blob = Data([0x30, 0x82, 0x01]) + Data(plist.utf8) + Data([0xa0, 0x00])
        XCTAssertEqual(APNsEnvironment.apsEnvironment(provision: blob), "development")
        XCTAssertNil(APNsEnvironment.apsEnvironment(provision: Data([1, 2, 3])))
    }

    func testURLRule() {
        XCTAssertNotNil(URLRule.parse("https://example.com/a?b=c#d"))
        XCTAssertNotNil(URLRule.parse("HTTP://EXAMPLE.com"))
        XCTAssertNil(URLRule.parse("javascript:alert(1)"))
        XCTAssertNil(URLRule.parse("https:///path"))
        XCTAssertNil(URLRule.parse("https://u@example.com"))
        XCTAssertNil(URLRule.parse("file:///etc/passwd"))
        XCTAssertNil(URLRule.parse("two https://a.com https://b.com"))
        XCTAssertEqual(URLRule.parse("http://a.com/x y")?.href, "http://a.com/x%20y")
        XCTAssertEqual(SendDetection.detect("http://a.com/x y"), .url)
        XCTAssertEqual(URLRule.parse("https://a.com/\u{301}x")?.href, "https://a.com/%CC%81x")
        XCTAssertNil(URLRule.parse("https://a\u{200D}b.com/"))
    }

    /// the banner userInfo starts empty; only "m" comes from the relay payload.
    func testBannerUserInfoKeepsOnlyM() {
        let b = Banner(body: "hi", locKey: nil, category: .url, threadId: "t", rowid: 7, tap: .openURL("https://a.com/"))
        let info = b.userInfo(m: "abc")
        XCTAssertEqual(Set(info.keys.compactMap { $0 as? String }), ["m", "rowid", "tap", "url"])
        XCTAssertEqual(info["m"] as? String, "abc")
        XCTAssertEqual((info["rowid"] as? NSNumber)?.int64Value, 7)
        XCTAssertEqual(info["tap"] as? String, "url")
        XCTAssertEqual(info["url"] as? String, "https://a.com/")
        let p = Banner(body: "x", locKey: nil, category: .event, threadId: "t", rowid: nil, tap: .peers(nil))
        XCTAssertEqual(Set(p.userInfo(m: nil).keys.compactMap { $0 as? String }), ["tap"])
    }

    /// tap routing counts only with a valid stamp under the per-install key.
    func testTapStamp() throws {
        let path = NSTemporaryDirectory() + "pa-tap-\(UUID().uuidString).sqlite"
        let key = try TapStamp.key(try Store(path: path))
        XCTAssertEqual(key.count, 32)
        XCTAssertEqual(try TapStamp.key(try Store(path: path)), key)   // a second connection reads the same key
        let b = Banner(body: "hi", locKey: nil, category: .url, threadId: "t", rowid: 7, tap: .openURL("https://a.com/"))
        let good = b.userInfo(m: "abc", key: key)
        XCTAssertTrue(TapStamp.verified(good, key: key))
        // forged by the relay: no stamp, or a stamp moved to another row / tap
        var forged: [AnyHashable: Any] = ["m": "abc", "rowid": NSNumber(value: 7), "tap": "url"]
        XCTAssertFalse(TapStamp.verified(forged, key: key))
        forged = good; forged["rowid"] = NSNumber(value: 8)
        XCTAssertFalse(TapStamp.verified(forged, key: key))
        forged = good; forged["tap"] = "detail"
        XCTAssertFalse(TapStamp.verified(forged, key: key))
        forged = good; forged["peer"] = "x"
        XCTAssertFalse(TapStamp.verified(forged, key: key))
        XCTAssertFalse(TapStamp.verified(good, key: Data(count: 32)))
        XCTAssertFalse(TapStamp.verified(good, key: nil))
        XCTAssertFalse(TapStamp.verified(b.userInfo(m: "abc"), key: key))
    }

    /// History clears handled message notifications only: not notices, pairing notices, or an "m" still to drain.
    func testMessageNotificationClearedOnHistory() throws {
        let key = try TapStamp.key(try Store(path: NSTemporaryDirectory() + "pa-clear-\(UUID().uuidString).sqlite"))
        func cleared(_ b: Banner, handled: Bool = false, stamp k: Data?) -> Bool {
            MessageNotification.clearedOnHistory(category: b.category.rawValue, info: b.userInfo(m: "abc", key: k, handled: handled), key: key)
        }
        let url = Banner(body: "https://a.com/", locKey: nil, category: .url, threadId: "p.x", rowid: 7, tap: .openURL("https://a.com/"))
        let text = Banner(body: "hi", locKey: nil, category: .text, threadId: "p.x", rowid: 8, tap: .detail)
        let tel = Banner(body: "+15551234567", locKey: nil, category: .tel, threadId: "p.x", rowid: 9, tap: .detail)
        XCTAssertTrue(cleared(url, stamp: key))
        XCTAssertTrue(cleared(text, stamp: key))
        XCTAssertTrue(cleared(tel, stamp: key))
        // without a valid stamp the app still has to drain "m"
        XCTAssertFalse(cleared(url, stamp: nil))
        XCTAssertFalse(cleared(text, stamp: Data(count: 32)))
        // notices, pairing notices, and the locked or fallback "New message" stay
        let pair = Banner(body: "pair", locKey: nil, category: .event, threadId: "k", rowid: nil, tap: .peers(nil))
        let pairAgain = Banner(body: "pair", locKey: nil, category: .notice, threadId: "k", rowid: nil, tap: .peers(nil))
        for b in [pair, pairAgain, Banner.invalid, Banner.dropped, Banner.locked, Banner.fallback] {
            XCTAssertFalse(cleared(b, handled: true, stamp: key), b.body)
        }
        XCTAssertFalse(MessageNotification.clearedOnHistory(category: BannerCategory.text.rawValue,
                                                             info: Banner.expiryUserInfo(m: "abc"), key: key))
    }

    /// the expiry fallback keeps only "m" of a relay payload, whatever else it carries.
    func testExpiryUserInfo() {
        let relay: [AnyHashable: Any] = ["m": "abc", "aps": ["alert": ["title": "x", "body": "evil", "subtitle": "s"]],
                                         "rowid": NSNumber(value: 7), "tap": "url", "url": "https://evil.example/", "s": "x"]
        let info = Banner.expiryUserInfo(m: relay["m"])
        XCTAssertEqual(Set(info.keys.compactMap { $0 as? String }), ["m"])
        XCTAssertEqual(info["m"] as? String, "abc")
        XCTAssertTrue(Banner.expiryUserInfo(m: nil).isEmpty)
    }

    func testStatusSentencesEndWithAPeriod() {
        for t in [S.thisDeviceRemoved, S.accountDeleted, S.waiting("X"), S.signedOutResume, S.notificationsOff] {
            XCTAssertTrue(t.hasSuffix("."), t)
            XCTAssertTrue(t.first!.isUppercase, t)
        }
        XCTAssertFalse(S.notificationsOff.hasSuffix("cannot receive."))
    }

    func testDeviceLimitTrustsLine() {
        XCTAssertEqual(S.trusts(0, trustedBy: 0), "Trusts 0 devices. Trusted by 0.")
        XCTAssertEqual(S.trusts(1, trustedBy: 2), "Trusts 1 device. Trusted by 2.")
        XCTAssertEqual(S.trusts(2, trustedBy: 1), "Trusts 2 devices. Trusted by 1.")
    }

    func testDeviceLimitPairsLine() {
        XCTAssertEqual(S.pairs(0), "Not paired")
        XCTAssertEqual(S.pairs(1), "Paired with 1 device")
        XCTAssertEqual(S.pairs(2), "Paired with 2 devices")
        XCTAssertEqual(S.pairs(255), "Paired with 255 devices")
    }

    func testPeerStatusIconsLabel() {
        XCTAssertEqual(S.peerStatusIcons(sendScreen: true, content: true, lockScreen: false),
                       "Send screen on; content in notifications on; content on lock screen off")
        XCTAssertEqual(S.peerStatusIcons(sendScreen: false, content: false, lockScreen: false),
                       "Send screen off; content in notifications off; content on lock screen off")
    }
}
