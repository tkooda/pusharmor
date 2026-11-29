import Foundation

/// User-facing strings from the design (ios sections 5-11, catalog Notice rule).
public enum S {
    public static let title = "PushArmor"
    public static let fallback = "New message"
    /// The text of a History row whose message type is from a newer version.
    public static let unknownType = "Unknown message type, please update"
    /// The row error of a received file that could not be decrypted for lack of memory.
    public static let notEnoughMemory = "Not enough memory to decrypt"
    /// The row error of a received file whose decrypt stopped when the app closed, with no
    /// low-memory warning during it.
    public static let decryptInterrupted = "Decryption was interrupted"
    /// The toast after a message in a newer format version arrived.
    public static let newerVersion = "A device uses a newer version. Update PushArmor"
    public static let locked = "New message. Unlock to view."
    public static let dropped = "Unable to read a message.\nIt is not valid or was damaged."
    public static let invalid = "Unable to read a message.\nIt is not valid or was damaged."
    public static let unknownSender = "Unknown sender"
    public static let aPeer = "A device"
    /// A pairing request from a device whose name is known.
    public static func pairCommit(_ name: String) -> String { quoted(name) + " wants to pair." }
    /// A pairing request from a device with no known name: the title, and its platform and ID.
    public static let newDeviceWantsToPair = "A new device wants to pair"
    public static func deviceWithId(_ platform: String?, _ id: PeerId) -> String {
        PeerLabel.platformName(platform) + " device with ID " + Ids.deviceId(id.raw)
    }
    public static func pairOpen(_ fp: String) -> String { "New device: compare \(fp)" }
    public static let pairReply = "Pairing code ready. Open PushArmor."
    /// A device name in straight double quotes; "A device" (a name that is not known) stays as it is.
    public static func quoted(_ x: String) -> String { x == aPeer ? aPeer : "\"\(x)\"" }
    public static func pairAgain(_ x: String) -> String { quoted(x) + " wants to pair again." }
    /// Pair refused on this device: one line per reason, each says why and what to do.
    public static func alreadyPaired(_ x: String) -> String { "Already paired with \"\(x)\"." }
    public static func pairingInProgress(_ x: String) -> String { "Pairing with \"\(x)\" is already in progress." }
    public static func cannotPairYet(_ x: String) -> String { "\"\(x)\" can't pair right now. Open PushArmor on that device, then try again." }
    public static let tooManyPairings = "Too many pairings are in progress. Finish or cancel one, then try again."
    public static func pairCrossing(_ x: String) -> String { "Pairing with " + quoted(x) + " is in progress. Open PushArmor." }
    public static func approved(_ name: String) -> String { quoted(name) + " confirmed this device." }
    public static func renamed(_ old: String, _ new: String) -> String { quoted(old) + " renamed to \"\(new)\"." }
    public static let peerListChanged = "Device list changed."
    public static let thisDeviceRemoved = "This device was removed from the account. Log in again."
    public static let accountDeleted = "The account was deleted on another device."
    public static func denied(_ name: String) -> String { quoted(name) + " rejected this device." }
    public static func loggedOutNotice(_ name: String) -> String { quoted(name) + " logged out." }
    public static func loggedInNotice(_ name: String) -> String { quoted(name) + " logged in." }
    /// Sync deletions: a del from another device removed messages here.
    public static func messagesDeleted(_ count: Int, _ name: String) -> String {
        (count == 1 ? "1 message" : "\(count) messages") + " deleted by " + quoted(name) + "."
    }
    public static func newMessageFrom(_ peer: String) -> String { "New message from " + quoted(peer) }
    /// A pairing that failed because the other device's name could not be read.
    public static func nameUnreadable(_ platform: String?) -> String {
        "Unable to pair with " + PeerLabel.platformName(platform) + " device\nIts name could not be read. Try pairing again"
    }
    public static func pairingFailed(_ x: String) -> String { "Unable to pair with " + quoted(x) + ".\nTap Pair to start again." }
    public static func pairingTimedOut(_ x: String) -> String {
        "Unable to pair with " + quoted(x) + ".\nIt did not answer in time. Tap Pair to start again."
    }
    public static func waiting(_ x: String) -> String { "Waiting for \"\(x)\": open PushArmor there and tap Codes match." }
    public static func noReplyFrom(_ x: String) -> String { "No reply from " + quoted(x) }
    public static let noReplyCheck = "Check that notifications are on for PushArmor on both devices, then try again"
    public static func stillHolds(_ x: String) -> String { "\"\(x)\" still holds an earlier pairing. On \"\(x)\", tap Cancel pairing request, then tap Send again." }
    public static func notPairedOn(_ x: String) -> String { "Not paired on \"\(x)\"" }
    public static func declinedBy(_ x: String) -> String { "Rejected by \"\(x)\"" }
    /// Rename to a name another device already has: line 1 names it, line 2 the next step.
    public static func nameUsed(_ x: String, _ id: PeerId) -> String {
        "Name already used by \"\(x)\" (\(Ids.deviceId(id.raw)))\nRemove that device, or rename it on that device"
    }
    public static func removeConfirm(_ x: String) -> String {
        "Remove \"\(x)\" from this account? \"\(x)\" must log in again and pair with every device again."
    }
    public static func deleteMissingTitle(_ x: String) -> String { "Delete \"\(x)\"?" }
    public static func deleteMissingMessage(_ x: String) -> String { "This removes \"\(x)\" from this device." }
    /// Device-limit row: how many devices it trusts and how many trust it.
    public static func trusts(_ n: Int, trustedBy m: Int) -> String {
        "Trusts \(n) \(n == 1 ? "device" : "devices"). Trusted by \(m)."
    }
    /// Device-limit row: how many devices it is paired with.
    public static func pairs(_ n: Int) -> String {
        n == 0 ? "Not paired" : n == 1 ? "Paired with 1 device" : "Paired with \(n) devices"
    }
    public static func sentTo(_ n: Int, _ m: Int) -> String { "Sent to \(n) of \(m) " + (m == 1 ? "device" : "devices") }
    /// History line for a message that reached its one recipient (F22).
    public static func sentToOne(_ x: String) -> String { "Sent to \"\(x)\"" }
    /// History title of a send to two or more devices: "Sent to N devices" when every one got it.
    public static func historySentTo(_ n: Int, _ m: Int) -> String { m >= 2 && n == m ? "Sent to \(m) devices" : sentTo(n, m) }
    /// Send banner when every chosen device got the message.
    public static func messageSentTo(_ x: String) -> String { "Message sent to \"\(x)\"" }
    public static func messageSentTo(count n: Int) -> String { "Message sent to \(n) devices" }
    /// Send progress popup: the caption, and the step under its bar (as the Android client words them).
    /// Every name is quoted: "A", "A" and "B", or "A", "B", and "C".
    public static func sending(_ type: SendType, to names: [String]) -> String {
        "Sending " + (type == .url ? "URL" : type == .tel ? "phone number" : "text") + " to " + cutList(names) + "..."
    }
    /// The caption for two or more devices: the names follow as a list, one per line.
    public static func sendingHeader(_ type: SendType) -> String {
        "Sending " + (type == .url ? "URL" : type == .tel ? "phone number" : "text") + " to:"
    }
    public static func encryptingFor(_ names: [String]) -> String { "Encrypting for " + cutList(names) }
    public static func sendingTo(_ names: [String]) -> String { "Sending to " + cutList(names) }
    static func cutList(_ names: [String]) -> String { ErrorCopy.quotedList(names.map(cutName)) }
    /// Names in the send progress popup: at most 20 characters, cut with "..."; a device ID
    /// after the name stays whole.
    static func cutName(_ shown: String) -> String {
        let (name, id) = PeerLabel.idSplit(shown)
        return (name.count > 20 ? String(name.prefix(17)).trimmingCharacters(in: .whitespaces) + "..." : name) + id
    }
    public static let pairHowTo1 = "Install PushArmor on the other device."
    public static let pairHowTo2 = "Log in with the same account."
    public static let pairHowTo3 = "It appears here. Tap Pair."
    public static let firstPairStep1 = "Install PushArmor on another device."
    public static let firstPairStep2 = "Log in with the same account."
    public static let firstPairStep3 = "When it shows below, tap Pair, then tap Codes match when the codes match."
    /// Extra line on an unpaired command line device: prefix text, then the command in monospace (no-break spaces keep it whole).
    public static func pairCommandPrefix(_ name: String) -> String { "To pair, run this on \"\(name)\": " }
    public static func pairCommand(_ id: PeerId) -> String { "pusharmor\u{00A0}pair\u{00A0}" + id.shortHex }
    public static let firstPairWaiting = "Waiting for another device to log in."
    public static let deviceReset = "This device was reset. Log in to start again."
    public static let launchFailedTitle = "Unable to open PushArmor data"
    public static let launchFailed = "PushArmor could not open its data on this device. Free some storage space, then leave PushArmor and open it again."
    public static let keysBrokenTitle = "This device's keys have become unusable."
    public static let keysBrokenBody = "Tap Retry to try again. If this keeps happening, you can delete the broken keys. You will then log in again and pair all your devices again."
    public static let keysBrokenConfirmTitle = "Delete broken keys?"
    public static let keysBrokenConfirmBody = "This cannot be undone. You will need to pair all your devices again."
    public static let dataBrokenTitle = "This device's data has become unusable."
    public static let dataBrokenBody = "Tap Retry to try again. If this keeps happening, you can reset this device. You will then log in again and pair all your devices again."
    public static let dataBrokenConfirmTitle = "Reset this device?"
    public static let dataBrokenConfirmBody = "This removes all accounts from this device and cannot be undone. You will need to pair all your devices again."
    public static let updateRequired = "Update PushArmor to continue."
    public static let updateTitle = "Please update PushArmor"
    public static let updateBody = "This version no longer works with the relay server. Update to keep sending and receiving."
    public static let emailInvalid = "Not a valid email address"
    public static let signedOutResume = "This device is logged out. Log in to resume."
    public static let notificationsOff = "Notifications are off. This device cannot receive messages."
    /// The "cannot receive" banner while notifications are off: line 1, then line 2.
    public static let cannotReceive = "This device cannot receive messages."
    public static let allowNotifications = "Allow notifications for PushArmor in Settings."
    /// Line 2 while the relay server cannot reach the push service (a relay-side fault).
    public static func relayFault(_ vendor: String) -> String {
        "The relay server cannot reach \(vendor)'s push service right now. This is not a problem on this device. Try again later."
    }
    public static let relayFaultApple = relayFault("Apple")
    /// Check again on the banner: the test push went through.
    public static let checkWorking = "Working"
    /// Check again on the banner: no reply, or the relay server is busy.
    public static let checkFailed = "Unable to check right now. Try again later."
    /// Check again on the banner: the cause is still there.
    public static let stillCannotReceive = "Still cannot receive messages."
    public static let relayHelp = "To log in on another device, use this address. Find it in iOS Settings > Apple ID > Sign in with Apple, or at appleid.apple.com > Hide My Email."
    /// Device limit rows: full sentences, so each ends with a period.
    public static let unreachable = "Unreachable."
    public static let loggedOutBadge = "Logged out."
    public static let pushRegistrationFailed = ErrorCopy.text(.turnOnNotifications, .appleUnreachable)
    /// History Open when no app takes the URL or the phone number.
    public static let noAppLink = "No app can open this URL."
    public static let noAppDial = "No app can call this number."
    /// Google login with no client id in this build.
    public static let loginFailed = ErrorCopy.text(.loginGoogle, .googleUnavailable)
    /// Wait text: over 60 s whole minutes rounded up, else whole seconds rounded up; same words as the other clients.
    public static func wait(ms: Int) -> String {
        let s = max(1, (ms + 999) / 1000)
        if s > 60 { let m = (s + 59) / 60; return m == 1 ? "1 minute" : "\(m) minutes" }
        return s == 1 ? "1 second" : "\(s) seconds"
    }
    /// Over this wait, an error names the local time the wait ends instead of the length.
    public static let longWaitMs = 3_600_000
    /// The local time `ms` from `now` as "Mon, Nov 30th @ 10:00 am": fixed English, the same on every client.
    public static func localTime(afterMs ms: Int, now: Date = Date(), calendar: Calendar = Calendar(identifier: .gregorian),
                                 timeZone: TimeZone = .current) -> String {
        var cal = calendar
        cal.timeZone = timeZone
        let c = cal.dateComponents([.weekday, .month, .day, .hour, .minute], from: now.addingTimeInterval(Double(ms) / 1000))
        let d = c.day!, h = c.hour!, m = c.minute!
        let suf = (11...13).contains(d % 100) ? "th" : [1: "st", 2: "nd", 3: "rd"][d % 10] ?? "th"
        let day = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"][c.weekday! - 1]
        let month = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"][c.month! - 1]
        return "\(day), \(month) \(d)\(suf) @ \((h + 11) % 12 + 1):\(m < 10 ? "0" : "")\(m) \(h < 12 ? "am" : "pm")"
    }
    /// Send button label: the label alone, or "Send code in 42 seconds" while the countdown runs.
    public static func sendLabel(_ label: String, leftMs: Int) -> String { leftMs > 0 ? label + " in " + wait(ms: leftMs) : label }
    /// Login error text: line 1 the step `a`, line 2 the cause. The id token of a Google or
    /// Apple login that the relay server refuses names that service.
    public static func loginError(_ r: AuthResult, _ a: ErrorCopy.Action) -> String {
        let provider: String? = a == .loginGoogle ? "Google" : a == .loginApple ? "Apple" : nil
        let reason: ErrorCopy.Reason
        switch r {
        case .network: reason = .unreachable
        case .badEmail: reason = .badEmail
        case .emailSendFailed: reason = .emailSendFailed
        case .rateLimited(let s): reason = .rateLimited(waitMs: s * 1000)
        case .failed(let status, let word): reason = ErrorCopy.reason(status: status, error: word, provider: provider)
        case .ticket, .requestToken: reason = .unknown
        }
        return ErrorCopy.text(a, reason)
    }
    /// The step of a running sign-in, log out, account delete, or device refresh, under its
    /// progress indicator.
    public static let stepSendingCode = "Sending the code"
    public static let stepCheckingCode = "Checking the code"
    public static let stepSettingUp = "Setting up this device"
    public static let stepLoadingDevices = "Loading your devices"
    public static let stepLoggingIn = "Logging in"
    public static let stepLoggingOut = "Logging out"
    public static let stepDeletingAccount = "Deleting your account"
    public static let stepUpdatingDevices = "Updating devices"
    public static func stepRemoving(_ names: [String]) -> String { "Removing " + ErrorCopy.quotedList(names) }

    /// Under a History row whose delete did not reach every device.
    public static func notDeletedOn(_ names: [String]) -> String {
        names.count == 1 ? "Not deleted on \"\(names[0])\"" : "Not deleted on \(names.count) devices"
    }
    public static func receivedWhileLocked(_ n: Int) -> String { "\(n) " + (n == 1 ? "message" : "messages") + " received while locked" }
    public static let thisPhoneOldInstall = "(this phone, old install)"
    /// Share sheet texts when nothing can be sent: line 1, then line 2.
    public static let shareLoggedOut = ErrorCopy.Action.send.line + "\nThis device is logged out. Open PushArmor and log in."
    public static let shareNothing = ErrorCopy.Action.send.line + "\nThere is no text or URL to send."
    public static let shareNoPeers = ErrorCopy.Action.send.line + "\nThis device is not paired with any devices yet. Open PushArmor to pair."
    /// The data or the keys did not open: the same reasons the app gives. Nothing is saved
    /// there, so a data error is storage full or the app's open-failure text, never could not save.
    public static func shareDataFailed(_ e: Error) -> String {
        if case .storageFull = ErrorCopy.reason(local: e) { return ErrorCopy.text(.send, .storageFull) }
        return ErrorCopy.Action.send.line + "\n" + launchFailed
    }
    public static let shareKeysUnusable = ErrorCopy.text(.send, .keysUnusable)
    public static let showContentSwitch = "Allow message content in notifications"
    public static let lockScreenSwitch = "Allow message content on lock screen"
    public static let peerShowContentSwitch = "Show message content in notifications"
    public static let peerLockScreenSwitch = "Show message content on lock screen"
    /// One spoken label for the device row status icons.
    public static func peerStatusIcons(sendScreen: Bool, content: Bool, lockScreen: Bool) -> String {
        func onOff(_ b: Bool) -> String { b ? "on" : "off" }
        return "Send screen \(onOff(sendScreen)); content in notifications \(onOff(content)); content on lock screen \(onOff(lockScreen))"
    }
    /// Pairing card titles: the name in quotes when it is known, else the platform.
    public static func pairWith(name: String?, platform: String?) -> String {
        name.map { "Pair with " + quoted($0) } ?? "Pair with new " + PeerLabel.platformName(platform) + " device"
    }
    public static func pairingWith(name: String?, platform: String?) -> String {
        name.map { "Pairing with " + quoted($0) } ?? "Pairing with new " + PeerLabel.platformName(platform) + " device"
    }
    public static func awaitingResponse(name: String?, platform: String?) -> String {
        name.map { "Awaiting " + quoted($0) + "'s response" } ?? "Awaiting " + PeerLabel.platformName(platform) + " device's response"
    }
    public static let confirmCode = "Confirm the other device shows this code."
    public static let newPeerWantsToPair = "A new device wants to pair."
    public static func timesOutIn(_ t: String) -> String { "Times out in \(t)" }
    public static let sameAccount = "Use the same account on every device you want to pair."
    public static let noPeersBody = "Install PushArmor on your other devices and log in with the same account. They show up here, ready to pair."
    public static let noMessagesBody = "Messages you send or receive show here."
}

/// Notification categories (section 6.2).
public enum BannerCategory: String, Sendable {
    case url = "PA_URL", text = "PA_TEXT", tel = "PA_TEL", event = "PA_EVENT", notice = "PA_NOTICE"
}

/// What the NSE shows for one push.
public struct Banner: Equatable, Sendable {
    public enum Tap: Equatable, Sendable { case openURL(String), detail, peers(String?), history, none }

    public var body: String
    public var locKey: String?          // PA_FALLBACK, PA_LOCKED, PA_DROPPED, PA_INVALID
    public var category: BannerCategory
    public var threadId: String
    public var rowid: Int64?
    public var tap: Tap
    /// The notification title: the sender's device name in quotes over a shown message, else the app name.
    public var title: String = S.title

    public static let dropThread = "pa.notice"

    public static var dropped: Banner {
        Banner(body: S.dropped, locKey: "PA_DROPPED", category: .notice, threadId: dropThread, rowid: nil, tap: .history)
    }
    public static var invalid: Banner {
        Banner(body: S.invalid, locKey: "PA_INVALID", category: .notice, threadId: dropThread, rowid: nil, tap: .history)
    }
    public static var locked: Banner {
        Banner(body: S.locked, locKey: "PA_LOCKED", category: .event, threadId: "pa.locked", rowid: nil, tap: .none)
    }
    public static var fallback: Banner {
        Banner(body: S.fallback, locKey: "PA_FALLBACK", category: .event, threadId: "pa.fallback", rowid: nil, tap: .none)
    }

    /// threadIdentifier = peer id hash (local only).
    public static func peerThread(_ id: PeerId) -> String {
        "p." + B64URL.encode(Bytes.sha256(id.raw).prefix(12))
    }

    /// NSE time expiry before the commit: userInfo is only "m"; nothing else of the
    /// relay's payload is kept, and with no routing keys the app drains "m".
    public static func expiryUserInfo(m: Any?) -> [AnyHashable: Any] {
        guard let m = m else { return [:] }
        return ["m": m]
    }

    /// Notification userInfo: only "m" is kept from the relay payload, then the routing keys,
    /// stamped with a MAC under the per-install tap key (TapStamp) when one is given. "done"
    /// marks a push the NSE handled, covered by the same MAC.
    public func userInfo(m: Any?, key: Data? = nil, handled: Bool = false) -> [AnyHashable: Any] {
        var info: [AnyHashable: Any] = [:]
        if let m = m { info["m"] = m }
        if let r = rowid { info["rowid"] = NSNumber(value: r) }
        switch tap {
        case .openURL(let u): info["tap"] = "url"; info["url"] = u
        case .detail: info["tap"] = "detail"
        case .peers(let id): info["tap"] = "peers"; if let id = id { info["peer"] = id }
        case .history: info["tap"] = "history"
        case .none: info["tap"] = "none"
        }
        if handled { info["done"] = "1" }
        if let k = key { info[TapStamp.field] = TapStamp.mac(info, key: k) }
        return info
    }
}

/// Tap routing stamp: a push the NSE did not rewrite keeps relay userInfo, so a tap
/// acts on rowid / tap / url / peer only when they carry a MAC under a per-install key kept
/// in the App Group store.
public enum TapStamp {
    public static let field = "s"
    static let settingKey = "tap_key"

    /// The per-install key; created on first use (a concurrent creator keeps the first one).
    public static func key(_ store: Store) throws -> Data {
        if let k = try store.setting(settingKey).flatMap(B64URL.decode), k.count == 32 { return k }
        let fresh = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try store.db.exec("INSERT OR IGNORE INTO settings (key, value) VALUES (?, ?)", [.text(settingKey), .text(B64URL.encode(fresh))])
        if let k = try store.setting(settingKey).flatMap(B64URL.decode), k.count == 32 { return k }
        try store.setSetting(settingKey, B64URL.encode(fresh))   // a corrupt value is replaced
        return fresh
    }

    /// HMAC-SHA256 over the routing keys and "done", each length-prefixed (absent and empty differ).
    static func mac(_ info: [AnyHashable: Any], key: Data) -> String {
        B64URL.encode(Data(HMAC<SHA256>.authenticationCode(for: routing(info), using: SymmetricKey(data: key))))
    }

    static func routing(_ info: [AnyHashable: Any]) -> Data {
        var d = Data()
        let rowid = (info["rowid"] as? NSNumber).map { String($0.int64Value) }
        for v in [rowid, info["tap"] as? String, info["url"] as? String, info["peer"] as? String,
                  info["done"] as? String] {
            guard let v = v else { d.append(0); continue }
            let b = Data(v.utf8)
            d.append(1)
            withUnsafeBytes(of: UInt32(b.count).bigEndian) { d.append(contentsOf: $0) }
            d.append(b)
        }
        return d
    }

    /// The "m" the app drains from a delivered or tapped notification: none only
    /// when the stamp verifies and the NSE marked the push handled (a rowid or "done"). A relay
    /// "rowid" or "done" without a valid stamp is drained.
    public static func drainM(_ info: [AnyHashable: Any], key: Data?) -> String? {
        guard let m = info["m"] as? String else { return nil }
        if (info["rowid"] != nil || info["done"] != nil) && verified(info, key: key) { return nil }
        return m
    }

    /// True when the routing keys carry a valid stamp.
    public static func verified(_ info: [AnyHashable: Any], key: Data?) -> Bool {
        guard let k = key, let s = info[field] as? String, let got = B64URL.decode(s) else { return false }
        return HMAC<SHA256>.isValidAuthenticationCode(got, authenticating: routing(info), using: SymmetricKey(data: k))
    }
}

/// Delivered message notifications that History clears once it shows: URL, text, and phone
/// number banners whose "m" the app does not still have to drain. Pairing and other notices stay.
public enum MessageNotification {
    static let categories: Set<String> = [BannerCategory.url.rawValue, BannerCategory.text.rawValue, BannerCategory.tel.rawValue]

    public static func clearedOnHistory(category: String, info: [AnyHashable: Any], key: Data?) -> Bool {
        categories.contains(category) && TapStamp.drainM(info, key: key) == nil
    }
}

/// Lock-screen body choice (section 6.2): effective = main AND peer;
/// content shows only while message content is allowed in notifications (main and peer).
public enum LockScreen {
    public static func body(mainShow: Bool, peerShow: Bool, mainContent: Bool, peerContent: Bool,
                            locked: Bool, peerName: String, content: String) -> String {
        if !(mainContent && peerContent) { return S.newMessageFrom(peerName) }
        if !(mainShow && peerShow) && locked { return S.newMessageFrom(peerName) }
        return content
    }
}

/// "$X" for a peer without a name: "New" and its platform, for example "New Android device".
public enum PeerLabel {
    public static func platformName(_ p: String?) -> String {
        switch p {
        case "android": return "Android"
        case "ios": return "iOS"
        case "chrome": return "Chrome"
        case "firefox": return "Firefox"
        case "cli": return "CLI"
        default: return "Unknown"
        }
    }

    public static func unnamed(platform: String?) -> String { "New " + platformName(platform) + " device" }

    /// "Added" date on device cards: YYYY-MM-DD from created (seconds), in local time.
    public static func addedDate(_ created: Int64, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date(timeIntervalSince1970: TimeInterval(created)))
    }

    public static func label(_ p: Peer?) -> String {
        guard let p = p else { return S.aPeer }
        return p.name.map(DeviceName.display) ?? unnamed(platform: p.platform)
    }

    /// Devices in alphabetical order of the shown name: case-insensitive, locale-aware. Ties keep their order.
    public static func sortedByName<T>(_ items: [T], name: (T) -> String) -> [T] {
        items.enumerated().sorted {
            let c = name($0.element).localizedCaseInsensitiveCompare(name($1.element))
            return c == .orderedSame ? $0.offset < $1.offset : c == .orderedAscending
        }.map { $0.element }
    }

    public static func sorted(_ peers: [Peer]) -> [Peer] { sortedByName(peers) { label($0) } }

    /// The label in places that show only a name: when another device's shown name is the same
    /// ignoring ASCII case, its device ID follows, as "Pixel 8 (907-331-064)". A paired device
    /// counts only other paired devices; a device not paired counts every other device in `peers`.
    public static func label(_ p: Peer?, among peers: [Peer]) -> String {
        guard let p = p else { return S.aPeer }
        let l = label(p)
        let key = DeviceName.fold(l)
        let mine = paired(p)
        let clash = peers.contains { $0.id.text != p.id.text && (!mine || paired($0)) && DeviceName.fold(label($0)) == key }
        return clash ? l + " (" + Ids.deviceId(p.id.raw) + ")" : l
    }

    /// Paired: pinned by a pairing, and not removed or rejected.
    public static func paired(_ p: Peer) -> Bool { p.pinned && p.state != .removed && p.state != .denied }

    /// A shown name cut before a " (NNN-NNN-NNN)" device ID at its end ("" when none), so a
    /// place that shortens the name keeps the ID whole.
    public static func idSplit(_ shown: String) -> (name: String, id: String) {
        guard let r = shown.range(of: #" \(\d{3}-\d{3}-\d{3}\)$"#, options: .regularExpression), r.lowerBound > shown.startIndex
        else { return (shown, "") }
        return (String(shown[..<r.lowerBound]), String(shown[r.lowerBound...]))
    }
}
