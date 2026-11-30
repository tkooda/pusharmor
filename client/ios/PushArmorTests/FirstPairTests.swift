import XCTest
import PushArmorCore
@testable import PushArmor

/// the first-pair steps show in Devices while no device is paired, list the
/// devices waiting to pair, go once a pairing completes, and come back when the last one is removed.
@MainActor
final class FirstPairTests: XCTestCase {
    func testFirstPairFollowsPairedDevices() throws {
        let store = try ScreenshotSample.makeStore()
        let model = AppModel()
        model.peers = try store.peers()
        XCTAssertFalse(model.needsFirstPair)   // the sample has paired devices

        // zero devices
        try store.db.exec("DELETE FROM peers")
        model.peers = try store.peers()
        XCTAssertTrue(model.needsFirstPair)
        XCTAssertTrue(model.waitingToPair.isEmpty)

        // a device waiting to pair
        let id = String(repeating: "N", count: 40)
        try store.db.exec("""
            INSERT INTO peers (id, state, listed, reachable, platform, created, name, name_n)
            VALUES (?, 'unruled', 1, 1, 'chrome', 1761300000, 'New laptop', 1)
            """, [.text(id)])
        model.peers = try store.peers()
        XCTAssertTrue(model.needsFirstPair)
        XCTAssertEqual(model.waitingToPair.map { $0.id.text }, [id])

        // the pairing completes: the tabs return
        try store.db.exec("UPDATE peers SET state = 'approved', sign_pub = ?, enc_pub = ?, pairing_id = ? WHERE id = ?",
                          [.blob(Data(repeating: 2, count: 65)), .blob(Data(repeating: 3, count: 65)),
                           .blob(Data(repeating: 1, count: 16)), .text(id)])
        model.peers = try store.peers()
        XCTAssertFalse(model.needsFirstPair)
        XCTAssertTrue(model.waitingToPair.isEmpty)

        // the last paired device removed: the first-pair screen again
        try store.db.exec("UPDATE peers SET state = 'removed', sign_pub = NULL, enc_pub = NULL, pairing_id = NULL")
        model.peers = try store.peers()
        XCTAssertTrue(model.needsFirstPair)
        XCTAssertTrue(model.waitingToPair.isEmpty)
    }

    /// A reply that gives up while another screen shows: the pairing error shows when the main screen appears, once.
    func testReplyGiveUpOffTheMainScreenShowsOnTheMainScreen() throws {
        let store = try ScreenshotSample.makeStore()
        let p = try XCTUnwrap(store.peers().first)
        let model = AppModel()
        model.peers = [p]
        model.phase = .signedOut
        model.replyGaveUp(p.id, .result("failed"))
        XCTAssertNil(model.toast)
        model.phase = .main
        let t = try XCTUnwrap(Core.pairAgainToast(.success(.result("failed")), name: model.label(p)))
        XCTAssertEqual(model.toast, t)
        model.toast = nil
        model.phase = .main
        XCTAssertNil(model.toast)
    }

    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A Remove or Codes match failure while another screen shows: the error shows when the main screen appears, once.
    func testRemoveAndApproveErrorsOffTheMainScreenShowOnTheMainScreen() async throws {
        let store = try ScreenshotSample.makeStore()
        let p = try XCTUnwrap(store.peers().first)
        let model = AppModel()
        model.peers = [p]
        model.phase = .signedOut
        let t = ErrorCopy.text(.remove("Laptop"), .unreachable)
        model.showOnMain(t)
        XCTAssertNil(model.toast)
        model.phase = .main
        XCTAssertEqual(model.toast, t)
        model.toast = nil
        model.phase = .main
        XCTAssertNil(model.toast)
        // Codes match with no Core: the failure is held, then shows on the main screen
        model.phase = .signedOut
        _ = await model.approve(p)
        XCTAssertNil(model.toast)
        model.phase = .main
        XCTAssertEqual(model.toast, Core.failText(nil as ApproveOutcome?, .confirm(model.label(p))))
        // Remove and Send again on Codes match return at once with no Core, so only their source is checked
        let app = try source("App/AppModel.swift")
        XCTAssertFalse(app.contains("phase == .main, let t = Core.failText"))
    }

    /// A Reject failure while another screen shows: the error shows when the main screen appears.
    func testRejectErrorOffTheMainScreenShowsOnTheMainScreen() async throws {
        let store = try ScreenshotSample.makeStore()
        let p = try XCTUnwrap(store.peers().first)
        let model = AppModel()
        model.peers = [p]
        model.phase = .signedOut
        await model.deny(p)                                                 // no Core: the reject fails
        XCTAssertNil(model.toast)
        model.phase = .main
        XCTAssertEqual(model.toast, Core.failText(nil as ApproveOutcome?, .reject(model.label(p))))
    }

    /// Two errors held off the main screen: both show, in turn, each when the banner before it goes.
    func testHeldErrorsShowInTurn() {
        let model = AppModel()
        model.phase = .signedOut
        let a = ErrorCopy.text(.remove("Laptop"), .unreachable)
        let b = ErrorCopy.text(.remove("Phone"), .unreachable)
        model.showOnMain(a)
        model.showOnMain(b)
        model.phase = .main
        XCTAssertEqual(model.toast, a)
        model.toast = nil
        XCTAssertEqual(model.toast, b)
        model.toast = nil
        XCTAssertNil(model.toast)
    }

    /// Log out drops the held errors: none shows after the next log in.
    func testLogOutDropsHeldErrors() async {
        let model = AppModel()
        model.phase = .signedOut
        model.showOnMain(ErrorCopy.text(.remove("Laptop"), .unreachable))
        await model.signOut()
        model.phase = .main
        XCTAssertNil(model.toast)
    }

    /// A log out from another device, and an account delete or removal, also drop the held errors:
    /// none shows after the next log in.
    func testSessionEndDropsHeldErrors() {
        for end in [AppModel.Phase.signedOut, .removed] {
            let model = AppModel()
            model.phase = .nameDevice
            model.showOnMain(ErrorCopy.text(.remove("Laptop"), .unreachable))
            model.phase = end                                               // as reload() or route() sets it
            model.phase = .main
            XCTAssertNil(model.toast)
        }
    }

    /// A Reject, Codes match, or Remove request in flight across a log out: its failure comes in
    /// a later session and is dropped, so it does not show after the next log in.
    func testRequestErrorOfAnEndedSessionIsDropped() throws {
        let t = ErrorCopy.text(.remove("Laptop"), .unreachable)
        for end in [AppModel.Phase.signedOut, .removed] {
            let model = AppModel()
            model.phase = .nameDevice
            let s = model.session                                           // the request starts
            model.phase = end                                               // the session ends while it runs
            model.phase = .main                                             // the next log in
            model.showOnMain(t, from: s)                                    // then it fails
            XCTAssertNil(model.toast)
            model.phase = .nameDevice
            model.phase = .main
            XCTAssertNil(model.toast)
        }
        // a failure in the session it started in still shows
        let model = AppModel()
        model.phase = .main
        model.showOnMain(t, from: model.session)
        XCTAssertEqual(model.toast, t)
        // each of these requests passes the session it started in
        let app = try source("App/AppModel.swift")
        for k in [".remove(label(p))) { showOnMain(t, from: s) }", ".reject(label(p))) { showOnMain(t, from: s) }"] {
            XCTAssertTrue(app.contains(k), k)
        }
        XCTAssertEqual(app.components(separatedBy: ".confirm(label(p))) { showOnMain(t, from: s) }").count, 3)
    }

    /// A switch to another account ends the session before the new account's screen shows:
    /// held errors of the account before do not show, and its requests' errors are dropped.
    func testAccountSwitchEndsTheSession() throws {
        let app = try source("App/AppModel.swift")
        let start = try XCTUnwrap(app.range(of: "private func afterSwitch() async {"))
        let end = try XCTUnwrap(app.range(of: "await route()", range: start.upperBound..<app.endIndex))
        let body = app[start.upperBound..<end.lowerBound]
        XCTAssertTrue(body.contains("endSession()"))
    }
}
