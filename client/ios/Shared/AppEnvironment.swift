import Foundation
import UserNotifications
import PushArmorCore

/// Shared setup of the app, the NSE and the share extension: the App Group store, the
/// Keychain access group and the platform hooks (ios section 2).
final class AppEnvironment: PlatformHooks {
    static let shared = AppEnvironment()

    /// Info.plist keys set from build settings (project.yml).
    let appGroup: String = Bundle.main.object(forInfoDictionaryKey: "PAAppGroup") as? String ?? ""
    let keychainGroup: String = Bundle.main.object(forInfoDictionaryKey: "PAKeychainGroup") as? String ?? ""
    let googleClientId: String = Bundle.main.object(forInfoDictionaryKey: "PAGoogleClientID") as? String ?? ""
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"

    /// App Group defaults, so the app, the NSE and the share extension see the same 426 mark.
    var defaults: UserDefaults { (appGroup.isEmpty ? nil : UserDefaults(suiteName: appGroup)) ?? .standard }
    /// True when this version got HTTP 426 from the relay server.
    var updateRequired: Bool { UpdateGate.required(defaults, version: Self.version) }
    private var updateObserver: NSObjectProtocol?

    init() {
        // Any 426, in any process and on any request, marks this version.
        updateObserver = NotificationCenter.default.addObserver(forName: APIClient.upgradeRequired, object: nil, queue: nil) { [weak self] _ in
            guard let self else { return }
            UpdateGate.mark(self.defaults, version: Self.version)
        }
    }

    var containerURL: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)!
    }
    var storeDir: URL { containerURL.appendingPathComponent("store", isDirectory: true) }
    var dbURL: URL { storeDir.appendingPathComponent("pa.sqlite") }
    var canaryURL: URL { storeDir.appendingPathComponent("canary") }
    var inbox: LockedInbox { LockedInbox(dir: storeDir.appendingPathComponent("locked-inbox", isDirectory: true)) }
    lazy var keychain = KeychainKeyStore(accessGroup: keychainGroup)

    /// First launch (app only): store/ marked isExcludedFromBackup (side files inherit it),
    /// the canary with protection complete, the locked-inbox directory with protection none.
    func prepareDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: storeDir, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var dir = storeDir
        var rv = URLResourceValues()
        rv.isExcludedFromBackup = true
        try dir.setResourceValues(rv)
        if !fm.fileExists(atPath: canaryURL.path) {
            try Data([1]).write(to: canaryURL, options: [.atomic, .completeFileProtection])
        }
        try inbox.ensureDirectory()
    }

    /// Open pa.sqlite (WAL, file protection completeUntilFirstUserAuthentication).
    func openStore() throws -> Store {
        let s = try Store(path: dbURL.path)
        protectFiles()
        return s
    }

    /// App launch only: as openStore, but nil for a corrupt pa.sqlite. Nothing is changed
    /// or deleted.
    func openStoreChecked() throws -> Store? {
        let s = try StoreRepair.open(path: dbURL.path)
        protectFiles()
        return s
    }

    /// Reset this device, only after the user confirms it: an empty pa.sqlite after a
    /// best-effort DELETE of this device with the surviving Keychain keys.
    func resetStore() async throws -> Store {
        let s = try await StoreRepair.reset(path: dbURL.path, vault: keychain) { await self.deleteSelfBestEffort() }
        protectFiles()
        return s
    }

    private func deleteSelfBestEffort() async {
        guard let t = try? keychain.peerId(), let id = PeerId(text: t), let keys = try? keychain.load() else { return }
        // confirmed: nothing left for the old_id DELETE after the next sign-in
        if await StoreRepair.deleteSelf(api: APIClient(holds: defaults), signer: keys.signer, id: id) { keychain.deleteAll() }
    }

    private func protectFiles() {
        for suffix in ["", "-wal", "-shm"] {
            let p = dbURL.path + suffix
            if FileManager.default.fileExists(atPath: p) {
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                       ofItemAtPath: p)
            }
        }
    }

    func makeCore(store: Store, keys: DeviceKeys) -> Core {
        let me = try? store.me()
        let api = APIClient(offsetS: me?.clockOffset ?? 0, holds: defaults)
        return Core(store: store, api: api, keys: keys, hooks: self)
    }

    // MARK: PlatformHooks

    func wipeKeys() { keychain.deleteAll() }
    func removeLockedInbox() { inbox.removeAll() }
    func removeDeliveredNotifications() { UNUserNotificationCenter.current().removeAllDeliveredNotifications() }
    func wipeFiles(tasks: [String]) { FileTransfers.shared.wipeAll(tasks: tasks) }

    /// Sync deletions: the delivered notifications of the deleted History rows go.
    /// Awaited, so the NSE does not hand over its content before the removal is asked for.
    func removeDeliveredNotifications(rowids: [Int64]) async {
        let gone = Set(rowids)
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications().filter { n in
            guard let r = n.request.content.userInfo["rowid"] as? NSNumber else { return false }
            return gone.contains(r.int64Value)
        }.map { $0.request.identifier }
        if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }

    /// The lock-screen switch reads the canary (protection complete): a failed read means
    /// the phone is locked.
    func isProtectedDataLocked() -> Bool { (try? Data(contentsOf: canaryURL)) == nil }
}

/// Banner -> notification content (NSE and app re-presentation).
enum BannerContent {
    /// Fresh content: nothing of the relay's alert (subtitle included) is kept; only "m"
    /// is copied into userInfo (spec 6.2).
    static func content(_ b: Banner, m: Any?, key: Data?, handled: Bool = false) -> UNMutableNotificationContent {
        let c = UNMutableNotificationContent()
        c.title = b.title
        c.body = b.body
        c.sound = .default
        c.categoryIdentifier = b.category.rawValue
        c.threadIdentifier = b.threadId
        c.userInfo = b.userInfo(m: m, key: key, handled: handled)
        return c
    }

    /// NSE time expiry before the commit: fresh "New message" content; nothing of the
    /// relay's alert or userInfo is kept but "m".
    static func expiry(m: Any?) -> UNMutableNotificationContent {
        let b = Banner.fallback
        let c = UNMutableNotificationContent()
        c.title = S.title
        c.body = b.body
        c.sound = .default
        c.categoryIdentifier = b.category.rawValue
        c.threadIdentifier = b.threadId
        c.userInfo = Banner.expiryUserInfo(m: m)
        return c
    }

    /// Category ids with their actions; every category sets hiddenPreviewsBodyPlaceholder
    /// "New message". Copy actions require authentication.
    static func categories() -> Set<UNNotificationCategory> {
        let open = UNNotificationAction(identifier: "OPEN", title: "Open", options: [.foreground])
        let copy = UNNotificationAction(identifier: "COPY", title: "Copy", options: [.authenticationRequired])
        let ok = UNNotificationAction(identifier: "OK", title: "OK", options: [])
        func cat(_ id: BannerCategory, _ actions: [UNNotificationAction]) -> UNNotificationCategory {
            UNNotificationCategory(identifier: id.rawValue, actions: actions, intentIdentifiers: [],
                                   hiddenPreviewsBodyPlaceholder: S.fallback, options: [])
        }
        return [cat(.url, [open, copy]), cat(.text, [copy]), cat(.tel, [copy]), cat(.event, []), cat(.notice, [ok])]
    }
}
