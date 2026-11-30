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
    func testRemoveAndApproveErrorsOffTheMainScreenShowOnTheMainScreen() throws {
        let model = AppModel()
        model.phase = .signedOut
        let t = ErrorCopy.text(.remove("Laptop"), .unreachable)
        model.showOnMain(t)
        XCTAssertNil(model.toast)
        model.phase = .main
        XCTAssertEqual(model.toast, t)
        model.toast = nil
        model.phase = .main
        XCTAssertNil(model.toast)
        let app = try source("App/AppModel.swift")
        XCTAssertTrue(app.contains("if let t = Core.failText(out, .remove(label(p))) { showOnMain(t) }"))
        XCTAssertTrue(app.contains("reload()\n            if let t = Core.failText(r, .confirm(label(p))) { showOnMain(t) }"))
        XCTAssertFalse(app.contains("if phase == .main, let t = Core.failText(out, .remove(label(p)))"))
    }
}
