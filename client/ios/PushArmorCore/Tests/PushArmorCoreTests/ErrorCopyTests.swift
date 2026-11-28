import XCTest
@testable import PushArmorCore

/// error texts: action line, then reason line, exact approved words.
final class ErrorCopyTests: XCTestCase {
    func reply(_ status: Int, _ body: String = "{}", retryAfter: String? = nil) -> APIOutcome {
        .reply(APIReply(status: status, body: Data(body.utf8), retryAfterHeader: retryAfter))
    }

    func testActionLines() {
        let lines: [(ErrorCopy.Action, String)] = [
            (.send, "Unable to send."),
            (.sendOne("Ndev"), "Unable to send to \"Ndev\"."),
            (.refresh, "Unable to refresh the device list."),
            (.rename, "Unable to rename this device."),
            (.pair("Ndev"), "Unable to pair with \"Ndev\"."),
            (.cancelPairing("Ndev"), "Unable to cancel pairing with \"Ndev\"."),
            (.confirm("Ndev"), "Unable to confirm \"Ndev\"."),
            (.reject("Ndev"), "Unable to reject \"Ndev\"."),
            (.remove("Ndev"), "Unable to remove \"Ndev\"."),
            (.evict, "Unable to remove the chosen devices."),
            (.logout, "Unable to log out."),
            (.sendCode, "Unable to send the code."),
            (.checkCode, "Unable to check the code."),
            (.login, "Unable to log in."),
            (.loginGoogle, "Unable to log in with Google."),
            (.loginApple, "Unable to log in with Apple."),
            (.prepareLogin, "Unable to start the login."),
            (.deleteAccount, "Unable to delete the account."),
            (.deleteOnOtherDevices, "Unable to delete on your other devices."),
            (.deleteOnThisDevice, "Unable to delete on this device."),
            (.deleteOnRelayServer, "Unable to delete on the relay server."),
            (.changeSetting, "Unable to change this setting."),
            (.turnOnNotifications, "Unable to turn on notifications."),
            (.saveMessage, "Unable to save the message."),
        ]
        for (a, s) in lines { XCTAssertEqual(a.line, s) }
    }

    func testReasonLines() {
        let lines: [(ErrorCopy.Reason, String)] = [
            (.unreachable, "The relay server could not be reached. Check your internet connection and try again."),
            (.serverDown, "The relay server is not working right now. Try again later."),
            (.rateLimited(waitMs: 30_000), "Too many tries. Try again in 30 seconds."),
            (.rateLimited(waitMs: 61_000), "Too many tries. Try again in 2 minutes."),
            (.tooOld, "This version of PushArmor is too old. Update PushArmor to continue."),
            (.removed, "This device was removed from the account. Log in again."),
            (.loggedOut, "This device is logged out. Log in to resume."),
            (.loginExpired, "The login expired. Log in again."),
            (.badLink, "The login link is not valid. Request a new code and try again."),
            (.clockOff, "This device's clock is off by more than 5 minutes. Fix the clock and try again."),
            (.blocked, "This account is blocked."),
            (.wrongCode, "The code is not correct. Check the newest email from PushArmor and try again."),
            (.codeExpired, "The code expired. Request a new code to continue."),
            (.securityCheck, "The security check did not finish. Try again."),
            (.emailSendFailed, "The relay server could not send the email. Try again."),
            (.badEmail, "Only email addresses with plain ASCII characters are supported."),
            (.emailNotVerified, "This Google account has no verified email address."),
            (.notConfirmed(provider: "Google"), "Google did not confirm the login. Try again."),
            (.notConfirmed(provider: "Apple"), "Apple did not confirm the login. Try again."),
            (.windowClosed, "The login window was closed. Try again."),
            (.badReply, "The relay server sent a reply this device cannot use. Try again."),
            (.refused, "The relay server did not accept the request. Update PushArmor and try again."),
            (.tooLong, "The message is longer than 2000 characters."),
            (.notificationsUnavailable,
             "Notifications are not available on this device. Allow notifications for PushArmor in iOS Settings, then try again."),
            (.keysUnusable, "This device's security keys cannot be used right now. Restart the device and try again."),
            (.storageFull, "Storage is full. Free some space and try again."),
            (.saveFailed, "PushArmor could not save its data on this device. Restart PushArmor and try again."),
            (.pushRejected, "Its push service did not accept the message. Try again later."),
            (.pushNotSupported, "This device's push service is not supported yet."),
            (.notReady, "It has not finished turning on notifications. Open PushArmor on it."),
            (.unknown, "Try again."),
        ]
        for (r, s) in lines {
            XCTAssertEqual(r.line, s)
            let t = ErrorCopy.text(.rename, r)
            XCTAssertEqual(t, "Unable to rename this device.\n" + s)
            XCTAssertTrue(t.unicodeScalars.allSatisfy { $0.isASCII }, t)
            for l in t.split(separator: "\n") { XCTAssertFalse(l.hasPrefix("\""), t) }
        }
    }

    func testReasonFromReplies() {
        XCTAssertEqual(ErrorCopy.reason(from: nil), .unreachable)
        XCTAssertEqual(ErrorCopy.reason(from: .network), .unreachable)
        XCTAssertEqual(ErrorCopy.reason(from: reply(503)), .serverDown)
        XCTAssertEqual(ErrorCopy.reason(from: reply(500)), .serverDown)
        XCTAssertEqual(ErrorCopy.reason(from: reply(429, "{}", retryAfter: "42")), .rateLimited(waitMs: 42_000))
        // a JSON-only retry_after is no longer the wait
        XCTAssertEqual(ErrorCopy.reason(from: reply(429, "{\"retry_after\":42}")), .rateLimited(waitMs: 60_000))
        XCTAssertEqual(ErrorCopy.reason(from: reply(429)), .rateLimited(waitMs: 60_000))
        XCTAssertEqual(ErrorCopy.reason(from: reply(426)), .tooOld)
        XCTAssertEqual(ErrorCopy.reason(from: reply(413, "{\"error\":\"too large\"}")), .tooLong)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"clock skew\"}")), .clockOff)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"unknown peer\"}")), .removed)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"logged out\"}")), .loggedOut)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"invalid client signature\"}")), .refused)
        XCTAssertEqual(ErrorCopy.reason(from: reply(400, "{\"error\":\"bad request\"}")), .refused)
        XCTAssertEqual(ErrorCopy.reason(from: reply(404)), .refused)
        XCTAssertEqual(ErrorCopy.reason(from: reply(405)), .refused)
        XCTAssertEqual(ErrorCopy.reason(from: reply(400, "{\"error\":\"push endpoint not allowed\"}")), .pushNotSupported)
        XCTAssertEqual(ErrorCopy.reason(from: reply(200, "x")), .badReply)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"ticket expired\"}")), .loginExpired)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"invalid ticket\"}")), .badLink)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"bad ticket\"}")), .badLink)
        XCTAssertEqual(ErrorCopy.reason(from: reply(403, "{\"error\":\"banned\"}")), .blocked)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"wrong code\"}")), .wrongCode)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"code expired\"}")), .codeExpired)
        XCTAssertEqual(ErrorCopy.reason(from: reply(403, "{\"error\":\"turnstile failed\"}")), .securityCheck)
        XCTAssertEqual(ErrorCopy.reason(from: reply(502, "{\"error\":\"email send failed\"}")), .emailSendFailed)
        XCTAssertEqual(ErrorCopy.reason(from: reply(502)), .serverDown)
        XCTAssertEqual(ErrorCopy.reason(from: reply(400, "{\"error\":\"bad email\"}")), .badEmail)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"email not verified\"}")), .emailNotVerified)
        XCTAssertEqual(ErrorCopy.reason(from: reply(401, "{\"error\":\"invalid id_token\"}"), provider: "Google"),
                       .notConfirmed(provider: "Google"))
        XCTAssertEqual(ErrorCopy.reason(from: reply(409, "{\"error\":\"other\"}")), .unknown)
    }

    /// a failed id check is not a removal: the not-accepted line, never the removed line.
    func testBadIdIsNotRemoval() {
        let r = ErrorCopy.reason(from: reply(401, "{\"error\":\"bad id\"}"))
        XCTAssertEqual(r, .refused)
        XCTAssertNotEqual(r, .removed)
        XCTAssertEqual(ErrorCopy.text(.refresh, r),
                       "Unable to refresh the device list.\nThe relay server did not accept the request. Update PushArmor and try again.")
    }

    func testLocalErrors() {
        XCTAssertEqual(ErrorCopy.reason(local: DBError.sql(13, "database or disk is full")), .storageFull)
        XCTAssertEqual(ErrorCopy.reason(local: DBError.sql(10, "disk I/O error")), .saveFailed)
        XCTAssertEqual(ErrorCopy.reason(local: DBError.open("x")), .saveFailed)
        XCTAssertEqual(ErrorCopy.reason(local: Core.CoreError.notPinned), .unknown)
    }

    /// a rename shows the name rule only for a bad name; any other failure says why.
    func testRenameFailText() {
        XCTAssertEqual(ErrorCopy.renameFailText("a\"b", .success(.network)), "Invalid characters")
        XCTAssertEqual(ErrorCopy.renameFailText("a!", .success(.network)), "Invalid characters")
        XCTAssertEqual(ErrorCopy.renameFailText("-a", .success(.network)), "Invalid characters")
        XCTAssertEqual(ErrorCopy.renameFailText("", .success(.network)), "Name too short")
        XCTAssertNil(ErrorCopy.renameFailText("Ndev", .success(reply(200))))
        XCTAssertEqual(ErrorCopy.renameFailText("Ndev", .success(.network)),
                       "Unable to rename this device.\nThe relay server could not be reached. Check your internet connection and try again.")
        XCTAssertEqual(ErrorCopy.renameFailText("Ndev", .success(reply(503))),
                       "Unable to rename this device.\nThe relay server is not working right now. Try again later.")
        XCTAssertEqual(ErrorCopy.renameFailText("Ndev", .success(.keysUnusable)),
                       "Unable to rename this device.\nThis device's security keys cannot be used right now. Restart the device and try again.")
        XCTAssertEqual(ErrorCopy.renameFailText("Ndev", .failure(Core.CoreError.notPinned)), "Unable to rename this device.\nTry again.")
        XCTAssertEqual(ErrorCopy.renameFailText("Ndev", .failure(DBError.sql(13, "full"))),
                       "Unable to rename this device.\nStorage is full. Free some space and try again.")
    }
    func testPairingKeepsTheErrorWord() {
        func t(_ s: Int, _ w: String) -> String? { Core.pairAgainToast(.success(.error(s, w)), name: "Laptop") }
        XCTAssertEqual(t(401, "clock skew"),
                       "Unable to pair with \"Laptop\".\nThis device's clock is off by more than 5 minutes. Fix the clock and try again.")
        XCTAssertEqual(t(401, "logged out"), "Unable to pair with \"Laptop\".\nThis device is logged out. Log in to resume.")
        XCTAssertEqual(t(401, "unknown peer"), "Unable to pair with \"Laptop\".\nThis device was removed from the account. Log in again.")
        XCTAssertEqual(Core.failText(ApproveOutcome.error(401, "clock skew"), .confirm("Laptop")),
                       "Unable to confirm \"Laptop\".\nThis device's clock is off by more than 5 minutes. Fix the clock and try again.")
        XCTAssertEqual(Core.failText(ApproveOutcome.error(401, "logged out"), .reject("Laptop")),
                       "Unable to reject \"Laptop\".\nThis device is logged out. Log in to resume.")
        XCTAssertEqual(Core.failText(ApproveOutcome.error(401, "unknown peer"), .reject("Laptop")),
                       "Unable to reject \"Laptop\".\nThis device was removed from the account. Log in again.")
    }

    func testTokenNetworkFailureSaysUnreachable() {
        XCTAssertEqual(ErrorCopy.tokenFailReason(URLError(.notConnectedToInternet), provider: "Google"), .unreachable)
        XCTAssertEqual(ErrorCopy.tokenFailReason(URLError(.timedOut), provider: "Google"), .unreachable)
        let wrapped = NSError(domain: "com.apple.AuthenticationServices.AuthorizationError", code: 1000,
                              userInfo: [NSUnderlyingErrorKey: URLError(.networkConnectionLost) as NSError])
        XCTAssertEqual(ErrorCopy.tokenFailReason(wrapped, provider: "Apple"), .unreachable)
        XCTAssertEqual(ErrorCopy.tokenFailReason(NSError(domain: "x", code: 1), provider: "Apple"), .notConfirmed(provider: "Apple"))
        XCTAssertEqual(ErrorCopy.tokenFailReason(nil, provider: "Google"), .notConfirmed(provider: "Google"))
        XCTAssertEqual(ErrorCopy.text(.loginGoogle, ErrorCopy.tokenFailReason(URLError(.notConnectedToInternet), provider: "Google")),
                       "Unable to log in with Google.\nThe relay server could not be reached. Check your internet connection and try again.")
    }

    /// The step captions, as approved.
    func testStepCaptions() {
        XCTAssertEqual([S.stepSendingCode, S.stepCheckingCode, S.stepSettingUp, S.stepLoadingDevices],
                       ["Sending the code", "Checking the code", "Setting up this device", "Loading your devices"])
        XCTAssertEqual(S.stepRemoving(["Pixel"]), "Removing \"Pixel\"")
        XCTAssertEqual([S.stepLoggingIn, S.stepLoggingOut, S.stepDeletingAccount, S.stepUpdatingDevices],
                       ["Logging in", "Logging out", "Deleting your account", "Updating devices"])
    }

    /// Save to Files: a cancel shows nothing, a full disk says so, anything else asks to try again.
    func testSaveFailText() {
        XCTAssertNil(ErrorCopy.saveFailText(CocoaError(.userCancelled)))
        XCTAssertEqual(ErrorCopy.saveFailText(CocoaError(.fileWriteOutOfSpace)),
                       "Unable to save the message.\nStorage is full. Free some space and try again.")
        XCTAssertEqual(ErrorCopy.saveFailText(CocoaError(.fileWriteUnknown)), "Unable to save the message.\nTry again.")
        struct OtherError: Error {}
        XCTAssertEqual(ErrorCopy.saveFailText(OtherError()), "Unable to save the message.\nTry again.")
    }

    /// Fixed texts copied from the other clients.
    func testFixedTexts() {
        XCTAssertEqual(ErrorCopy.Action.cancelPairing(S.aPeer).line, "Unable to cancel pairing with A device.")
        XCTAssertEqual(S.noAppLink, "No app can open this URL.")
        XCTAssertEqual(S.unreachable, "Unreachable.")
        XCTAssertEqual(S.loggedOutBadge, "Logged out.")
        XCTAssertEqual(S.noAppDial, "No app can call this number.")
        XCTAssertTrue(S.keysBrokenBody.contains("You will then log in again"))
        XCTAssertFalse(S.keysBrokenBody.contains("sign in"))
    }

    func testGreyedChipTapSaysWhy() {
        let to = "Unable to send to \"Tablet\".\n"
        XCTAssertEqual(ErrorCopy.greyedText("Tablet", note: "Logged out"),
                       to + "That device is logged out. Log in on that device to receive messages.")
        XCTAssertEqual(ErrorCopy.greyedText("Tablet", note: "Send only"),
                       to + "It has not listened recently. Run pusharmor listen on it.")
        XCTAssertEqual(ErrorCopy.greyedText("Tablet", note: "(missing)"), to + "It is no longer on this account.")
        XCTAssertEqual(ErrorCopy.greyedText("Tablet", note: S.notPairedOn("Tablet")),
                       to + "It is not paired with this device. Pair with it to send it messages.")
        XCTAssertEqual(ErrorCopy.greyedText("Tablet", note: S.declinedBy("Tablet")),
                       to + "It rejected this device. Pair with it again to send it messages.")
        XCTAssertEqual(ErrorCopy.greyedText("Tablet", note: nil), to + "It cannot be reached right now. Try again later.")
    }
}
