import Foundation
import SwiftUI
import UIKit
import UserNotifications
import PushArmorCore

/// App state and actions for the SwiftUI screens (ios sections 5, 7-11). Every DB write is
/// one short transaction in PushArmorCore; this type only orchestrates.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case welcome                    // permission explainer
        case signIn(AuthPurpose)
        case code(email: String, purpose: AuthPurpose)
        case limitPicker
        case nameDevice
        case main
        case removed                    // "This device was removed from the account. Log in again."
        case banned
        case signedOut                  // "This device is logged out. Log in to resume."
        case keysBroken                 // the saved keys failed the launch check
        case dataBroken                 // pa.sqlite is corrupt; nothing is deleted until Reset this device
    }

    struct LimitEntry: Identifiable, Hashable {
        let id: String
        let platform: String
        let created: Int64
        let approves: Int
        let approvedBy: Int
        let reachable: Bool
        let loggedOut: Bool
        let oldInstall: Bool
        /// How many devices it is paired with; nil from a Worker that does not send it.
        var pairs: Int? = nil
    }

    @Published var phase: Phase = .loading {
        didSet {
            if phase == .main { showHeldGaveUps() }
            // log out, a log out from another device, account delete, removal: the session ends
            else if phase != oldValue, [Phase.signedOut, .removed, .banned].contains(phase) { endSession() }
        }
    }
    @Published var me: Me?
    @Published var peers: [Peer] = []
    @Published var pairings: [String: PairingEntry] = [:]
    @Published var history: [HistoryRow] = [] { didSet { historyIds = Set(history.compactMap { $0.peerId }) } }
    /// The devices with rows in History (their ids), set with history.
    private(set) var historyIds: Set<String> = []
    /// The step of a running sign-in, log out, or account delete, under its indicator.
    @Published var caption: String? { didSet { if caption == nil { stepDone = nil } } }
    /// A counted sign-in or account delete running: its steps done of stepTotal, for its bar;
    /// nil when none runs.
    @Published var stepDone: Int?
    @Published var stepTotal = 0
    /// A log out running: its steps done of logoutSteps, for its bar; nil when none runs.
    @Published var logoutDone: Int?
    /// Log out's steps: this device, then the relay server.
    static let logoutSteps = 2
    /// A delete running: its step, for the bar above History; nil when none runs.
    @Published var deleteProgress: DeleteProgress?
    /// The bottom banner: every transient message, success or failure. A new text
    /// clears toastIsSuccess; a successful send sets it right after.
    @Published var toast: String? {
        willSet { toastIsSuccess = false }
        // the banner went: the next held error shows
        didSet { if toast == nil { showHeldGaveUps() } }
    }
    /// The banner shows a success check and goes after about 2 s.
    @Published var toastIsSuccess = false
    /// Only a launch failure (the store did not open) still shows as an alert.
    @Published var errorText: String?
    /// Address last sent to and when its resend countdown ends; kept while the sign-in screen is left and re-entered.
    @Published var resend = ResendGate()
    /// The relay server answered 426: this version is too old. Kept until the version changes.
    @Published var updateRequired = AppEnvironment.shared.updateRequired
    /// pa.sqlite was corrupt and was recreated by Reset this device; shown on the log-in screen.
    @Published var repairedNotice = false
    @Published var lockedLine: String?
    @Published var notificationsOff = false
    /// Not yet asked for notification permission: every app open shows the system prompt.
    @Published var notificationsUndecided = false
    /// The relay server cannot reach Apple's push service for this device (my_relay_fault).
    @Published var relayFault = false
    /// The relay server does not take this device's push service (push_unsupported).
    @Published var pushUnsupported = false
    @Published var pushRegisterFailed = false
    @Published var limitEntries: [LimitEntry] = []
    @Published var limitTicked: Set<String> = []
    @Published var refreshGreyUntil: Date = .distantPast
    /// Refresh and pull-to-refresh stay greyed this long after use.
    static let refreshGreySeconds: TimeInterval = 10
    /// Try again on a pairing card stays greyed this long after a tap (per device, in memory only).
    @Published var tryAgainGreyUntil: [String: Date] = [:]
    static let tryAgainGreySeconds: TimeInterval = 10
    /// Check again on the "cannot receive" banner stays greyed this long after a tap.
    @Published var checkGreyUntil: Date = .distantPast
    static let checkGreySeconds: TimeInterval = 10
    /// A Refresh (button or pull) is running: the toolbar shows a bar in its place.
    @Published var refreshing = false
    /// The running Refresh's steps done of Core.refreshSteps, for its bar.
    @Published var refreshDone = 0
    @Published var highlightPeer: String?
    @Published var showHistory = false
    /// Peer ids with a pairAgain call running; their Pair buttons are disabled.
    @Published var pairAgainBusy: Set<String> = []
    /// Keys of taps still running ("send", "pair:<id>", ...); their buttons are disabled.
    @Published var busy: Set<String> = []
    /// The running send's progress (25, 50, 75, 100) and its try number (2 or 3 when trying again), for the send popup.
    @Published var sendStep = 0
    @Published var sendRetry = 0

    /// Runs [body] unless the same key is still running, so a second tap does not run twice.
    func once(_ key: String, _ body: () async -> Void) async {
        guard !busy.contains(key) else { return }
        busy.insert(key)
        defer { busy.remove(key) }
        await body()
    }

    let env = AppEnvironment.shared
    private(set) var core: Core? {
        didSet {
            // the core before (another account, new keys) resends no more replies
            if oldValue !== core { oldValue?.stopReplyRetries() }
            core?.onReplyGaveUp = { [weak self, weak c = core] peer, r in
                // the core and session the give-up came in: one that ended before it shows is dropped
                guard let c = c else { return }
                let s = c.replySession
                Task { @MainActor in
                    guard let self = self, self.core === c, c.replySession == s else { return }
                    self.replyGaveUp(peer, r)
                }
            }
        }
    }
    private(set) var store: Store?
    var pushInfo: PushInfo?
    private var limitTicket: (ticket: String, at: Date)?
    private var requestToken: String?
    private var pendingKeys: DeviceKeys?
    /// The file transfer launch step ran (once per process).
    private var filesLaunched = false
    /// File records by History rowid, sends not in History yet, and bytes of running transfers by file id.
    @Published var files: [Int64: FileRecord] = [:]
    @Published var pendingSends: [FileRecord] = []
    @Published var fileBytes: [Int64: Int64] = [:] { didSet { fileSendProgress() } }
    /// The History tab shows: decrypts run only then.
    var historyVisible = false
    var decryptRunning = false
    /// Files whose decrypt failed in a way the store could not record: not tried again by
    /// themselves in this process (the Decrypt button still tries).
    var decryptSkip = Set<Int64>()
    /// The file send the send popup shows.
    var sendingFile: Int64?

    var auth: AuthClient { AuthClient(api: core?.api ?? APIClient(holds: env.defaults)) }

    // MARK: launch

    func start() async {
        #if DEBUG
        if ScreenshotSample.isOn {
            UNUserNotificationCenter.current().setNotificationCategories(BannerContent.categories())
            store = try? ScreenshotSample.makeStore()
            core = nil
            phase = ScreenshotSample.signIn ? .signIn(.register) : .main
            if ScreenshotSample.update { updateRequired = true }
            reload()
            if let r = ScreenshotSample.detail(history) { showHistory = true; detailRow = r }
            toast = ScreenshotSample.sentToast ?? ScreenshotSample.sendErrorToast
            toastIsSuccess = ScreenshotSample.sentOK
            sample = true
            started = true
            await ScreenshotSample.notifyIfAsked()
            return
        }
        #endif
        wireFiles()
        await open()
        UNUserNotificationCenter.current().setNotificationCategories(BannerContent.categories())
        UIApplication.shared.registerForRemoteNotifications()
        await checkPermission()
        await route()
        await onForeground()
        started = true
        if let t = pendingTap {
            pendingTap = nil
            await handleTap(t.info, action: t.action)
        }
    }

    /// Opens the store and loads the keys. A store that does not open shows plain text; keys
    /// that do not work show their own screen. The next foreground tries again.
    private func open() async {
        launchRetry = false
        launchStop = nil
        do {
            try env.prepareDirectories()
            if store == nil {
                guard let store = try env.openStoreChecked() else {
                    // corrupt: nothing was changed or deleted
                    launchStop = .dataBroken
                    return
                }
                self.store = store
            }
            if let store = store, let keys = try env.keychain.bootstrap(store: store) {
                core = env.makeCore(store: store, keys: keys)
                // once after an app update: unknown rows this version reads become their usual rows;
                // a failure leaves them as they are and the next launch tries again
                let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? ""
                try? core?.reparseUnknownRows(version: AppEnvironment.version + "+" + build)
            }
        } catch let stop as KeyBootstrap.Stop {
            // nothing was changed or deleted
            launchRetry = stop == .retryLater
            launchStop = AppModel.phase(for: stop)
        } catch {
            errorText = S.launchFailed
        }
    }

    /// The last launch stopped on a passing Keychain fault and changed nothing.
    private var launchRetry = false
    /// The screen the last launch stopped on; route() shows it instead of the usual one.
    private var launchStop: Phase?

    /// Keys that fail the launch check get their own screen. A passing fault (before the
    /// first unlock) shows the loading screen; the next foreground tries again.
    static func phase(for stop: KeyBootstrap.Stop) -> Phase? {
        switch stop {
        case .unusable: return .keysBroken
        case .retryLater: return .loading
        }
    }

    /// Retry on the broken keys or broken data screen: the launch again, on this device only.
    func retryKeys() async {
        await once("open") {
            await open()
            await route()
        }
    }

    /// Reset this device, after the confirmation on the broken data screen: a best-effort
    /// delete of this device on the relay server, then an empty store; the user then signs in again.
    func resetDevice() async {
        await once("open") {
            busy.insert("reset")
            defer { busy.remove("reset") }
            do {
                store = try await env.resetStore()
                AppModel.clearAfterReset(hooks: env)
                repairedNotice = true
            } catch {
                toast = ErrorCopy.text(.prepareLogin, ErrorCopy.reason(local: error))
            }
            await open()
            await route()
        }
    }

    /// After a reset, as after Delete broken keys: the locked inbox and the delivered
    /// notifications belong to the old store, so they go too.
    static func clearAfterReset(hooks: PlatformHooks) {
        hooks.wipeFiles(tasks: [])
        hooks.removeLockedInbox()
        hooks.removeDeliveredNotifications()
    }

    /// Delete broken keys, after the confirmation: the user then signs in again.
    func deleteBrokenKeys() {
        guard let store = store else { return }
        do {
            phase = try AppModel.deleteBrokenKeys(store: store, hooks: env)
            launchStop = nil
            pendingKeys = nil
        } catch {
            toast = AppModel.deleteBrokenKeysFailText(error)
        }
    }

    /// The toast when Delete broken keys did not complete: storage full or could not save.
    static func deleteBrokenKeysFailText(_ e: Error) -> String {
        ErrorCopy.text(.prepareLogin, ErrorCopy.reason(local: e))
    }

    /// The DB part first, keeping this id as old_id for the DELETE after the next sign-in;
    /// if it fails the keys stay. Then the keys, the locked inbox, and the delivered
    /// notifications. The next screen is the sign-in.
    static func deleteBrokenKeys(store: Store, hooks: PlatformHooks) throws -> Phase {
        let tasks = ((try? store.allFiles()) ?? []).compactMap { $0.task }
        try store.keysLost()
        hooks.wipeFiles(tasks: tasks)
        // the next register makes new keys
        try store.setSetting(KeyBootstrap.registerKeysSetting, nil)
        hooks.wipeKeys()
        hooks.removeLockedInbox()
        hooks.removeDeliveredNotifications()
        return .signIn(.register)
    }

    /// a launch error must not leave the app dead until force-quit. True when the
    /// store did not open, a signed-in device has no keys loaded, or a device with no
    /// account had its launch stopped by a passing Keychain fault.
    static func needsReopen(hasStore: Bool, hasCore: Bool, me: Me?, launchRetry: Bool = false) -> Bool {
        if !hasStore { return true }
        guard !hasCore, let me = me, !me.removed else { return false }
        return me.id != nil || launchRetry
    }

    /// A notification tap that arrived before start() finished; replayed after it.
    private var started = false
    /// Screenshot sample data has no keys on purpose; it must not reopen on foreground.
    private var sample = false
    private var pendingTap: (info: [AnyHashable: Any], action: String)?

    /// Which screen to show.
    func route() async {
        if launchStop == .dataBroken { phase = .dataBroken; return }
        guard let store = store, let me = try? store.me() else { phase = .loading; return }
        self.me = me
        if let p = launchStop { phase = p; return }
        if AppModel.welcomes(notificationsOff: notificationsOff, me: me) { phase = .welcome; return }
        if let r = AppModel.restoredCode(me: me, email: try? store.setting("code_email"),
                                         purpose: try? store.setting("code_purpose")) {
            // the request_token is bound to the keys made for this sign-in
            if case .code(_, .register) = r, pendingKeys == nil { pendingKeys = try? env.keychain.load() }
            phase = r
            return
        }
        if me.removed { phase = .removed; return }
        if me.id == nil { phase = .signIn(.register); return }
        repairedNotice = false
        if me.loggedOut { phase = .signedOut; return }
        if me.name == nil { phase = .nameDevice; return }
        phase = .main
        reload()
    }

    /// A device with no account stays on the notification explainer until notifications are on.
    static func welcomes(notificationsOff: Bool, me: Me) -> Bool { notificationsOff && me.id == nil }

    /// The explainer routes again on every foreground, so notifications turned on in
    /// Settings go on to the log-in screen with no tap.
    static func reroutesOnForeground(_ phase: Phase) -> Bool { phase == .welcome }

    /// the email-code step survives process death. Its request_token, address, and
    /// purpose are saved; a register or login code step comes back on the next launch.
    static func restoredCode(me: Me, email: String?, purpose: String?) -> Phase? {
        guard me.requestToken != nil, let email = email,
              let p = purpose.flatMap(AuthPurpose.init(rawValue:)) else { return nil }
        switch p {
        case .register where me.id == nil || me.removed: return .code(email: email, purpose: p)
        case .login where me.id != nil && !me.removed && me.loggedOut: return .code(email: email, purpose: p)
        default: return nil
        }
    }

    func reload() {
        guard let store = store else { return }
        me = try? store.me()
        if let m = me, let next = AppModel.phaseAfterReload(phase, me: m) { phase = next }
        peers = (try? store.peers()) ?? []
        pairings = Dictionary(uniqueKeysWithValues: ((try? store.pairings()) ?? []).map { ($0.peerId.text, $0) })
        _ = try? core?.settlePendingDeletes()
        history = HistoryFilter.listed((try? store.history()) ?? [])
        loadFiles()
        fileSendProgress()
        decryptDue()
        relayFault = (try? store.setting(Core.relayFaultKey)) == "1"
        pushUnsupported = (try? store.setting(Core.pushUnsupportedKey)) == "1"
    }

    /// the main screen must not stay up once this device is removed or logged out
    /// (a 401 or a message seen during any action), not only at the next foreground.
    static func phaseAfterReload(_ phase: Phase, me: Me) -> Phase? {
        guard phase == .main else { return nil }
        if me.removed { return .removed }
        if me.loggedOut { return .signedOut }
        return nil
    }

    /// Launch and every foreground: locked-inbox drain, delivered notifications, push
    /// reconcile, retries, timeouts, permission check.
    func onForeground() async {
        await checkPermission()
        if AppModel.reroutesOnForeground(phase) { await route() }
        askIfUndecided()
        if started, !sample, AppModel.needsReopen(hasStore: store != nil, hasCore: core != nil, me: try? store?.me(), launchRetry: launchRetry) {
            await once("open") {
                await open()
                await route()
            }
        }
        guard let core = core, phase == .main || phase == .signedOut else { return }
        try? core.pruneHistory()
        let (n, lockedMs, held) = await core.drainLockedInbox(env.inbox)
        if n > 0 { lockedLine = S.receivedWhileLocked(n) }
        await drainDelivered(skip: lockedMs, held: held)
        if phase == .main {
            await core.appOpen(push: pushInfo)
            // file transfers: take over NSE downloads, check arrived files, catch-up, finish sends
            let files = FileTransfers.shared
            let launch = !filesLaunched
            filesLaunched = true
            files.stampActive()
            Task.detached {
                if launch { files.launch(core: core) }
                files.catchUp(core: core)
                files.finishSends(core: core)
            }
        }
        else { await core.retryPendingLogout(); await core.allowReconcile() }
        reload()
        if (try? core.takeNewerVersionSeen()) == true { toast = S.newerVersion }
        if (try? core.store.me().removed) == true { phase = .removed }
    }

    /// getDeliveredNotifications(): each one with "m" the NSE did not stamp as handled runs
    /// steps 4-9 with no banner, then is removed (a relay rowid alone does not skip it).
    /// skip: the "m" values the locked-inbox drain just ran; held: those it kept after
    /// a fault, left in place.
    func drainDelivered(skip: Set<String> = [], held: Set<String> = []) async {
        guard let core = core else { return }
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let drained = await core.drainDelivered(delivered.map { $0.request.content.userInfo }, skip: skip, held: held)
        let done = drained.map { delivered[$0].request.identifier }
        if !done.isEmpty { center.removeDeliveredNotifications(withIdentifiers: done) }
    }

    /// History shows every received message: their delivered notifications go (only those
    /// whose "m" needs no drain); pairing and other notices stay.
    func clearMessageNotifications() async {
        guard let store = store else { return }
        let key = try? TapStamp.key(store)
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications().filter {
            MessageNotification.clearedOnHistory(category: $0.request.content.categoryIdentifier,
                                                 info: $0.request.content.userInfo, key: key)
        }.map { $0.request.identifier }
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    // MARK: notifications and push token

    func requestNotifications() async {
        let center = UNUserNotificationCenter.current()
        _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        await checkPermission()
        if phase == .welcome { await route() }
    }

    /// Not yet asked: show the system prompt without holding up the rest of the app open.
    private func askIfUndecided() {
        #if DEBUG
        if ScreenshotSample.isOn { return }
        #endif
        guard notificationsUndecided else { return }
        Task { await once("notify") { await requestNotifications() } }
    }

    func checkPermission() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        notificationsUndecided = s.authorizationStatus == .notDetermined
        notificationsOff = AppModel.notificationsAreOff(s.authorizationStatus, alert: s.alertSetting)
    }

    /// Notifications are off until allowed: not yet asked, denied, or alerts turned off.
    /// iOS drops alert pushes in all three cases, so this device receives nothing.
    static func notificationsAreOff(_ status: UNAuthorizationStatus, alert: UNNotificationSetting) -> Bool {
        switch status {
        case .notDetermined, .denied: return true
        default: return alert == .disabled
        }
    }

    /// The "cannot receive" banner: on the tabs and the logged-out screen while notifications
    /// are off, and on the tabs while the relay server cannot reach Apple's push service or
    /// does not take this device's push service. It has no close control.
    var showsCannotReceive: Bool {
        (notificationsOff || ((relayFault || pushUnsupported) && phase == .main))
            && (phase == .main || phase == .signedOut)
    }

    /// Check again on the "cannot receive" banner: notifications first; with them on, the
    /// relay server sends one test push. It went through: "Working" and the banner goes.
    /// "none" keeps the banner with no line; no reply or a 429: "Unable to check right now".
    func checkAgain() async {
        guard startCheckGrey() else { return }
        await once("check") {
            await checkPermission()
            if notificationsOff {
                toast = AppModel.checkLine(nil)
                return
            }
            guard let core = core, phase == .main else { return }
            let r = await core.checkPush(pushInfo)
            reload()
            guard let line = AppModel.checkLine(r) else { return }
            toast = line
            toastIsSuccess = r == .sent
        }
    }

    func checkGreyed(at now: Date = Date()) -> Bool { now < checkGreyUntil }
    /// Starts the grey time of Check again; false while it still runs (the tap does nothing).
    func startCheckGrey(at now: Date = Date()) -> Bool {
        guard !checkGreyed(at: now) else { return false }
        checkGreyUntil = now.addingTimeInterval(AppModel.checkGreySeconds)
        return true
    }

    /// The line after Check again; nil result: notifications are still off (no test push).
    static func checkLine(_ r: PushCheckResult?) -> String? {
        switch r {
        case nil, .relay, .gone, .failed: return S.stillCannotReceive
        case .sent: return S.checkWorking
        case .noAddress: return nil
        case .unavailable: return S.checkFailed
        }
    }

    // MARK: draft

    /// The Send draft: kept in the store (not in backups), so it survives a kill and goes
    /// with the wipe. Typing changes it at once; the store write waits 0.5 s for more.
    var draft: String { pendingDraft ?? AppModel.loadDraft(store) }
    private var pendingDraft: String?
    private var draftSave: Task<Void, Never>?

    func setDraft(_ t: String) {
        pendingDraft = t
        draftSave?.cancel()
        draftSave = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled { self?.saveDraft() }
        }
    }

    /// Writes a draft still waiting; also when the app goes to the background.
    func saveDraft() {
        guard let t = pendingDraft else { return }
        pendingDraft = nil
        AppModel.saveDraft(t, to: store)
    }

    static func loadDraft(_ store: Store?) -> String { (try? store?.setting(SettingKey.sendDraft)) ?? nil ?? "" }

    /// An empty draft deletes the row. A wiped device keeps none.
    static func saveDraft(_ t: String, to store: Store?) {
        guard let store = store, (try? store.me().removed) != true else { return }
        try? store.setSetting(SettingKey.sendDraft, t.isEmpty ? nil : t)
    }

    func openNotificationSettings() {
        if let u = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(u) }
    }

    /// The APNs environment from embedded.mobileprovision (ios 5.2).
    static func pushType() -> PushInfo.Kind {
        #if targetEnvironment(simulator)
        return APNsEnvironment.pushType(fileFound: false, env: nil, isSimulator: true)
        #else
        let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
        let data = url.flatMap { try? Data(contentsOf: $0) }
        return APNsEnvironment.pushType(fileFound: data != nil, env: data.flatMap(APNsEnvironment.apsEnvironment), isSimulator: false)
        #endif
    }

    func didRegister(token: Data) async {
        pushRegisterFailed = false
        pushInfo = PushInfo(type: AppModel.pushType(), tokenBytes: token)
        // on any screen: reconcilePush skips a device with no account or logged out
        if let core = core {
            await core.reconcilePush(pushInfo)
            pushUnsupported = core.pushUnsupported()
        }
    }

    func didFailToRegister() { pushRegisterFailed = true }

    func retryPushRegistration() {
        pushRegisterFailed = false
        UIApplication.shared.registerForRemoteNotifications()
    }

    // MARK: sign-in

    /// Keys first (section 3): every flow binds to sha256(sign_pub).
    func keysForSignIn(_ purpose: AuthPurpose) throws -> DeviceKeys {
        if purpose != .register, let c = core { return c.keys }
        if let k = pendingKeys { return k }
        // a register that may have reached the relay server: the same keys give the same id
        let inFlight = purpose == .register && (try? store?.setting(KeyBootstrap.registerKeysSetting)) == "1"
        if inFlight, let k = try? env.keychain.load() {
            pendingKeys = k
            return k
        }
        guard KeyBootstrap.mayReplaceForSignIn(me: try? store?.me(), registerInFlight: inFlight) else {
            throw KeyBootstrap.Stop.unusable
        }
        env.keychain.deleteAll()
        let k = try env.keychain.create()
        pendingKeys = k
        return k
    }

    func nonce(_ purpose: AuthPurpose) throws -> String {
        Ids.oauthNonce(purpose: purpose.rawValue, signPub: try keysForSignIn(purpose).signer.publicKey)
    }

    /// Send code: one run at a time, so a second tap cannot send a second request.
    func emailStart(_ email: String, purpose asked: AuthPurpose, turnstile: String) async {
        await once("sendCode") { await emailStartOnce(email, purpose: asked, turnstile: turnstile) }
    }

    private func emailStartOnce(_ email: String, purpose asked: AuthPurpose, turnstile: String) async {
        guard Ids.normalizeEmail(email) != nil else { toast = ErrorCopy.text(.sendCode, .badEmail); return }
        caption = S.stepSendingCode
        defer { caption = nil }
        // an address of another account switches to that account first
        var purpose = asked
        if let a = accounts {
            do {
                let next = try a.beforeEmail(email, purpose: asked)
                purpose = next.purpose
                if next.switched { await afterSwitch() }
            } catch {
                toast = ErrorCopy.text(.sendCode, ErrorCopy.reason(local: error))
                return
            }
        }
        guard let k = try? keysForSignIn(purpose) else { toast = ErrorCopy.text(.prepareLogin, .keysUnusable); return }
        let r = await auth.emailStart(email: email, signPub: k.signer.publicKey, purpose: purpose, turnstile: turnstile)
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        switch r {
        case .requestToken(let t):
            resend = ResendGate(sentTo: ResendGate.key(email), untilMs: nowMs + ResendGate.resendMs)
            requestToken = t
            try? store?.setMe("request_token", .text(t))
            try? store?.setSetting("code_email", email)
            try? store?.setSetting("code_purpose", purpose.rawValue)
            phase = .code(email: email, purpose: purpose)
        default:
            // A 429 starts the countdown from Retry-After so the next try does not spend a security check for nothing.
            if case .rateLimited(let s) = r { resend = ResendGate(sentTo: ResendGate.key(email), untilMs: nowMs + s * 1000) }
            toast = S.loginError(r, .sendCode)
        }
    }

    func emailVerify(_ code: String, purpose: AuthPurpose) async {
        await once("verify") { await emailVerifyOnce(code, purpose: purpose) }
    }

    /// Back from the code step: forget the saved step so a relaunch does not bring it back.
    func leaveCode(_ purpose: AuthPurpose) {
        clearCodeStep()
        phase = .signIn(purpose)
    }

    private func clearCodeStep() {
        requestToken = nil
        try? store?.setMe("request_token", .null)
        try? store?.setSetting("code_email", nil)
        try? store?.setSetting("code_purpose", nil)
    }

    private func emailVerifyOnce(_ code: String, purpose: AuthPurpose) async {
        guard let t = requestToken ?? (try? store?.me().requestToken) ?? nil else { phase = .signIn(purpose); return }
        countSteps(purpose == .deleteAccount ? 2 : 3)
        nextStep(S.stepCheckingCode)
        defer { caption = nil }
        await finishTicket(await auth.emailVerify(requestToken: t, code: code), purpose: purpose, action: .checkCode)
    }

    func appleToken(idToken: String, code: String?, purpose: AuthPurpose) async {
        await once("apple") {
            guard let k = try? keysForSignIn(purpose) else { toast = ErrorCopy.text(.prepareLogin, .keysUnusable); return }
            countSteps(purpose == .deleteAccount ? 1 : 2)
            defer { caption = nil }
            await finishTicket(await auth.appleToken(idToken: idToken, signPub: k.signer.publicKey, purpose: purpose, code: code),
                               purpose: purpose, action: .loginApple)
        }
    }

    func googleToken(idToken: String, purpose: AuthPurpose) async {
        guard let k = try? keysForSignIn(purpose) else { toast = ErrorCopy.text(.prepareLogin, .keysUnusable); return }
        countSteps(purpose == .deleteAccount ? 1 : 2)
        defer { caption = nil }
        await finishTicket(await auth.googleToken(idToken: idToken, signPub: k.signer.publicKey, purpose: purpose), purpose: purpose,
                           action: .loginGoogle)
    }

    /// A counted sign-in or account delete of `total` steps starts; nextStep shows each.
    private func countSteps(_ total: Int) {
        stepTotal = total
        stepDone = nil
    }

    /// The next counted step: its caption, and its bar one step on.
    private func nextStep(_ text: String) {
        caption = text
        stepDone = (stepDone ?? -1) + 1
    }

    func finishTicket(_ r: AuthResult, purpose: AuthPurpose, action: ErrorCopy.Action) async {
        guard case .ticket(let ticket, let email) = r else {
            toast = S.loginError(r, action)
            return
        }
        clearCodeStep()
        // the email code was right; what follows is the login itself
        let act: ErrorCopy.Action = action == .checkCode ? .login : action
        switch purpose {
        case .register:
            if let a = accounts {
                do {
                    if let r = try a.beforeRegister(ticketEmail: email) {
                        await afterSwitch()
                        toast = ErrorCopy.text(act, r)
                        return
                    }
                } catch {
                    toast = ErrorCopy.text(act, ErrorCopy.reason(local: error))
                    return
                }
            }
            try? store?.setMe("signed_in_email", .text(email))
            await register(ticket: ticket, evict: [])
        case .login: await login(ticket: ticket, email: email, action: act)
        case .deleteAccount: await deleteAccount(ticket: ticket, email: email)
        }
    }

    /// Accounts of this device: the active one and the archived ones.
    private var accounts: Accounts? { store.map { Accounts(store: $0, vault: env.keychain) } }

    /// After a switch of the active account: its keys, its screen. Notifications of the
    /// account before go.
    private func afterSwitch() async {
        // the account before: its session ends, so its held errors do not show
        endSession()
        pendingKeys = nil
        requestToken = nil
        limitTicket = nil
        core = nil
        env.removeDeliveredNotifications()
        await open()
        await route()
    }

    func register(ticket: String, evict: [String]) async {
        guard let store = store, let keys = pendingKeys ?? core?.keys else { return }
        let c = env.makeCore(store: store, keys: keys)
        core = c
        try? store.setSetting(KeyBootstrap.registerKeysSetting, "1")
        let removing = limitEntries.filter { evict.contains($0.id) }.map { PeerLabel.platformName($0.platform) }
        nextStep(removing.isEmpty ? S.stepSettingUp : S.stepRemoving(removing))
        let r = await c.register(ticket: ticket, push: pushInfo, evict: evict)
        settleRegisterKeys(r)
        switch r {
        case .registered(let id):
            pendingKeys = nil
            try? env.keychain.savePeerId(id)
            limitTicket = nil
            nextStep(evict.isEmpty ? S.stepLoadingDevices : S.stepLoggingIn)
            await route()
        case .peerLimit(let t, let list):
            limitTicket = (t, Date())
            let old = try? store.me().oldId
            limitEntries = AppModel.limitOrder(list.compactMap { e in
                guard let id = e["id"]?.stringValue else { return nil }
                func int(_ k: String) -> Int { if case .number(let s)? = e[k] { return Int(s) ?? 0 }; return 0 }
                func bool(_ k: String) -> Bool { if case .bool(let b)? = e[k] { return b }; return false }
                var pairs: Int? = nil
                if case .number(let s)? = e["pairs"] { pairs = Int(s) }
                return LimitEntry(id: id, platform: e["platform"]?.stringValue ?? "", created: Int64(int("created")),
                                  approves: int("approves"), approvedBy: int("approved_by"), reachable: bool("reachable"),
                                  loggedOut: bool("logged_out"), oldInstall: id == old, pairs: pairs)
            })
            phase = .limitPicker
        case .idCollision:
            let next = AppModel.afterIdCollision(deleteKeys: { env.keychain.deleteAll() },
                                                 createKeys: { try env.keychain.create() })
            pendingKeys = next.keys
            core = next.keys.map { env.makeCore(store: store, keys: $0) }
            limitTicket = nil
            toast = next.toast
            phase = .signIn(.register)
        case .banned: phase = .banned
        case .ticketExpired: toast = ErrorCopy.text(.login, .loginExpired); phase = .signIn(.register)
        case .network: toast = ErrorCopy.text(.login, .unreachable)
        case .failed(let s, let e): toast = ErrorCopy.text(.login, ErrorCopy.reason(status: s, error: e))
        }
    }

    /// Device limit order: fewest pairs first, then oldest added first. When a row has no
    /// pairs count (an older Worker), fewest pairings (trusts + trusted by) first instead.
    static func limitOrder(_ list: [LimitEntry]) -> [LimitEntry] {
        let counted = list.allSatisfy { $0.pairs != nil }
        return list.sorted { a, b in
            let pa = counted ? a.pairs! : a.approves + a.approvedBy
            let pb = counted ? b.pairs! : b.approves + b.approvedBy
            return pa != pb ? pa < pb : a.created < b.created
        }
    }

    /// 409 id collision: the ticket is bound to the old key, so it cannot be sent again.
    /// New keys are made for a fresh login. A failed create leaves no keys; the next
    /// login makes them.
    static func afterIdCollision(deleteKeys: () -> Void,
                                 createKeys: () throws -> DeviceKeys) -> (keys: DeviceKeys?, toast: String) {
        deleteKeys()
        guard let k = try? createKeys() else { return (nil, ErrorCopy.text(.login, .keysUnusable)) }
        return (k, ErrorCopy.Action.login.line + "\nLog in again.")
    }

    private func settleRegisterKeys(_ r: RegisterOutcome) {
        if !AppModel.keepsRegisterKeys(r) { try? store?.setSetting(KeyBootstrap.registerKeysSetting, nil) }
    }

    /// True when the register may have reached the relay server without this device
    /// saving the result: no reply, a peer limit still to settle, a 5xx, or a success the
    /// store failed to save. The keys are then kept for the next register.
    static func keepsRegisterKeys(_ r: RegisterOutcome) -> Bool {
        switch r {
        case .network, .peerLimit: return true
        case .failed(let status, _): return (200..<300).contains(status) || status >= 500
        case .registered, .idCollision, .banned, .ticketExpired: return false
        }
    }

    /// Limit picker submit: after 10 min the ticket is expired; ticks are kept.
    func submitEvict() async {
        await once("evict") { await submitEvictOnce() }
    }

    private func submitEvictOnce() async {
        guard let t = limitTicket else { return }
        defer { caption = nil }
        if Date().timeIntervalSince(t.at) > 600 {
            toast = ErrorCopy.text(.login, .loginExpired)
            phase = .signIn(.register)
            return
        }
        countSteps(2)
        await register(ticket: t.ticket, evict: Array(limitTicked))
    }

    func cancelLimit() {
        limitTicket = nil
        phase = .signIn(.register)
    }

    func setName(_ name: String) async {
        guard let core = core else { return }
        let c = DeviceName.checkInput(name)
        guard let name = c.name else { toast = c.error; return }
        await once("setName") {
            if (try? core.store.me().name) == nil {
                try? core.store.setMe("name", .text(name))
            } else {
                await renameToast(core, name)
            }
            await route()
        }
    }

    func login(ticket: String, email: String, action: ErrorCopy.Action) async {
        guard let core = core, let a = accounts else { return }
        nextStep(S.stepSettingUp)
        switch await a.login(core: core, ticket: ticket, email: email, push: pushInfo) {
        case .loggedIn:
            nextStep(S.stepLoadingDevices)
            await route()
        case .switched(let r):
            await afterSwitch()
            toast = ErrorCopy.text(action, r)
        case .failed(let r):
            toast = ErrorCopy.text(action, r)
            await route()
        }
    }

    /// logged out here at once; the relay server call runs after and is retried on
    /// later app opens until it goes through.
    func signOut() async {
        // errors held for this account do not show after the next log in
        endSession()
        guard let core = core else { return }
        caption = S.stepLoggingOut
        logoutDone = 0
        do { try core.logoutLocal() } catch { toast = ErrorCopy.text(.logout, ErrorCopy.reason(local: error)) }
        logoutDone = 1
        await route()
        Task {
            await core.retryPendingLogout()
            logoutDone = nil
            if caption == S.stepLoggingOut { caption = nil }
        }
    }

    func deleteAccount(ticket: String, email: String) async {
        guard let core = core, let a = accounts else { return }
        nextStep(S.stepDeletingAccount)
        if let r = await a.deleteAccount(core: core, ticket: ticket, email: email) {
            toast = ErrorCopy.text(.deleteAccount, r)
        } else {
            phase = .removed
        }
    }

    // MARK: peers and pairing

    /// A device's name where no ID shows next to it: with its ID when another device the
    /// Devices screen lists shows the same name.
    func label(_ p: Peer) -> String { PeerLabel.label(p, among: DeviceList.visible(peers, withHistory: historyIds)) }

    /// A device's name in History rows: with its ID when another paired device, or another
    /// device in History, shows the same name (a paired device counts only paired ones).
    func historyLabel(_ p: Peer) -> String {
        PeerLabel.label(p, among: peers.filter { historyIds.contains($0.id.text) || PeerLabel.paired($0) })
    }

    func pair(_ p: Peer) async {
        guard let core = core else { return }
        await once("pair:" + p.id.text) {
            let r: Result<PairSendResult, Error>
            do { r = .success(try await core.startPair(p.id)) } catch { r = .failure(error) }
            if let t = Core.pairAgainToast(r, name: label(p)) { toast = t }
            reload()
        }
    }
    func sendAgain(_ p: Peer) async {
        await once("sendAgain:" + p.id.text) {
            if let r = await core?.sendAgain(p.id), let t = Core.pairAgainToast(.success(r), name: label(p)) { toast = t }
            reload()
        }
    }
    func tryAgainGreyed(_ id: String, at now: Date = Date()) -> Bool { now < (tryAgainGreyUntil[id] ?? .distantPast) }
    /// Starts the grey time; false while it still runs (the tap does nothing).
    func startTryAgainGrey(_ id: String, at now: Date = Date()) -> Bool {
        guard !tryAgainGreyed(id, at: now) else { return false }
        tryAgainGreyUntil[id] = now.addingTimeInterval(AppModel.tryAgainGreySeconds)
        return true
    }
    func tryAgain(_ p: Peer) async {
        guard startTryAgainGrey(p.id.text) else { return }
        if let r = await core?.tryAgain(p.id), let t = Core.pairAgainToast(.success(r), name: label(p)) { toast = t }
        reload()
    }
    /// Automatic reply resends gave up: the pairing error, with the failure that ended them.
    /// Off the main screen it is held and shows when the main screen appears.
    func replyGaveUp(_ peer: PeerId, _ r: PairSendResult) {
        guard phase == .main else { held.append(.gaveUp(peer, r)); return }
        guard let p = peers.first(where: { $0.id == peer }),
              let t = Core.pairAgainToast(.success(r), name: label(p)) else { return }
        toast = t
    }
    private enum Held {
        case gaveUp(PeerId, PairSendResult)
        case text(String)
    }
    /// Reply give-ups and errors that came while another screen showed, in the order they came.
    private var held: [Held] = []
    /// Counted up at each session end: a request's error from an ended session is dropped.
    private(set) var session = 0
    /// The session ended: its held errors go, and its reply resends stop with no give-up shown.
    private func endSession() {
        held = []
        session += 1
        core?.stopReplyRetries()
    }
    /// An error for the main screen: off it, it is held and shows when the main screen appears.
    func showOnMain(_ t: String) {
        guard phase == .main else { held.append(.text(t)); return }
        toast = t
    }
    /// The error of a request that started in session `s`: dropped when that session ended
    /// before it failed, so it does not show after the next log in.
    func showOnMain(_ t: String, from s: Int) {
        guard s == session else { return }
        showOnMain(t)
    }
    /// On the main screen with no banner showing, the next held error shows; the others
    /// show in turn, each when the banner before it goes.
    private func showHeldGaveUps() {
        while phase == .main, toast == nil, !held.isEmpty {
            switch held.removeFirst() {
            case .gaveUp(let peer, let r): replyGaveUp(peer, r)
            case .text(let t): showOnMain(t)
            }
        }
    }
    /// Reply: one run per device at a time, so a double tap sends one pair message.
    func reply(_ p: Peer) async {
        await once("reply:" + p.id.text) {
            if let r = await core?.tapReply(p.id), let t = Core.pairAgainToast(.success(r), name: label(p)) { toast = t }
            reload()
        }
    }
    func cancelPairing(_ p: Peer) async {
        guard let core = core else { return }
        await once("cancelPairing:" + p.id.text) {
            let e = await core.cancelPairing(p.id)
            reload()
            if let e = e { toast = ErrorCopy.text(.cancelPairing(label(p)), ErrorCopy.reason(local: e)) }
        }
    }
    /// [Pair] on a device that asks to pair again or rejected this device: one run per peer at
    /// a time; a failure shows a toast.
    func pairAgain(_ p: Peer) async {
        guard let core = core, !pairAgainBusy.contains(p.id.text) else { return }
        pairAgainBusy.insert(p.id.text)
        defer { pairAgainBusy.remove(p.id.text) }
        let r: Result<PairSendResult, Error>
        do { r = .success(try await core.pairAgain(p.id)) } catch { r = .failure(error) }
        if let t = Core.pairAgainToast(r, name: label(p)) { toast = t }
        reload()
    }
    func remove(_ p: Peer) async {
        guard let core = core else { return }
        let s = session
        await once("remove:" + p.id.text) {
            let out = try? await core.removePeer(p.id)
            reload()
            if let t = Core.failText(out, .remove(label(p))) { showOnMain(t, from: s) }
        }
    }
    func localDelete(_ p: Peer) async { await core?.localDelete(p.id); reload() }
    func setHidden(_ p: Peer, _ h: Bool) {
        do { try core?.setHidden(p.id, h) } catch { settingFailed(error) }
        reload()
    }
    func setPeerSwitches(_ p: Peer, lockShow: Bool? = nil, showContent: Bool? = nil) {
        do { try core?.setPeerSwitches(p.id, lockShow: lockShow, showContent: showContent) } catch { settingFailed(error) }
        reload()
    }

    func approve(_ p: Peer) async -> ApproveOutcome? {
        var r: ApproveOutcome?
        let s = session
        await once("approve:" + p.id.text) {
            r = await core?.approve(p.id)
            // the app removes the reply notice once N shows the fingerprint
            reload()
            if let t = Core.failText(r, .confirm(label(p))) { showOnMain(t, from: s) }
        }
        return r
    }

    func approveSendAgain(_ p: Peer) async {
        guard let core = core else { return }
        let s = session
        let r = await core.postApprove(p.id, fresh: false)
        reload()
        if let t = Core.failText(r, .confirm(label(p))) { showOnMain(t, from: s) }
    }

    func deny(_ p: Peer) async {
        let s = session
        await once("deny:" + p.id.text) {
            let r = await core?.deny(p.id)
            reload()
            if let t = Core.failText(r, .reject(label(p))) { showOnMain(t, from: s) }
        }
    }

    func refresh() async {
        guard Date() >= refreshGreyUntil, let core = core else { return }
        refreshGreyUntil = Date().addingTimeInterval(AppModel.refreshGreySeconds)
        refreshing = true
        refreshDone = 0
        defer { refreshing = false }
        let out = await core.refresh(push: pushInfo, step: { n in await MainActor.run { self.refreshDone = n } })
        if let t = ErrorCopy.refreshFailText(out.fetch, push: out.push) { toast = t }
        reload()
    }

    /// A tap on a greyed (removed, missing or unreachable) row is a fetch trigger.
    func tapGreyed() async {
        await core?.fetchPeers()
        reload()
    }

    /// Remove the "Pairing fingerprint ready" notice once the fingerprint shows (pk).
    func fingerprintShown(_ p: Peer) {
        guard let me = me?.id, let e = pairings[p.id.text] else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [AppModel.pairingNoticeKey(me: me, peer: p.id, role: e.role)])
    }

    /// The pairing notice key is pk(N, X) on both devices: this device is N or X by its role.
    static func pairingNoticeKey(me: PeerId, peer: PeerId, role: PairDecide.Role) -> String {
        role == .x ? PairingCrypto.pairingKey(nId: peer, xId: me) : PairingCrypto.pairingKey(nId: me, xId: peer)
    }

    func countdown(_ e: PairingEntry) -> String? { Pairing.countdown(startedAt: e.startedAt, now: Int64(Date().timeIntervalSince1970)) }

    func hintLine(_ e: PairingEntry, _ p: Peer) -> String? { core?.hintLine(e, peer: p) }

    func canSendAgain(_ e: PairingEntry) -> Bool { core?.canSendAgain(e) ?? false }

    func noReply(_ e: PairingEntry, _ p: Peer) -> Bool { core?.noReply(e, peer: p) ?? false }

    /// Without Core only screenshot mode runs the same rule on the loaded pairings.
    func offersCancel(_ p: Peer) -> Bool {
        if let core { return core.offersCancel(p) }
        #if DEBUG
        // Screenshot mode runs with no Core and still shows the footer.
        if ScreenshotSample.isOn { return pairings[p.id.text] != nil || p.notPairedOnPeer }
        #endif
        // No Core (it failed to start): Cancel pairing would do nothing, so it is not offered.
        return false
    }

    /// Reject and Pair replace Cancel pairing on a half-state row (no Core: not offered).
    func offersPairAgain(_ p: Peer) -> Bool { core?.offersPairAgain(p) ?? false }

    var allSet: [Peer] { peers.filter { $0.inAll } }

    /// The tab bar shows: the banner then sits inside each tab, above the tab bar.
    var showsTabs: Bool { phase == .main }

    /// Logged in with no paired device: the Devices tab shows the first-pair steps, and Send
    /// and History offer Pair a device. State-driven, so it goes once a pairing
    /// completes and comes back when the last paired device is removed.
    var needsFirstPair: Bool { !peers.contains { $0.pinned && $0.state == .approved } }

    /// A plain launch opens Send only when a pairing is complete on both sides (this device
    /// approved the other and the other approves this one), else Devices.
    var launchesOnSend: Bool { peers.contains { $0.pinned && $0.state == .approved && $0.approvesMe } }

    /// Devices of this account waiting to pair: the Devices tab Pairing section.
    var waitingToPair: [Peer] {
        peers.filter { pairings[$0.id.text] != nil || (!$0.pinned && $0.state != .removed) }
    }

    var showAllOption: Bool { (try? store?.boolSetting(SettingKey.showAll, default: true)) ?? true }

    // MARK: send

    /// True when sent; false (draft kept) when not.
    @discardableResult
    func send(_ text: String, asURL: Bool = false, asText: Bool, toAll: Bool, peerIds: [String]) async -> Bool {
        // One send per tap: a second tap while the first is on its way keeps the draft and does nothing.
        guard let core = core, !busy.contains("send") else { return false }
        busy.insert("send")
        defer { busy.remove("send") }
        let type = SendScreenRules.sendType(text, asURL: asURL, asText: asText)
        let all = allSet
        let ids = toAll ? all.map { $0.id } : peerIds.compactMap { PeerId(text: $0) }
        var sent = false
        sendStep = 0
        sendRetry = 0
        do {
            let rep = try await SendProgress.$step.withValue({ s in
                _ = Task { @MainActor in if s > self.sendStep { self.sendStep = s } }
            }) {
                try await SendProgress.$retry.withValue({ a in
                    _ = Task { @MainActor in self.sendRetry = a }
                }) {
                    try await core.send(text, as: type, to: ids, allCount: all.count)
                }
            }
            toast = rep.toast
            toastIsSuccess = rep.allSent
            sent = true
        } catch {
            toast = ErrorCopy.sendFailText(error)
        }
        reload()
        return sent
    }

    // MARK: history

    func markRead(_ row: HistoryRow) {
        try? store?.db.exec("UPDATE history SET read = 1 WHERE rowid = ?", [.int(row.rowid)])
        reload()
    }

    /// With Sync deletions on, a row goes only once every other device took the del; else it
    /// stays, struck through, and the devices that did not take it are named.
    func deleteRows(_ ids: Set<Int64>) {
        guard let core = core else {
            for id in ids { try? store?.db.exec("DELETE FROM history WHERE rowid = ?", [.int(id)]) }
            reload()
            return
        }
        final class Local: @unchecked Sendable { var done = false, notice: String? }
        let local = Local()
        Task {
            do {
                // the list updates right after the local delete; the relay server file deletes go on after it
                let t = try await core.deleteHistoryRows(Array(ids), progress: { p in
                    await MainActor.run { self.deleteProgress = p }
                }, localDone: { notice in
                    await MainActor.run {
                        local.done = true
                        local.notice = notice
                        if let notice { self.toast = notice }
                        self.deleteDone(core)
                    }
                })
                if let t, local.notice == nil { toast = t }
            } catch { toast = ErrorCopy.deleteFailText(.deleteOnThisDevice, error) }
            if !local.done { deleteDone(core) }
        }
    }

    private func deleteDone(_ core: Core) {
        deleteProgress = nil
        // a deleted file row takes its file off this device
        try? core.pruneFiles(dir: filesDir)
        reload()
    }

    /// Copy from a screen: the value goes on the pasteboard and the banner says "Copied", or
    /// says to copy by hand when there was nothing to copy or the pasteboard took no text.
    func copy(_ value: String, success: String = ToastText.copied) {
        if !value.isEmpty { UIPasteboard.general.string = value }
        let r = ToastText.copyResult(value, pasteboardHasText: UIPasteboard.general.hasStrings, success: success)
        toast = r.text
        toastIsSuccess = r.ok
    }

    /// A tap on a device's name or ID: its device ID goes on the pasteboard.
    func copyDeviceId(_ id: Data) { copy(Ids.deviceId(id), success: ToastText.deviceIdCopied) }

    /// Tap on a url: re-check the parsed scheme, then open it directly.
    func open(_ row: HistoryRow) {
        markRead(row)
        guard row.dir == .incoming, row.type == "url", let u = URL(string: row.content), URLRule.isOpenable(u) else { return }
        UIApplication.shared.open(u)
    }

    // MARK: settings

    func boolSetting(_ k: String, _ d: Bool) -> Bool { (try? store?.boolSetting(k, default: d)) ?? d }
    func setBool(_ k: String, _ v: Bool) {
        do { try store?.setSetting(k, v ? "1" : "0") } catch { settingFailed(error) }
        objectWillChange.send()
    }
    var historyDays: Int { Int((try? store?.setting(SettingKey.historyDays)) ?? nil ?? "30") ?? 30 }
    func setHistoryDays(_ d: Int) {
        do { try store?.setSetting(SettingKey.historyDays, String(d)) } catch { settingFailed(error) }
        objectWillChange.send()
    }
    /// A setting write that threw: "Unable to change this setting." and why.
    private func settingFailed(_ e: Error) { toast = ErrorCopy.text(.changeSetting, ErrorCopy.reason(local: e)) }

    func rename(_ name: String) async {
        guard let core = core else { return }
        await once("rename") {
            await renameToast(core, name)
            reload()
        }
    }

    /// Renames this device; a failure shows the name rule only for a bad name, else the reason.
    private func renameToast(_ core: Core, _ name: String) async {
        let result: Result<APIOutcome, Error>
        do { result = .success(try await core.rename(name)) } catch { result = .failure(error) }
        if let t = ErrorCopy.renameFailText(name, result) { toast = t }
    }

    /// Notification tap routing (section 10).
    func handleTap(_ info: [AnyHashable: Any], action: String) async {
        if AppModel.defersTap(action: action, started: started) { pendingTap = (info, action); return }
        // a Copy on a cold launch runs at once: the store is opened here, ahead of start()
        if !started, store == nil {
            try? env.prepareDirectories()
            store = (try? env.openStoreChecked()) ?? nil
        }
        let key = store.flatMap { try? TapStamp.key($0) }
        if let m = TapStamp.drainM(info, key: key), let core = core {
            _ = await core.receiveTapped(m, inbox: env.inbox)
            reload()
        }
        // routing keys count only with the NSE stamp; relay userInfo is ignored
        let stamped = TapStamp.verified(info, key: key)
        let rowid = stamped ? (info["rowid"] as? NSNumber)?.int64Value : nil
        let row = AppModel.tapRow(rowid, store: store)
        if action == "COPY" {
            let value = row?.content ?? ""
            if !value.isEmpty { UIPasteboard.general.string = value }
            let r = ToastText.copyResult(value, pasteboardHasText: UIPasteboard.general.hasStrings)
            await postCopyNotice(r.text)
            return
        }
        switch stamped ? info["tap"] as? String : nil {
        case "url": if let r = row { open(r) }
        case "peers": highlightPeer = info["peer"] as? String
        case "history": showHistory = true
        case "detail": if let r = row { markRead(r); detailRow = r; showHistory = true }
        default: break
        }
    }

    /// A tap waits for the launch to finish, except Copy: it must run in the delegate callback,
    /// which is all the time the system gives an app that was not running.
    static func defersTap(action: String, started: Bool) -> Bool { !started && action != "COPY" }

    /// The result of a notification Copy as a local notification: line one is the title,
    /// line two the body. No category, so it carries no Copy action.
    private func postCopyNotice(_ text: String) async {
        let lines = ToastText.shown(text).split(separator: "\n", maxSplits: 1).map(String.init)
        let c = UNMutableNotificationContent()
        c.title = lines.first ?? ""
        if lines.count > 1 { c.body = lines[1] }
        let req = UNNotificationRequest(identifier: "copy-result", content: c, trigger: nil)
        try? await UNUserNotificationCenter.current().add(req)
    }

    /// The tapped row comes from the store: the NSE wrote it while the app was in the
    /// background, so the in-memory history does not have it yet.
    static func tapRow(_ rowid: Int64?, store: Store?) -> HistoryRow? {
        guard let r = rowid else { return nil }
        return (try? store?.historyRow(r)) ?? nil
    }

    /// The History row that is open, with its text and action buttons under it.
    @Published var detailRow: HistoryRow?
}
