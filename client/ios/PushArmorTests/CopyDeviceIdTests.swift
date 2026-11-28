import XCTest
import UIKit
import PushArmorCore
@testable import PushArmor

/// A tap on a device's name or ID copies its device ID and shows the toast.
@MainActor
final class CopyDeviceIdTests: XCTestCase {
    func testCopyDeviceIdPutsTheIdOnThePasteboardAndToasts() {
        let model = AppModel()
        let raw = Data(repeating: 7, count: 16)
        model.copyDeviceId(raw)
        XCTAssertEqual(UIPasteboard.general.string, Ids.deviceId(raw))
        XCTAssertEqual(model.toast, "Device ID copied")
    }
}
