import Foundation

public enum ReceiveMode: Sendable {
    /// Notification Service Extension: banner, one try for pair sends (8 s cap).
    case nse
    /// App drain of the locked inbox or delivered notifications: no banner.
    case drain
    /// A "c" returned by POST /approve: never a push, no banner, no event, no Invalid.
    case returnedC
}

public struct ReceiveResult: Sendable {
    public var banner: Banner?
    public var rowid: Int64?
    /// The step 8-9 transaction committed (serviceExtensionTimeWillExpire then delivers
    /// the banner).
    public var committed: Bool
    /// A url/text/tel row was written (drain counts these).
    public var newMessage: Bool
    /// An approve (pushed or returned) verified in this run.
    public var approveVerified: Bool
    /// The NSE ran steps 3-9 or wrote the drop event: the app drain skips this push.
    public var handled = false
    /// A drop caused by a thrown store error (busy, I/O, me() read), not a final verdict.
    public var fault = false
    /// A verified remove(me) or delete applied: the removal check runs before any wipe.
    var removalSignal = false
    /// History rows a del removed: receive awaits the removal of their delivered notifications.
    var deletedRowids: [Int64] = []
    /// A file message wrote this files record (the NSE may start its download).
    public var fileId: Int64?

    static func plain(_ b: Banner?) -> ReceiveResult {
        ReceiveResult(banner: b, rowid: nil, committed: false, newMessage: false, approveVerified: false)
    }
}

extension Core {
    var lockSettings: (show: Bool, content: Bool) {
        ((try? store.boolSetting(SettingKey.lockShow, default: true)) ?? true,
         (try? store.boolSetting(SettingKey.showContent, default: true)) ?? true)
    }

    /// The 6.2 banner for a History message row.
    /// A device's name in notices and toasts, with its ID when another device the Devices
    /// screen lists shows the same name.
    public func shownName(_ p: Peer?) -> String {
        let shown = Set(HistoryFilter.listed((try? store.history()) ?? []).compactMap { $0.peerId })
        return PeerLabel.label(p, among: DeviceList.visible((try? store.peers()) ?? [], withHistory: shown))
    }

    public func banner(forRow row: HistoryRow) -> Banner {
        let pid = row.peerId.flatMap { PeerId(text: $0) }
        let peer = pid.flatMap { try? store.peer($0) }
        let ls = lockSettings
        let body = LockScreen.body(mainShow: ls.show, peerShow: peer?.lockShow ?? true, mainContent: ls.content,
                                   peerContent: peer?.showContent ?? true, locked: hooks?.isProtectedDataLocked() ?? false,
                                   peerName: shownName(peer), content: row.content)
        let cat: BannerCategory
        let tap: Banner.Tap
        switch row.type {
        case "url": cat = .url; tap = .openURL(row.content)
        case "tel": cat = .tel; tap = .detail
        default: cat = .text; tap = .detail
        }
        let title = body == row.content ? peer.map { S.quoted(shownName($0)) } ?? S.unknownSender : S.title
        return Banner(body: body, locKey: nil, category: cat, threadId: pid.map(Banner.peerThread) ?? Banner.dropThread,
                      rowid: row.rowid, tap: tap, title: title)
    }

    func noticeBanner(_ body: String, peer: PeerId?, category: BannerCategory, thread: String? = nil, tap: Banner.Tap) -> Banner {
        Banner(body: body, locKey: nil, category: category, threadId: thread ?? peer.map(Banner.peerThread) ?? Banner.dropThread,
               rowid: nil, tap: tap)
    }

    /// A drop: event row (when the DB is readable) and the could-not-read banner. A fault drop
    /// writes no event: the push is retried, and the retry writes it if it ends unreadable.
    /// A drop whose event write throws is a fault too: the drop is final only once stored.
    func drop(_ mode: ReceiveMode, peer: PeerId? = nil, invalid: Bool = false, fault: Bool = false) -> ReceiveResult {
        if mode == .returnedC { return .plain(nil) }
        let now = clock()
        var r = ReceiveResult.plain(mode == .nse ? (invalid ? .invalid : .dropped) : nil)
        r.fault = fault
        if !fault {
            do {
                try store.addEvent(invalid ? .invalid : .couldNotRead, peer: peer, content: invalid ? S.invalid : S.dropped, now: now)
            } catch {
                r.fault = true
            }
        }
        return r
    }

    /// Steps 1 and 3-10 of ios 6.1 (step 2, the key load, is done by the caller).
    public func receive(_ m: String, mode: ReceiveMode) async -> ReceiveResult {
        // step 1
        guard m.utf8.count <= InnerMessage.maxWire, B64URL.isStrict(m) else { return drop(mode) }
        // step 3
        guard let me = try? store.me() else { return drop(mode, fault: true) }
        guard let myId = me.id, !me.removed else { return drop(mode) }
        if m.utf8.count == PairMessage.wireLength {
            if mode == .returnedC { return .plain(nil) }
            return await receivePair(m, me: myId, mode: mode)
        }
        let r = receiveInner(m, me: myId, mode: mode)
        if !r.deletedRowids.isEmpty { await hooks?.removeDeliveredNotifications(rowids: r.deletedRowids) }
        if r.removalSignal && mode != .nse { await confirmRemoval() }
        return r
    }

    /// NSE: the removal check for a pushed remove(me) or delete, run only when `run` (enough
    /// budget left). Its removal banner shows only once the wipe is confirmed; until then the
    /// banner says the device list changed.
    public func confirmPushedRemoval(_ r: ReceiveResult, run: Bool) async -> ReceiveResult {
        guard r.removalSignal else { return r }
        if run, await confirmRemoval(timeout: 5) { return r }
        var u = r
        u.banner = Banner(body: S.peerListChanged, locKey: nil, category: .event,
                          threadId: r.banner?.threadId ?? Banner.dropThread, rowid: nil, tap: .peers(nil))
        return u
    }

    struct Applied {
        var banner: Banner?
        var rowid: Int64?
        var newMessage = false
        var approveVerified = false
        var removalSignal = false
        /// History rows a del removed: their delivered notifications go after the commit.
        var deletedRowids: [Int64] = []
        var fileId: Int64?
    }

    /// Steps 4-8 and the step 9 table for an inner message against the stored pins and windows.
    func runPipeline(_ m: String, me: PeerId) -> ReceivePipeline.Result {
        let store = self.store
        return ReceivePipeline.run(
            m: m, me: me, key: keys.decryptor,
            pin: { id in
                guard let p = try? store.peer(id), p.pinned else { return nil }
                return PinState(id: id, signPub: p.signPub!, encPub: p.encPub!, pairingId: p.pairingId!, ruling: p.state)
            },
            window: { id in
                guard let p = try? store.peer(id), let rp = try? store.replay(id), rp.pairingId == p.pairingId else { return nil }
                return rp.window
            },
            hasHistory: { id, n in
                guard let p = try? store.peer(id), let pid = p.pairingId else { return false }
                return (try? store.historyRow(peer: id, pairingId: pid, n: n)) != nil
            })
    }

    /// GET /peers "removed": each entry is the sealed remove(B) a peer sent for me. Open it
    /// like a live push, quietly: a fresh remove(B) applies exactly as the push would (same replay
    /// bookkeeping); anything else is dropped with no notice and no History row.
    /// The Worker keeps at most RM_MAX_ENTRIES (8) stored removes per device; entries past
    /// that are ignored, as a malformed entry is, so a bad reply cannot cost more HPKE opens.
    static let maxFetchedRemoves = 8

    func applyFetchedRemoves(_ removed: JSONValue?, me: PeerId, now: Int64) throws {
        guard let members = removed?.objectMembers else { return }
        for (bT, v) in members.prefix(Core.maxFetchedRemoves) {
            guard let b = PeerId(text: bT), b != me, let m = v.stringValue,
                  m.utf8.count <= InnerMessage.maxWire, B64URL.isStrict(m) else { continue }
            let r = runPipeline(m, me: me)
            guard r.outcome == .accept, let j = r.json, case .remove(let t) = j.content, t == b.text else { continue }
            _ = try apply(r, me: me, mode: .drain, now: now)
        }
    }

    func receiveInner(_ m: String, me: PeerId, mode: ReceiveMode) -> ReceiveResult {
        let now = clock()
        let store = self.store
        do {
            let (r, applied) = try store.db.write { () -> (ReceivePipeline.Result, Applied?) in
                let r = runPipeline(m, me: me)
                if r.newerVersion, mode != .returnedC { try store.setSetting(SettingKey.newerVersionSeen, "1") }
                if r.ignored, mode != .returnedC, let w = r.windowAfter, let pid = r.pairingId {
                    try store.saveReplay(r.verifiedFrom!, pairingId: pid, window: w)
                }
                if r.nameUnreadable, let from = r.verifiedFrom {
                    // its name could not be read: the pairing fails and the device waits to pair again
                    try store.dropPin(from)
                    if var q = try store.peer(from) { q.note = PairNote.nameUnreadable.rawValue; try store.savePeer(q) }
                }
                guard r.outcome == .accept else { return (r, nil) }
                // a returned c may only be an approve; anything else is dropped before
                // the replay window is saved, so a real delivery of it still applies.
                if mode == .returnedC { guard let j = r.json, case .approve = j.content else { return (r, nil) } }
                return (r, try apply(r, me: me, mode: mode, now: now))
            }
            switch r.outcome {
            case .accept:
                guard let a = applied else { return drop(mode) }
                var res = ReceiveResult(banner: mode == .nse ? a.banner : nil, rowid: a.rowid, committed: true,
                                        newMessage: a.newMessage, approveVerified: a.approveVerified)
                res.removalSignal = a.removalSignal
                res.deletedRowids = a.deletedRowids
                res.fileId = a.fileId
                return res
            case .invalid:
                return drop(mode, peer: r.verifiedFrom, invalid: true)
            case .represent:
                guard mode == .nse, let from = r.verifiedFrom, let j = r.json, let pid = r.pairingId,
                      let row = try? store.historyRow(peer: from, pairingId: pid, n: j.n) else { return .plain(nil) }
                // a row of a type from a newer version, or a file row, re-presents the generic fallback
                let b = row.type == "unknown" || row.type == "file" ? Banner.fallback : banner(forRow: row)
                return ReceiveResult(banner: b, rowid: row.rowid, committed: true, newMessage: false,
                                     approveVerified: false)
            case .noop:
                guard mode == .nse, let from = r.verifiedFrom, let j = r.json else { return .plain(nil) }
                let p = try? store.peer(from)
                return .plain(controlBanner(j.content, peer: p, name: r.name, me: me, removed: 0))
            case .unreadable:
                if r.ignored { return .plain(mode == .nse ? .fallback : nil) }
                if r.nameUnreadable, let from = r.verifiedFrom {
                    let platform = (try? store.peer(from))?.platform
                    return .plain(mode == .nse ? noticeBanner(S.nameUnreadable(platform), peer: from, category: .notice,
                                                              tap: .peers(from.text)) : nil)
                }
                if let u = r.unknownFrom, mode != .returnedC, (try? store.peer(u)) == nil {
                    try? store.setMe("fetch_due", .int(1))
                }
                return drop(mode, peer: r.verifiedFrom)
            }
        } catch {
            return drop(mode, fault: true)
        }
    }

    /// True once after a message in a newer format version arrived: the app shows
    /// S.newerVersion and the flag clears.
    public func takeNewerVersionSeen() throws -> Bool {
        try store.db.write { () -> Bool in
            guard try store.boolSetting(SettingKey.newerVersionSeen, default: false) else { return false }
            try store.setSetting(SettingKey.newerVersionSeen, nil)
            return true
        }
    }

    /// The banner a control type shows (also re-presented for a seen-n duplicate).
    func controlBanner(_ c: MessageContent, peer p: Peer?, name: String?, me: PeerId, removed: Int? = nil) -> Banner? {
        let id = p?.id
        let nm = shownName(p)
        switch c {
        case .approve: return noticeBanner(S.approved(p?.state == .approved ? nm : S.aPeer), peer: id, category: .event, tap: .peers(id?.text))
        case .rename:
            // a rename with no name was never shown; a duplicate of an applied rename no
            // longer knows the old name, so it says "A device" rather than "X" renamed to "X"
            guard let name = name else { return nil }
            return noticeBanner(S.renamed(p?.name == name ? S.aPeer : nm, DeviceName.display(name)), peer: id, category: .event, tap: .peers(id?.text))
        case .remove(let t): return noticeBanner(t == me.text ? S.thisDeviceRemoved : S.peerListChanged, peer: id, category: .event, tap: .peers(nil))
        case .delete: return noticeBanner(S.accountDeleted, peer: id, category: .event, tap: .peers(nil))
        case .deny: return noticeBanner(S.denied(nm), peer: id, category: .notice, tap: .peers(id?.text))
        case .logout: return noticeBanner(S.loggedOutNotice(nm), peer: id, category: .notice, tap: .peers(id?.text))
        case .login: return noticeBanner(S.loggedInNotice(nm), peer: id, category: .notice, tap: .peers(id?.text))
        case .del(let ids): return noticeBanner(S.messagesDeleted(removed ?? ids.count, nm), peer: id, category: .event, tap: .history)
        case .url, .text, .tel, .file, .unknown: return nil
        }
    }

    /// The History type and content of a url, text, tel or file message (a file row is named at
    /// `now`, Unix s); nil for any other type.
    static func contentRow(_ c: MessageContent, now: Int64) -> (type: String, content: String)? {
        switch c {
        case .url(let s), .text(let s), .tel(let s):
            var type = "text", content = s
            if case .url = c, let u = URLRule.parse(s) { type = "url"; content = u.href }
            if case .tel = c, PhoneDetection.isPhone(s) { type = "tel" }
            return (type, content)
        case .file(let f):
            return ("file", FileFlow.name(f.name, timeSec: now))
        default:
            return nil
        }
    }

    /// Settings key: the app version that last parsed the unknown rows again.
    public static let reparsedVersionKey = "reparsed_version"

    /// Once per app version (`version`, e.g. "0.0.60+61"): every unknown row with its stored JSON
    /// that this version now reads becomes the row a receive would have stored, in place (same
    /// rowid, time, device, direction and read state). Quiet: no notification, no download
    /// start, no message sent. A file gets its files record as an arrival that did not start a
    /// download, which only the Download button starts. Rows this version still does not read stay unknown with their JSON.
    public func reparseUnknownRows(version: String) throws {
        guard try store.setting(Core.reparsedVersionKey) != version else { return }
        let now = clock()
        try store.db.write {
            let rows = try store.db.query("SELECT rowid, created_local, raw_json FROM history WHERE type = 'unknown' AND raw_json IS NOT NULL")
            for row in rows {
                guard let rowid = row.int("rowid"), let created = row.int("created_local"), let raw = row.text("raw_json"),
                      let j = try? InnerJSON.parse(Data(raw.utf8)), let c = Core.contentRow(j.content, now: created) else { continue }
                try store.db.exec("UPDATE history SET type = ?, content = ?, msg_id = ?, raw_json = NULL WHERE rowid = ?",
                                  [.text(c.type), .text(c.content), .opt(j.id), .int(rowid)])
                if case .file(let f) = j.content {
                    var rec = Core.receivedFile(f, historyRowid: rowid, now: now)
                    rec.name = c.content
                    rec.created = created
                    // waits for the Download button: no automatic download, now or at a later catch-up
                    if rec.state == "pending" { rec.code = Core.manualOnlyCode }
                    try store.addFile(rec)
                }
            }
            try store.setSetting(Core.reparsedVersionKey, version)
        }
    }

    /// Step 9: the acceptance table, inside the step 8 transaction.
    func apply(_ r: ReceivePipeline.Result, me: PeerId, mode: ReceiveMode, now: Int64) throws -> Applied? {
        guard let from = r.verifiedFrom, let j = r.json, let w = r.windowAfter, let pid = r.pairingId,
              var p = try store.peer(from) else { return nil }
        try store.saveReplay(from, pairingId: pid, window: w)
        p.missing = false
        var a = Applied()
        switch j.content {
        case .url, .text, .tel:
            guard let c = Core.contentRow(j.content, now: now) else { return nil }
            try store.savePeer(p)
            let rowid = try store.addMessage(dir: .incoming, peer: from, type: c.type, content: c.content, n: j.n, pairingId: pid,
                                             read: false, results: nil, now: now, msgId: j.id)
            a.rowid = rowid
            a.newMessage = true
            if let row = try store.historyRow(rowid) { a.banner = banner(forRow: row) }
            return a
        case .file(let f):
            // the file row (content: the file name); its transfer state is the files record
            guard let c = Core.contentRow(j.content, now: now) else { return nil }
            try store.savePeer(p)
            let rowid = try store.addMessage(dir: .incoming, peer: from, type: c.type,
                                             content: c.content, n: j.n,
                                             pairingId: pid, read: false, results: nil, now: now, msgId: j.id)
            a.rowid = rowid
            // a file already past expires is stored expired (never downloaded); its notification is
            // the generic one, as for any message whose content is not shown
            a.fileId = try store.addFile(Core.receivedFile(f, historyRowid: rowid, now: now))
            a.newMessage = true
            a.banner = Banner.fallback
            return a
        case .unknown(let k):
            // a row with no actions that shows S.unknownType (content: the raw type key), stored
            // like a text row with the received JSON, parsed again after an app update; the
            // notification stays the generic fallback
            try store.savePeer(p)
            a.rowid = try store.addMessage(dir: .incoming, peer: from, type: "unknown", content: k, n: j.n,
                                           pairingId: pid, read: false, results: nil, now: now, msgId: j.id,
                                           rawJSON: r.raw.map { String(decoding: $0, as: UTF8.self) })
            a.newMessage = true
            a.banner = Banner.fallback
            return a
        case .approve(let f):
            guard let name = r.name else { return nil }
            if p.state == .approved {
                if !p.approveVerified {
                    p.approveVerified = true
                    p.approveVerifiedAt = now
                    a.approveVerified = true
                    try store.deletePairing(from)   // the entry ends when X's approve verifies
                }
                if Int64(f.n) > p.nameN { p.name = name; p.nameN = Int64(f.n) }
            } else if Int64(f.n) > p.pendingN {
                p.pendingName = name
                p.pendingN = Int64(f.n)
            }
            try store.savePeer(p)
        case .rename(let f):
            guard let name = r.name else { return nil }
            let old = shownName(p)
            if Int64(f.n) > p.nameN { p.name = name; p.nameN = Int64(f.n) }
            try store.savePeer(p)
            a.banner = noticeBanner(S.renamed(old, DeviceName.display(name)), peer: from, category: .event, tap: .peers(from.text))
            return a
        case .remove(let t):
            try store.savePeer(p)
            if t == me.text {
                try store.setSetting(Core.removalCheckKey, "remove")
                a.removalSignal = true
            } else if let tid = PeerId(text: t) {
                if try store.peer(tid) == nil {
                    var np = Peer(id: tid)
                    np.state = .removed
                    try store.savePeer(np)
                } else {
                    try store.dropPin(tid, state: .removed)
                }
            }
        case .delete:
            try store.savePeer(p)
            try store.setSetting(Core.removalCheckKey, "delete")
            a.removalSignal = true
        case .logout, .login:
            var loggedOut = false
            if case .logout = j.content { loggedOut = true }
            if Int64(j.n) > p.logoutN {
                p.loggedOut = loggedOut
                p.logoutN = Int64(j.n)
            }
            try store.savePeer(p)
        case .deny:
            p.deniedMeMsg = true
            try store.savePeer(p)
        case .del(let ids):
            // always obeyed, whatever this device's own Sync deletions setting
            try store.savePeer(p)
            a.deletedRowids = try store.deleteHistory(msgIds: ids)
        }
        a.banner = controlBanner(j.content, peer: try store.peer(from) ?? p, name: r.name, me: me, removed: a.deletedRowids.count)
        return a
    }
}
