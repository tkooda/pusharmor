import XCTest
import UIKit
import PushArmorCore
@testable import PushArmor

/// A tap on a paired device in the Devices list copies its device ID and shows "Device ID copied";
/// it does not open the Send screen.
@MainActor
final class DeviceTapSendTests: XCTestCase {
    private func source(_ path: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(path)
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testTheTapCopiesTheDeviceId() throws {
        let peers = try source("App/Views/PeersView.swift")
        XCTAssertTrue(peers.contains(".onTapGesture { if greyed { Task { await model.tapGreyed() } } else { model.copyDeviceId(p.id.raw) } }"))
        XCTAssertTrue(peers.contains(".accessibilityHint(greyed ? \"\" : \"Copies the device ID\")"))
        XCTAssertFalse(peers.contains("openSend"))
        XCTAssertFalse(try source("App/AppModel.swift").contains("openSend"))
        XCTAssertFalse(try source("App/Views/MainView.swift").contains("model.sendTo"))
        XCTAssertFalse(try source("App/Views/ComposeView.swift").contains("model.sendTo"))
    }

    /// Every device row copies its ID on a tap: the pairing and waiting cards and the rejected rows too.
    func testEveryDeviceRowCopiesTheIdOnTap() throws {
        let peers = try source("App/Views/PeersView.swift")
        XCTAssertEqual(peers.components(separatedBy: ".onTapGesture { model.copyDeviceId(p.id.raw) }").count - 1, 2)
        XCTAssertEqual(peers.components(separatedBy: ".accessibilityHint(\"Copies the device ID\")").count - 1, 2)
    }

    func testTheCopyPutsThePeerIdOnThePasteboardAndToasts() {
        let model = AppModel()
        let raw = Data([0x10] + [UInt8](repeating: 3, count: 29))
        model.copyDeviceId(raw)
        XCTAssertEqual(UIPasteboard.general.string, Ids.deviceId(raw))
        XCTAssertEqual(model.toast, "Device ID copied")
    }

    /// History is unchanged: no tap there copies a device ID.
    func testHistoryHasNoDeviceIdCopy() throws {
        XCTAssertFalse(try source("App/Views/HistoryView.swift").contains("copyDeviceId"))
        XCTAssertFalse(try source("PushArmorCore/Sources/PushArmorCore/HistoryRecipients.swift").contains("let id"))
    }
}
