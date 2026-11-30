import XCTest
@testable import PushArmorCore

/// Per-platform state-machine tests (component-ci section 3 and ios section 13) over two or
/// more devices and a fake Worker.
final class StateMachineTests: XCTestCase {
    var w: FakeWorker!
    var clock: TestClock!

    override func setUp() {
        w = FakeWorker()
        clock = TestClock()
    }

    func dev(_ name: String) throws -> Device { try Device(worker: w, clock: clock, name: name) }

    func pairToShown(_ n: Device, _ x: Device) async throws { try await Scenario.pairToShown(w, n, x) }
    func pairFully(_ n: Device, _ x: Device) async throws { try await Scenario.pairFully(w, n, x) }

    func testFullPairingAndSend() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        // send N -> X
        await n.core.fetchPeers(force: true)
        XCTAssertEqual(try n.core.allSet().map { $0.id }, [x.id])
        let rep = try await n.core.send("https://example.com/a", as: .url, to: [x.id], allCount: 1)
        XCTAssertTrue(rep.allSent)
        XCTAssertEqual(rep.toast, S.messageSentTo(PeerLabel.label(try n.core.store.peer(x.id))))
        XCTAssertEqual(S.messageSentTo("Laptop"), "Message sent to \"Laptop\"")
        XCTAssertEqual(S.sending(.url, to: ["Laptop"]), "Sending URL to \"Laptop\"...")
        XCTAssertEqual(S.sending(.tel, to: ["A", "B"]), "Sending phone number to \"A\" and \"B\"...")
        XCTAssertEqual(S.sending(.text, to: ["A very long device name", "B", "C"]),
                       "Sending text to \"A very long devic...\", \"B\", and \"C\"...")
        XCTAssertEqual(S.sendingHeader(.url), "Sending URL to:")
        XCTAssertEqual(S.sendingHeader(.tel), "Sending phone number to:")
        XCTAssertEqual(S.sendingHeader(.text), "Sending text to:")
        XCTAssertEqual(S.deleteMissingTitle("Old"), "Delete \"Old\"?")
        XCTAssertEqual(S.deleteMissingMessage("Old"), "This removes \"Old\" from this device.")
        XCTAssertEqual(S.encryptingFor(["Laptop"]), "Encrypting for \"Laptop\"")
        XCTAssertEqual(S.encryptingFor(["A", "B"]), "Encrypting for \"A\" and \"B\"")
        XCTAssertEqual(S.sendingTo(["Laptop"]), "Sending to \"Laptop\"")
        XCTAssertEqual(S.sendingTo(["A", "B", "C"]), "Sending to \"A\", \"B\", and \"C\"")
        XCTAssertEqual(S.messageSentTo(count: 3), "Message sent to 3 devices")
        XCTAssertEqual(S.sentToOne("Laptop"), "Sent to \"Laptop\"")
        let pushed = w.take(x.id)
        XCTAssertEqual(pushed.count, 1)
        let r = await x.core.receive(pushed[0], mode: .nse)
        XCTAssertEqual(r.banner?.body, "https://example.com/a")
        XCTAssertEqual(r.banner?.title, "\"Ndev\"")   // the sender's device name in quotes
        XCTAssertEqual(r.banner?.category, .url)
        XCTAssertTrue(r.newMessage)
        // a Worker retry duplicate re-presents the same row, no new row
        let again = await x.core.receive(pushed[0], mode: .nse)
        XCTAssertEqual(again.rowid, r.rowid)
        XCTAssertEqual(try x.core.store.history().filter { $0.type == "url" }.count, 1)
        // the outgoing History row carries the results
        XCTAssertEqual(try n.core.store.history().first?.dir, .outgoing)
    }

    func testSendReportsProgressSteps() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        final class Steps: @unchecked Sendable {
            let lock = NSLock()
            var all: [Int] = []
            func add(_ s: Int) { lock.lock(); all.append(s); lock.unlock() }
        }
        let steps = Steps()
        _ = try await SendProgress.$step.withValue({ steps.add($0) }) {
            try await n.core.send("hello", as: .text, to: [x.id], allCount: 1)
        }
        XCTAssertEqual(steps.all.first, SendProgress.encrypted)
        XCTAssertEqual(steps.all.last, 100)
        XCTAssertTrue(steps.all.contains(50))
    }

    func testReplayOfMessageWithoutHistoryIsInvalid() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        _ = try await n.core.send("hello", as: .text, to: [x.id], allCount: 1)
        let m = w.take(x.id)[0]
        _ = await x.core.receive(m, mode: .nse)
        try x.core.store.db.exec("DELETE FROM history WHERE type = 'text'")
        let r = await x.core.receive(m, mode: .nse)
        XCTAssertEqual(r.banner, .invalid)
        XCTAssertEqual(try x.core.store.history().first?.event, .invalid)
        XCTAssertEqual(try x.core.store.history().first?.peerId, n.id.text)   // named after a verified signature
    }

    func testControlSeenNAndReturnedCNeverInvalid() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairToShown(n, x)
        let v4 = await x.core.approve(n.id)
        XCTAssertEqual(v4, .stored)
        let v5 = await n.core.approve(x.id)
        XCTAssertEqual(v5, .completed)
        let pushed = w.take(x.id)
        let a = await x.core.receive(pushed[0], mode: .nse)
        XCTAssertEqual(a.banner?.body, S.approved("Ndev"))
        let dup = await x.core.receive(pushed[0], mode: .nse)
        XCTAssertEqual(dup.banner?.body, S.approved("Ndev"))       // same notice re-presented
        XCTAssertFalse(try x.core.store.history().contains { $0.event == .invalid })
        // a re-sent approve whose returned c is already seen: silent no-op
        try x.core.store.db.exec("UPDATE peers SET approve_verified = 0")
        _ = await x.core.postApprove(n.id, fresh: false)
        XCTAssertFalse(try x.core.store.history().contains { $0.event == .invalid })
    }

    /// a returned c that is not an approve is dropped with no History row, and its n
    /// is not consumed, so the real push still applies.
    func testReturnedCOtherThanApproveIsDropped() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        _ = try await n.core.send("https://example.com/c", as: .url, to: [x.id], allCount: 1)
        let m = w.take(x.id)[0]
        let rc = await x.core.receive(m, mode: .returnedC)
        XCTAssertNil(rc.rowid)
        XCTAssertFalse(try x.core.store.history().contains { $0.type == "url" })
        let r = await x.core.receive(m, mode: .nse)
        XCTAssertEqual(r.banner?.body, "https://example.com/c")
        XCTAssertEqual(try x.core.store.history().filter { $0.type == "url" }.count, 1)
    }

    func testCounterReservedByTwoProcessesIsDistinct() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let start = try n.core.store.peer(x.id)!.lastN
        let path = n.path
        let threads = 4, per = 25
        let group = DispatchGroup()
        let lock = NSLock()
        var got: [UInt64] = []
        for _ in 0 ..< threads {
            group.enter()
            Thread.detachNewThread {
                let s = try! Store(path: path)   // a second connection, as another process would open
                var mine: [UInt64] = []
                for _ in 0 ..< per { mine.append(try! s.reserveCounter(x.id).n) }
                lock.lock(); got += mine; lock.unlock()
                group.leave()
            }
        }
        group.wait()
        XCTAssertEqual(Set(got).count, threads * per)
        XCTAssertEqual(got.max(), UInt64(start) + UInt64(threads * per))
    }

    func testWipeResetsPerPeerRulingState() throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try n.core.store.db.write {
            try n.core.store.db.exec("""
                INSERT INTO peers (id, state, approve_verified, approve_verified_at, logged_out, logout_n, name, name_n)
                VALUES ('\(x.id.text)', 'approved', 1, 5, 1, 7, 'Xdev', 3)
                ON CONFLICT(id) DO UPDATE SET state = 'approved', approve_verified = 1, approve_verified_at = 5,
                  logged_out = 1, logout_n = 7, name = 'Xdev', name_n = 3
                """)
        }
        n.core.selfRemoved()
        let p = try n.core.store.peer(x.id)!
        XCTAssertEqual(p.state, .unruled)
        XCTAssertFalse(p.approveVerified)
        XCTAssertNil(p.approveVerifiedAt)
        XCTAssertFalse(p.loggedOut)
        XCTAssertEqual(p.logoutN, 0)
        XCTAssertNil(p.name)
        XCTAssertEqual(p.nameN, 0)
    }

    final class RecordingHooks: PlatformHooks {
        var wiped = 0
        func wipeKeys() { wiped += 1 }
        func removeLockedInbox() {}
        func removeDeliveredNotifications() {}
        func isProtectedDataLocked() -> Bool { false }
        var removedRowids: [Int64] = []
        func removeDeliveredNotifications(rowids: [Int64]) { removedRowids += rowids }
    }

    /// a failed DB wipe keeps the keys (the next 401 tries again); once it commits the
    /// keys go.
    func testSelfRemovedKeepsKeysWhenWipeFails() throws {
        let n = try dev("Ndev")
        let hooks = RecordingHooks()
        n.core.hooks = hooks
        try n.core.store.db.exec("CREATE TEMP TRIGGER fail_wipe BEFORE UPDATE ON me BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        n.core.selfRemoved()
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try n.core.store.me().removed)
        try n.core.store.db.exec("DROP TRIGGER fail_wipe")
        n.core.selfRemoved()
        XCTAssertEqual(hooks.wiped, 1)
        XCTAssertTrue(try n.core.store.me().removed)
    }

    /// a 401 "unknown peer" the removal check GET answers with 200: keys kept, the check
    /// cleared, and the call shows as could not be reached.
    func testUnknownPeerRefutedByCheckKeepsKeys() async throws {
        let n = try dev("Ndev")
        let hooks = RecordingHooks()
        n.core.hooks = hooks
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        let out = await n.core.signed("GET", "/v1/peers")
        XCTAssertNil(out.reply)
        XCTAssertEqual(ErrorCopy.reason(from: out), .unreachable)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 2)
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try n.core.store.me().removed)
        XCTAssertNil(try n.core.store.setting(Core.removalCheckKey))
    }

    /// a 401 "unknown peer" the removal check GET also answers with "unknown peer": wiped.
    func testUnknownPeerConfirmedByCheckWipes() async throws {
        let n = try dev("Ndev")
        let hooks = RecordingHooks()
        n.core.hooks = hooks
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        let out = await n.core.signed("GET", "/v1/peers")
        XCTAssertEqual(out.reply?.error, "unknown peer")
        XCTAssertEqual(w.count("GET", "/v1/peers"), 2)
        XCTAssertEqual(hooks.wiped, 1)
        XCTAssertTrue(try n.core.store.me().removed)
        XCTAssertNil(try n.core.store.setting(Core.removalCheckKey))
    }

    /// a removal check with no reply keeps the keys and the check; the next app open runs
    /// it again and wipes on "unknown peer".
    func testUnknownPeerCheckWithNoReplyRunsAgainAtAppOpen() async throws {
        let n = try dev("Ndev")
        let hooks = RecordingHooks()
        n.core.hooks = hooks
        let fw: FakeWorker = w
        var seen = 0
        fw.onRequest = { _, _ in
            seen += 1
            if seen == 2 { fw.offline = true }
        }
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        let out = await n.core.signed("GET", "/v1/peers")
        fw.onRequest = nil
        fw.offline = false
        XCTAssertNil(out.reply)
        XCTAssertEqual(ErrorCopy.reason(from: out), .unreachable)
        XCTAssertEqual(seen, 2)
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try n.core.store.me().removed)
        XCTAssertEqual(try n.core.store.setting(Core.removalCheckKey), "401")
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        await n.core.appOpen(push: nil)
        XCTAssertEqual(hooks.wiped, 1)
        XCTAssertTrue(try n.core.store.me().removed)
        XCTAssertNil(try n.core.store.setting(Core.removalCheckKey))
    }

    /// a 401 "unknown peer" whose removal check GET gets the `check` replies, in order.
    func unknownPeerThenCheck(_ check: [(Int, String)]) async throws -> (Device, RecordingHooks, APIOutcome) {
        let n = try dev("Ndev")
        let hooks = RecordingHooks()
        n.core.hooks = hooks
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        for (status, body) in check { w.script("GET", "/v1/peers", status, body) }
        let out = await n.core.signed("GET", "/v1/peers")
        return (n, hooks, out)
    }

    /// a removal check GET answered with clock skew is sent once more; a second clock skew
    /// keeps the keys and the check for the next app open.
    func testRemovalCheckClockSkewTwiceKeepsKeys() async throws {
        let skew = (401, "{\"error\":\"clock skew\"}")
        let (n, hooks, out) = try await unknownPeerThenCheck([skew, skew])
        XCTAssertNil(out.reply)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 3)
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try n.core.store.me().removed)
        XCTAssertEqual(try n.core.store.setting(Core.removalCheckKey), "401")
        // one clock skew, then "unknown peer": the retry confirms it
        let (n2, h2, _) = try await unknownPeerThenCheck([skew, (401, "{\"error\":\"unknown peer\"}")])
        XCTAssertEqual(w.count("GET", "/v1/peers"), 6)
        XCTAssertEqual(h2.wiped, 1)
        XCTAssertTrue(try n2.core.store.me().removed)
    }

    /// a removal check GET answered with 426 keeps the keys and the check.
    func testRemovalCheck426KeepsKeys() async throws {
        let (n, hooks, out) = try await unknownPeerThenCheck([(426, "{\"error\":\"upgrade required\"}")])
        XCTAssertNil(out.reply)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 2)
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try n.core.store.me().removed)
        XCTAssertEqual(try n.core.store.setting(Core.removalCheckKey), "401")
    }

    /// a removal check GET answered with 429 is not retried and keeps the keys and the check.
    func testRemovalCheck429KeepsKeys() async throws {
        let (n, hooks, out) = try await unknownPeerThenCheck([(429, "{\"error\":\"rate limited\"}")])
        XCTAssertNil(out.reply)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 2)
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try n.core.store.me().removed)
        XCTAssertEqual(try n.core.store.setting(Core.removalCheckKey), "401")
    }

    /// a removal check GET answered with any other 401 or a 4xx is no clear answer: keys
    /// kept, and the check stays for the next app open.
    func testRemovalCheckOtherAnswersKeepTheCheck() async throws {
        var gets = 0
        for check in [(401, "{\"error\":\"logged out\"}"), (401, "{\"error\":\"bad id\"}"),
                      (400, "{\"error\":\"bad request\"}"), (404, "{\"error\":\"not found\"}")] {
            let (n, hooks, out) = try await unknownPeerThenCheck([check])
            gets += 2
            XCTAssertNil(out.reply)
            XCTAssertEqual(w.count("GET", "/v1/peers"), gets)
            XCTAssertEqual(hooks.wiped, 0)
            XCTAssertFalse(try n.core.store.me().removed)
            XCTAssertEqual(try n.core.store.setting(Core.removalCheckKey), "401")
        }
    }

    /// a pushed delete only sets the removal check; the keys stay until the check GET also
    /// says "unknown peer".
    func testDeleteMessageSetsTheCheckOnly() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let hooks = RecordingHooks()
        x.core.hooks = hooks
        let m = try n.core.buildMessage(to: x.id) { _ in .delete }
        let g = w.count("GET", "/v1/peers")
        let r = await x.core.receive(m, mode: .nse)
        XCTAssertTrue(r.removalSignal)
        XCTAssertEqual(w.count("GET", "/v1/peers"), g)
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try x.core.store.me().removed)
        XCTAssertEqual(try x.core.store.setting(Core.removalCheckKey), "delete")
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        await x.core.appOpen(push: nil)
        XCTAssertEqual(w.count("GET", "/v1/peers"), g + 1)
        XCTAssertEqual(hooks.wiped, 1)
        XCTAssertTrue(try x.core.store.me().removed)
    }

    /// a signed message with a valid n and no known type key is ignored: no row, no could-not-read,
    /// n consumed, and a repeat is a silent no-op.
    func testSignedUnknownTypeIsIgnoredAndConsumesN() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let pin = try n.core.store.reserveCounter(x.id)
        let m = try InnerMessage.seal(raw: Data("{\"n\":\(pin.n),\"zzz\":1}".utf8), approve: false, signer: n.keys.signer,
                                      from: n.id, to: x.id, toEncPub: pin.encPub, pairingId: pin.pairingId, keys: nil)
        let before = try x.core.store.history().count
        let r = await x.core.receive(m, mode: .nse)
        XCTAssertNotEqual(r.banner, Banner.dropped)
        XCTAssertEqual(r.banner, Banner.fallback)
        XCTAssertNil(r.rowid)
        XCTAssertEqual(try x.core.store.history().count, before)
        XCTAssertEqual(try x.core.store.replay(n.id)?.window.outcome(pin.n, control: true, hasHistory: false), .noop)
        let dup = await x.core.receive(m, mode: .nse)
        XCTAssertNotEqual(dup.banner, Banner.dropped)
        XCTAssertEqual(try x.core.store.history().count, before)
        let app = await x.core.receive(m, mode: .drain)
        XCTAssertNil(app.banner)
        XCTAssertEqual(try x.core.store.history().count, before)
    }

    /// Seal a raw inner JSON from n to x with the next n; "N" in the template is that n.
    func sealRaw(_ n: Device, _ x: Device, _ json: String) throws -> (String, UInt64) {
        let pin = try n.core.store.reserveCounter(x.id)
        let m = try InnerMessage.seal(raw: Data(json.replacingOccurrences(of: "N", with: String(pin.n)).utf8), approve: false,
                                      signer: n.keys.signer, from: n.id, to: x.id, toEncPub: pin.encPub,
                                      pairingId: pin.pairingId, keys: nil)
        return (m, pin.n)
    }

    /// an unknown type with "show": true: one unread History row (type "unknown", content the raw
    /// type key), the generic fallback banner, a new message for the drain count like text; a
    /// repeat re-presents the fallback and adds no row; a del of its id removes it.
    func testSignedUnknownTypeWithShowWritesUnknownRow() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let (m, _) = try sealRaw(n, x, "{\"v\":1,\"n\":N,\"id\":\"abc_DEF-123\",\"show\":true,\"zzz\":\"v\"}")
        let before = try x.core.store.history().count
        let r = await x.core.receive(m, mode: .nse)
        XCTAssertEqual(r.banner, Banner.fallback)
        XCTAssertTrue(r.newMessage)
        XCTAssertNotNil(r.rowid)
        let rows = try x.core.store.history()
        XCTAssertEqual(rows.count, before + 1)
        let row = try XCTUnwrap(rows.first { $0.rowid == r.rowid })
        XCTAssertEqual(row.type, "unknown")
        XCTAssertEqual(row.content, "zzz")
        XCTAssertEqual(row.msgId, "abc_DEF-123")
        XCTAssertEqual(row.peerId, n.id.text)
        XCTAssertEqual(row.dir, .incoming)
        XCTAssertFalse(row.read)
        XCTAssertEqual(MessageActions.actions(forType: row.type), [])
        XCTAssertFalse(try x.core.takeNewerVersionSeen())
        let dup = await x.core.receive(m, mode: .nse)
        XCTAssertEqual(dup.banner, Banner.fallback)
        XCTAssertEqual(try x.core.store.history().count, before + 1)
        let app = await x.core.receive(m, mode: .drain)
        XCTAssertNil(app.banner)
        XCTAssertEqual(try x.core.store.history().count, before + 1)
        XCTAssertEqual(try x.core.store.deleteHistory(msgIds: ["abc_DEF-123"]), [row.rowid])
        XCTAssertEqual(try x.core.store.history().count, before)
        // a bad id still gives the row, with no message id
        let (m2, _) = try sealRaw(n, x, "{\"n\":N,\"id\":\"a b\",\"show\":true,\"zzz\":1}")
        let r2 = await x.core.receive(m2, mode: .nse)
        let row2 = try XCTUnwrap(try x.core.store.historyRow(XCTUnwrap(r2.rowid)))
        XCTAssertEqual(row2.type, "unknown")
        XCTAssertNil(row2.msgId)
    }

    /// an unknown type without "show": true (even with a valid id) is ignored: no row, n consumed.
    func testSignedUnknownTypeWithoutShowIsIgnored() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        for extra in ["", ",\"id\":\"abc_DEF-123\"", ",\"show\":1", ",\"show\":\"true\"", ",\"show\":false"] {
            let (m, sent) = try sealRaw(n, x, "{\"v\":1,\"n\":N,\"zzz\":1\(extra)}")
            let before = try x.core.store.history().count
            let r = await x.core.receive(m, mode: .nse)
            XCTAssertEqual(r.banner, Banner.fallback, extra)
            XCTAssertNil(r.rowid, extra)
            XCTAssertEqual(try x.core.store.history().count, before, extra)
            XCTAssertEqual(try x.core.store.replay(n.id)?.window.outcome(sent, control: true, hasHistory: false), .noop, extra)
        }
        XCTAssertFalse(try x.core.takeNewerVersionSeen())
    }

    /// a newer format version: with "show": true the unknown row, without it no row; both consume
    /// n and set the newer-version flag, which the app takes once.
    func testSignedNewerVersionSetsFlag() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let (m, _) = try sealRaw(n, x, "{\"v\":2,\"n\":N,\"id\":\"m2\",\"show\":true,\"text\":\"hi\"}")
        let before = try x.core.store.history().count
        let r = await x.core.receive(m, mode: .nse)
        XCTAssertEqual(r.banner, Banner.fallback)
        let row = try XCTUnwrap(try x.core.store.historyRow(XCTUnwrap(r.rowid)))
        XCTAssertEqual(row.type, "unknown")
        XCTAssertEqual(row.msgId, "m2")
        XCTAssertEqual(try x.core.store.history().count, before + 1)
        XCTAssertTrue(try x.core.takeNewerVersionSeen())
        XCTAssertFalse(try x.core.takeNewerVersionSeen())
        let (m2, sent2) = try sealRaw(n, x, "{\"v\":2,\"n\":N,\"id\":\"m3\",\"text\":\"hi\"}")
        let r2 = await x.core.receive(m2, mode: .nse)
        XCTAssertEqual(r2.banner, Banner.fallback)
        XCTAssertNil(r2.rowid)
        XCTAssertEqual(try x.core.store.history().count, before + 1)
        XCTAssertEqual(try x.core.store.replay(n.id)?.window.outcome(sent2, control: true, hasHistory: false), .noop)
        XCTAssertTrue(try x.core.takeNewerVersionSeen())
        XCTAssertFalse(try x.core.takeNewerVersionSeen())
    }

    /// an unknown type (with or without "show") or a newer version with "show" from a paired
    /// sender that is not approved is ignored: no row, no could-not-read, no notice, n not consumed.
    func testUnknownTypeFromUnapprovedSenderIsIgnored() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        for state in [PeerState.unruled, .denied] {
            try x.core.store.db.write {
                var p = try x.core.store.peer(n.id)!
                p.state = state
                try x.core.store.savePeer(p)
            }
            for json in ["{\"v\":1,\"n\":N,\"id\":\"m1\",\"show\":true,\"zzz\":1}", "{\"v\":1,\"n\":N,\"zzz\":1}",
                         "{\"v\":2,\"n\":N,\"id\":\"m2\",\"show\":true,\"text\":\"hi\"}"] {
                let label = "\(state) \(json)"
                let w0 = try XCTUnwrap(try x.core.store.replay(n.id)).window
                let (m, sent) = try sealRaw(n, x, json)
                let before = try x.core.store.history().count
                let r = await x.core.receive(m, mode: .nse)
                XCTAssertNotEqual(r.banner, Banner.dropped, label)
                XCTAssertNotEqual(r.banner, Banner.invalid, label)
                XCTAssertEqual(r.banner, Banner.fallback, label)
                XCTAssertNil(r.rowid, label)
                XCTAssertFalse(r.newMessage, label)
                let app = await x.core.receive(m, mode: .drain)
                XCTAssertNil(app.banner, label)
                XCTAssertNil(app.rowid, label)
                XCTAssertEqual(try x.core.store.history().count, before, label)
                let w1 = try XCTUnwrap(try x.core.store.replay(n.id)).window
                XCTAssertEqual(w1, w0, label)
                XCTAssertEqual(w1.outcome(sent, control: true, hasHistory: false), .accept, label)
            }
        }
        XCTAssertFalse(try x.core.takeNewerVersionSeen())
    }

    /// an unknown type with "show" (or a newer version with "show") whose n is stale, seen with no
    /// History row or outside the window, is ignored: no row, no invalid event or notice, the
    /// window unchanged.
    func testStaleUnknownTypeIsIgnored() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        for json in ["{\"v\":1,\"n\":N,\"id\":\"m1\",\"show\":true,\"zzz\":1}",
                     "{\"v\":2,\"n\":N,\"id\":\"m2\",\"show\":true,\"text\":\"hi\"}"] {
            // seen n, its History row gone
            let (m, sent) = try sealRaw(n, x, json)
            let first = await x.core.receive(m, mode: .nse)
            XCTAssertNotNil(first.rowid, json)
            try x.core.store.db.exec("DELETE FROM history WHERE type = 'unknown'")
            let before = try x.core.store.history().count
            let w0 = try XCTUnwrap(try x.core.store.replay(n.id)).window
            let r = await x.core.receive(m, mode: .nse)
            XCTAssertNotEqual(r.banner, Banner.invalid, json)
            XCTAssertEqual(r.banner, Banner.fallback, json)
            XCTAssertNil(r.rowid, json)
            let app = await x.core.receive(m, mode: .drain)
            XCTAssertNil(app.banner, json)
            XCTAssertEqual(try x.core.store.history().count, before, json)
            XCTAssertFalse(try x.core.store.history().contains { $0.event == .invalid }, json)
            XCTAssertEqual(try XCTUnwrap(try x.core.store.replay(n.id)).window, w0, json)
            // n <= h - 100, with its History row
            let (m2, sent2) = try sealRaw(n, x, json)
            let r2first = await x.core.receive(m2, mode: .nse)
            XCTAssertNotNil(r2first.rowid, json)
            let rp = try XCTUnwrap(try x.core.store.replay(n.id))
            var w = rp.window
            w.accept(sent2 + ReplayWindow.size)
            try x.core.store.saveReplay(n.id, pairingId: rp.pairingId, window: w)
            XCTAssertEqual(w.check(sent2), .tooOld, json)
            XCTAssertEqual(w.check(sent), .tooOld, json)
            let before2 = try x.core.store.history().count
            let r2 = await x.core.receive(m2, mode: .nse)
            XCTAssertNotEqual(r2.banner, Banner.invalid, json)
            XCTAssertEqual(r2.banner, Banner.fallback, json)
            XCTAssertNil(r2.rowid, json)
            let app2 = await x.core.receive(m2, mode: .drain)
            XCTAssertNil(app2.banner, json)
            XCTAssertEqual(try x.core.store.history().count, before2, json)
            XCTAssertFalse(try x.core.store.history().contains { $0.event == .invalid }, json)
            XCTAssertEqual(try XCTUnwrap(try x.core.store.replay(n.id)).window, w, json)
            // move the sender's counter past the new h for the next round
            for _ in 0 ..< ReplayWindow.size { _ = try n.core.store.reserveCounter(x.id) }
        }
    }

    /// parse: "show": true marks an unknown type as a row; a control with an id is that control;
    /// missing v is 1; a newer v with "show" is .unknown, without it throws newerVersion; a v that
    /// is not a positive integer is malformed.
    func testParseFormatV1() throws {
        let j = try InnerJSON.parse(Data("{\"n\":7,\"img\":\"x\",\"id\":\"m1\",\"show\":true}".utf8))
        XCTAssertEqual(j.content, .unknown("img"))
        XCTAssertEqual(j.id, "m1")
        XCTAssertEqual(j.v, 1)
        XCTAssertTrue(j.content.isContent)
        XCTAssertFalse(ReceivePipeline.isControl(j.content))
        for bad in ["{\"n\":7,\"img\":\"x\"}", "{\"n\":7,\"img\":\"x\",\"id\":\"m1\"}", "{\"v\":1,\"n\":7,\"id\":\"m1\"}",
                    "{\"n\":7,\"img\":\"x\",\"show\":1}", "{\"n\":7,\"img\":\"x\",\"show\":false}"] {
            XCTAssertThrowsError(try InnerJSON.parse(Data(bad.utf8)), bad) { e in
                guard case .unknownType(7)? = e as? InnerJSON.Failure else { return XCTFail(bad) }
            }
        }
        let t = try InnerJSON.parse(Data("{\"v\":1,\"n\":7,\"img\":\"x\",\"text\":\"hi\",\"id\":\"m1\",\"show\":true}".utf8))
        XCTAssertEqual(t.content, .text("hi"))
        XCTAssertEqual(t.id, "m1")
        XCTAssertEqual(try InnerJSON.parse(Data("{\"n\":7,\"text\":\"hi\"}".utf8)), InnerJSON(n: 7, content: .text("hi")))
        let d = try InnerJSON.parse(Data("{\"v\":1,\"n\":7,\"id\":\"m1\",\"deny\":1}".utf8))
        XCTAssertEqual(d.content, .deny)
        XCTAssertNil(d.id)
        let d2 = try InnerJSON.parse(Data("{\"n\":7,\"id\":\"m1\",\"show\":true,\"logout\":1}".utf8))
        XCTAssertEqual(d2.content, .logout)
        let nv = try InnerJSON.parse(Data("{\"v\":2,\"n\":7,\"id\":\"m1\",\"show\":true,\"text\":\"hi\"}".utf8))
        XCTAssertEqual(nv.v, 2)
        XCTAssertEqual(nv.content, .unknown("text"))
        XCTAssertEqual(nv.id, "m1")
        XCTAssertThrowsError(try InnerJSON.parse(Data("{\"v\":2,\"n\":7,\"id\":\"m1\",\"text\":\"hi\"}".utf8))) { e in
            guard case .newerVersion(7)? = e as? InnerJSON.Failure else { return XCTFail("v2") }
        }
        for bad in ["0", "-1", "1.5", "\"1\"", "true"] {
            XCTAssertThrowsError(try InnerJSON.parse(Data("{\"v\":\(bad),\"n\":7,\"show\":true,\"text\":\"hi\"}".utf8)), bad) { e in
                guard case .shape? = e as? InnerJSON.Failure else { return XCTFail(bad) }
            }
        }
    }

    /// a bad v is malformed: could not read, no row, no flag.
    func testSignedBadVersionIsUnreadable() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        for bad in ["0", "-1", "1.5", "\"1\"", "true"] {
            let (m, _) = try sealRaw(n, x, "{\"v\":\(bad),\"n\":N,\"show\":true,\"text\":\"hi\"}")
            let before = try x.core.store.history().filter { $0.type == "text" || $0.type == "unknown" }.count
            let r = await x.core.receive(m, mode: .nse)
            XCTAssertEqual(r.banner, Banner.dropped, bad)
            XCTAssertNil(r.rowid, bad)
            XCTAssertEqual(try x.core.store.history().filter { $0.type == "text" || $0.type == "unknown" }.count, before, bad)
        }
        XCTAssertFalse(try x.core.takeNewerVersionSeen())
    }

    /// every sent message carries v 1 and a fresh id; url, text and tel also carry show.
    func testSentMessagesCarryVersionIdAndShow() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        func json(_ m: String) throws -> String {
            let sp = try InnerMessage.split(try InnerMessage.open(m, me: x.id, key: x.keys.decryptor))
            return String(decoding: try Deflate.inflateRaw(sp.deflated), as: UTF8.self)
        }
        var ids = Set<String>()
        let controls: [MessageContent] = [.logout, .login, .delete, .deny, .del(["a"]), .remove(n.id.text)]
        for c in controls {
            let s = try json(try n.core.buildMessage(to: x.id) { _ in c })
            let v = try StrictJSON.parse(Data(s.utf8))
            XCTAssertTrue(s.hasPrefix("{\"v\":1,\"n\":"), s)
            let id = try XCTUnwrap(v["id"]?.stringValue, s)
            XCTAssertEqual(id.count, 22, s)
            XCTAssertTrue(InnerJSON.isValidId(id), s)
            XCTAssertNil(v["show"], s)
            XCTAssertEqual(try InnerJSON.parse(Data(s.utf8)).content, c, s)
            ids.insert(id)
        }
        XCTAssertEqual(ids.count, controls.count)
        let contents: [MessageContent] = [.text("hi"), .url("https://example.com/"), .tel("+1 555 0100")]
        for c in contents {
            let s = try json(try n.core.buildMessage(to: x.id, msgId: "m1") { _ in c })
            XCTAssertTrue(s.hasPrefix("{\"v\":1,\"n\":"), s)
            XCTAssertTrue(s.contains(",\"id\":\"m1\",\"show\":true,\"" + c.typeKey + "\":"), s)
            XCTAssertEqual(try InnerJSON.parse(Data(s.utf8)).content, c, s)
        }
    }

    /// a bad signature or a missing n still ends as could-not-read.
    func testUnreadableStillCouldNotRead() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let pin = try n.core.store.reserveCounter(x.id)
        let badSig = try InnerMessage.seal(raw: Data("{\"n\":\(pin.n),\"del\":1}".utf8), approve: false, signer: SoftwareSigner(),
                                           from: n.id, to: x.id, toEncPub: pin.encPub, pairingId: pin.pairingId, keys: nil)
        let noN = try InnerMessage.seal(raw: Data("{\"del\":1}".utf8), approve: false, signer: n.keys.signer,
                                        from: n.id, to: x.id, toEncPub: pin.encPub, pairingId: pin.pairingId, keys: nil)
        for m in [badSig, noN] {
            let r = await x.core.receive(m, mode: .nse)
            XCTAssertEqual(r.banner, Banner.dropped)
        }
        XCTAssertEqual(try x.core.store.history().filter { $0.event == .couldNotRead }.count, 2)
    }

    /// a 401 "bad id" is a failed id check: no removal check GET, no wipe.
    func testBadIdNeverStartsRemovalCheck() async throws {
        let n = try dev("Ndev")
        let hooks = RecordingHooks()
        n.core.hooks = hooks
        w.script("GET", "/v1/peers", 401, "{\"error\":\"bad id\"}")
        let out = await n.core.signed("GET", "/v1/peers")
        XCTAssertEqual(out.reply?.error, "bad id")
        XCTAssertEqual(w.count("GET", "/v1/peers"), 1)
        XCTAssertEqual(hooks.wiped, 0)
        XCTAssertFalse(try n.core.store.me().removed)
        XCTAssertNil(try n.core.store.setting(Core.removalCheckKey))
        // the NSE fetch stores no check for the app either
        w.script("GET", "/v1/peers", 401, "{\"error\":\"bad id\"}")
        _ = await n.core.signed("GET", "/v1/peers", confirm: false)
        XCTAssertEqual(w.count("GET", "/v1/peers"), 2)
        XCTAssertNil(try n.core.store.setting(Core.removalCheckKey))
        // the same device on the same path: "unknown peer" does start the check GET
        w.script("GET", "/v1/peers", 401, "{\"error\":\"unknown peer\"}")
        _ = await n.core.signed("GET", "/v1/peers")
        XCTAssertEqual(w.count("GET", "/v1/peers"), 4)
        XCTAssertEqual(hooks.wiped, 0)
    }

    /// n removes x; `prepare` sets up the Worker for x's removal check, then x runs the push.
    func removedByPeer(_ prepare: (FakeWorker) -> Void) async throws -> (Device, RecordingHooks) {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let hooks = RecordingHooks()
        x.core.hooks = hooks
        _ = try await n.core.removePeer(x.id)
        prepare(w)
        await x.drainInbox(w)
        return (x, hooks)
    }

    /// a verified remove(me) wipes only when the removal check GET also says "unknown peer".
    func testRemoveMessageWipesOnlyWhenConfirmed() async throws {
        let (x1, h1) = try await removedByPeer { $0.script("GET", "/v1/peers", 200, "{}") }
        XCTAssertEqual(h1.wiped, 0)
        XCTAssertFalse(try x1.core.store.me().removed)
        XCTAssertNil(try x1.core.store.setting(Core.removalCheckKey))
        let (x2, h2) = try await removedByPeer { _ in }
        XCTAssertEqual(h2.wiped, 1)
        XCTAssertTrue(try x2.core.store.me().removed)
        XCTAssertNil(try x2.core.store.setting(Core.removalCheckKey))
        let (x3, h3) = try await removedByPeer { $0.offline = true }
        w.offline = false
        XCTAssertEqual(h3.wiped, 0)
        XCTAssertFalse(try x3.core.store.me().removed)
        XCTAssertEqual(try x3.core.store.setting(Core.removalCheckKey), "remove")
        await x3.core.appOpen(push: nil)
        XCTAssertEqual(h3.wiped, 1)
        XCTAssertTrue(try x3.core.store.me().removed)
    }

    /// the NSE runs the removal check only with >= 10 s of budget left, at most once per
    /// push, and shows the removal banner only once the wipe is confirmed.
    func testNSERemovalCheckBudgetOnceAndBanner() async throws {
        let inbox = LockedInbox(dir: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("pa-nse-\(UUID().uuidString)"))
        func pushed() async throws -> (Device, RecordingHooks, String) {
            let n = try dev("Ndev"), x = try dev("Xdev")
            try await pairFully(n, x)
            let hooks = RecordingHooks()
            x.core.hooks = hooks
            await x.drainInbox(w)
            _ = try await n.core.removePeer(x.id)
            return (x, hooks, try XCTUnwrap(w.take(x.id).last))
        }
        // little budget: no check, the check stays for the app, no removal banner
        let (x1, h1, m1) = try await pushed()
        let g1 = w.count("GET", "/v1/peers")
        let r1 = await NSEFlow.handle(m: m1, loadKeys: { x1.keys }, openCore: { _ in x1.core }, inbox: inbox, nowMs: 1,
                                      budgetLeft: { 5 })
        XCTAssertEqual(w.count("GET", "/v1/peers"), g1)
        XCTAssertEqual(h1.wiped, 0)
        XCTAssertEqual(try x1.core.store.setting(Core.removalCheckKey), "remove")
        XCTAssertEqual(r1.banner?.body, S.peerListChanged)
        // a check with no good reply, then the NSE fetch gets "unknown peer": no second check
        let (x2, h2, m2) = try await pushed()
        clock.now += 100
        try x2.core.store.setMe("fetch_due", .int(1))
        let g2 = w.count("GET", "/v1/peers")
        w.script("GET", "/v1/peers", 503, "{}")
        let r2 = await NSEFlow.handle(m: m2, loadKeys: { x2.keys }, openCore: { _ in x2.core }, inbox: inbox, nowMs: 2,
                                      budgetLeft: { 30 })
        XCTAssertEqual(w.count("GET", "/v1/peers"), g2 + 2)
        XCTAssertEqual(h2.wiped, 0)
        XCTAssertNotNil(try x2.core.store.setting(Core.removalCheckKey))
        XCTAssertEqual(r2.banner?.body, S.peerListChanged)
        // enough budget and a confirmed removal: wiped, removal banner
        let (x3, h3, m3) = try await pushed()
        let r3 = await NSEFlow.handle(m: m3, loadKeys: { x3.keys }, openCore: { _ in x3.core }, inbox: inbox, nowMs: 3,
                                      budgetLeft: { 30 })
        XCTAssertEqual(h3.wiped, 1)
        XCTAssertEqual(r3.banner?.body, S.thisDeviceRemoved)
    }

    /// a signed-in device with no sign key is marked removed and keeps its id as old_id.
    func testKeysLostMarksRemovedAndKeepsOldId() throws {
        let n = try dev("Ndev")
        try n.core.store.keysLost()
        let me = try n.core.store.me()
        XCTAssertTrue(me.removed)
        XCTAssertEqual(me.oldId, n.id.text)
    }

    func testRegisterRetriesOnceOnClockSkew() async throws {
        let n = try dev("Ndev")
        w.script("POST", "/v1/peers", 401, "{\"error\":\"clock skew\"}")
        w.script("POST", "/v1/peers", 409, "{\"error\":\"id collision\"}")
        let r = await n.core.register(ticket: "t", push: nil)
        guard case .idCollision = r else { return XCTFail("expected the retried reply, got \(r)") }
        XCTAssertEqual(w.count("POST", "/v1/peers"), 2)
    }

    func testClockSkewRetryReservesNewN() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let before = try n.core.store.peer(x.id)!.lastN
        w.script("POST", "/v1/send", 401, "{\"error\":\"clock skew\"}")
        let rep = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
        XCTAssertEqual(rep.sent, 1)
        XCTAssertEqual(try n.core.store.peer(x.id)!.lastN, before + 2)  // discarded n, then a NEW n
        let r = await x.drainInbox(w)
        XCTAssertTrue(r[0].newMessage)
        let row = try x.core.store.history().first { $0.type == "text" }!
        XCTAssertEqual(row.n, before + 2)
        // a second 401 "clock skew" stops
        w.script("POST", "/v1/send", 401, "{\"error\":\"clock skew\"}")
        w.script("POST", "/v1/send", 401, "{\"error\":\"clock skew\"}")
        do {
            _ = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
            XCTFail("expected clock off")
        } catch {
            XCTAssertEqual(error as? Core.SendError, .clockOff)
        }
    }

    func testRetryPolicy() {
        // 5xx or network: 3 tries in all, 1 s then 3 s apart, with no budget
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 0, status: nil, retryAfter: nil, elapsed: 0), 1)
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 1, status: 503, retryAfter: nil, elapsed: 20), 3)
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 0, status: 500, retryAfter: nil, elapsed: 0), 1)
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 1, status: 599, retryAfter: nil, elapsed: 0), 3)
        XCTAssertNil(RetryPolicy.delay(retriesDone: 2, status: 502, retryAfter: nil, elapsed: 4))
        XCTAssertNil(RetryPolicy.delay(retriesDone: 2, status: nil, retryAfter: nil, elapsed: 4))
        XCTAssertNil(RetryPolicy.delay(retriesDone: 0, status: 400, retryAfter: nil, elapsed: 0))
        XCTAssertNil(RetryPolicy.delay(retriesDone: 0, status: 426, retryAfter: nil, elapsed: 0))
        // 429: unchanged
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 0, status: 429, retryAfter: nil, elapsed: 0), 0.5)
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 2, status: 429, retryAfter: nil, elapsed: 2), 3)
        XCTAssertNil(RetryPolicy.delay(retriesDone: 3, status: 429, retryAfter: nil, elapsed: 5))
        XCTAssertEqual(RetryPolicy.delay(retriesDone: 0, status: 429, retryAfter: 5, elapsed: 1), 5)
        XCTAssertNil(RetryPolicy.delay(retriesDone: 0, status: 429, retryAfter: 60, elapsed: 0))   // countdown instead
    }

    func testAllowReconcile() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        try await pairFully(n, x)
        // orphan o (no pin) and pinned x in the allow set
        try n.core.store.allowAdd([o.id.text, x.id.text])
        w.script("POST", "/v1/deny/" + o.id.text, 429, "{\"error\":\"rate limited\"}", retryAfter: "60")
        await n.core.allowReconcile()
        XCTAssertTrue(try n.core.store.allowSet().contains(o.id.text))  // kept on 429
        await n.core.allowReconcile()
        XCTAssertFalse(try n.core.store.allowSet().contains(o.id.text))
        XCTAssertTrue(try n.core.store.allowSet().contains(x.id.text))  // a pinned id is never withdrawn
        XCTAssertEqual(w.count("POST", "/v1/deny/" + x.id.text), 0)
        // 400 also removes the id
        try n.core.store.allowAdd([o.id.text])
        w.script("POST", "/v1/deny/" + o.id.text, 400, "{\"error\":\"bad request\"}")
        await n.core.allowReconcile()
        XCTAssertFalse(try n.core.store.allowSet().contains(o.id.text))
    }

    /// Deny on an unpinned row posts a deny (zero pairing id) so the Worker sets deny[X].
    func testDenyUnpinnedRowPostsDeny() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        XCTAssertFalse(try n.core.store.peer(x.id)!.pinned)
        _ = await n.core.deny(x.id)
        XCTAssertEqual(w.count("POST", "/v1/deny/" + x.id.text), 1)
        XCTAssertEqual(w.rows[n.id.text]!.deny[x.id.text], true)
        XCTAssertEqual(try n.core.store.peer(x.id)!.state, .denied)
    }

    /// A refused deny keeps the relay server's error word, so the toast says why.
    func testRefusedDenyKeepsTheErrorWord() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        w.script("POST", "/v1/deny/" + x.id.text, 401, "{\"error\":\"logged out\"}")
        let o = await n.core.deny(x.id)
        XCTAssertEqual(o, .error(401, "logged out"))
        XCTAssertEqual(Core.failText(o, .reject("Xdev")), "Unable to reject \"Xdev\".\nThis device is logged out. Log in to resume.")
    }

    /// Reject hides the row from the Devices list.
    func testRejectHidesRow() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        XCTAssertEqual(DeviceList.visible(try n.core.store.peers(), withHistory: []).map { $0.id.text }, [x.id.text])
        _ = await n.core.deny(x.id)
        XCTAssertTrue(DeviceList.visible(try n.core.store.peers(), withHistory: []).isEmpty)
    }

    /// A new pairing request from a rejected device shows its row again.
    func testNewRequestFromRejectedDeviceShowsItAgain() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        try x.core.store.db.write {
            var p = try x.core.store.peer(n.id)!
            p.state = .denied
            try x.core.store.savePeer(p)
        }
        XCTAssertTrue(DeviceList.visible(try x.core.store.peers(), withHistory: []).isEmpty)
        _ = try await n.core.startPair(x.id)
        await x.drainInbox(w)
        XCTAssertEqual(try x.core.store.peer(n.id)!.state, .unruled)
        XCTAssertNotNil(try x.core.store.pairing(n.id))
        XCTAssertEqual(DeviceList.visible(try x.core.store.peers(), withHistory: []).map { $0.id.text }, [n.id.text])
    }

    /// After Reject, the rejected device pairs again: its request shows the row again on the
    /// rejecting device, and the pairing completes in both orders of approve.
    func testRepairStartedByTheRejectedDevice() async throws {
        for rejectedApprovesFirst in [true, false] {
            w = FakeWorker()
            let n = try dev("Ndev"), x = try dev("Xdev")
            await n.core.fetchPeers(force: true)
            _ = await n.core.deny(x.id)
            try await Scenario.pairToShown(w, x, n)    // x commits to n despite n's deny
            XCTAssertEqual(try n.core.store.peer(x.id)!.state, .unruled)
            if rejectedApprovesFirst {
                let vx = await x.core.approve(n.id)
                XCTAssertEqual(vx, .stored)
                let vn = await n.core.approve(x.id)
                XCTAssertEqual(vn, .completed)
                await x.drainInbox(w)
            } else {
                let vn = await n.core.approve(x.id)
                XCTAssertEqual(vn, .stored)
                let vx = await x.core.approve(n.id)
                XCTAssertEqual(vx, .completed)
                await n.drainInbox(w)
            }
            XCTAssertNil(w.rows[n.id.text]!.deny[x.id.text])
            XCTAssertTrue(try n.core.store.peer(x.id)!.approveVerified)
            XCTAssertTrue(try x.core.store.peer(n.id)!.approveVerified)
        }
    }

    /// The History age prune deletes here only: no del goes to the other devices, with Sync
    /// deletions on.
    func testHistoryAgePruneSendsNoDel() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await x.drainInbox(w)
        try n.core.store.setSetting(SettingKey.syncDeletions, "1")
        try n.core.store.setSetting(SettingKey.historyDays, "14")
        _ = try n.core.store.addMessage(dir: .incoming, peer: x.id, type: "text", content: "old", n: nil, pairingId: nil,
                                        read: true, results: nil, now: clock.now - 20 * 86400, msgId: "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA")
        let calls = w.calls.count
        try n.core.pruneHistory()
        XCTAssertFalse(try n.core.store.history().contains { $0.content == "old" })
        XCTAssertFalse(w.calls[calls...].contains { $0.1 == "/v1/send" })
        let got = await x.drainInbox(w)
        XCTAssertTrue(got.isEmpty)
    }

    /// Both devices rejected each other: [Pair] under Rejected devices ends the rejection on
    /// both sides and the pairing completes.
    func testPairAfterMutualRejectCompletes() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = await n.core.deny(x.id)
        _ = await x.core.deny(n.id)
        XCTAssertEqual(DeviceList.rejected(try n.core.store.peers()).map { $0.id.text }, [x.id.text])
        XCTAssertEqual(DeviceList.rejected(try x.core.store.peers()).map { $0.id.text }, [n.id.text])
        try await Scenario.pairToShown(w, n, x)    // [Pair] on n's Rejected devices row
        XCTAssertEqual(try n.core.store.peer(x.id)!.state, .unruled)
        XCTAssertEqual(try x.core.store.peer(n.id)!.state, .unruled)
        XCTAssertTrue(DeviceList.rejected(try n.core.store.peers()).isEmpty)
        XCTAssertTrue(DeviceList.rejected(try x.core.store.peers()).isEmpty)
        let vx = await x.core.approve(n.id)
        XCTAssertEqual(vx, .stored)
        let vn = await n.core.approve(x.id)
        XCTAssertEqual(vn, .completed)
        await x.drainInbox(w)
        XCTAssertTrue(try n.core.store.peer(x.id)!.approveVerified)
        XCTAssertTrue(try x.core.store.peer(n.id)!.approveVerified)
    }

    /// Codes differ on a pinned row ends the pairing and drops the pin, so a later request or
    /// [Pair] is not refused as a pinned device.
    func testRejectOfPinnedRowDropsThePin() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairToShown(n, x)
        _ = await x.core.deny(n.id)
        let p = try x.core.store.peer(n.id)!
        XCTAssertEqual(p.state, .denied)
        XCTAssertFalse(p.pinned)
        XCTAssertNil(try x.core.store.pairing(n.id))
    }

    /// A removed device shows only while History holds rows from it; a rejected one never shows.
    func testDeviceListVisibleRules() throws {
        let a = try dev("Adev"), b = try dev("Bdev")
        var removed = Peer(id: a.id), rejected = Peer(id: b.id)
        removed.state = .removed
        rejected.state = .denied
        XCTAssertTrue(DeviceList.visible([removed, rejected], withHistory: []).isEmpty)
        XCTAssertEqual(DeviceList.visible([removed, rejected], withHistory: [a.id.text, b.id.text]).map { $0.id.text },
                       [a.id.text])
        XCTAssertEqual(DeviceList.rejected([removed, rejected]).map { $0.id.text }, [b.id.text])
    }

    /// Notices and toasts: a paired device takes the ID only from another paired device with
    /// the same name; a device not paired takes it from a paired or another listed device.
    func testShownNamePairedNeverTakesIdFromUnpaired() throws {
        let n = try dev("Ndev")
        let s = n.core.store
        let a = TestPeer(), b = TestPeer(), c = TestPeer(), d = TestPeer()
        func pin(_ p: inout Peer) { p.signPub = Data([1]); p.encPub = Data([2]); p.pairingId = Data(count: 8) }
        var pa = Peer(id: a.id); pa.name = "Xdev"; pa.state = .approved; pin(&pa); try s.savePeer(pa)
        var pb = Peer(id: b.id); pb.name = "xdev"; pb.state = .removed; pin(&pb); try s.savePeer(pb)
        var pc = Peer(id: c.id); pc.name = "XDEV"; pc.state = .denied; try s.savePeer(pc)
        XCTAssertEqual(n.core.shownName(pa), "Xdev")                                  // removed, rejected: never
        XCTAssertEqual(n.core.shownName(pc), "XDEV (" + Ids.deviceId(c.id.raw) + ")")  // rejected vs paired
        try s.addMessage(dir: .incoming, peer: b.id, type: "text", content: "1", n: 1, pairingId: nil, read: false, results: nil, now: 1)
        XCTAssertEqual(n.core.shownName(pa), "Xdev")
        XCTAssertEqual(n.core.shownName(pb), "xdev (" + Ids.deviceId(b.id.raw) + ")")  // removed vs paired
        var pd = Peer(id: d.id); pd.name = "XDev"; pd.state = .approved; pin(&pd); try s.savePeer(pd)
        XCTAssertEqual(n.core.shownName(pa), "Xdev (" + Ids.deviceId(a.id.raw) + ")")  // paired vs paired
        XCTAssertEqual(n.core.shownName(pd), "XDev (" + Ids.deviceId(d.id.raw) + ")")
    }

    /// History filter: a paired device takes the ID only from another paired device (in History
    /// or not); a removed device in History takes it from a paired one.
    func testHistoryFilterPairedClashOnlyWithPaired() throws {
        let path = NSTemporaryDirectory() + "pa-hc-\(UUID().uuidString).sqlite"
        let s = try Store(path: path)
        let a = TestPeer(), b = TestPeer(), c = TestPeer(), d = TestPeer()
        func pin(_ p: inout Peer) { p.signPub = Data([1]); p.encPub = Data([2]); p.pairingId = Data(count: 8) }
        func labels() throws -> [String: String] {
            var out: [String: String] = [:]
            for case let .peer(id, l) in HistoryFilter.options(rows: try s.history(), peers: try s.peers()) { out[id] = l }
            return out
        }
        var pa = Peer(id: a.id); pa.name = "Xdev"; pa.state = .approved; pin(&pa); try s.savePeer(pa)
        var pb = Peer(id: b.id); pb.name = "Tablet"; pb.state = .approved; pin(&pb); try s.savePeer(pb)
        var pd = Peer(id: d.id); pd.name = "XDEV"; pd.state = .removed; try s.savePeer(pd)
        try s.addMessage(dir: .incoming, peer: a.id, type: "text", content: "1", n: 1, pairingId: nil, read: false, results: nil, now: 1)
        try s.addMessage(dir: .incoming, peer: b.id, type: "text", content: "2", n: 1, pairingId: nil, read: false, results: nil, now: 2)
        XCTAssertEqual(try labels(), [a.id.text: "Xdev", b.id.text: "Tablet"])
        try s.addMessage(dir: .incoming, peer: d.id, type: "text", content: "3", n: 1, pairingId: nil, read: false, results: nil, now: 3)
        XCTAssertEqual(try labels(), [a.id.text: "Xdev", b.id.text: "Tablet", d.id.text: "XDEV (" + Ids.deviceId(d.id.raw) + ")"])
        var pc = Peer(id: c.id); pc.name = "xdev"; pc.state = .approved; pin(&pc); try s.savePeer(pc)   // no History rows
        XCTAssertEqual(try labels(), [a.id.text: "Xdev (" + Ids.deviceId(a.id.raw) + ")", b.id.text: "Tablet",
                                      d.id.text: "XDEV (" + Ids.deviceId(d.id.raw) + ")"])
    }

    func testMessagesMissingWithdrawsThenRetriesOnce() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        try await pairFully(n, x)
        // the Worker still has o in n's allow (a lost reply), unknown to the local set
        w.rows[n.id.text]!.allow[o.id.text] = true
        let out = try await n.core.logout()
        XCTAssertEqual(out.reply?.status, 200)
        XCTAssertEqual(w.count("POST", "/v1/deny/" + o.id.text), 1)       // withdraw
        XCTAssertEqual(w.count("POST", "/v1/peers/" + n.id.text + "/logout"), 2)  // refused once, retried once
        XCTAssertTrue(try n.core.store.me().loggedOut)
        // a withdraw sent while logged out succeeds
        try n.core.store.allowAdd([o.id.text])
        await n.core.allowReconcile()
        XCTAssertFalse(try n.core.store.allowSet().contains(o.id.text))
    }

    /// Log out is local at once; a failed relay server call stays pending and is retried.
    func testLogoutLocalFirstThenPendingRetry() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let path = "/v1/peers/" + n.id.text + "/logout"
        try n.core.logoutLocal()
        XCTAssertTrue(try n.core.store.me().loggedOut)
        XCTAssertTrue(n.core.logoutPending)
        w.offline = true
        await n.core.retryPendingLogout()
        XCTAssertTrue(try n.core.store.me().loggedOut)            // still logged out here
        XCTAssertTrue(n.core.logoutPending)                       // kept for the next try
        XCTAssertFalse(w.rows[n.id.text]!.loggedOut)
        w.offline = false
        w.script("POST", path, 503, "{\"error\":\"busy\"}")
        w.script("POST", path, 503, "{\"error\":\"busy\"}")
        w.script("POST", path, 503, "{\"error\":\"busy\"}")
        w.script("POST", path, 503, "{\"error\":\"busy\"}")
        await n.core.retryPendingLogout()
        XCTAssertTrue(n.core.logoutPending)                       // 5xx: kept
        await n.core.retryPendingLogout()
        XCTAssertFalse(n.core.logoutPending)
        XCTAssertTrue(w.rows[n.id.text]!.loggedOut)
        XCTAssertTrue(try n.core.store.me().loggedOut)
        let sent = w.count("POST", path)
        await n.core.retryPendingLogout()                         // nothing pending: no call
        XCTAssertEqual(w.count("POST", path), sent)
    }

    /// a pending logout is dropped once this device logs in again.
    func testPendingLogoutDroppedAfterLoggingInAgain() async throws {
        let n = try dev("Ndev")
        try n.core.logoutLocal()
        try n.core.store.setMe("logged_out", .int(0))
        await n.core.retryPendingLogout()
        XCTAssertFalse(n.core.logoutPending)
        XCTAssertEqual(w.count("POST", "/v1/peers/" + n.id.text + "/logout"), 0)
    }

    /// a login that finishes while a pending logout call is out stays logged in when the
    /// logout reply arrives.
    func testPendingLogoutReplyDoesNotUndoALogin() async throws {
        let n = try dev("Ndev")
        await n.core.fetchPeers(force: true)
        try n.core.logoutLocal()
        let core = n.core
        let fw: FakeWorker = w
        let me = n.id.text
        // the Worker handles the logout first; its reply arrives only after the login
        w.onRequest = { method, path in
            guard method == "POST", path.hasSuffix("/logout") else { return }
            fw.rows[me]!.loggedOut = true
            fw.script("POST", path, 200, "{\"r\":{}}")
            _ = try? await core.login(ticket: "t", push: nil)
        }
        await n.core.retryPendingLogout()
        w.onRequest = nil
        XCTAssertEqual(w.count("POST", "/v1/peers/" + n.id.text + "/login"), 1)
        XCTAssertEqual(w.count("POST", "/v1/peers/" + n.id.text + "/logout"), 1)
        XCTAssertFalse(w.rows[n.id.text]!.loggedOut)
        XCTAssertFalse(try n.core.store.me().loggedOut)
        XCTAssertFalse(n.core.logoutPending)
    }

    func testStaleAllowIdPlusOpenNEntryWithdrawnPauseSucceeds() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        _ = try await n.core.startPair(x.id)                    // open N entry, no pin
        w.rows[n.id.text]!.allow[x.id.text] = true               // stale allow on the Worker
        try n.core.store.allowAdd([x.id.text])
        await n.core.allowReconcile()
        XCTAssertNil(w.rows[n.id.text]!.allow[x.id.text])
        let out = try await n.core.logout()
        XCTAssertEqual(out.reply?.status, 200)
    }

    func testApproveLostThenRefetchOnOpenAndRefresh() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairToShown(n, x)
        let v6 = await n.core.approve(x.id)
        XCTAssertEqual(v6, .stored)
        let v7 = await x.core.approve(n.id)
        XCTAssertEqual(v7, .completed)
        _ = w.take(n.id)                                         // X's approve push is lost
        XCTAssertFalse(try n.core.store.peer(x.id)!.approveVerified)   // "Waiting for X"
        let sentBefore = try n.core.store.peer(x.id)!.approveC
        w.script("POST", "/v1/approve/" + x.id.text, 429, "{\"error\":\"rate limited\"}", retryAfter: "60")
        await n.core.resendWaitingApproves()                     // silent on 429
        XCTAssertFalse(try n.core.store.peer(x.id)!.approveVerified)
        await n.core.appOpen(push: nil)                          // same bytes, the Worker returns X's stored approve
        XCTAssertEqual(try n.core.store.peer(x.id)!.approveC, sentBefore)
        XCTAssertTrue(try n.core.store.peer(x.id)!.approveVerified)
        XCTAssertNil(try n.core.store.pairing(x.id))
        // X receives the relayed copy as a seen-n duplicate: no Invalid
        await x.drainInbox(w)
        XCTAssertFalse(try x.core.store.history().contains { $0.event == .invalid })
    }

    func testRenameWhileWaitingBuildsFreshApprove() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairToShown(n, x)
        let v8 = await n.core.approve(x.id)
        XCTAssertEqual(v8, .stored)
        let first = try n.core.store.peer(x.id)!.approveC
        _ = try await n.core.rename("Renamed")
        await n.core.resendWaitingApproves()
        let p = try n.core.store.peer(x.id)!
        XCTAssertNotEqual(p.approveC, first)
        XCTAssertEqual(p.approveNameRev, try n.core.store.me().nameRev)
        let v9 = await x.core.approve(n.id)
        XCTAssertEqual(v9, .completed)
        XCTAssertEqual(try x.core.store.peer(n.id)!.name, "Renamed")
    }

    /// A failed rename (no reply, or an error reply) puts the old name and name_rev back.
    func testFailedRenameKeepsOldName() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        let before = try n.core.store.me()
        let path = "/v1/peers/" + n.id.text
        w.offline = true
        let o1 = try await n.core.rename("Renamed")
        XCTAssertNil(o1.reply)
        XCTAssertEqual(try n.core.store.me().name, before.name)
        XCTAssertEqual(try n.core.store.me().nameRev, before.nameRev)
        w.offline = false
        w.script("PATCH", path, 400, "{\"error\":\"bad\"}")
        let o2 = try await n.core.rename("Renamed")
        XCTAssertEqual(o2.reply?.status, 400)
        XCTAssertEqual(try n.core.store.me().name, before.name)
        XCTAssertEqual(try n.core.store.me().nameRev, before.nameRev)
        let o3 = try await n.core.rename("Renamed")
        XCTAssertEqual(o3.reply?.ok, true)
        XCTAssertEqual(try n.core.store.me().name, "Renamed")
        XCTAssertEqual(try n.core.store.me().nameRev, before.nameRev + 1)
    }

    /// A re-presented rename never reads as a rename to the same name.
    func testRenameBannerIsNeverANoOp() throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let rename = MessageContent.rename(NameField(name: "UmVuYW1lZA", n: 2, s: "abc"))
        XCTAssertNil(x.core.controlBanner(rename, peer: nil, name: nil, me: x.id))
        var p = Peer(id: n.id)
        p.name = "Renamed"
        XCTAssertEqual(x.core.controlBanner(rename, peer: p, name: "Renamed", me: x.id)?.body,
                       "A device renamed to \"Renamed\".")
        XCTAssertEqual(x.core.controlBanner(rename, peer: nil, name: "Renamed", me: x.id)?.body,
                       "A device renamed to \"Renamed\".")
        p.name = "Old"
        XCTAssertEqual(x.core.controlBanner(rename, peer: p, name: "Renamed", me: x.id)?.body,
                       "\"Old\" renamed to \"Renamed\".")
    }

    func testPairingStatePersistsAcrossRestartAndTwoOpenAtOnce() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        await o.core.fetchPeers(force: true)
        _ = try await n.core.startPair(x.id)
        clock.now += 3600
        _ = try await n.core.startPair(o.id)
        await x.drainInbox(w)
        await o.drainInbox(w)
        await n.drainInbox(w)
        await x.drainInbox(w)
        await o.drainInbox(w)
        let fx = try n.core.store.peer(x.id)!.fingerprint, fo = try n.core.store.peer(o.id)!.fingerprint
        XCTAssertNotNil(fx)
        XCTAssertNotNil(fo)
        XCTAssertNotEqual(try n.core.store.peer(x.id)!.pairingId, try n.core.store.peer(o.id)!.pairingId)
        let ex = try n.core.store.pairing(x.id)!, eo = try n.core.store.pairing(o.id)!
        XCTAssertEqual(eo.startedAt - ex.startedAt, 3600)
        // restart at day 13: a new store connection reads the same state
        clock.now = ex.startedAt + 13 * 86400
        let reopened = try Store(path: n.path)
        let e2 = try reopened.pairing(x.id)!
        XCTAssertEqual(e2, ex)
        XCTAssertEqual(Pairing.countdown(startedAt: e2.startedAt, now: clock.now), "1 day")
        XCTAssertEqual(Pairing.countdown(startedAt: eo.startedAt, now: clock.now), "1 day")
        clock.now = ex.startedAt + 14 * 86400 - 1800
        XCTAssertEqual(Pairing.countdown(startedAt: e2.startedAt, now: clock.now), "30 minutes")
        XCTAssertEqual(Pairing.countdown(startedAt: eo.startedAt, now: clock.now), "1 hour")
    }

    func testDuplicateCommitResendsOnlyWhenAuthorized() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        // cap used up on X: the commit is prompted
        try x.core.store.setSetting("pair_cap", (0 ..< 10).map { String(clock.now - Int64($0) * 60) }.joined(separator: ","))
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        _ = await x.core.receive(commit, mode: .nse)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .prompted)
        XCTAssertEqual(w.inbox[n.id.text]?.count ?? 0, 0)
        _ = await x.core.receive(commit, mode: .nse)                    // replayed commit: sends nothing
        XCTAssertEqual(w.inbox[n.id.text]?.count ?? 0, 0)
        let rX = try x.core.store.pairing(n.id)!.r
        _ = await x.core.tapReply(n.id)                                 // tapped: not counted
        XCTAssertEqual(try x.core.store.capTimestamps().count, 10)
        XCTAssertEqual(w.take(n.id).count, 1)
        _ = await x.core.receive(commit, mode: .nse)                    // now authorized: same r_X re-sent
        let again = w.take(n.id)
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(try x.core.store.pairing(n.id)!.r, rX)
        let parsed = try PairMessage.open(again[0], me: n.id, key: n.keys.decryptor)
        guard case .reply(_, _, let r) = parsed.body else { return XCTFail() }
        XCTAssertEqual(r, rX)
    }

    func testFailedReplyRetriedOnOpenWithSameRX() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        w.offline = true
        _ = await x.core.receive(commit, mode: .nse)
        w.offline = false
        let e = try x.core.store.pairing(n.id)!
        XCTAssertTrue(e.authorized)
        XCTAssertTrue(e.unsent)
        XCTAssertEqual(e.state, .prompted)
        XCTAssertEqual(try x.core.store.capTimestamps().count, 1)       // counted when persisted
        await x.core.retryUnsentReplies()
        XCTAssertEqual(try x.core.store.pairing(n.id)!.state, .replied)
        XCTAssertEqual(try x.core.store.pairing(n.id)!.r, e.r)
        XCTAssertEqual(w.take(n.id).count, 1)
    }

    /// An automatic reply the relay server did not send is sent again by itself at once, then 5 s later.
    func testUnsentAutoReplyResentAtOnceThenAfter5s() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        final class Waits: @unchecked Sendable {
            let lock = NSLock()
            var all: [Double] = []
            var go: CheckedContinuation<Void, Never>?
            func sleep(_ d: Double) async {
                await withCheckedContinuation { c in lock.lock(); all.append(d); go = c; lock.unlock() }
            }
            func release() -> Bool {
                lock.lock(); let c = go; go = nil; lock.unlock()
                c?.resume()
                return c != nil
            }
        }
        let waits = Waits()
        x.core.replyRetrySleep = { await waits.sleep($0) }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}")
        w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}")    // the resend at once fails too
        _ = await x.core.receive(commit, mode: .drain)
        let e = try x.core.store.pairing(n.id)!
        XCTAssertTrue(e.unsent)
        XCTAssertEqual(e.state, .prompted)
        XCTAssertEqual(w.inbox[n.id.text]?.count ?? 0, 0)
        var tries = 0
        while !waits.release() && tries < 200 {                        // the next resend waits 5 s
            tries += 1
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(w.count("POST", "/v1/pair/" + n.id.text), 2)     // the reply, then once at once
        XCTAssertEqual(waits.all, [5])
        tries = 0
        while try x.core.store.pairing(n.id)?.state != .replied && tries < 200 {
            tries += 1
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertEqual(try x.core.store.pairing(n.id)!.state, .replied)
        XCTAssertFalse(try x.core.store.pairing(n.id)!.unsent)
        XCTAssertEqual(try x.core.store.pairing(n.id)!.r, e.r)
        XCTAssertEqual(w.take(n.id).count, 1)
        XCTAssertEqual(waits.all, [5])
    }

    /// An unsent reply is not sent again by itself an hour after its first send; app open still sends it.
    func testUnsentAutoReplyResendsStopAfterAnHour() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        x.core.replyRetrySleep = { c.now += Int64($0) }               // each wait passes at once
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<40 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        let t0 = clock.now
        _ = await x.core.receive(commit, mode: .drain)
        var tries = 0
        while tries < 300 {                                              // wait for the resend task to end
            x.core.replyRetryLock.lock(); let running = !x.core.replyRetrying.isEmpty; x.core.replyRetryLock.unlock()
            if !running { break }
            tries += 1
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertLessThanOrEqual(clock.now - t0, 3600)
        XCTAssertTrue(try x.core.store.pairing(n.id)!.unsent)
        XCTAssertEqual(try x.core.store.pairing(n.id)!.state, .prompted)
        let sends = w.count("POST", "/v1/pair/")
        let left = w.scripted.count
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
        XCTAssertGreaterThan(left, 0)
        clock.now = t0 + 7200
        await x.core.retryUnsentReplies()                                // app open
        XCTAssertEqual(w.count("POST", "/v1/pair/"), sends + 1)
        XCTAssertEqual(try x.core.store.pairing(n.id)!.state, .replied)
        XCTAssertFalse(try x.core.store.pairing(n.id)!.unsent)
        XCTAssertEqual(w.take(n.id).count, 1)
    }

    final class ReplyRetryLog: @unchecked Sendable {
        let lock = NSLock()
        var at: [Int64] = []
        func add(_ t: Int64) { lock.lock(); at.append(t); lock.unlock() }
    }

    private func waitReplyRetryEnd(_ x: Device) async throws {
        var tries = 0
        while tries < 300 {
            x.core.replyRetryLock.lock(); let running = !x.core.replyRetrying.isEmpty; x.core.replyRetryLock.unlock()
            if !running { break }
            tries += 1
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    /// The last automatic resend runs at the 1 hour mark, then the task stops.
    func testUnsentAutoReplyLastResendAtTheHourMark() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let log = ReplyRetryLog()
        x.core.replyRetrySleep = { c.now += Int64($0); log.add(c.now) }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        let e = try x.core.store.pairing(n.id)!
        let mark = (e.waitFrom ?? e.startedAt) + Core.replyRetryFor
        XCTAssertEqual(log.at.last, mark)
        XCTAssertEqual(clock.now, mark)
        XCTAssertTrue(e.unsent)
        let sends = w.count("POST", "/v1/pair/")
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(w.count("POST", "/v1/pair/"), sends)
    }

    /// A server wait ending exactly at the 1 hour mark is honored with a send at the mark;
    /// one ending past the mark gets no further send.
    func testUnsentAutoReplyServerWaitAtTheHourMark() async throws { try await serverWaitCase(past: false) }
    func testUnsentAutoReplyServerWaitPastTheHourMark() async throws { try await serverWaitCase(past: true) }

    private func serverWaitCase(past: Bool) async throws {
        do {
            let n = try dev("Ndev"), x = try dev("Xdev")
            await n.core.fetchPeers(force: true)
            await x.core.fetchPeers(force: true)
            let c = clock!
            let log = ReplyRetryLog()
            x.core.replyRetrySleep = { d in
                c.now += Int64(d)
                log.add(c.now)
                if log.at.count == 1, var e = try? x.core.store.pairing(n.id) {   // the server sets a wait
                    e.notBefore = (e.waitFrom ?? e.startedAt) + Core.replyRetryFor + (past ? 10 : 0)
                    try? x.core.store.savePairing(e)
                }
            }
            _ = try await n.core.startPair(x.id)
            let commit = w.take(x.id)[0]
            for _ in 0..<10 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
            _ = await x.core.receive(commit, mode: .drain)
            try await waitReplyRetryEnd(x)
            let e = try x.core.store.pairing(n.id)!
            let mark = (e.waitFrom ?? e.startedAt) + Core.replyRetryFor
            if past {
                XCTAssertEqual(log.at.count, 1)
                XCTAssertLessThan(clock.now, mark)
            } else {
                XCTAssertEqual(log.at.last, mark)
            }
            w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
        }
    }

    final class GaveUpLog: @unchecked Sendable {
        let lock = NSLock()
        var all: [(PeerId, PairSendResult)] = []
        func add(_ p: PeerId, _ r: PairSendResult) { lock.lock(); all.append((p, r)); lock.unlock() }
    }

    /// Resends that stop at the 1 hour mark report the last failure, shown as the pairing error;
    /// the request stays prompted and unsent, so Reply still sends it.
    func testUnsentAutoReplyGiveUpAtTheHourMarkShowsPairingError() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let gaveUp = GaveUpLog()
        x.core.replyRetrySleep = { c.now += Int64($0) }
        x.core.onReplyGaveUp = { gaveUp.add($0, $1) }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(gaveUp.all.count, 1)
        XCTAssertEqual(gaveUp.all.first?.0, n.id)
        XCTAssertEqual(gaveUp.all.first?.1, .result("failed"))
        XCTAssertEqual(gaveUp.all.first.flatMap { Core.pairAgainToast(.success($0.1), name: "Ndev") },
                       "Unable to pair with \"Ndev\".\nIt has not finished turning on notifications. Open PushArmor on it.")
        let e = try x.core.store.pairing(n.id)!
        XCTAssertTrue(e.unsent)
        XCTAssertEqual(e.state, .prompted)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
    }

    /// A server wait that ends past the 1 hour mark gives up at once with that wait, shown as the pairing error.
    func testUnsentAutoReplyServerWaitPastTheHourMarkShowsPairingError() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let log = ReplyRetryLog()
        let gaveUp = GaveUpLog()
        x.core.onReplyGaveUp = { gaveUp.add($0, $1) }
        x.core.replyRetrySleep = { d in
            c.now += Int64(d)
            log.add(c.now)
            if log.at.count == 1, var e = try? x.core.store.pairing(n.id) {   // the server sets a wait past the mark
                e.notBefore = (e.waitFrom ?? e.startedAt) + Core.replyRetryFor + 10
                try? x.core.store.savePairing(e)
            }
        }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<10 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        let e = try x.core.store.pairing(n.id)!
        let until = (e.waitFrom ?? e.startedAt) + Core.replyRetryFor + 10
        XCTAssertEqual(gaveUp.all.count, 1)
        XCTAssertEqual(gaveUp.all.first?.0, n.id)
        XCTAssertEqual(gaveUp.all.first?.1, .rateLimited(until))
        XCTAssertEqual(gaveUp.all.first.flatMap { Core.pairAgainToast(.success($0.1), name: "Ndev", now: until - 120) },
                       "Unable to pair with \"Ndev\".\nToo many tries. Try again in 2 minutes.")
        XCTAssertTrue(e.unsent)
        XCTAssertEqual(e.state, .prompted)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
    }

    /// Resends that give up after a "waiting" last resend (nothing went out) whose wait already ended still
    /// show the pairing error, with the second line used when there is no wait (not "Try again in 1 second").
    func testUnsentAutoReplyGiveUpAfterWaitingShowsPairingError() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let gaveUp = GaveUpLog()
        x.core.replyRetrySleep = { c.now += Int64($0) }
        x.core.onReplyGaveUp = { gaveUp.add($0, $1) }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(gaveUp.all.count, 1)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
        let until = c.now - 1
        x.core.startReplyRetry(n.id, last: .waiting(until))              // past the mark; the last resend was "waiting"
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(gaveUp.all.count, 2)
        XCTAssertEqual(gaveUp.all.last?.1, .result("failed"))
        XCTAssertEqual(gaveUp.all.last.flatMap { Core.pairAgainToast(.success($0.1), name: "Ndev", now: c.now) },
                       "Unable to pair with \"Ndev\".\nIt has not finished turning on notifications. Open PushArmor on it.")
    }

    /// Reply that the server answers with a wait past the new hour: the tap shows the pairing
    /// error; the resend task, which gives up at once, does not show it a second time.
    func testReplyTapWithWaitPastTheHourShowsPairingErrorOnce() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let gaveUp = GaveUpLog()
        x.core.replyRetrySleep = { c.now += Int64($0) }
        x.core.onReplyGaveUp = { gaveUp.add($0, $1) }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(gaveUp.all.count, 1)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
        w.script("POST", "/v1/pair/", 429, "{\"error\":\"rate limited\"}", retryAfter: "7200")
        let r = await x.core.tapReply(n.id)
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(r, .rateLimited(c.now + 7200))
        XCTAssertNotNil(r.flatMap { Core.pairAgainToast(.success($0), name: "Ndev", now: c.now) })   // the tap shows it
        XCTAssertEqual(gaveUp.all.count, 1)                                 // the resend task does not show it again
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
    }

    /// Reply while the resend task runs (here in its wait), answered with a server wait past the new hour:
    /// the tap shows the pairing error; the running task, which then gives up, does not show it a second time.
    func testReplyTapWhileResendsRunShowsPairingErrorOnce() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let gaveUp = GaveUpLog()
        x.core.replyRetrySleep = { c.now += Int64($0) }
        x.core.onReplyGaveUp = { gaveUp.add($0, $1) }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(gaveUp.all.count, 1)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
        let nid = n.id
        var e = try x.core.store.pairing(nid)!
        e.waitFrom = c.now                                                  // a new hour of resends
        try x.core.store.savePairing(e)
        let log = ReplyRetryLog()
        let taps = GaveUpLog()
        let fw: FakeWorker = self.w
        x.core.replyRetrySleep = { d in
            c.now += Int64(d)
            log.add(c.now)
            if log.at.count == 1 {                                          // the tap, during the task's first wait
                fw.script("POST", "/v1/pair/", 429, "{\"error\":\"rate limited\"}", retryAfter: "7200")
                if let r = await x.core.tapReply(nid) { taps.add(nid, r) }
            }
        }
        w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}")             // the task's first resend
        x.core.startReplyRetry(nid, last: .result("failed"))
        try await waitReplyRetryEnd(x)
        let nb = try x.core.store.pairing(nid)!.notBefore
        XCTAssertEqual(taps.all.count, 1)
        XCTAssertEqual(taps.all.first?.1, .rateLimited(nb))                 // the tap shows it
        XCTAssertEqual(gaveUp.all.count, 1)                                 // the running task does not show it again
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
    }

    /// Reply that fails while the resend task is ending (here as it gives up): the task does not
    /// end, so the reply is still resent.
    func testReplyTapWhileResendTaskEndsIsStillResent() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let gaveUp = GaveUpLog()
        let nid = n.id
        let fw: FakeWorker = self.w
        x.core.replyRetrySleep = { c.now += Int64($0) }
        x.core.onReplyGaveUp = { peer, r in
            gaveUp.add(peer, r)
            guard gaveUp.all.count == 1, var e = try? x.core.store.pairing(nid) else { return }
            // the tap, after the task's last check: a new hour of resends, and its send failed
            e.waitFrom = c.now
            try? x.core.store.savePairing(e)
            fw.lock.lock(); fw.scripted.removeAll(); fw.lock.unlock()
            fw.script("POST", "/v1/pair/", 200, "{\"r\":\"sent\"}")
            x.core.startReplyRetry(nid, last: .result("failed"), shown: true)
        }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(gaveUp.all.count, 1)
        let e = try x.core.store.pairing(nid)!
        XCTAssertFalse(e.unsent)                                            // the resend after the tap went out
        XCTAssertEqual(e.state, .replied)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
    }

    /// An automatic send that fails while the resend task is ending (here as it gives up): the
    /// task does not end, so the reply is still resent.
    func testAutoSendWhileResendTaskEndsIsStillResent() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let gaveUp = GaveUpLog()
        let nid = n.id
        let fw: FakeWorker = self.w
        x.core.replyRetrySleep = { c.now += Int64($0) }
        x.core.onReplyGaveUp = { peer, r in
            gaveUp.add(peer, r)
            guard gaveUp.all.count == 1, var e = try? x.core.store.pairing(nid) else { return }
            // the send, after the task's last check: a new hour of resends, and it failed
            e.waitFrom = c.now
            try? x.core.store.savePairing(e)
            fw.lock.lock(); fw.scripted.removeAll(); fw.lock.unlock()
            fw.script("POST", "/v1/pair/", 200, "{\"r\":\"sent\"}")
            x.core.startReplyRetry(nid, last: .result("failed"))
        }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        XCTAssertEqual(gaveUp.all.count, 1)
        let e = try x.core.store.pairing(nid)!
        XCTAssertFalse(e.unsent)                                            // the resend after the send went out
        XCTAssertEqual(e.state, .replied)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
    }

    /// The session ends (log out) while resends run: the task stops with no more sends and
    /// reports no give-up, so none shows after the next log in.
    func testResendsOfAnEndedSessionStopWithNoGiveUp() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        let c = clock!
        let gaveUp = GaveUpLog()
        let sleeps = GaveUpLog()
        let nid = n.id
        x.core.replyRetrySleep = { s in
            c.now += Int64(s)
            sleeps.add(nid, .result("slept"))
            if sleeps.all.count == 2 { x.core.stopReplyRetries() }
        }
        x.core.onReplyGaveUp = { gaveUp.add($0, $1) }
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        for _ in 0..<60 { w.script("POST", "/v1/pair/", 200, "{\"r\":\"failed\"}") }
        _ = await x.core.receive(commit, mode: .drain)
        try await waitReplyRetryEnd(x)
        try await Task.sleep(nanoseconds: 100_000_000)                     // a task that did not stop would run on
        XCTAssertEqual(sleeps.all.count, 2)
        XCTAssertTrue(gaveUp.all.isEmpty)
        XCTAssertTrue(try x.core.store.pairing(nid)!.unsent)
        w.lock.lock(); w.scripted.removeAll(); w.lock.unlock()
    }

    /// N committed, then X replied: plain waiting until 2 minutes pass with no answer, then the
    /// no-reply error, also after a reload. Automatic resends keep the window; Try again
    /// re-sends at once (no 60 s gate) and starts a new window.
    func testNoReplyErrorAfterTwoMinutes() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = try await n.core.startPair(x.id)
        _ = w.take(x.id)                                                // lost commit
        let px = try n.core.store.peer(x.id)!
        clock.now += PairDecide.noReplySeconds - 1
        XCTAssertFalse(n.core.noReply(try n.core.store.pairing(x.id)!, peer: px))
        await n.core.refresh(push: nil)                                 // automatic resend: same window
        XCTAssertEqual(w.take(x.id).count, 1)
        XCTAssertNil(try n.core.store.pairing(x.id)!.waitFrom)
        clock.now += 1
        XCTAssertTrue(n.core.noReply(try n.core.store.pairing(x.id)!, peer: px))
        let n2 = try Device(worker: w, clock: clock, name: "Ndev", path: n.path, keys: n.keys)
        XCTAssertTrue(n2.core.noReply(try n2.core.store.pairing(x.id)!, peer: px))   // rebuilt from storage
        var holds = px
        holds.getApprovesMe = true                                      // the earlier-pairing hint comes first
        XCTAssertFalse(n.core.noReply(try n.core.store.pairing(x.id)!, peer: holds))
        XCTAssertEqual(S.noReplyFrom("Xdev"), "No reply from \"Xdev\"")
        XCTAssertEqual(S.noReplyCheck, "Check that notifications are on for PushArmor on both devices, then try again")
        let greyed = await n.core.sendAgain(x.id)                       // 1 s after the last send
        XCTAssertNil(greyed)
        let v = await n.core.tryAgain(x.id)
        XCTAssertEqual(v, .sent)
        let commits = w.take(x.id)
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(try n.core.store.pairing(x.id)!.waitFrom, clock.now)
        XCTAssertFalse(n.core.noReply(try n.core.store.pairing(x.id)!, peer: px))
        // X replies on its own; the reply is lost
        _ = await x.core.receive(commits[0], mode: .nse)
        _ = w.take(n.id)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .replied)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.waitFrom, clock.now)
        let pn = try x.core.store.peer(n.id)!
        clock.now += PairDecide.noReplySeconds - 1
        await x.core.appOpen(push: nil)                                 // automatic resend: same window
        XCTAssertEqual(w.take(n.id).count, 1)
        XCTAssertFalse(x.core.noReply(try x.core.store.pairing(n.id)!, peer: pn))
        clock.now += 1
        XCTAssertTrue(x.core.noReply(try x.core.store.pairing(n.id)!, peer: pn))
        let r = await x.core.tryAgain(n.id)
        XCTAssertEqual(r, .sent)
        XCTAssertEqual(w.take(n.id).count, 1)
        XCTAssertFalse(x.core.noReply(try x.core.store.pairing(n.id)!, peer: pn))
    }

    func testPairRetryWaitsForNotBefore() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        w.script("POST", "/v1/pair/", 429, "{\"error\":\"rate limited\"}", retryAfter: "60")
        let r = try await n.core.startPair(x.id)
        XCTAssertEqual(r, .rateLimited(clock.now + 60))
        clock.now += 30
        let greyed = await n.core.sendAgain(x.id)        // greyed 60 s after the last send, whatever its result
        XCTAssertNil(greyed)
        clock.now += 31
        try n.core.store.db.exec("UPDATE pairing SET last_send_at = 0, not_before = ?", [.int(clock.now + 30)])
        let v10 = await n.core.sendAgain(x.id)
        XCTAssertEqual(v10, .waiting(clock.now + 30))
        clock.now += 30
        let v11 = await n.core.sendAgain(x.id)
        XCTAssertEqual(v11, .sent)
    }

    func testCapTwoConcurrentCommitsAtCapMinusOne() async throws {
        let x = try dev("Xdev"), a = try dev("Adev"), b = try dev("Bdev")
        await x.core.fetchPeers(force: true)
        await a.core.fetchPeers(force: true)
        await b.core.fetchPeers(force: true)
        try x.core.store.setSetting("pair_cap", (0 ..< 9).map { String(clock.now - Int64($0) * 60) }.joined(separator: ","))
        _ = try await a.core.startPair(x.id)
        _ = try await b.core.startPair(x.id)
        let ms = w.take(x.id)
        // two NSE processes on the same store file
        let x2 = Core(store: try Store(path: x.path), api: x.core.api, keys: x.keys, clock: { [clock] in clock!.now })
        async let r1 = x.core.receive(ms[0], mode: .nse)
        async let r2 = x2.receive(ms[1], mode: .nse)
        _ = await (r1, r2)
        let states = try x.core.store.pairings().map { $0.authorized }
        XCTAssertEqual(states.filter { $0 }.count, 1)
        XCTAssertEqual(states.filter { !$0 }.count, 1)
        XCTAssertEqual(try x.core.store.capTimestamps().count, 10)
    }

    func testCrossingLowerIdStaysN() async throws {
        let a = try dev("Adev"), b = try dev("Bdev")
        await a.core.fetchPeers(force: true)
        await b.core.fetchPeers(force: true)
        _ = try await a.core.startPair(b.id)
        _ = try await b.core.startPair(a.id)
        let low = a.id < b.id ? a : b, high = a.id < b.id ? b : a
        let toLow = await low.drainInbox(w)
        XCTAssertEqual(toLow.first?.banner?.body, S.pairCrossing(PeerLabel.label(try low.core.store.peer(high.id))))
        await high.drainInbox(w)                                   // wipes its N entry, replies as X
        XCTAssertEqual(try high.core.store.pairing(low.id)?.role, .x)
        await low.drainInbox(w)                                    // reply -> open
        await high.drainInbox(w)
        XCTAssertEqual(try low.core.store.pairing(high.id)?.role, .n)
        XCTAssertEqual(try low.core.store.pairing(high.id)?.state, .shown)
        XCTAssertEqual(try high.core.store.pairing(low.id)?.state, .shown)
        XCTAssertEqual(try low.core.store.peer(high.id)!.fingerprint, try high.core.store.peer(low.id)!.fingerprint)
        XCTAssertEqual(try high.core.store.capTimestamps().count, 0)    // tapped reply, not counted
    }

    // MARK: crossing commits: any timing of Pair taps ends at the compare-codes state

    /// Two listed devices, (lower id, higher id).
    private func crossingPair() async throws -> (low: Device, high: Device) {
        let a = try dev("Adev"), b = try dev("Bdev")
        await a.core.fetchPeers(force: true)
        await b.core.fetchPeers(force: true)
        if a.id < b.id { return (a, b) }
        return (b, a)
    }

    /// Deliver pushes both ways, `first` drains first, until both inboxes are empty.
    @discardableResult
    private func settle(_ first: Device, _ second: Device) async -> [ReceiveResult] {
        var out: [ReceiveResult] = []
        for _ in 0 ..< 20 {
            if (w.inbox[first.id.text] ?? []).isEmpty && (w.inbox[second.id.text] ?? []).isEmpty { break }
            let r1 = await first.drainInbox(w)
            out += r1
            let r2 = await second.drainInbox(w)
            out += r2
        }
        return out
    }

    /// Both sides at the compare-codes state: one N and one X, both shown, the same
    /// fingerprint, and no push dropped on the way.
    private func assertCompareCodes(_ a: Device, _ b: Device, _ results: [ReceiveResult]) throws {
        XCTAssertEqual(try a.core.store.pairing(b.id)?.state, .shown)
        XCTAssertEqual(try b.core.store.pairing(a.id)?.state, .shown)
        XCTAssertNotEqual(try a.core.store.pairing(b.id)?.role, try b.core.store.pairing(a.id)?.role)
        let fp = try a.core.store.peer(b.id)?.fingerprint
        XCTAssertNotNil(fp)
        XCTAssertEqual(fp, try b.core.store.peer(a.id)?.fingerprint)
        XCTAssertEqual(try a.core.store.peer(b.id)?.pairingId, try b.core.store.peer(a.id)?.pairingId)
        XCTAssertFalse(results.contains { $0.banner == Banner.dropped })
    }

    func testCrossingSimultaneousTapsBothDelivered() async throws {
        let (low, high) = try await crossingPair()
        _ = try await low.core.startPair(high.id)
        _ = try await high.core.startPair(low.id)
        // both commits delivered at once
        let toLow = w.take(low.id), toHigh = w.take(high.id)
        var rs: [ReceiveResult] = []
        for m in toLow {
            let r = await low.core.receive(m, mode: .nse)
            rs.append(r)
        }
        for m in toHigh {
            let r = await high.core.receive(m, mode: .nse)
            rs.append(r)
        }
        XCTAssertEqual(rs.first?.banner?.body, S.pairCrossing(PeerLabel.label(try low.core.store.peer(high.id))))
        XCTAssertEqual(w.inbox[high.id.text]?.count, 1)                 // the lower side's commit, re-sent
        XCTAssertEqual(try high.core.store.pairing(low.id)?.role, .x)
        let more = await settle(low, high)
        rs += more
        try assertCompareCodes(low, high, rs)
        // the re-sent commit got a second, identical reply: it re-presents the notice only
        XCTAssertEqual(more.filter { $0.banner?.body == S.pairReply }.count, 2)
        XCTAssertEqual(try low.core.store.pairing(high.id)?.role, .n)
    }

    func testCrossingLowerTapsThenHigherTapsBeforeTheCommitIsRead() async throws {
        let (low, high) = try await crossingPair()
        _ = try await low.core.startPair(high.id)
        _ = try await high.core.startPair(low.id)
        let rs = await settle(high, low)
        try assertCompareCodes(low, high, rs)
    }

    func testCrossingHigherTapsThenLowerTaps() async throws {
        let (low, high) = try await crossingPair()
        _ = try await high.core.startPair(low.id)
        _ = try await low.core.startPair(high.id)
        let rs = await settle(low, high)
        try assertCompareCodes(low, high, rs)
    }

    func testCrossingStaleRequestOnTheLowerSide() async throws {
        let (low, high) = try await crossingPair()
        _ = try await low.core.startPair(high.id)
        _ = w.take(high.id)                                             // the higher side never got it
        let old = try low.core.store.pairing(high.id)!
        clock.now += 5 * 3600
        _ = try await high.core.startPair(low.id)
        let rs = await settle(low, high)
        try assertCompareCodes(low, high, rs)
        // the old request was answered as it was: same r_N and c_N
        XCTAssertEqual(try low.core.store.pairing(high.id)?.r, old.r)
        XCTAssertEqual(try low.core.store.pairing(high.id)?.cN, old.cN)
        XCTAssertEqual(try high.core.store.pairing(low.id)?.cN, old.cN)
    }

    func testCrossingStaleRequestOnTheHigherSide() async throws {
        let (low, high) = try await crossingPair()
        _ = try await high.core.startPair(low.id)
        _ = w.take(low.id)                                              // the lower side never got it
        clock.now += 5 * 3600
        _ = try await low.core.startPair(high.id)
        let rs = await settle(high, low)
        try assertCompareCodes(low, high, rs)
        XCTAssertEqual(try low.core.store.pairing(high.id)?.role, .n)
    }

    func testCrossingSendAgainOnBothSides() async throws {
        let (low, high) = try await crossingPair()
        _ = try await low.core.startPair(high.id)
        _ = try await high.core.startPair(low.id)
        clock.now += 61
        let v1 = await low.core.sendAgain(high.id)
        XCTAssertEqual(v1, .sent)
        let v2 = await high.core.sendAgain(low.id)
        XCTAssertEqual(v2, .sent)
        let rs = await settle(low, high)
        try assertCompareCodes(low, high, rs)
        // Send again during the compare step re-sends the open on N; X re-presents it
        clock.now += 61
        let n = try low.core.store.pairing(high.id)?.role == .n ? low : high
        let x = n === low ? high : low
        let v3 = await n.core.sendAgain(x.id)
        XCTAssertEqual(v3, .sent)
        let rs2 = await settle(x, n)
        try assertCompareCodes(low, high, rs2)
    }

    func testCrossingLostCommitRecoveredByTheResend() async throws {
        let (low, high) = try await crossingPair()
        _ = try await low.core.startPair(high.id)
        _ = w.take(high.id)                                             // lost push
        _ = try await high.core.startPair(low.id)
        let rs = await settle(low, high)
        try assertCompareCodes(low, high, rs)
    }

    func testCrossingLostResendRecoveredBySendAgain() async throws {
        let (low, high) = try await crossingPair()
        _ = try await low.core.startPair(high.id)
        _ = w.take(high.id)                                             // lost push
        _ = try await high.core.startPair(low.id)
        await low.drainInbox(w)                                         // crossing: re-sends its commit
        XCTAssertEqual(w.take(high.id).count, 1)                        // lost too
        XCTAssertEqual(try high.core.store.pairing(low.id)?.state, .committed)
        clock.now += 61
        let v = await low.core.sendAgain(high.id)
        XCTAssertEqual(v, .sent)
        let rs = await settle(high, low)
        try assertCompareCodes(low, high, rs)
    }

    func testCrossingResendIsOneCommitWithStoredCNUnthrottledAndWaitsForNotBefore() async throws {
        let (low, high) = try await crossingPair()
        _ = try await low.core.startPair(high.id)
        _ = w.take(high.id)
        _ = try await high.core.startPair(low.id)
        let commit = w.take(low.id)
        XCTAssertEqual(commit.count, 1)
        let cN = try low.core.store.pairing(high.id)!.cN
        clock.now += 5
        let greyed = await low.core.sendAgain(high.id)                  // a tap is still throttled
        XCTAssertNil(greyed)
        let posts = w.count("POST", "/v1/pair/")
        let r = await low.core.receive(commit[0], mode: .nse)
        XCTAssertEqual(r.banner?.body, S.pairCrossing(PeerLabel.label(try low.core.store.peer(high.id))))
        XCTAssertEqual(w.count("POST", "/v1/pair/") - posts, 1)
        let resent = w.take(high.id)
        XCTAssertEqual(resent.count, 1)
        let parsed = try PairMessage.open(resent[0], me: high.id, key: high.keys.decryptor)
        guard case .commit(let c) = parsed.body else { return XCTFail() }
        XCTAssertEqual(c, cN)
        XCTAssertEqual(try low.core.store.pairing(high.id)?.lastSendAt, clock.now)
        // a server wait holds: nothing is posted before not_before
        try low.core.store.db.exec("UPDATE pairing SET not_before = ?", [.int(clock.now + 30)])
        let waitFrom = clock.now
        let posts2 = w.count("POST", "/v1/pair/")
        let r2 = await low.core.receive(commit[0], mode: .nse)
        XCTAssertEqual(r2.banner?.body, S.pairCrossing(PeerLabel.label(try low.core.store.peer(high.id))))
        XCTAssertEqual(w.count("POST", "/v1/pair/"), posts2)
        XCTAssertEqual(w.take(high.id).count, 0)
        XCTAssertEqual(try low.core.store.pairing(high.id)?.lastSendAt, waitFrom)
        clock.now += 30
        _ = await low.core.receive(commit[0], mode: .nse)
        XCTAssertEqual(w.count("POST", "/v1/pair/") - posts2, 1)
        XCTAssertEqual(w.take(high.id).count, 1)
    }

    func testRefreshAndAppOpenResendTheWaitingPairMessage() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = try await n.core.startPair(x.id)
        let cN = try n.core.store.pairing(x.id)!.cN
        _ = w.take(x.id)                                                // lost commit
        await n.core.refresh(push: nil)                                 // within 60 s of the last send: nothing
        XCTAssertEqual(w.inbox[x.id.text]?.count ?? 0, 0)
        clock.now += 61
        try n.core.store.db.exec("UPDATE pairing SET not_before = ?", [.int(clock.now + 30)])
        await n.core.refresh(push: nil)                                 // a server wait holds
        XCTAssertEqual(w.inbox[x.id.text]?.count ?? 0, 0)
        clock.now += 30
        await n.core.refresh(push: nil)                                 // N committed: the same commit
        let commits = w.take(x.id)
        XCTAssertEqual(commits.count, 1)
        let parsed = try PairMessage.open(commits[0], me: x.id, key: x.keys.decryptor)
        guard case .commit(let c) = parsed.body else { return XCTFail() }
        XCTAssertEqual(c, cN)
        _ = await x.core.receive(commits[0], mode: .nse)                // X replies
        _ = w.take(n.id)                                                // lost reply
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .replied)
        clock.now += 61
        await x.core.appOpen(push: nil)                                 // X replied: the same reply
        let replies = w.take(n.id)
        XCTAssertEqual(replies.count, 1)
        _ = await n.core.receive(replies[0], mode: .nse)                // N shown, sends the open
        _ = w.take(x.id)                                                // lost open
        clock.now += 61
        await n.core.appOpen(push: nil)                                 // N shown: the same open
        let opened = await x.drainInbox(w)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .shown)
        let fp = try x.core.store.peer(n.id)!.fingerprint
        XCTAssertNotNil(fp)
        XCTAssertEqual(fp, try n.core.store.peer(x.id)!.fingerprint)
        XCTAssertEqual(opened.first?.banner?.body, S.pairOpen(fp!))
        // a repeated open on X at compare codes re-presents the notice: no "could not read"
        clock.now += 61
        await n.core.refresh(push: nil)
        let again = await x.drainInbox(w)
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(again.first?.banner?.body, S.pairOpen(fp!))
        XCTAssertFalse(try x.core.store.history().contains { $0.event == .couldNotRead })
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .shown)
        // X's approve verified on N: the open is not sent again
        var p = try n.core.store.peer(x.id)!
        p.approveVerified = true
        try n.core.store.savePeer(p)
        clock.now += 61
        await n.core.refresh(push: nil)
        XCTAssertEqual(w.inbox[x.id.text]?.count ?? 0, 0)
    }

    func testAppOpenDoesNotSendForAPromptedReply() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        // cap used up on X: the commit is prompted and waits for the [Reply] tap
        try x.core.store.setSetting("pair_cap", (0 ..< 10).map { String(clock.now - Int64($0) * 60) }.joined(separator: ","))
        _ = try await n.core.startPair(x.id)
        await x.drainInbox(w)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .prompted)
        clock.now += 61
        await x.core.appOpen(push: nil)
        XCTAssertEqual(w.inbox[n.id.text]?.count ?? 0, 0)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .prompted)
    }

    func testRule3dHalfStateNoticeAndCancelPairing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        // a commit from a pinned, fully paired id: plain drop, nothing changes
        let lastN = try x.core.store.peer(n.id)!.lastN
        try n.core.store.dropPin(x.id)                                     // N lost its half, pairs again
        try n.core.store.db.exec("UPDATE peers SET state = 'unruled'")
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        let r = await x.core.receive(commit, mode: .nse)
        XCTAssertEqual(r.banner, .dropped)
        XCTAssertNil(try x.core.store.pairing(n.id))
        XCTAssertEqual(try x.core.store.peer(n.id)!.lastN, lastN)
        XCTAssertEqual(try x.core.store.capTimestamps().count, 1)          // only the first pairing's reply
        // X sees approves_me false in a GET fetched after the approve verified: half state
        w.rows[n.id.text]!.allow = [:]
        clock.now += 10
        await x.core.fetchPeers(force: true)
        XCTAssertTrue(try x.core.store.peer(n.id)!.notPairedOnPeer)
        let r2 = await x.core.receive(commit, mode: .nse)
        XCTAssertEqual(r2.banner?.body, S.pairAgain("Ndev"))
        XCTAssertEqual(r2.banner?.category, .notice)
        // Cancel pairing: entry, pin, pairing id, counter and window gone, then a fresh pairing
        await x.core.cancelPairing(n.id)
        let p = try x.core.store.peer(n.id)!
        XCTAssertFalse(p.pinned)
        XCTAssertEqual(p.lastN, 0)
        XCTAssertNil(try x.core.store.replay(n.id))
        XCTAssertFalse(try x.core.store.allowSet().contains(n.id.text))   // withdrawn by the reconcile
        XCTAssertNil(w.rows[x.id.text]!.allow[n.id.text])
        let r3 = await x.core.receive(commit, mode: .nse)
        XCTAssertEqual(r3.banner?.body, Core.pairRequestText(try x.core.store.peer(n.id), from: n.id).body)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.role, .x)
    }

    func testPairAgainNoticeText() {
        XCTAssertEqual(S.pairAgain("Ndev"), "\"Ndev\" wants to pair again.")
    }

    func testPairAgainOnHalfStateStartsFreshPairing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        try n.core.store.dropPin(x.id)                                     // N lost its half, pairs again
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        w.rows[n.id.text]!.allow = [:]
        clock.now += 10
        await x.core.fetchPeers(force: true)
        let r = await x.core.receive(commit, mode: .nse)
        XCTAssertEqual(r.banner?.body, S.pairAgain("Ndev"))
        let before = try x.core.store.peer(n.id)!
        XCTAssertTrue(x.core.offersPairAgain(before))                     // the row shows Reject and Pair
        XCTAssertEqual(Core.pairAgainStatus(before), "Wants to pair again")
        let oldPid = before.pairingId
        // one tap: Cancel pairing (awaited, allow withdrawn), then Pair
        let v = try await x.core.pairAgain(n.id)
        XCTAssertEqual(v, .sent)
        let p = try x.core.store.peer(n.id)!
        XCTAssertFalse(p.pinned)
        XCTAssertNil(p.pairingId)
        XCTAssertEqual(p.lastN, 0)
        XCTAssertNil(p.note)
        XCTAssertNil(try x.core.store.replay(n.id))
        XCTAssertNil(w.rows[x.id.text]!.allow[n.id.text])
        XCTAssertFalse(x.core.offersPairAgain(p))
        XCTAssertEqual(try x.core.store.pairing(n.id)?.role, .n)          // new pairing started
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .committed)
        // both sides hold a committed entry: the existing crossing rule settles it
        await n.drainInbox(w)
        if n.id < x.id {
            clock.now += 61                                                // lower id waits; N taps Send again
            _ = await n.core.sendAgain(x.id)
            await x.drainInbox(w)                                          // X wipes its entry, replies
            await n.drainInbox(w)
            await x.drainInbox(w)
        } else {
            await x.drainInbox(w)                                          // N replied: X sends the open
            await n.drainInbox(w)
        }
        XCTAssertEqual(try x.core.store.pairing(n.id)?.state, .shown)
        XCTAssertEqual(try n.core.store.pairing(x.id)?.state, .shown)
        let fp = try x.core.store.peer(n.id)!.fingerprint
        XCTAssertNotNil(fp)
        XCTAssertEqual(fp, try n.core.store.peer(x.id)!.fingerprint)
        XCTAssertNotEqual(try x.core.store.peer(n.id)!.pairingId, oldPid)
    }

    /// X on a half-state row: N re-paired and X got the commit with Pair again offered.
    private func halfStateRow() async throws -> (n: Device, x: Device) {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        try n.core.store.dropPin(x.id)
        _ = try await n.core.startPair(x.id)
        let commit = w.take(x.id)[0]
        w.rows[n.id.text]!.allow = [:]
        clock.now += 10
        await x.core.fetchPeers(force: true)
        _ = await x.core.receive(commit, mode: .nse)
        XCTAssertTrue(x.core.offersPairAgain(try x.core.store.peer(n.id)!))
        return (n, x)
    }

    func testPairAgainSecondTapChangesNothing() async throws {
        let (n, x) = try await halfStateRow()
        let v = try await x.core.pairAgain(n.id)
        XCTAssertEqual(v, .sent)
        let entry = try x.core.store.pairing(n.id)
        XCTAssertNotNil(entry)
        XCTAssertFalse(w.take(n.id).isEmpty)                             // the commit went out
        do {
            _ = try await x.core.pairAgain(n.id)
            XCTFail("second Pair again must not run")
        } catch let e as Core.PairStartError {
            XCTAssertEqual(e, .notOffered)
        }
        XCTAssertEqual(try x.core.store.pairing(n.id), entry)             // the sent commit is kept
        XCTAssertTrue(w.take(n.id).isEmpty)
        XCTAssertNil(Core.pairAgainToast(.failure(Core.PairStartError.notOffered), name: "Laptop"))
    }

    func testPairAgainRefusedKeepsRow() async throws {
        let (n, x) = try await halfStateRow()
        try x.core.store.db.exec("UPDATE peers SET list_enc_pub = NULL WHERE id = ?", [.text(n.id.text)])
        let before = try x.core.store.peer(n.id)!
        do {
            _ = try await x.core.pairAgain(n.id)
            XCTFail("Pair again must refuse an unlisted peer")
        } catch let e as Core.PairStartError {
            XCTAssertEqual(e, .notListed)
            XCTAssertEqual(Core.pairAgainToast(.failure(e), name: "Laptop"), S.cannotPairYet("Laptop"))
        }
        let after = try x.core.store.peer(n.id)!
        XCTAssertEqual(after.pinned, before.pinned)                       // nothing dropped
        XCTAssertTrue(x.core.offersPairAgain(after))
    }

    func testPairAgainToastText() {
        func t(_ r: Result<PairSendResult, Error>) -> String? { Core.pairAgainToast(r, name: "Laptop") }
        XCTAssertNil(t(.success(.sent)))
        XCTAssertEqual(Core.pairAgainToast(.success(.rateLimited(1_000_090)), name: "Laptop", now: 1_000_000),
                       "Unable to pair with \"Laptop\".\nToo many tries. Try again in 2 minutes.")
        XCTAssertEqual(t(.success(.network)),
                       "Unable to pair with \"Laptop\".\nThe relay server could not be reached. Check your internet connection and try again.")
        XCTAssertEqual(t(.success(.error(500))), "Unable to pair with \"Laptop\".\nThe relay server is not working right now. Try again later.")
        XCTAssertEqual(t(.success(.error(426))), "Unable to pair with \"Laptop\".\nThis version of PushArmor is too old. Update PushArmor to continue.")
        XCTAssertEqual(t(.success(.result("gone"))), "Unable to pair with \"Laptop\".\nTry again.")
        XCTAssertEqual(t(.success(.result("failed:net"))),
                       "Unable to pair with \"Laptop\".\nIts push service did not accept the message. Try again later.")
        XCTAssertEqual(t(.success(.result("failed"))),
                       "Unable to pair with \"Laptop\".\nIt has not finished turning on notifications. Open PushArmor on it.")
        XCTAssertEqual(t(.failure(Core.CoreError.notPinned)), "Unable to pair with \"Laptop\".\nTry again.")
        // each refusal says why and what to do
        XCTAssertNil(t(.failure(Core.PairStartError.notOffered)))
        XCTAssertEqual(t(.failure(Core.PairStartError.pinned)), "Already paired with \"Laptop\".")
        XCTAssertEqual(t(.failure(Core.PairStartError.openEntry)), "Pairing with \"Laptop\" is already in progress.")
        XCTAssertEqual(t(.failure(Core.PairStartError.notListed)),
                       "\"Laptop\" can't pair right now. Open PushArmor on that device, then try again.")
        XCTAssertEqual(t(.failure(Core.PairStartError.tooManyOpen)),
                       "Too many pairings are in progress. Finish or cancel one, then try again.")
    }

    func testFailedCallShowsAToast() {
        func reply(_ status: Int, _ body: String) -> APIOutcome { .reply(APIReply(status: status, body: Data(body.utf8))) }
        let rm = ErrorCopy.Action.remove("Laptop")
        XCTAssertNil(Core.failText(reply(200, "{}"), rm))
        XCTAssertEqual(Core.failText(APIOutcome.network, rm),
                       "Unable to remove \"Laptop\".\nThe relay server could not be reached. Check your internet connection and try again.")
        XCTAssertEqual(Core.failText(reply(500, "{\"error\":\"x\"}"), rm),
                       "Unable to remove \"Laptop\".\nThe relay server is not working right now. Try again later.")
        XCTAssertEqual(Core.failText(reply(401, "{\"error\":\"clock skew\"}"), rm),
                       "Unable to remove \"Laptop\".\nThis device's clock is off by more than 5 minutes. Fix the clock and try again.")
        XCTAssertEqual(Core.failText(nil as APIOutcome?, rm), "Unable to remove \"Laptop\".\nTry again.")   // threw before any reply
        XCTAssertNil(Core.failText(ApproveOutcome.denied, .confirm("Laptop")))
        XCTAssertNil(Core.failText(ApproveOutcome.result("gone"), .confirm("Laptop")))
        XCTAssertEqual(Core.failText(ApproveOutcome.network, .confirm("Laptop")),
                       "Unable to confirm \"Laptop\".\nThe relay server could not be reached. Check your internet connection and try again.")
        XCTAssertEqual(Core.failText(ApproveOutcome.error(500), .reject("Laptop")),
                       "Unable to reject \"Laptop\".\nThe relay server is not working right now. Try again later.")
        XCTAssertEqual(Core.failText(ApproveOutcome.error(0), .reject("Laptop")), "Unable to reject \"Laptop\".\nTry again.")
        XCTAssertEqual(Core.failText(nil as ApproveOutcome?, .confirm("Laptop")), "Unable to confirm \"Laptop\".\nTry again.")
        // too many tries says how long to wait
        XCTAssertEqual(Core.failText(ApproveOutcome.rateLimited(1_000_090), .confirm("Laptop"), now: 1_000_000),
                       "Unable to confirm \"Laptop\".\nToo many tries. Try again in 2 minutes.")
        XCTAssertEqual(Core.failText(ApproveOutcome.rateLimited(1_000_030), .reject("Laptop"), now: 1_000_000),
                       "Unable to reject \"Laptop\".\nToo many tries. Try again in 30 seconds.")
    }

    func testWaitingRowGets3dNoticeOnCommitFromX() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairToShown(n, x)
        let ap = await n.core.approve(x.id)                             // N waits for X
        XCTAssertEqual(ap, .stored)
        // X lost its state and pairs again from scratch as N
        try x.core.store.dropPin(n.id)
        _ = try await x.core.startPair(n.id)
        let r = await n.drainInbox(w)
        XCTAssertEqual(r.first?.banner?.body, S.pairAgain(PeerLabel.label(try n.core.store.peer(x.id))))   // no name yet
    }

    func testTimeoutWhileLoggedOutKeepsWaitingThenCompletesAfterLogin() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairToShown(n, x)
        let v12 = await n.core.approve(x.id)
        XCTAssertEqual(v12, .stored)
        let v13 = await x.core.approve(n.id)
        XCTAssertEqual(v13, .completed)
        _ = w.take(n.id)                                                // lost approve push
        _ = try await n.core.logout()
        clock.now += 14 * 86400 + 1
        await n.core.checkTimeouts()
        XCTAssertNotNil(try n.core.store.pairing(x.id))                 // stays Waiting
        XCTAssertTrue(try n.core.store.peer(x.id)!.pinned)
        _ = try await n.core.login(ticket: "t", push: nil)
        XCTAssertTrue(try n.core.store.peer(x.id)!.approveVerified)
        XCTAssertNil(try n.core.store.pairing(x.id))
        await n.core.checkTimeouts()
        XCTAssertTrue(try n.core.store.peer(x.id)!.pinned)
    }

    func testPairingStartedAheadOfTheClockStillTimesOutAfter14Days() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairToShown(n, x)
        var e = try XCTUnwrap(try n.core.store.pairing(x.id))
        e.startedAt = clock.now + 365 * 86400
        try n.core.store.savePairing(e)
        let t0 = clock.now
        await n.core.checkTimeouts()
        XCTAssertEqual(try n.core.store.pairing(x.id)?.startedAt, t0)   // stamped now, still pending
        clock.now += 14 * 86400
        await n.core.checkTimeouts()
        XCTAssertNil(try n.core.store.pairing(x.id))
        XCTAssertFalse(try n.core.store.peer(x.id)!.pinned)
    }

    /// a pairing started again while the timeout check waits on a reply is not dropped by
    /// that check.
    func testTimeoutCheckSparesPairingStartedDuringResend() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        try await pairToShown(n, x)
        clock.now += 60
        try await pairToShown(n, o)
        let v = await n.core.approve(x.id)                              // waits for X: resent at timeout
        XCTAssertEqual(v, .stored)
        _ = w.take(x.id)
        clock.now += 14 * 86400 + 1
        let fresh = Data(repeating: 7, count: 32)
        let store = n.core.store, now = clock.now, oid = o.id.text
        w.onRequest = { method, path in
            guard method == "POST", path.hasPrefix("/v1/approve/") else { return }
            // a new pairing with O starts while the approve to X is in flight
            try? store.db.exec("UPDATE pairing SET r = ?, started_at = ? WHERE peer_id = ?", [.blob(fresh), .int(now), .text(oid)])
        }
        await n.core.checkTimeouts()
        w.onRequest = nil
        let eo = try XCTUnwrap(try n.core.store.pairing(o.id))
        XCTAssertEqual(eo.r, fresh)
        XCTAssertEqual(eo.startedAt, now)
        XCTAssertTrue(try n.core.store.peer(o.id)!.pinned)
    }

    func testTimeoutFoundWhileLoggedOutDropsLocallyAndWithdraws() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = try await n.core.startPair(x.id)
        await x.drainInbox(w)
        await n.drainInbox(w)
        await x.drainInbox(w)                                           // both shown, X approves nothing
        // N's allow set holds X (an approve was being prepared), then N logs out
        try n.core.store.allowAdd([x.id.text])
        w.rows[n.id.text]!.allow[x.id.text] = true
        w.rows[n.id.text]!.loggedOut = true
        try n.core.store.setMe("logged_out", .int(1))
        clock.now += 14 * 86400 + 1
        let callsBefore = w.calls.count
        await n.core.checkTimeouts()
        XCTAssertFalse(try n.core.store.peer(x.id)!.pinned)
        XCTAssertEqual(try n.core.store.peer(x.id)!.note, PairNote.timedOut.rawValue)
        // nothing sent except through the reconcile: one withdraw, accepted while logged out
        XCTAssertEqual(w.calls.count - callsBefore, 1)
        XCTAssertNil(w.rows[n.id.text]!.allow[x.id.text])
        let out = try await n.core.login(ticket: "t", push: nil)
        XCTAssertEqual(out.reply?.status, 200)
    }

    func testPeerWithdrawsAfterPairingShowsNotPairedJustCompletedStaysPaired() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        // an older GET (fetched before the verify) showing approves_me false never counts
        var p = try n.core.store.peer(x.id)!
        p.getApprovesMe = false
        p.getAt = p.approveVerifiedAt! - 1
        try n.core.store.savePeer(p)
        XCTAssertFalse(try n.core.store.peer(x.id)!.notPairedOnPeer)
        XCTAssertTrue(try n.core.store.peer(x.id)!.inAll)
        // X withdraws: a later GET shows approves_me false
        w.rows[x.id.text]!.allow = [:]
        clock.now += 5
        await n.core.fetchPeers(force: true)
        XCTAssertTrue(try n.core.store.peer(x.id)!.notPairedOnPeer)
        XCTAssertFalse(try n.core.store.peer(x.id)!.inAll)
        XCTAssertTrue(n.core.offersCancel(try n.core.store.peer(x.id)!))
        XCTAssertFalse(n.core.offersPairAgain(try n.core.store.peer(x.id)!))   // withdrawn only: Cancel pairing request
    }

    /// An approve whose name entry does not verify fails the pairing: no pin, no paired device
    /// without a name, and the row says why.
    func testApproveWithUnreadableNameFailsThePairing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await Scenario.pairToShown(w, n, x)
        try x.core.store.setMe("name", .text("a\"b"))   // a name no receiver accepts
        let v2 = await x.core.approve(n.id)
        XCTAssertEqual(v2, .stored)
        let v3 = await n.core.approve(x.id)
        XCTAssertNotEqual(v3, .completed)
        let p = try n.core.store.peer(x.id)!
        XCTAssertFalse(p.pinned)
        XCTAssertFalse(p.approveVerified)
        XCTAssertNil(p.name)
        XCTAssertEqual(p.state, .unruled)
        XCTAssertEqual(p.note, PairNote.nameUnreadable.rawValue)
        XCTAssertNil(try n.core.store.pairing(x.id))
        XCTAssertEqual(S.nameUnreadable("firefox"),
                       "Unable to pair with Firefox device\nIts name could not be read. Try pairing again")
    }

    /// A paired device that rejected this one: Waiting to pair with Reject and Pair; Reject moves
    /// it to Rejected devices.
    func testPeerThatRejectedThisDeviceOffersRejectAndPair() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        w.rows[x.id.text]!.allow = [:]
        w.rows[x.id.text]!.deny = [n.id.text: true]
        clock.now += 5
        await n.core.fetchPeers(force: true)
        let p = try n.core.store.peer(x.id)!
        XCTAssertTrue(p.declinedByPeer)
        XCTAssertTrue(n.core.offersPairAgain(p))
        XCTAssertEqual(Core.pairAgainStatus(p), "Rejected this device")
        _ = await n.core.deny(x.id)
        XCTAssertEqual(DeviceList.rejected(try n.core.store.peers()).map { $0.id.text }, [x.id.text])
    }

    func testDifferentCNAbortsVisiblyAndWrongPairingIdCouldNotRead() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = try await n.core.startPair(x.id)
        await x.drainInbox(w)
        _ = w.take(n.id)
        let oldCN = try x.core.store.pairing(n.id)?.cN
        // N restarts the pairing (new r_N): a different c_N aborts X's entry, and the new
        // commit is taken as a new pairing request, not dropped
        try n.core.store.deletePairing(x.id)
        _ = try await n.core.startPair(x.id)
        let r = await x.drainInbox(w)
        XCTAssertEqual(r.first?.banner?.body, Core.pairRequestText(try x.core.store.peer(n.id), from: n.id).body)
        let e = try XCTUnwrap(try x.core.store.pairing(n.id))
        XCTAssertEqual(e.role, .x)
        XCTAssertNotEqual(e.cN, oldCN)
        XCTAssertNil(try x.core.store.peer(n.id)!.note)
    }

    /// an abort while X shows the fingerprint drops the pin X made, and N's next pairing
    /// reaches X and ends X's earlier Reject.
    func testAbortInShownDropsPinKeepsRulingAndNextPairingWorks() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await Scenario.pairToShown(w, n, x)
        XCTAssertTrue(try x.core.store.peer(n.id)!.pinned)
        try x.core.store.db.exec("UPDATE peers SET state = 'denied' WHERE id = ?", [.text(n.id.text)])
        // N taps Cancel pairing request, then Pair, before X approved: a different c_N aborts
        // X's entry, and X takes the new commit instead of dropping it
        await n.core.cancelPairing(x.id)
        _ = w.take(x.id)
        _ = try await n.core.startPair(x.id)
        let r = await x.drainInbox(w)
        let p = try x.core.store.peer(n.id)!
        XCTAssertFalse(p.pinned)
        XCTAssertNil(p.fingerprint)
        XCTAssertNil(try x.core.store.replay(n.id))
        XCTAssertEqual(p.state, .unruled)
        XCTAssertEqual(r.first?.banner?.body, Core.pairRequestText(try x.core.store.peer(n.id), from: n.id).body)
        XCTAssertEqual(try x.core.store.pairing(n.id)?.role, .x)
    }

    func testWrongPairingIdIsCouldNotRead() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        try x.core.store.db.exec("UPDATE peers SET pairing_id = ? WHERE id = ?", [.blob(Data(count: 8)), .text(n.id.text)])
        try x.core.store.db.exec("UPDATE replay SET pairing_id = ? WHERE peer_id = ?", [.blob(Data(count: 8)), .text(n.id.text)])
        _ = try await n.core.send("x", as: .text, to: [x.id], allCount: 1)
        let r = await x.drainInbox(w)
        XCTAssertEqual(r.first?.banner, .dropped)
        XCTAssertEqual(try x.core.store.history().first?.event, .couldNotRead)
    }

    func testSelfRemovalWipeLeavesNoRows() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        try await pairFully(n, x)
        await o.core.fetchPeers(force: true)
        _ = try await o.core.startPair(x.id)
        await x.drainInbox(w)                                             // x holds an open entry and a cap stamp
        _ = try await n.core.send("keep me", as: .text, to: [x.id], allCount: 1)
        await x.drainInbox(w)
        _ = try await n.core.removePeer(x.id)
        let r = await x.drainInbox(w)
        XCTAssertEqual(r.last?.banner?.body, S.thisDeviceRemoved)
        let s = x.core.store
        XCTAssertTrue(try s.me().removed)
        XCTAssertEqual(try s.pairings().count, 0)
        XCTAssertEqual(try s.capTimestamps().count, 0)
        XCTAssertEqual(try s.db.query("SELECT * FROM replay").count, 0)
        XCTAssertEqual(try s.peers().filter { $0.lastN != 0 || $0.pinned }.count, 0)
        XCTAssertTrue(try s.history().contains { $0.content == "keep me" })   // history kept
        // n dropped x's pin, keeps the row as removed
        XCTAssertEqual(try n.core.store.peer(x.id)?.state, .removed)
    }

    /// a remove(B) the peer missed live arrives in GET /v1/peers "removed".
    /// o is the receiver, n removes x. Returns the sealed remove message n sent for o.
    func pairAnyNames(_ n: Device, _ x: Device) async throws {
        try await pairToShown(n, x)
        let v2 = await x.core.approve(n.id)
        XCTAssertEqual(v2, .stored)
        let v3 = await n.core.approve(x.id)
        XCTAssertEqual(v3, .completed)
        await x.drainInbox(w)
        XCTAssertTrue(try n.core.store.peer(x.id)!.approveVerified)
        XCTAssertTrue(try x.core.store.peer(n.id)!.approveVerified)
    }

    func removedSetup(_ n: Device, _ x: Device, _ o: Device) async throws -> String {
        try await pairAnyNames(n, o)
        try await pairAnyNames(o, x)
        _ = w.take(o.id)
        _ = try await n.core.removePeer(x.id)
        return try XCTUnwrap(w.take(o.id).last)
    }

    func testFetchedRemoveAppliesAndLaterLivePushIsDuplicate() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        let m = try await removedSetup(n, x, o)
        let before = try o.core.store.history().count
        w.removed[o.id.text] = [x.id.text: m]
        clock.now += 100
        await o.core.fetchPeers(force: true)
        let px = try o.core.store.peer(x.id)
        XCTAssertEqual(px?.state, .removed)
        XCTAssertEqual(px?.pinned, false)
        XCTAssertEqual(px?.missing, false)
        XCTAssertEqual(try o.core.store.history().count, before)
        // the live push arriving later is a duplicate no-op
        let r = await o.core.receive(m, mode: .drain)
        XCTAssertFalse(r.committed)
        XCTAssertEqual(try o.core.store.history().count, before)
        XCTAssertEqual(try o.core.store.peer(x.id)?.state, .removed)
    }

    func testFetchedRemoveAfterLivePushIsSilentNoOp() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        let m = try await removedSetup(n, x, o)
        _ = await o.core.receive(m, mode: .drain)
        XCTAssertEqual(try o.core.store.peer(x.id)?.state, .removed)
        let before = try o.core.store.history().count
        w.removed[o.id.text] = [x.id.text: m]
        clock.now += 100
        await o.core.fetchPeers(force: true)
        XCTAssertEqual(try o.core.store.peer(x.id)?.state, .removed)
        XCTAssertEqual(try o.core.store.history().count, before)
    }

    func testFetchedRemoveTamperedIsIgnoredAndPeerGoesMissing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        let m = try await removedSetup(n, x, o)
        let before = try o.core.store.history().count
        var chars = Array(m)
        let i = chars.count / 2
        chars[i] = chars[i] == "A" ? "B" : "A"
        w.removed[o.id.text] = [x.id.text: String(chars)]
        clock.now += 100
        await o.core.fetchPeers(force: true)
        let px = try o.core.store.peer(x.id)
        XCTAssertEqual(px?.state, .approved)
        XCTAssertEqual(px?.missing, true)
        XCTAssertEqual(try o.core.store.history().count, before)
    }

    func testFetchedRemoveUnknownSignerIsIgnoredAndPeerGoesMissing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev"), z = try dev("Zdev")
        _ = try await removedSetup(n, x, o)
        try z.core.store.pin(o.id, signPub: o.keys.signer.publicKey, encPub: o.keys.decryptor.publicKey,
                             pairingId: Data(count: 8), fingerprint: "AAAA")
        let forged = try z.core.buildMessage(to: o.id) { _ in .remove(x.id.text) }
        let before = try o.core.store.history().count
        w.removed[o.id.text] = [x.id.text: forged]
        clock.now += 100
        await o.core.fetchPeers(force: true)
        let px = try o.core.store.peer(x.id)
        XCTAssertEqual(px?.state, .approved)
        XCTAssertEqual(px?.missing, true)
        XCTAssertEqual(try o.core.store.history().count, before)
    }

    /// only the first 8 "removed" entries (the Worker's limit) are opened; the rest are ignored.
    func testFetchedRemovesPastTheWorkerLimitAreIgnored() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), o = try dev("Odev")
        let m = try await removedSetup(n, x, o)
        // keys starting with "!" sort before any id, so x's entry comes 9th
        var rm: [String: String] = [x.id.text: m]
        for i in 0 ..< 8 { rm["!\(i)"] = "AAAA" }
        w.removed[o.id.text] = rm
        clock.now += 100
        await o.core.fetchPeers(force: true)
        XCTAssertEqual(try o.core.store.peer(x.id)?.state, .approved)
        XCTAssertEqual(try o.core.store.peer(x.id)?.missing, true)
        // as the 8th entry it applies
        rm.removeValue(forKey: "!7")
        w.removed[o.id.text] = rm
        clock.now += 100
        await o.core.fetchPeers(force: true)
        XCTAssertEqual(try o.core.store.peer(x.id)?.state, .removed)
    }

    func testLogoutNoticeEventsAndOrdering() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        _ = try await n.core.logout()
        let r = await x.drainInbox(w)
        XCTAssertEqual(r.first?.banner?.body, S.loggedOutNotice("Ndev"))
        XCTAssertEqual(r.first?.banner?.category, .notice)
        XCTAssertTrue(try x.core.store.peer(n.id)!.loggedOut)
        XCTAssertNil(try x.core.store.history().first)                     // device status is a notice, never a History row
        XCTAssertEqual(r.first?.banner?.tap, .peers(n.id.text))
        XCTAssertFalse(try x.core.store.peer(n.id)!.inAll)
    }

    func testUnknownSenderSetsFetchDueAndEventsMerge() async throws {
        let x = try dev("Xdev"), o = try dev("Odev")
        await o.core.fetchPeers(force: true)
        // forge: o pins x locally only, so x does not know o
        try o.core.store.pin(x.id, signPub: x.keys.signer.publicKey, encPub: x.keys.decryptor.publicKey,
                             pairingId: Data(count: 8), fingerprint: "AAAA")
        let m = try o.core.buildMessage(to: x.id) { _ in .text("hi") }
        let m2 = try o.core.buildMessage(to: x.id) { _ in .text("hi") }
        clock.now += 100
        let r = await x.core.receive(m, mode: .nse)
        XCTAssertEqual(r.banner, .dropped)
        _ = await x.core.receive(m2, mode: .nse)
        let h = try x.core.store.history()
        XCTAssertEqual(h.count, 1)
        XCTAssertEqual(h[0].count, 2)
        XCTAssertNil(h[0].peerId)                                         // "Unknown sender"
        XCTAssertFalse(h[0].read == false)                               // events never unread
        // the NSE ran one fetch inside the coalescing window rules
        XCTAssertTrue(try x.core.store.me().fetchDue || w.count("GET", "/v1/peers") >= 1)
    }

    func testRenameRefusesDoubleQuote() async throws {
        let n = try dev("Ndev")
        do {
            _ = try await n.core.rename("Bad \"name\"")
            XCTFail("a name with a double quote was accepted")
        } catch Core.CoreError.refused(let what) {
            XCTAssertEqual(what, "name")
        }
        XCTAssertEqual(try n.core.store.me().name, "Ndev")
    }

    func testDBMigrationIdempotent() throws {
        let path = NSTemporaryDirectory() + "pa-mig-\(UUID().uuidString).sqlite"
        _ = try Store(path: path)
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        XCTAssertEqual(try s.db.one("PRAGMA journal_mode")?.text("journal_mode"), "wal")
        XCTAssertNil(try s.me().id)
    }

    /// a version 1 file with a pairing row opens at version 2; the row keeps its fields and has no wait_from.
    func testDBMigration1To2KeepsPairings() throws {
        let path = NSTemporaryDirectory() + "pa-mig1-\(UUID().uuidString).sqlite"
        let id = PeerId(raw: Data((0 ..< 30).map { UInt8($0) }))!
        do {
            // DB(path:) migrates to the latest version: undo migrations 6, 4, 3 and 2 to get a version 1 file (8 already undid 5)
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("ALTER TABLE history DROP COLUMN del_accepted")
            try db.exec("ALTER TABLE history DROP COLUMN del_requested")
            try db.exec("ALTER TABLE history DROP COLUMN msg_id")
            try db.exec("ALTER TABLE pairing DROP COLUMN wait_from")
            try db.exec("DROP TABLE files")
            try db.exec("PRAGMA user_version = 1")
            try db.exec("INSERT INTO pairing (peer_id, role, state, started_at, last_send_at) VALUES (?, 'N', 'committed', 1000, 1010)", [.text(id.text)])
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        let e = try XCTUnwrap(try s.pairing(id))
        XCTAssertEqual(e.startedAt, 1000)
        XCTAssertEqual(e.lastSendAt, 1010)
        XCTAssertNil(e.waitFrom)
    }

    /// a version 3 file with History rows opens at version 5; the rows keep their fields and
    /// have no pending delete.
    func testDBMigration3To4KeepsHistory() throws {
        let path = NSTemporaryDirectory() + "pa-mig3-\(UUID().uuidString).sqlite"
        let id = PeerId(raw: Data((0 ..< 30).map { UInt8($0) }))!
        do {
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("ALTER TABLE history DROP COLUMN del_accepted")
            try db.exec("ALTER TABLE history DROP COLUMN del_requested")
            try db.exec("DROP TABLE files")
            try db.exec("PRAGMA user_version = 3")
            try db.exec("INSERT INTO history (dir, peer_id, type, content, read, created_local, msg_id) VALUES ('in', ?, 'text', 'kept', 0, 1000, 'm1')",
                        [.text(id.text)])
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        let rows = try s.history()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].content, "kept")
        XCTAssertEqual(rows[0].msgId, "m1")
        XCTAssertEqual(rows[0].delRequested, [])
        XCTAssertEqual(rows[0].delPending, [])
        try s.setDelPending(rows[0].rowid, requested: ["d1", "d2"], accepted: ["d2"])
        XCTAssertEqual(try s.historyRow(rows[0].rowid)?.delPending, ["d1"])
    }

    /// a version 2 file with History rows opens at version 5; the rows keep their fields and have no message id.
    func testDBMigration2To3KeepsHistory() throws {
        let path = NSTemporaryDirectory() + "pa-mig2-\(UUID().uuidString).sqlite"
        let id = PeerId(raw: Data((0 ..< 30).map { UInt8($0) }))!
        do {
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("ALTER TABLE history DROP COLUMN del_accepted")
            try db.exec("ALTER TABLE history DROP COLUMN del_requested")
            try db.exec("ALTER TABLE history DROP COLUMN msg_id")
            try db.exec("DROP TABLE files")
            try db.exec("PRAGMA user_version = 2")
            try db.exec("INSERT INTO history (dir, peer_id, type, content, read, created_local) VALUES ('in', ?, 'text', 'kept', 0, 1000)",
                        [.text(id.text)])
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        let rows = try s.history()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows[0].content, "kept")
        XCTAssertEqual(rows[0].peerId, id.text)
        XCTAssertEqual(rows[0].createdLocal, 1000)
        XCTAssertNil(rows[0].msgId)
    }

    /// a corrupt pa.sqlite is only reported: the file stays as it was and nothing runs. Only
    /// a reset (after the user confirms) runs beforeReset and recreates it empty; a healthy
    /// one is kept.
    func testCorruptStoreIsNotRepairedUntilReset() async throws {
        let path = NSTemporaryDirectory() + "pa-bad-\(UUID().uuidString).sqlite"
        let bad = Data(repeating: 0x5a, count: 4096)
        try bad.write(to: URL(fileURLWithPath: path))
        XCTAssertNil(try StoreRepair.open(path: path))
        XCTAssertNil(try StoreRepair.open(path: path))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), bad)
        var called = 0
        let s = try await StoreRepair.reset(path: path, vault: FakeVault()) { called += 1 }
        XCTAssertEqual(called, 1)
        XCTAssertNil(try s.me().id)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        try s.setMe("name", .text("kept"))
        let s2 = try XCTUnwrap(try StoreRepair.open(path: path))
        XCTAssertEqual(called, 1)
        XCTAssertEqual(try s2.me().name, "kept")
    }

    /// reset removes every archived account: no archive rows, and the archived Keychain
    /// items are dropped.
    func testResetRemovesArchivedAccounts() async throws {
        let path = NSTemporaryDirectory() + "pa-arch-\(UUID().uuidString).sqlite"
        let s0 = try Store(path: path)
        try s0.db.exec("CREATE TABLE IF NOT EXISTS archive (account TEXT PRIMARY KEY, email TEXT, data BLOB NOT NULL)")
        try s0.db.exec("INSERT INTO archive (account, email, data) VALUES ('a', 'e', x'01')")
        let vault = FakeVault()
        vault.archive = ["a": ["sign": Data([1])]]
        let s = try await StoreRepair.reset(path: path, vault: vault) {}
        XCTAssertNil(try s.db.one("SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'archive'"))
        XCTAssertTrue(vault.archive.isEmpty)
    }

    /// the best-effort DELETE of this device is signed with the surviving keys and
    /// retried once on clock skew.
    func testDeleteSelfAfterCorruption() async {
        let w = FakeWorker(), p = TestPeer()
        w.add(p.id, signPub: p.signPub, encPub: p.encPub)
        let api = APIClient(base: URL(string: "https://api.test")!, transport: w, clockMs: { 1761300000000 }, sleep: { _ in })
        w.script("DELETE", "/v1/peers/", 401, "{\"error\":\"clock skew\"}")
        let ok = await StoreRepair.deleteSelf(api: api, signer: p.signer, id: p.id)
        XCTAssertTrue(ok)
        XCTAssertEqual(w.count("DELETE", "/v1/peers/" + p.id.text), 2)
        XCTAssertNil(w.rows[p.id.text])
        w.offline = true
        let ok2 = await StoreRepair.deleteSelf(api: api, signer: p.signer, id: p.id)
        XCTAssertFalse(ok2)
    }

    /// a failed Refresh gives its outcome and the mapped toast; a good one gives no toast.
    func testRefreshReportsFailure() async throws {
        let n = try dev("Ndev")
        for _ in 0 ..< 3 { w.script("GET", "/v1/peers", 503, "{\"error\":\"unavailable\"}") }
        let out = await n.core.refresh(push: nil).fetch
        XCTAssertEqual(out?.reply?.status, 503)
        XCTAssertEqual(ErrorCopy.refreshFailText(out),
                       "Unable to refresh the device list.\nThe relay server is not working right now. Try again later.")
        w.script("GET", "/v1/peers", 401, "{\"error\":\"bad id\"}")
        let bad = await n.core.refresh(push: nil).fetch
        XCTAssertEqual(ErrorCopy.refreshFailText(bad),
                       "Unable to refresh the device list.\nThe relay server did not accept the request. Update PushArmor and try again.")
        XCTAssertEqual(try n.core.store.me().id, n.id)
        let good = await n.core.refresh(push: nil).fetch
        XCTAssertEqual(good?.reply?.status, 200)
        XCTAssertNil(ErrorCopy.refreshFailText(good))
        XCTAssertNil(ErrorCopy.refreshFailText(nil))
    }

    /// my_relay_fault in GET /v1/peers is stored; an absent field (an older relay server) is no fault.
    func testRelayFaultFromPeerList() async throws {
        let n = try dev("Ndev")
        XCTAssertFalse(n.core.relayFault())
        w.rows[n.id.text]!.relayFault = true
        await n.core.fetchPeers(force: true)
        XCTAssertTrue(n.core.relayFault())
        w.rows[n.id.text]!.relayFault = false
        await n.core.fetchPeers(force: true)
        XCTAssertFalse(n.core.relayFault())
    }

    /// Check again: a signed POST /v1/peers/<id>/check (retried like any other call); "sent" clears the relay fault,
    /// "relay" sets it, "gone" sends the push address again and keeps the fault, a 429 or
    /// no reply is unavailable, and anything else is "failed".
    func testCheckPushResults() async throws {
        let n = try dev("Ndev")
        let path = "/v1/peers/" + n.id.text + "/check"
        let push = PushInfo(type: .apns, tokenBytes: Data([0x01, 0x02]))
        w.script("POST", path, 200, "{\"result\":\"relay\"}")
        let relay = await n.core.checkPush(push)
        XCTAssertEqual(relay, .relay)
        XCTAssertTrue(n.core.relayFault())
        w.script("POST", path, 200, "{\"result\":\"sent\"}")
        let sent = await n.core.checkPush(push)
        XCTAssertEqual(sent, .sent)
        XCTAssertFalse(n.core.relayFault())
        let patches = w.count("PATCH", "/v1/peers/")
        try n.core.store.setSetting("my_push_sha256", Ids.pushSha256(push))
        try n.core.store.setMe("last_push_sha256", .text(Ids.pushSha256(push)))
        try n.core.store.setSetting(Core.relayFaultKey, "1")
        w.script("POST", path, 200, "{\"result\":\"gone\"}")
        let gone = await n.core.checkPush(push)
        XCTAssertEqual(gone, .gone)
        XCTAssertEqual(w.count("PATCH", "/v1/peers/"), patches + 1)
        XCTAssertTrue(n.core.relayFault())
        w.script("POST", path, 200, "{\"result\":\"none\"}")
        let none = await n.core.checkPush(push)
        XCTAssertEqual(none, .noAddress)
        for (status, body) in [(200, "{\"result\":\"failed\"}"), (200, "{\"result\":\"other\"}"), (200, "{\"result\":\"unavailable\"}"),
                               (503, "{\"error\":\"unavailable\"}")] {
            // a 5xx is tried 3 times in all, like any other call
            for _ in 0 ..< (status == 503 ? 3 : 1) { w.script("POST", path, status, body) }
            let r = await n.core.checkPush(push)
            XCTAssertEqual(r, .failed, body)
        }
        XCTAssertEqual(w.count("POST", path), 10)
        // a 429 with no retry_after: the 429 policy (3 retries) runs, then unavailable
        for _ in 0 ..< 4 { w.script("POST", path, 429, "{\"error\":\"rate limited\"}") }
        let limited = await n.core.checkPush(push)
        XCTAssertEqual(limited, .unavailable)
        w.offline = true
        let offline = await n.core.checkPush(push)
        XCTAssertEqual(offline, .unavailable)
        XCTAssertEqual(w.count("POST", path), 14)
    }

    /// A push token that arrives on the name step (signed in, not yet named) is sent at
    /// once; a logged-out device sends none.
    func testPushTokenOnTheNameStepIsSent() async throws {
        let n = try dev("Ndev")
        try n.core.store.setMe("name", .null)
        let before = w.count("PATCH", "/v1/peers/")
        let out = await n.core.reconcilePush(PushInfo(type: .apns, tokenBytes: Data([0x07, 0x08])))
        XCTAssertEqual(out?.reply?.ok, true)
        XCTAssertEqual(w.count("PATCH", "/v1/peers/"), before + 1)
        try n.core.store.setMe("logged_out", .int(1))
        _ = await n.core.reconcilePush(PushInfo(type: .apns, tokenBytes: Data([0x09])))
        XCTAssertEqual(w.count("PATCH", "/v1/peers/"), before + 1)
    }

    /// A 400 "push endpoint not allowed" to the push PATCH marks this device's push service
    /// as not supported; each app open tries the PATCH again, and one that works clears it.
    /// On Refresh a failed PATCH gives a toast.
    func testPushNotSupportedShowsUntilAPatchWorks() async throws {
        let n = try dev("Ndev")
        let push = PushInfo(type: .apns, tokenBytes: Data([0x01, 0x02]))
        let refused = "{\"error\":\"push endpoint not allowed\"}"
        w.script("PATCH", "/v1/peers/", 400, refused)
        let out = await n.core.reconcilePush(push)
        XCTAssertEqual(out?.reply?.status, 400)
        XCTAssertTrue(n.core.pushUnsupported())
        let patches = w.count("PATCH", "/v1/peers/")
        w.script("PATCH", "/v1/peers/", 400, refused)
        await n.core.appOpen(push: push)
        XCTAssertEqual(w.count("PATCH", "/v1/peers/"), patches + 1)
        XCTAssertTrue(n.core.pushUnsupported())
        w.script("PATCH", "/v1/peers/", 400, refused)
        let r = await n.core.refresh(push: push)
        XCTAssertNil(ErrorCopy.refreshFailText(r.fetch))
        XCTAssertEqual(ErrorCopy.refreshFailText(r.fetch, push: r.push),
                       "Unable to turn on notifications.\nThis device's push service is not supported yet.")
        for _ in 0 ..< 3 { w.script("PATCH", "/v1/peers/", 503, "{\"error\":\"unavailable\"}") }
        await n.core.appOpen(push: push)
        XCTAssertTrue(n.core.pushUnsupported())                           // another failure keeps it
        await n.core.appOpen(push: push)
        XCTAssertFalse(n.core.pushUnsupported())                          // a PATCH that works clears it
        let ok = await n.core.refresh(push: push)
        XCTAssertNil(ErrorCopy.refreshFailText(ok.fetch, push: ok.push))
    }

    /// Log in after a logout: a failed call or a throw shows "Unable to log in." and why.
    func testLoginFailText() {
        func reply(_ status: Int, _ body: String) -> APIOutcome { .reply(APIReply(status: status, body: Data(body.utf8))) }
        XCTAssertNil(Core.failText(.success(reply(200, "{}")), .login))
        XCTAssertEqual(Core.failText(.success(reply(401, "{\"error\":\"ticket expired\"}")), .login),
                       "Unable to log in.\nThe login expired. Log in again.")
        XCTAssertEqual(Core.failText(.success(APIOutcome.network), .login),
                       "Unable to log in.\nThe relay server could not be reached. Check your internet connection and try again.")
        XCTAssertEqual(Core.failText(Result<APIOutcome, Error>.failure(Core.CoreError.noIdentity), .login), "Unable to log in.\nTry again.")
    }

    /// The relay server's test push is told apart from a message push.
    func testCheckPushIsRecognized() {
        XCTAssertTrue(PushCheck.isCheck(["aps": ["content-available": 1], "check": 1]))
        XCTAssertFalse(PushCheck.isCheck(["aps": ["content-available": 1], "m": "abc"]))
        XCTAssertFalse(PushCheck.isCheck([:]))
        XCTAssertEqual(S.relayFaultApple, "The relay server cannot reach Apple's push service right now. "
                       + "This is not a problem on this device. Try again later.")
        XCTAssertEqual(S.checkWorking, "Working")
        XCTAssertEqual(S.checkFailed, "Unable to check right now. Try again later.")
        XCTAssertEqual(S.stillCannotReceive, "Still cannot receive messages.")
    }

    /// a 401 "bad id" (a failed id check) is not a confirmed delete; only "unknown peer"
    /// (no row for this device) counts as done.
    func testDeleteSelfBadIdIsFailure() async {
        let w = FakeWorker(), p = TestPeer()
        w.add(p.id, signPub: p.signPub, encPub: p.encPub)
        let api = APIClient(base: URL(string: "https://api.test")!, transport: w, clockMs: { 1761300000000 }, sleep: { _ in })
        w.script("DELETE", "/v1/peers/", 401, "{\"error\":\"bad id\"}")
        let bad = await StoreRepair.deleteSelf(api: api, signer: p.signer, id: p.id)
        XCTAssertFalse(bad)
        XCTAssertEqual(w.count("DELETE", "/v1/peers/" + p.id.text), 1)
        w.script("DELETE", "/v1/peers/", 401, "{\"error\":\"unknown peer\"}")
        let gone = await StoreRepair.deleteSelf(api: api, signer: p.signer, id: p.id)
        XCTAssertTrue(gone)
    }

    func testCliPeerListeningParsedAndSendOnlyExcluded() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        w.rows[x.id.text]!.platform = "cli"
        w.rows[x.id.text]!.listening = true
        await n.core.fetchPeers(force: true)
        var p = try n.core.store.peer(x.id)!
        XCTAssertEqual(p.platform, "cli")
        XCTAssertTrue(p.listening)
        XCTAssertTrue(p.inAll)
        XCTAssertTrue(p.canReceive)
        // a cli device that stopped listening: send only, out of All and not a send target
        w.rows[x.id.text]!.listening = false
        await n.core.fetchPeers(force: true)
        p = try n.core.store.peer(x.id)!
        XCTAssertFalse(p.listening)
        XCTAssertFalse(p.inAll)
        XCTAssertFalse(p.canReceive)
        XCTAssertEqual(try n.core.allSet().count, 0)
        // the key absent (another platform) reads as listening
        w.rows[x.id.text]!.listening = nil
        await n.core.fetchPeers(force: true)
        XCTAssertTrue(try n.core.store.peer(x.id)!.listening)
    }

    /// a version 4 file with a peer row opens at version 5; the row keeps its fields.
    func testDBMigration4To5KeepsPeers() throws {
        let path = NSTemporaryDirectory() + "pa-mig4-\(UUID().uuidString).sqlite"
        let id = PeerId(raw: Data((0 ..< 30).map { UInt8($0) }))!
        do {
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("DROP TABLE files")
            try db.exec("PRAGMA user_version = 4")
            try db.exec("INSERT INTO peers (id, platform, name) VALUES (?, 'android', 'kept')", [.text(id.text)])
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        let p = try XCTUnwrap(try s.peer(id))
        XCTAssertEqual(p.name, "kept")
        XCTAssertEqual(p.platform, "android")
    }

    /// a version 7 file with a peer row opens at version 8; the row keeps its fields and the
    /// version column is gone.
    func testDBMigration7To8DropsPeerVersion() throws {
        let path = NSTemporaryDirectory() + "pa-mig7-\(UUID().uuidString).sqlite"
        let id = PeerId(raw: Data((0 ..< 30).map { UInt8($0) }))!
        do {
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("ALTER TABLE peers ADD COLUMN version TEXT")
            try db.exec("ALTER TABLE files DROP COLUMN fail_from")
            try db.exec("PRAGMA user_version = 7")
            try db.exec("INSERT INTO peers (id, platform, name, note, version) VALUES (?, 'android', 'kept', 'n', '0.0.54')", [.text(id.text)])
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        XCTAssertEqual(try s.db.one("SELECT COUNT(*) AS c FROM peers")?.int("c"), 1)
        let p = try XCTUnwrap(try s.peer(id))
        XCTAssertEqual(p.name, "kept")
        XCTAssertEqual(p.platform, "android")
        XCTAssertFalse(try s.db.query("PRAGMA table_info(peers)").contains { $0.text("name") == "version" })
    }

    /// a version 8 file with a file row opens at version 9; the row keeps its fields and has no failure time.
    func testDBMigration8To9AddsFailFrom() throws {
        let path = NSTemporaryDirectory() + "pa-mig8-\(UUID().uuidString).sqlite"
        do {
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("ALTER TABLE files DROP COLUMN fail_from")
            try db.exec("PRAGMA user_version = 8")
            try db.exec("INSERT INTO files (id, dir, key, name, size, state, attempts, created) VALUES (1, 'in', 'k', 'a.txt', 5, 'pending', 3, 10)")
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        let f = try XCTUnwrap(try s.file(1))
        XCTAssertEqual(f.name, "a.txt")
        XCTAssertEqual(f.attempts, 3)
        XCTAssertNil(f.failFrom)
    }

    /// a version 6 file row stored as the unknown type (content "file") opens at version 7 as a
    /// file row named by its file; one with no file record and a real unknown type stay unknown.
    func testDBMigration6To7MakesFileRows() throws {
        let path = NSTemporaryDirectory() + "pa-mig6-\(UUID().uuidString).sqlite"
        do {
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("ALTER TABLE peers ADD COLUMN version TEXT")
            try db.exec("ALTER TABLE files DROP COLUMN fail_from")
            try db.exec("PRAGMA user_version = 6")
            try db.exec("INSERT INTO history (rowid, dir, peer_id, type, content, created_local) VALUES (1, 'in', 'p', 'unknown', 'file', 10)")
            try db.exec("INSERT INTO history (rowid, dir, peer_id, type, content, created_local) VALUES (2, 'out', NULL, 'unknown', 'file', 11)")
            try db.exec("INSERT INTO history (rowid, dir, peer_id, type, content, created_local) VALUES (3, 'in', 'p', 'unknown', 'file', 12)")
            try db.exec("INSERT INTO history (rowid, dir, peer_id, type, content, created_local) VALUES (4, 'in', 'p', 'unknown', 'poll', 13)")
            try db.exec("INSERT INTO files (dir, history_rowid, key, name, size, state, created) VALUES ('in', 1, 'k', 'Trail map.pdf', 5, 'pending', 10)")
            try db.exec("INSERT INTO files (dir, history_rowid, key, name, size, state, created) VALUES ('out', 2, 'k', 'notes.txt', 5, 'done', 11)")
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        let rows = Dictionary(uniqueKeysWithValues: try s.history().map { ($0.rowid, $0) })
        XCTAssertEqual(rows[1]?.type, "file")
        XCTAssertEqual(rows[1]?.content, "Trail map.pdf")
        XCTAssertEqual(rows[2]?.type, "file")
        XCTAssertEqual(rows[2]?.content, "notes.txt")
        XCTAssertEqual(rows[3]?.type, "unknown")
        XCTAssertEqual(rows[3]?.content, "file")
        XCTAssertEqual(rows[4]?.type, "unknown")
        XCTAssertEqual(rows[4]?.content, "poll")
    }

    func testSendFailureResultsEachShowALine() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        let label = PeerLabel.label(try n.core.store.peer(x.id))
        w.rows[x.id.text]!.allow[n.id.text] = nil
        var rep = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
        XCTAssertEqual(rep.lines, ["Unable to send to \"\(label)\".\nIt is not paired with this device. Pair with it to send it messages."])
        w.rows[x.id.text]!.allow[n.id.text] = true
        w.rows[x.id.text]!.deny[n.id.text] = true
        rep = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
        XCTAssertEqual(rep.lines, ["Unable to send to \"\(label)\".\nIt isn't paired with this device."])
        w.rows[x.id.text] = nil
        rep = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
        XCTAssertEqual(rep.lines, ["Unable to send to \"\(label)\".\nIt is no longer on this account."])
        XCTAssertEqual(rep.toast, "Sent to 0 of 1 device\nUnable to send to \"\(label)\".\nIt is no longer on this account.")
    }

    func testSendResultWordsShowTwoLinesEach() {
        let x = "Tablet"
        XCTAssertNil(ErrorCopy.sendResultText("sent", x))
        XCTAssertEqual(ErrorCopy.sendResultText("gone", x), "Unable to deliver message to \"Tablet\".\nOpen PushArmor on it to resolve.")
        XCTAssertEqual(ErrorCopy.sendResultText("logged out", x),
                       "Unable to send to \"Tablet\".\nThat device is logged out. Log in on that device to receive messages.")
        XCTAssertEqual(ErrorCopy.sendResultText("not listening", x),
                       "Unable to send to \"Tablet\".\nIt has not listened recently. Run pusharmor listen on it.")
        XCTAssertEqual(ErrorCopy.sendResultText("unapproved", x),
                       "Unable to send to \"Tablet\".\nIt is not paired with this device. Pair with it to send it messages.")
        XCTAssertEqual(ErrorCopy.sendResultText("denied", x), "Unable to send to \"Tablet\".\nIt isn't paired with this device.")
        XCTAssertEqual(ErrorCopy.sendResultText("unknown", x), "Unable to send to \"Tablet\".\nIt is no longer on this account.")
        let rejected = "Unable to send to \"Tablet\".\nIts push service did not accept the message. Try again later."
        let notReady = "Unable to send to \"Tablet\".\nIt has not finished turning on notifications. Open PushArmor on it."
        XCTAssertEqual(ErrorCopy.sendResultText("failed:net", x), rejected)
        XCTAssertEqual(ErrorCopy.sendResultText("failed:410", x), rejected)
        XCTAssertEqual(ErrorCopy.sendResultText("failed", x), notReady)
        XCTAssertEqual(ErrorCopy.sendResultText("some new word", x), notReady)
    }

    func testSendPushFailureAndMissingResult() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        let label = PeerLabel.label(try n.core.store.peer(x.id))
        w.script("POST", "/v1/send", 200, "{\"r\":{\"\(x.id.text)\":\"failed:net\"}}")
        var rep = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
        XCTAssertEqual(rep.toast, "Sent to 0 of 1 device\nUnable to send to \"\(label)\".\nIts push service did not accept the message. Try again later.")
        w.script("POST", "/v1/send", 200, "{\"r\":{}}")
        rep = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
        XCTAssertEqual(rep.toast, "Sent to 0 of 1 device\nUnable to send to \"\(label)\".\nIt has not finished turning on notifications. Open PushArmor on it.")
    }

    func testSendFailureToasts() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        for _ in 0 ..< 3 { w.script("POST", "/v1/send", 500, "{}") }
        do {
            _ = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
            XCTFail("expected a failed send")
        } catch {
            XCTAssertEqual(error as? Core.SendError, .rejected(.serverDown))
            XCTAssertEqual(ErrorCopy.sendFailText(error), "Unable to send.\nThe relay server is not working right now. Try again later.")
        }
        XCTAssertEqual(ErrorCopy.sendFailText(Core.SendError.clockOff),
                       "Unable to send.\nThis device's clock is off by more than 5 minutes. Fix the clock and try again.")
        XCTAssertEqual(ErrorCopy.sendFailText(Core.SendError.tooLong), "Unable to send.\nThe message is longer than 2000 characters.")
        XCTAssertEqual(ErrorCopy.sendFailText(Core.SendError.rejected(.unreachable)),
                       "Unable to send.\nThe relay server could not be reached. Check your internet connection and try again.")
        XCTAssertEqual(ErrorCopy.sendFailText(Core.CoreError.notPinned), "Unable to send.\nTry again.")
    }

    func testSendNotListeningShowsSendOnly() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        w.rows[x.id.text]!.platform = "cli"
        w.rows[x.id.text]!.listening = false
        let rep = try await n.core.send("hi", as: .text, to: [x.id], allCount: 1)
        XCTAssertEqual(rep.results[x.id.text], "not listening")
        let label = PeerLabel.label(try n.core.store.peer(x.id))
        XCTAssertEqual(rep.toast, "Sent to 0 of 1 device\nUnable to send to \"\(label)\".\nIt has not listened recently. Run pusharmor listen on it.")
        XCTAssertFalse(try n.core.store.peer(x.id)!.listening)
        XCTAssertTrue(try n.core.store.me().fetchDue)
        XCTAssertTrue(w.take(x.id).isEmpty)
    }

    func testLockScreenBody() {
        func b(_ ms: Bool, _ ps: Bool, _ ma: Bool, _ pa: Bool, _ locked: Bool) -> String {
            LockScreen.body(mainShow: ms, peerShow: ps, mainContent: !ma, peerContent: !pa, locked: locked, peerName: "P", content: "C")
        }
        XCTAssertEqual(b(true, true, false, false, true), "C")
        XCTAssertEqual(b(false, true, false, false, true), "New message from \"P\"")
        XCTAssertEqual(b(true, false, false, false, true), "New message from \"P\"")
        XCTAssertEqual(b(false, false, false, false, false), "C")          // unlocked: full content
        XCTAssertEqual(b(true, true, true, false, false), "New message from \"P\"")
        XCTAssertEqual(b(true, true, false, true, false), "New message from \"P\"")
    }

    func testHistoryFilter() throws {
        let path = NSTemporaryDirectory() + "pa-hf-\(UUID().uuidString).sqlite"
        let s = try Store(path: path)
        let a = TestPeer(), b = TestPeer()
        var pa = Peer(id: a.id); pa.name = "A"; try s.savePeer(pa)
        var pb = Peer(id: b.id); pb.name = "B"; try s.savePeer(pb)
        try s.addMessage(dir: .incoming, peer: a.id, type: "text", content: "1", n: 1, pairingId: nil, read: false, results: nil, now: 1)
        var f = HistoryFilter.options(rows: try s.history(), peers: try s.peers())
        XCTAssertEqual(f, [.all])                                          // only one peer: per-peer entries hidden
        try s.addMessage(dir: .incoming, peer: b.id, type: "text", content: "2", n: 1, pairingId: nil, read: false, results: nil, now: 2)
        try s.addMessage(dir: .outgoing, peer: a.id, type: "text", content: "3", n: nil, pairingId: nil, read: true, results: "{}", now: 3)
        try s.addEvent(.couldNotRead, peer: nil, content: S.dropped, now: 4)
        f = HistoryFilter.options(rows: try s.history(), peers: try s.peers())
        XCTAssertEqual(f, [.all, .peer(a.id.text, "A"), .peer(b.id.text, "B"), .unknown])
        XCTAssertEqual(HistoryFilter.apply(.peer(a.id.text, "A"), try s.history()).map { $0.content }, ["1"])  // received only
        XCTAssertEqual(HistoryFilter.apply(.unknown, try s.history()).count, 1)
        XCTAssertEqual(HistoryFilter.apply(.all, try s.history()).count, 4)
    }

    func testHistoryListsNoDeviceStatus() throws {
        let path = NSTemporaryDirectory() + "pa-hs-\(UUID().uuidString).sqlite"
        let s = try Store(path: path)
        let a = TestPeer()
        try s.addMessage(dir: .incoming, peer: a.id, type: "text", content: "1", n: 1, pairingId: nil, read: false, results: nil, now: 1)
        try s.addEvent(.loggedOut, peer: a.id, content: "e", now: 2)          // stored by an older version
        try s.addEvent(.loggedIn, peer: a.id, content: "e", now: 3)
        try s.addEvent(.denied, peer: a.id, content: "e", now: 4)
        try s.addEvent(.couldNotRead, peer: nil, content: S.dropped, now: 5)
        XCTAssertEqual(HistoryFilter.listed(try s.history()).map { $0.event }, [.couldNotRead, nil])
        XCTAssertEqual(try s.history().count, 5)                           // kept in the database
    }

    func testRejectStoresNoHistoryRow() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        _ = await n.core.deny(x.id)
        _ = await x.drainInbox(w)
        XCTAssertTrue(try x.core.store.history().allSatisfy { $0.event != .denied })
    }

    // MARK: Sync deletions

    /// a sent message carries a new id: stored on the out row and on the receiver's in row.
    func testSyncDeletionsIdOnSendAndReceive() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        _ = try await n.core.send("hello", as: .text, to: [x.id], allCount: 1)
        let out = try XCTUnwrap(try n.core.store.history().first { $0.dir == .outgoing })
        let id = try XCTUnwrap(out.msgId)
        XCTAssertEqual(id.count, 22)
        await x.drainInbox(w)
        let row = try XCTUnwrap(try x.core.store.history().first { $0.type == "text" })
        XCTAssertEqual(row.msgId, id)
    }

    /// a del removes the matching rows, received and sent, and their notifications; the
    /// receiver obeys with its own setting off; no History row; one banner.
    func testSyncDeletionsDelRemovesRowsReceiverSettingOff() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = try await n.core.send("one", as: .text, to: [x.id], allCount: 1)
        await x.drainInbox(w)
        _ = try await x.core.send("two", as: .text, to: [n.id], allCount: 1)
        await n.drainInbox(w)
        _ = try await x.core.send("three", as: .text, to: [n.id], allCount: 1)
        await n.drainInbox(w)
        let keep = try XCTUnwrap(try x.core.store.history().first { $0.content == "three" })
        let hooks = RecordingHooks()
        x.core.hooks = hooks
        try x.core.store.setSetting(SettingKey.syncDeletions, "0")
        let xRows = try x.core.store.history().filter { $0.content == "one" || $0.content == "two" }
        XCTAssertEqual(xRows.count, 2)
        let nRows = try n.core.store.history().filter { $0.content == "one" || $0.content == "two" }
        let sends = w.count("POST", "/v1/send")
        try await n.core.deleteHistoryRows(nRows.map { $0.rowid })
        XCTAssertEqual(w.count("POST", "/v1/send"), sends + 1)
        XCTAssertTrue(try n.core.store.history().filter { $0.content == "one" || $0.content == "two" }.isEmpty)
        let before = try x.core.store.history().count
        let r = await x.drainInbox(w)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].banner?.body, "2 messages deleted by \"Ndev\".")
        XCTAssertNil(r[0].rowid)
        XCTAssertEqual(try x.core.store.history().count, before - 2)
        XCTAssertNotNil(try x.core.store.historyRow(keep.rowid))
        XCTAssertEqual(Set(hooks.removedRowids), Set(xRows.map { $0.rowid }))
        XCTAssertEqual(S.messagesDeleted(1, "Ndev"), "1 message deleted by \"Ndev\".")
        XCTAssertEqual(S.messagesDeleted(0, "Ndev"), "0 messages deleted by \"Ndev\".")
    }

    /// the banner counts the rows removed on this device, not the ids the del names.
    func testSyncDeletionsBannerCountsRowsRemovedHere() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        await x.core.fetchPeers(force: true)
        _ = try await n.core.send("one", as: .text, to: [x.id], allCount: 1)
        _ = try await n.core.send("two", as: .text, to: [x.id], allCount: 1)
        await x.drainInbox(w)
        try x.core.store.setSetting(SettingKey.syncDeletions, "0")
        let gone = try XCTUnwrap(try x.core.store.history().first { $0.content == "one" })
        try await x.core.deleteHistoryRows([gone.rowid])
        let nRows = try n.core.store.history().filter { $0.content == "one" || $0.content == "two" }
        XCTAssertEqual(nRows.count, 2)
        try await n.core.deleteHistoryRows(nRows.map { $0.rowid })
        var r = await x.drainInbox(w)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].banner?.body, "1 message deleted by \"Ndev\".")
        _ = try await n.core.send("three", as: .text, to: [x.id], allCount: 1)
        await x.drainInbox(w)
        let xThree = try XCTUnwrap(try x.core.store.history().first { $0.content == "three" })
        try await x.core.deleteHistoryRows([xThree.rowid])
        let three = try XCTUnwrap(try n.core.store.history().first { $0.content == "three" })
        try await n.core.deleteHistoryRows([three.rowid])
        r = await x.drainInbox(w)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].banner?.body, "0 messages deleted by \"Ndev\".")
    }

    /// setting off: rows go at once, nothing is sent; setting on: a del with the ids.
    func testSyncDeletionsSettingOffSendsNothing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        _ = try await n.core.send("a", as: .text, to: [x.id], allCount: 1)
        _ = try await n.core.send("b", as: .text, to: [x.id], allCount: 1)
        _ = w.take(x.id)
        try n.core.store.setSetting(SettingKey.syncDeletions, "0")
        let sends = w.count("POST", "/v1/send")
        let a = try XCTUnwrap(try n.core.store.history().first { $0.content == "a" })
        try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertEqual(w.count("POST", "/v1/send"), sends)
        XCTAssertNil(try n.core.store.historyRow(a.rowid))
        XCTAssertTrue(w.take(x.id).isEmpty)
        try n.core.store.setSetting(SettingKey.syncDeletions, "1")
        let b = try XCTUnwrap(try n.core.store.history().first { $0.content == "b" })
        let notice = try await n.core.deleteHistoryRows([b.rowid])
        XCTAssertNil(notice)
        XCTAssertNil(try n.core.store.historyRow(b.rowid))
        XCTAssertEqual(w.count("POST", "/v1/send"), sends + 1)
        XCTAssertEqual(w.take(x.id).count, 1)
    }

    /// one del call fails: every call is still sent, the rows of the failed call stay with the
    /// device pending, the others go, and the notice names the device with the reason.
    func testSyncDeletionsPartialWorkerFailureKeepsOnlyThoseRows() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        let ids = (0 ..< 250).map { _ in InnerJSON.newId() }
        var rowOf: [String: Int64] = [:]
        for id in ids {
            rowOf[id] = try n.core.store.addMessage(dir: .outgoing, peer: x.id, type: "text", content: "m", n: nil, pairingId: nil,
                                                    read: true, results: nil, now: clock.now, msgId: id)
        }
        let chunks = try InnerJSON.delChunks(ids)
        XCTAssertGreaterThan(chunks.count, 1)
        let sends = w.count("POST", "/v1/send")
        let fw: FakeWorker = w
        // the second del call gets a 400
        w.onRequest = { method, path in
            guard method == "POST", path == "/v1/send", fw.count("POST", "/v1/send") == sends + 1 else { return }
            fw.script("POST", "/v1/send", 400, "{\"error\":\"bad request\"}")
        }
        let label = PeerLabel.label(try n.core.store.peer(x.id))
        let notice = try await n.core.deleteHistoryRows(ids.map { rowOf[$0]! })
        XCTAssertEqual(notice, "Unable to delete on \"\(label)\"\nThe relay server did not accept the request. Update PushArmor and try again.")
        w.onRequest = nil
        XCTAssertEqual(w.count("POST", "/v1/send"), sends + chunks.count)
        for (i, chunk) in chunks.enumerated() {
            for id in chunk {
                if i == 1 {
                    let row = try XCTUnwrap(try n.core.store.historyRow(rowOf[id]!))
                    XCTAssertEqual(row.delRequested, [x.id.text])
                    XCTAssertEqual(row.delPending, [x.id.text])
                } else {
                    XCTAssertNil(try n.core.store.historyRow(rowOf[id]!))
                }
            }
        }
    }

    /// a device that is logged out drops out of the delete: the row goes and nothing is named.
    func testSyncDeletionsLoggedOutDeviceDropsOut() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        _ = try await n.core.send("a", as: .text, to: [x.id], allCount: 1)
        let a = try XCTUnwrap(try n.core.store.history().first { $0.content == "a" })
        w.rows[x.id.text]!.loggedOut = true
        let notice = try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertNil(notice)
        XCTAssertNil(try n.core.store.historyRow(a.rowid))
        XCTAssertEqual(ErrorCopy.deleteResultText([(name: "Tablet", word: "failed:x")]),
                       "Unable to delete on \"Tablet\"\nIts push service did not accept the message. Try again later.")
    }

    /// a device's push failed: the del goes again to that device only; once it is sent there
    /// is no notice and the rows are gone.
    func testSyncDeletionsFailedPushIsResentToThatDeviceOnly() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), y = try dev("Xdev") // pairFully checks the name "Xdev"
        try await pairFully(n, x)
        try await pairFully(n, y)
        await n.core.fetchPeers(force: true)
        _ = try await n.core.send("a", as: .text, to: [x.id, y.id], allCount: 2)
        _ = w.take(x.id)
        _ = w.take(y.id)
        let a = try XCTUnwrap(try n.core.store.history().first { $0.content == "a" })
        let sends = w.count("POST", "/v1/send")
        w.script("POST", "/v1/send", 200, JOut.obj([("r", .obj([(x.id.text, .str("failed:503")), (y.id.text, .str("sent"))]))]).text)
        let notice = try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertNil(notice)
        XCTAssertNil(try n.core.store.historyRow(a.rowid))
        XCTAssertEqual(w.count("POST", "/v1/send"), sends + 2)
        XCTAssertEqual(w.take(x.id).count, 1)
        XCTAssertTrue(w.take(y.id).isEmpty)
    }

    /// one device did not take the del: the row stays with that device pending and the
    /// notice names it; Delete again goes to that device only, and then the row goes.
    func testSyncDeletionsPendingRowIsResentToRemainingDevicesOnly() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), y = try dev("Xdev") // pairFully checks the name "Xdev"
        try await pairFully(n, x)
        try await pairFully(n, y)
        await n.core.fetchPeers(force: true)
        _ = try await n.core.send("a", as: .text, to: [x.id, y.id], allCount: 2)
        _ = w.take(x.id)
        _ = w.take(y.id)
        let a = try XCTUnwrap(try n.core.store.history().first { $0.content == "a" })
        let label = n.core.shownName(try n.core.store.peer(x.id))   // both are "Xdev": the ID follows
        XCTAssertTrue(label.hasPrefix("Xdev ("))
        w.rows[x.id.text]!.push = false
        let notice = try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertEqual(notice, "Unable to delete on \"\(label)\"\nOpen PushArmor on it to resolve.")
        let kept = try XCTUnwrap(try n.core.store.historyRow(a.rowid))
        XCTAssertEqual(Set(kept.delRequested), [x.id.text, y.id.text])
        XCTAssertEqual(kept.delAccepted, [y.id.text])
        XCTAssertEqual(kept.delPending, [x.id.text])
        XCTAssertEqual(w.take(y.id).count, 1)
        w.rows[x.id.text]!.push = true
        let sends = w.count("POST", "/v1/send")
        let again = try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertNil(again)
        XCTAssertNil(try n.core.store.historyRow(a.rowid))
        XCTAssertEqual(w.count("POST", "/v1/send"), sends + 1)
        XCTAssertEqual(w.take(x.id).count, 1)
        XCTAssertTrue(w.take(y.id).isEmpty)
    }

    /// two devices did not take the del: the row stays and the notice names both.
    func testSyncDeletionsTwoDevicesMissedItNamesThem() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev"), y = try dev("Xdev") // pairFully checks the name "Xdev"
        try await pairFully(n, x)
        try await pairFully(n, y)
        await n.core.fetchPeers(force: true)
        _ = try await n.core.send("a", as: .text, to: [x.id, y.id], allCount: 2)
        let a = try XCTUnwrap(try n.core.store.history().first { $0.content == "a" })
        w.rows[x.id.text]!.push = false
        w.rows[y.id.text]!.push = false
        let names = try n.core.syncTargets().map { n.core.shownName(try n.core.store.peer($0)) }   // same name: IDs follow
        let notice = try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertEqual(notice, "Unable to delete on \"\(names[0])\" and \"\(names[1])\"")
        XCTAssertEqual(try n.core.store.historyRow(a.rowid)?.delPending.count, 2)
        XCTAssertEqual(ErrorCopy.quotedList(["A", "B", "C"]), "\"A\", \"B\", and \"C\"")
        XCTAssertEqual(S.notDeletedOn(["A"]), "Not deleted on \"A\"")
        XCTAssertEqual(S.notDeletedOn(["A", "B"]), "Not deleted on 2 devices")
    }

    /// a pending device that is removed or logged out drops out; with nothing left pending the
    /// row goes. Sync deletions off: a pending row goes at once with no del.
    func testSyncDeletionsPendingDeviceGoneDeletesRow() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        _ = try await n.core.send("a", as: .text, to: [x.id], allCount: 1)
        _ = try await n.core.send("b", as: .text, to: [x.id], allCount: 1)
        w.rows[x.id.text]!.push = false
        let rows = try n.core.store.history().filter { $0.type == "text" }
        let notice = try await n.core.deleteHistoryRows(rows.map { $0.rowid })
        XCTAssertNotNil(notice)
        XCTAssertEqual(try n.core.store.history().filter { !$0.delPending.isEmpty }.count, 2)
        XCTAssertTrue(try n.core.settlePendingDeletes().isEmpty)
        let b = try XCTUnwrap(rows.first { $0.content == "b" })
        try n.core.store.setSetting(SettingKey.syncDeletions, "0")
        let sends = w.count("POST", "/v1/send")
        let off = try await n.core.deleteHistoryRows([b.rowid])
        XCTAssertNil(off)
        XCTAssertNil(try n.core.store.historyRow(b.rowid))
        XCTAssertEqual(w.count("POST", "/v1/send"), sends)
        try n.core.store.setSetting(SettingKey.syncDeletions, "1")
        try n.core.store.db.write { if var q = try n.core.store.peer(x.id) { q.loggedOut = true; try n.core.store.savePeer(q) } }
        let a = try XCTUnwrap(rows.first { $0.content == "a" })
        XCTAssertEqual(try n.core.settlePendingDeletes(), [a.rowid])
        XCTAssertNil(try n.core.store.historyRow(a.rowid))
    }

    /// a delete in several calls reports each finished call, a retry, and the local step last.
    func testSyncDeletionsProgressSteps() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        let ids = (0 ..< 250).map { _ in InnerJSON.newId() }
        var rowids: [Int64] = []
        for id in ids {
            rowids.append(try n.core.store.addMessage(dir: .outgoing, peer: x.id, type: "text", content: "m", n: nil, pairingId: nil,
                                                      read: true, results: nil, now: clock.now, msgId: id))
        }
        let total = try InnerJSON.delChunks(ids).count
        XCTAssertEqual(total, 2)
        w.script("POST", "/v1/send", 200, JOut.obj([("r", .obj([(x.id.text, .str("failed:503"))]))]).text)
        final class Steps: @unchecked Sendable {
            let lock = NSLock()
            var list: [DeleteProgress] = []
            func add(_ p: DeleteProgress) { lock.lock(); list.append(p); lock.unlock() }
        }
        let steps = Steps()
        let notice = try await n.core.deleteHistoryRows(rowids) { steps.add($0) }
        XCTAssertNil(notice)
        XCTAssertEqual(steps.list.map { $0.caption }, [
            "Deleting on your other devices (0 of 2)",
            "Deleting on your other devices (1 of 2)",
            "Deleting on your other devices (2 of 2)",
            "Trying again (attempt 2 of 3)",
            "Deleting on this device",
        ])
        XCTAssertEqual(steps.list.map { $0.done }, [0, 1, 2, 2, 2])
        XCTAssertTrue(steps.list.allSatisfy { $0.total == 2 })
        XCTAssertTrue(try n.core.store.history().filter { $0.type == "text" }.isEmpty)
    }

    /// an older row without an id is deleted here only: no del.
    func testSyncDeletionsRowWithoutIdSendsNothing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        let rowid = try n.core.store.addMessage(dir: .outgoing, peer: x.id, type: "text", content: "old", n: nil, pairingId: nil,
                                                read: true, results: nil, now: clock.now)
        let sends = w.count("POST", "/v1/send")
        try await n.core.deleteHistoryRows([rowid])
        XCTAssertEqual(w.count("POST", "/v1/send"), sends)
        XCTAssertNil(try n.core.store.historyRow(rowid))
    }

    static let fileIdA = "202611230347-0123456789abcdef0123456789abcdef"
    static let fileIdB = "202611230348-fedcba9876543210fedcba9876543210"

    /// A file row of `d` with its files record, whose file URL ends in `fileId`.
    func fileRow(_ d: Device, peer: PeerId, dir: HistoryDir, fileId: String) throws -> Int64 {
        let rowid = try d.core.store.addMessage(dir: dir, peer: peer, type: "file", content: "a.bin", n: nil, pairingId: nil,
                                                read: true, results: nil, now: clock.now, msgId: InnerJSON.newId())
        var f = FileRecord(dir: dir, key: FileTests.ref.key, name: "a.bin", size: 1, state: "ready", created: clock.now)
        f.historyRowid = rowid
        f.url = "https://b2file.pusharmor.com/v1/202611230347/3f9a1c5e7b2d4a60/" + fileId
        _ = try d.core.store.addFile(f)
        return rowid
    }

    func fileDeletes() -> [String] { w.calls.filter { $0.0 == "DELETE" && $0.1.hasPrefix("/v1/file/") }.map { $0.1 } }

    /// setting on, no other devices: a sent and a received file row each delete their file on
    /// the relay server, in order, PA-FILE1 signed; a text row and a file URL of another form
    /// call nothing.
    func testSyncDeletionsFileRowsDeleteTheFileOnTheRelayServer() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let sent = try fileRow(n, peer: x.id, dir: .outgoing, fileId: Self.fileIdA)
        let received = try fileRow(n, peer: x.id, dir: .incoming, fileId: Self.fileIdB)
        let odd = try fileRow(n, peer: x.id, dir: .incoming, fileId: "202611230347-0123456789ABCDEF0123456789ABCDEF")
        let text = try n.core.store.addMessage(dir: .outgoing, peer: x.id, type: "text", content: "t", n: nil, pairingId: nil,
                                               read: true, results: nil, now: clock.now, msgId: InnerJSON.newId())
        w.script("DELETE", "/v1/file/", 200, "{}")
        w.script("DELETE", "/v1/file/", 200, "{}")
        let notice = try await n.core.deleteHistoryRows([sent, text, received, odd])
        XCTAssertNil(notice)
        XCTAssertEqual(fileDeletes(), ["/v1/file/" + Self.fileIdA, "/v1/file/" + Self.fileIdB])
        for r in [sent, text, received, odd] { XCTAssertNil(try n.core.store.historyRow(r)) }
        let h = w.lastHeaders
        XCTAssertEqual(h["PA-ID"], n.id.text)
        let t = try XCTUnwrap(h["PA-Time"])
        let sig = try XCTUnwrap(B64URL.decode(try XCTUnwrap(h["PA-Sig"])))
        XCTAssertTrue(Signatures.verify(sig, data: Bytes.ascii("PA-FILE1\nDELETE\n/v1/file/" + Self.fileIdB + "\n" + t),
                                        publicKey: n.keys.signer.publicKey))
    }

    /// setting off: the file row goes here only, with no call.
    func testSyncDeletionsOffFileRowCallsNothing() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try n.core.store.setSetting(SettingKey.syncDeletions, "0")
        let row = try fileRow(n, peer: x.id, dir: .outgoing, fileId: Self.fileIdA)
        let notice = try await n.core.deleteHistoryRows([row])
        XCTAssertNil(notice)
        XCTAssertNil(try n.core.store.historyRow(row))
        XCTAssertTrue(fileDeletes().isEmpty)
    }

    /// 404 (already gone) is success: no notice.
    func testSyncDeletionsFileAlreadyGoneHasNoNotice() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let row = try fileRow(n, peer: x.id, dir: .incoming, fileId: Self.fileIdA)
        w.script("DELETE", "/v1/file/", 404, "{\"error\":\"not found\"}")
        let notice = try await n.core.deleteHistoryRows([row])
        XCTAssertNil(notice)
        XCTAssertEqual(fileDeletes().count, 1)
    }

    /// a failed file delete (5xx after the retries, or any other reply): one notice, with the
    /// first failure's reason.
    func testSyncDeletionsFileDeleteFailureNotice() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let a = try fileRow(n, peer: x.id, dir: .outgoing, fileId: Self.fileIdA)
        let b = try fileRow(n, peer: x.id, dir: .incoming, fileId: Self.fileIdB)
        for _ in 0 ..< 3 { w.script("DELETE", "/v1/file/", 503, "{\"error\":\"storage error\"}") }
        w.script("DELETE", "/v1/file/", 403, "{\"error\":\"unapproved\"}")
        let notice = try await n.core.deleteHistoryRows([a, b])
        XCTAssertEqual(notice, "Unable to delete on the relay server.\nThe relay server is not working right now. Try again later.\nIt will be deleted from the relay server when it expires")
        XCTAssertEqual(fileDeletes(), Array(repeating: "/v1/file/" + Self.fileIdA, count: 3) + ["/v1/file/" + Self.fileIdB])
        XCTAssertNil(try n.core.store.historyRow(a))
        XCTAssertNil(try n.core.store.historyRow(b))
    }

    /// the local delete is reported before any relay server file delete starts, so the list
    /// updates at once; a later file delete failure is still the result.
    func testSyncDeletionsLocalDoneBeforeFileDeletes() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let row = try fileRow(n, peer: x.id, dir: .outgoing, fileId: Self.fileIdA)
        w.script("DELETE", "/v1/file/", 403, "{\"error\":\"unapproved\"}")
        final class Seen: @unchecked Sendable {
            let lock = NSLock()
            var calls: [Int] = [], gone: [Bool] = [], notices: [String?] = []
        }
        let seen = Seen()
        let w: FakeWorker = self.w
        let notice = try await n.core.deleteHistoryRows([row], localDone: { local in
            let gone = (try? n.core.store.historyRow(row)) == nil
            let calls = w.calls.filter { $0.0 == "DELETE" && $0.1.hasPrefix("/v1/file/") }.count
            seen.lock.lock(); seen.calls.append(calls); seen.gone.append(gone); seen.notices.append(local); seen.lock.unlock()
        })
        XCTAssertEqual(seen.calls, [0])
        XCTAssertEqual(seen.gone, [true])
        XCTAssertEqual(seen.notices, [nil])
        XCTAssertEqual(fileDeletes().count, 1)
        XCTAssertNotNil(notice)
        XCTAssertTrue(notice!.hasPrefix("Unable to delete on the relay server.\n"))
    }

    /// the del notice is kept when the file delete fails too.
    func testSyncDeletionsDelNoticeWinsOverFileNotice() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        let row = try fileRow(n, peer: x.id, dir: .outgoing, fileId: Self.fileIdA)
        let label = PeerLabel.label(try n.core.store.peer(x.id))
        w.offline = true
        let notice = try await n.core.deleteHistoryRows([row])
        w.offline = false
        XCTAssertEqual(notice, "Unable to delete on \"\(label)\"\nThe relay server could not be reached. Check your internet connection and try again.")
    }

    /// the relay server cannot be reached: the rows stay pending and the notice says why.
    func testSyncDeletionsWorkerFailureKeepsRows() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        _ = try await n.core.send("a", as: .text, to: [x.id], allCount: 1)
        let a = try XCTUnwrap(try n.core.store.history().first { $0.content == "a" })
        let label = PeerLabel.label(try n.core.store.peer(x.id))
        w.offline = true
        var notice = try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertEqual(notice, "Unable to delete on \"\(label)\"\nThe relay server could not be reached. Check your internet connection and try again.")
        w.offline = false
        XCTAssertEqual(try n.core.store.historyRow(a.rowid)?.delPending, [x.id.text])
        w.script("POST", "/v1/send", 400, "{\"error\":\"bad request\"}")
        notice = try await n.core.deleteHistoryRows([a.rowid])
        XCTAssertTrue(notice?.hasPrefix("Unable to delete on \"\(label)\"\n") == true)
        XCTAssertNotNil(try n.core.store.historyRow(a.rowid))
    }

    /// many ids: one delete splits into several del sends, each within the size cap, and the
    /// receiver deletes every row.
    func testSyncDeletionsSplitsOverTheSizeCap() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await pairFully(n, x)
        await n.core.fetchPeers(force: true)
        let ids = (0 ..< 250).map { _ in InnerJSON.newId() }
        var rowids: [Int64] = []
        for id in ids {
            rowids.append(try n.core.store.addMessage(dir: .outgoing, peer: x.id, type: "text", content: "m", n: nil, pairingId: nil,
                                                      read: true, results: nil, now: clock.now, msgId: id))
            _ = try x.core.store.addMessage(dir: .incoming, peer: n.id, type: "text", content: "m", n: nil, pairingId: nil,
                                            read: false, results: nil, now: clock.now, msgId: id)
        }
        let sends = w.count("POST", "/v1/send")
        try await n.core.deleteHistoryRows(rowids)
        let chunks = try InnerJSON.delChunks(ids).count
        XCTAssertGreaterThan(chunks, 1)
        XCTAssertEqual(w.count("POST", "/v1/send"), sends + chunks)
        let pushed = w.take(x.id)
        XCTAssertEqual(pushed.count, chunks)
        XCTAssertTrue(pushed.allSatisfy { $0.utf8.count <= InnerMessage.maxWire })
        for m in pushed { _ = await x.core.receive(m, mode: .nse) }
        XCTAssertTrue(try x.core.store.history().filter { $0.type == "text" }.isEmpty)
        XCTAssertTrue(try n.core.store.history().filter { $0.type == "text" }.isEmpty)
    }

    func testSortedByNameIgnoresCase() {
        XCTAssertEqual(PeerLabel.sortedByName(["gamma", "Beta", "alpha", "Beta2"]) { $0 }, ["alpha", "Beta", "Beta2", "gamma"])
    }
}
