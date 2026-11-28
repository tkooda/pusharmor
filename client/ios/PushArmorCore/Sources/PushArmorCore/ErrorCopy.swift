import Foundation

/// Error texts: line 1 says what could not be done, line 2 says why and what to do next.
/// Device names are in straight double quotes and never start a text.
public enum ErrorCopy {
    /// Line 1: the action that did not complete.
    public enum Action: Equatable, Sendable {
        case send
        case sendOne(String)
        case refresh
        case rename
        case pair(String)
        case cancelPairing(String)
        case confirm(String)
        case reject(String)
        case remove(String)
        case evict
        case logout
        case sendCode
        case checkCode
        case login
        case loginGoogle
        case loginApple
        case prepareLogin
        case deleteAccount
        /// Deleting History rows while Sync deletions could not reach the other devices.
        case deleteOnOtherDevices
        /// Deleting History rows failed in this device's own data.
        case deleteOnThisDevice
        /// Deleting a file row's file on the relay server with Sync deletions on.
        case deleteOnRelayServer
        case changeSetting
        case turnOnNotifications
        case saveMessage

        public var line: String {
            switch self {
            case .send: return "Unable to send."
            case .sendOne(let x): return "Unable to send to \"\(x)\"."
            case .refresh: return "Unable to refresh the device list."
            case .rename: return "Unable to rename this device."
            case .pair(let x): return "Unable to pair with \"\(x)\"."
            case .cancelPairing(let x): return "Unable to cancel pairing with " + S.quoted(x) + "."
            case .confirm(let x): return "Unable to confirm \"\(x)\"."
            case .reject(let x): return "Unable to reject \"\(x)\"."
            case .remove(let x): return "Unable to remove \"\(x)\"."
            case .evict: return "Unable to remove the chosen devices."
            case .logout: return "Unable to log out."
            case .sendCode: return "Unable to send the code."
            case .checkCode: return "Unable to check the code."
            case .login: return "Unable to log in."
            case .loginGoogle: return "Unable to log in with Google."
            case .loginApple: return "Unable to log in with Apple."
            case .prepareLogin: return "Unable to start the login."
            case .deleteAccount: return "Unable to delete the account."
            case .deleteOnOtherDevices: return "Unable to delete on your other devices."
            case .deleteOnThisDevice: return "Unable to delete on this device."
            case .deleteOnRelayServer: return "Unable to delete on the relay server."
            case .changeSetting: return "Unable to change this setting."
            case .turnOnNotifications: return "Unable to turn on notifications."
            case .saveMessage: return "Unable to save the message."
            }
        }
    }

    /// Line 2: why, and the next step.
    public enum Reason: Equatable, Sendable {
        case unreachable
        case serverDown
        case rateLimited(waitMs: Int)
        case tooOld
        case removed
        case loggedOut
        case loginExpired
        case badLink
        case clockOff
        case blocked
        case wrongCode
        case codeExpired
        case securityCheck
        case emailSendFailed
        case badEmail
        case emailNotVerified
        case notConfirmed(provider: String)
        case windowClosed
        case badReply
        case refused
        case tooLong
        case notificationsUnavailable
        case appleUnreachable
        case googleUnavailable
        case keysUnusable
        case storageFull
        case saveFailed
        case pushRejected
        case pushNotSupported
        case notReady
        /// The login is for the account of `email`; `active` is this device's account.
        case otherLogin(email: String)
        case deleteOtherAccount(email: String)
        case otherAccount
        case unknown

        public var line: String {
            switch self {
            case .unreachable: return "The relay server could not be reached. Check your internet connection and try again."
            case .serverDown: return "The relay server is not working right now. Try again later."
            case .rateLimited(let ms):
                // a long wait names the time it ends, in local time
                if ms >= S.longWaitMs { return "The relay server asked to wait until \(S.localTime(afterMs: ms)). Try again after that." }
                return "Too many tries. Try again in \(S.wait(ms: ms))."
            case .tooOld: return "This version of PushArmor is too old. Update PushArmor to continue."
            case .removed: return "This device was removed from the account. Log in again."
            case .loggedOut: return "This device is logged out. Log in to resume."
            case .loginExpired: return "The login expired. Log in again."
            case .badLink: return "The login link is not valid. Request a new code and try again."
            case .clockOff: return "This device's clock is off by more than 5 minutes. Fix the clock and try again."
            case .blocked: return "This account is blocked."
            case .wrongCode: return "The code is not correct. Check the newest email from PushArmor and try again."
            case .codeExpired: return "The code expired. Request a new code to continue."
            case .securityCheck: return "The security check did not finish. Try again."
            case .emailSendFailed: return "The relay server could not send the email. Try again."
            case .badEmail: return "Only email addresses with plain ASCII characters are supported."
            case .emailNotVerified: return "This Google account has no verified email address."
            case .notConfirmed(let p): return "\(p) did not confirm the login. Try again."
            case .windowClosed: return "The login window was closed. Try again."
            case .badReply: return "The relay server sent a reply this device cannot use. Try again."
            case .refused: return "The relay server did not accept the request. Update PushArmor and try again."
            case .tooLong: return "The message is longer than 2000 characters."
            case .notificationsUnavailable:
                return "Notifications are not available on this device. Allow notifications for PushArmor in iOS Settings, then try again."
            case .appleUnreachable:
                return "Apple's notification service could not be reached. Check your internet connection and try again."
            case .googleUnavailable: return "Google login is not available in this version. Update PushArmor."
            case .keysUnusable: return "This device's security keys cannot be used right now. Restart the device and try again."
            case .storageFull: return "Storage is full. Free some space and try again."
            case .saveFailed: return "PushArmor could not save its data on this device. Restart PushArmor and try again."
            case .pushRejected: return "Its push service did not accept the message. Try again later."
            case .pushNotSupported: return "This device's push service is not supported yet."
            case .notReady: return "It has not finished turning on notifications. Open PushArmor on it."
            case .otherLogin(let b): return "To finish logging in as \"\(b)\", log in again."
            case .deleteOtherAccount(let b): return "This login is for \"\(b)\", not the account on this device. Log in with the account you want to delete."
            case .otherAccount: return "This login is for another account."
            case .unknown: return "Try again."
            }
        }
    }

    /// The two-line text.
    public static func text(_ a: Action, _ r: Reason) -> String { a.line + "\n" + r.line }

    /// The reason for a call outcome; nil or no reply = could not be reached. A 2xx reply
    /// reaches here only when its body could not be used. `provider` names the sign-in
    /// service for a refused id token.
    public static func reason(from out: APIOutcome?, provider: String? = nil) -> Reason {
        if out?.isKeysUnusable == true { return .keysUnusable }
        guard let r = out?.reply else { return .unreachable }
        return reason(status: r.status, error: r.error, retryAfter: r.retryAfter, provider: provider)
    }

    /// The reason for one Worker reply status and error word. A failed id check (401
    /// "bad id") is not a removal: the relay server did not accept the request.
    public static func reason(status: Int, error: String?, retryAfter: Int? = nil, provider: String? = nil) -> Reason {
        switch (status, error) {
        case (200 ..< 300, _): return .badReply
        case (426, _): return .tooOld
        case (429, _): return .rateLimited(waitMs: (retryAfter ?? 60) * 1000)
        case (413, _): return .tooLong
        case (401, "clock skew"?): return .clockOff
        case (401, "unknown peer"?): return .removed
        case (401, "logged out"?): return .loggedOut
        case (401, "bad id"?): return .refused
        case (401, "invalid client signature"?): return .refused
        case (401, "ticket expired"?): return .loginExpired
        case (401, "invalid ticket"?), (401, "bad ticket"?): return .badLink
        case (401, "account mismatch"?): return .otherAccount
        case (401, "wrong code"?): return .wrongCode
        case (401, "code expired"?): return .codeExpired
        case (401, "email not verified"?): return .emailNotVerified
        case (401, "invalid id_token"?): return provider.map { Reason.notConfirmed(provider: $0) } ?? .unknown
        case (403, "banned"?): return .blocked
        case (403, "turnstile failed"?): return .securityCheck
        case (400, "bad email"?): return .badEmail
        case (400, "push endpoint not allowed"?): return .pushNotSupported
        case (400, "bad request"?), (404, _), (405, _): return .refused
        case (502, "email send failed"?): return .emailSendFailed
        case (500 ..< 600, _): return .serverDown
        default: return .unknown
        }
    }

    /// The reason when Google or Apple gave no id token: a network error (also as an
    /// underlying error) = could not be reached, else `provider` did not confirm the login.
    public static func tokenFailReason(_ e: Error?, provider: String) -> Reason {
        var cur = e.map { $0 as NSError }
        while let n = cur {
            if n.domain == NSURLErrorDomain { return .unreachable }
            cur = n.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return .notConfirmed(provider: provider)
    }

    /// The toast after a rename of this device, nil when it went through: "Invalid characters",
    /// "Name too long", or "Name too short" for a bad name, else "Unable to rename this device." and the reason.
    public static func renameFailText(_ name: String, _ result: Result<APIOutcome, Error>) -> String? {
        if let e = DeviceName.inputError(name) { return e }
        switch result {
        case .success(let out):
            if out.reply?.ok == true { return nil }
            return text(.rename, reason(from: out))
        case .failure(let e):
            return text(.rename, reason(local: e))
        }
    }

    /// The toast after Refresh, nil when the device list came back (or no call was made) and
    /// the push update `push` went through (or none was needed).
    public static func refreshFailText(_ out: APIOutcome?, push: APIOutcome? = nil) -> String? {
        if let out = out, !Core.fetchOk(out) { return text(.refresh, reason(from: out)) }
        guard let push = push, push.reply?.ok != true else { return nil }
        return text(.turnOnNotifications, reason(from: push))
    }

    /// The two lines for one chosen device that did not get a send; nil when it did. A
    /// result word this version does not know reads as not ready yet.
    public static func sendResultText(_ word: String, _ x: String) -> String? {
        let sendTo = Action.sendOne(x).line
        switch word {
        case "sent": return nil
        case "gone": return "Unable to deliver message to \"\(x)\".\nOpen PushArmor on it to resolve."
        case "logged out": return sendTo + "\nThat device is logged out. Log in on that device to receive messages."
        case "not listening": return sendTo + "\nIt has not listened recently. Run pusharmor listen on it."
        case "unapproved": return sendTo + "\nIt is not paired with this device. Pair with it to send it messages."
        case "denied": return sendTo + "\nIt isn't paired with this device."
        case "unknown": return sendTo + "\nIt is no longer on this account."
        default: return text(.sendOne(x), word.hasPrefix("failed:") ? .pushRejected : .notReady)
        }
    }

    /// The two lines when a greyed device chip on the Send screen is tapped: the chip's note
    /// ("Logged out", "Send only", "(missing)", "Not paired on ...", "Rejected by ...") gives the reason.
    public static func greyedText(_ x: String, note: String?) -> String {
        let sendTo = Action.sendOne(x).line
        switch note {
        case "Logged out"?: return sendResultText("logged out", x) ?? sendTo
        case "Send only"?: return sendResultText("not listening", x) ?? sendTo
        case "(missing)"?: return sendResultText("unknown", x) ?? sendTo
        case let n? where n.hasPrefix("Not paired on "): return sendResultText("unapproved", x) ?? sendTo
        case let n? where n.hasPrefix("Rejected by "):
            return sendTo + "\nIt rejected this device. Pair with it again to send it messages."
        default: return sendTo + "\nIt cannot be reached right now. Try again later."
        }
    }

    /// The toast for a send that threw: "Unable to send." and the reason.
    public static func sendFailText(_ e: Error) -> String {
        switch e as? Core.SendError {
        case .rejected(let r)?: return text(.send, r)
        case .clockOff?: return text(.send, .clockOff)
        case .tooLong?: return text(.send, .tooLong)
        default: return text(.send, reason(local: e))
        }
    }

    /// Delete of History rows: the del send failed (rows kept) or the local delete failed.
    public static func deleteFailText(_ a: Action, _ e: Error) -> String {
        switch e as? Core.SendError {
        case .rejected(let r)?: return text(a, r)
        case .clockOff?: return text(a, .clockOff)
        default: return text(a, reason(local: e))
        }
    }

    /// The notice after a delete, nil when every device took it: one device by name with line
    /// 2 of its send result text (or of `error` when its del call failed), or the names of
    /// several.
    public static func deleteResultText(_ failed: [(name: String, word: String)], error: Error? = nil) -> String? {
        guard let f = failed.first else { return nil }
        guard failed.count == 1 else { return "Unable to delete on " + quotedList(failed.map { $0.name }) }
        let line = "Unable to delete on \"\(f.name)\""
        if f.word == Core.delCallFailed, let e = error {
            let t = deleteFailText(.deleteOnOtherDevices, e)
            guard let i = t.firstIndex(of: "\n") else { return line }
            return line + String(t[i...])
        }
        guard let t = sendResultText(f.word, f.name), let i = t.firstIndex(of: "\n") else { return line }
        return line + String(t[i...])
    }

    /// "\"A\" and \"B\"", "\"A\", \"B\", and \"C\"".
    public static func quotedList(_ names: [String]) -> String {
        let q = names.map { "\"\($0)\"" }
        if q.count <= 2 { return q.joined(separator: " and ") }
        return q.dropLast().joined(separator: ", ") + ", and " + q[q.count - 1]
    }

    /// The toast after Save to Files, nil when the user cancelled: a full disk says so,
    /// else a plain retry.
    public static func saveFailText(_ e: Error) -> String? {
        guard let c = e as? CocoaError else { return text(.saveMessage, .unknown) }
        if c.code == .userCancelled { return nil }
        return text(.saveMessage, c.code == .fileWriteOutOfSpace ? .storageFull : .unknown)
    }

    /// The reason for a local data error: SQLITE_FULL = storage full, any other store error =
    /// could not save.
    public static func reason(local e: Error) -> Reason {
        if case DBError.sql(let code, _)? = e as? DBError, code & 0xff == 13 { return .storageFull }
        if e is DBError { return .saveFailed }
        return .unknown
    }
}
