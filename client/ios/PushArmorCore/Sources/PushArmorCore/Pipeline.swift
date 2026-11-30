import Foundation

/// The pinned state of one sender as the receive pipeline needs it.
public struct PinState: Sendable {
    public var id: PeerId
    public var signPub: Data
    public var encPub: Data
    public var pairingId: Data
    public var ruling: PeerState
    public init(id: PeerId, signPub: Data, encPub: Data, pairingId: Data, ruling: PeerState) {
        self.id = id
        self.signPub = signPub
        self.encPub = encPub
        self.pairingId = pairingId
        self.ruling = ruling
    }
}

/// Steps 4-9 of ios 6.1 for an inner message, as a pure function of the receiver state
/// (catalog Inner message, Replay window, Receiver acceptance). The store layer persists
/// the result in one transaction.
public enum ReceivePipeline {
    public enum Outcome: Equatable, Sendable {
        /// Accepted: the window advanced; apply the message.
        case accept
        /// A replay: "Invalid message received" (notice and History event).
        case invalid
        /// A seen n of url/text/tel with a History row: re-present that row, nothing else.
        case represent
        /// A seen n of a control type: silent duplicate, no state change.
        case noop
        /// Every other drop: generic "could not read".
        case unreadable
    }

    public struct Result: Sendable {
        public var outcome: Outcome
        /// Set once the signature verified (rows name the peer only then).
        public var verifiedFrom: PeerId?
        /// The from id when no pin exists for it (an unknown sender sets fetch_due).
        public var unknownFrom: PeerId?
        public var json: InnerJSON?
        /// approve / rename: the verified name.
        public var name: String?
        /// Unreadable outcome only: a verified, fresh approve from the pinned pairing whose name
        /// entry did not verify. The pairing fails visibly rather than waiting to time out.
        public var nameUnreadable = false
        public var windowAfter: ReplayWindow?
        public var pairingId: Data?
        /// Unreadable outcome only: a verified message of an unknown type. windowAfter is set when the
        /// sender is approved and its n is fresh (to be consumed); the receiver shows no row, no event
        /// and no error.
        public var ignored = false
        /// A verified message from an approved sender in a newer format version: the app shows
        /// S.newerVersion once.
        public var newerVersion = false
        /// Accept outcome only: the inflated inner JSON as received.
        public var raw: Data? = nil

        static func drop(_ from: PeerId? = nil) -> Result {
            Result(outcome: .unreadable, verifiedFrom: from, unknownFrom: nil, json: nil, name: nil, windowAfter: nil, pairingId: nil)
        }

        /// An unknown type from a sender that is not approved, or with a stale n: ignored, n not consumed.
        static func ignore(_ from: PeerId, pairingId: Data) -> Result {
            var r = Result(outcome: .unreadable, verifiedFrom: from, unknownFrom: nil, json: nil, name: nil, windowAfter: nil,
                           pairingId: pairingId)
            r.ignored = true
            return r
        }
    }

    public static func isControl(_ c: MessageContent) -> Bool { !c.isContent }

    /// - Parameters:
    ///   - pin: the pinned keys, pairing id and ruling for a from id (nil = not pinned).
    ///   - window: the replay window for a pinned sender.
    ///   - hasHistory: a History row exists for (sender, pairing id, n).
    public static func run(m: String, me: PeerId, key: PADecryptor, pin: (PeerId) -> PinState?,
                           window: (PeerId) -> ReplayWindow?, hasHistory: (PeerId, UInt64) -> Bool) -> Result {
        // step 1 / 4: strict b64url, size, HPKE open
        guard let plain = try? InnerMessage.open(m, me: me, key: key) else { return .drop() }
        // step 5: split, zero padding, length
        guard let sp = try? InnerMessage.split(plain) else { return .drop() }
        // step 6: account prefix, signer, one verify before inflate
        guard sp.from.sameAccount(as: me) else { return .drop() }
        guard let p = pin(sp.from) else {
            var r = Result.drop()
            r.unknownFrom = sp.from
            return r
        }
        let signPub: Data
        if let k = sp.keys {
            // embedded keys must be valid, hash to the from id and equal the pinned keys
            guard PublicKeys.validPair(signPub: k.signPub, encPub: k.encPub), sp.from.matches(signPub: k.signPub, encPub: k.encPub),
                  k.signPub == p.signPub, k.encPub == p.encPub else { return .drop() }
            signPub = k.signPub
        } else {
            signPub = p.signPub
        }
        guard Signatures.verify(sp.sig, data: InnerMessage.signedBytes(recipient: me, tail: sp.tail), publicKey: signPub) else {
            return .drop()
        }
        let from = sp.from
        guard sp.pairingId == p.pairingId, p.ruling != .removed else { return .drop(from) }
        // step 7: inflate with the cap only after the verify; strict JSON
        guard let raw = try? Deflate.inflateRaw(sp.deflated) else { return .drop(from) }
        let parsed: InnerJSON?
        var ignoredN: UInt64 = 0
        var newer = false
        do {
            parsed = try InnerJSON.parse(raw)
        } catch InnerJSON.Failure.unknownType(let n) {
            parsed = nil
            ignoredN = n
        } catch InnerJSON.Failure.newerVersion(let n) {
            parsed = nil
            ignoredN = n
            newer = true
        } catch {
            return .drop(from)
        }
        guard let j = parsed else {
            // verified, from the pinned pairing, no known type or a newer format, and no "show":
            // consume n like a control message, do nothing else
            guard sp.keys == nil else { return .drop(from) }
            guard p.ruling == .approved else { return .ignore(from, pairingId: p.pairingId) }
            guard var w = window(from) else { return .drop(from) }
            var r = Result(outcome: .unreadable, verifiedFrom: from, unknownFrom: nil, json: nil, name: nil, windowAfter: nil,
                           pairingId: p.pairingId)
            r.ignored = true
            r.newerVersion = newer
            if case .accept = w.outcome(ignoredN, control: true, hasHistory: false) { w.accept(ignoredN); r.windowAfter = w }
            return r
        }
        var isApprove = false
        if case .approve = j.content { isApprove = true }
        guard isApprove == (sp.keys != nil) else { return .drop(from) }
        if case .unknown = j.content, p.ruling != .approved { return .ignore(from, pairingId: p.pairingId) }
        // approve / rename: the name entry is checked before the replay window
        var name: String?
        switch j.content {
        case .approve(let f), .rename(let f):
            guard f.n == j.n, let v = NameEntry.verify(f, owner: from, recipient: me, pairingId: p.pairingId, ownerSignPub: p.signPub) else {
                var d = Result.drop(from)
                if isApprove, p.ruling == .approved || p.ruling == .unruled, let w = window(from),
                   case .accept = w.outcome(j.n, control: isControl(j.content), hasHistory: hasHistory(from, j.n)) {
                    d.nameUnreadable = true
                }
                return d
            }
            name = v
        default: break
        }
        // step 8: replay window
        guard var w = window(from) else { return .drop(from) }
        var r = Result(outcome: .accept, verifiedFrom: from, unknownFrom: nil, json: j, name: name, windowAfter: nil,
                       pairingId: p.pairingId)
        r.newerVersion = j.v > 1 && p.ruling == .approved
        r.raw = raw
        switch w.outcome(j.n, control: isControl(j.content), hasHistory: hasHistory(from, j.n)) {
        case .accept: break
        case .invalid:
            // a stale n of an unknown type is ignored, not reported as invalid; n is not consumed
            if case .unknown = j.content {
                var g = Result.ignore(from, pairingId: p.pairingId)
                g.newerVersion = r.newerVersion
                return g
            }
            r.outcome = .invalid; return r
        case .represent: r.outcome = .represent; return r
        case .noop: r.outcome = .noop; return r
        }
        // step 9: acceptance table
        switch j.content {
        case .url, .text, .tel, .file, .unknown, .rename, .remove, .delete, .logout, .login, .deny, .del:
            guard p.ruling == .approved else { return .drop(from) }
        case .approve:
            guard p.ruling == .approved || p.ruling == .unruled else { return .drop(from) }
        }
        w.accept(j.n)
        r.windowAfter = w
        return r
    }
}

/// A GET /peers entry check (catalog IDs, Encodings): account prefix, valid 65-byte points,
/// sign_pub != enc_pub, keys hash to the id's keyhash.
public enum PeerEntryCheck {
    public static func valid(id: String, signPub: String, encPub: String, myAccount: Data) -> (PeerId, Data, Data)? {
        guard let pid = PeerId(text: id), pid.account == myAccount,
              let s = B64URL.decode(signPub), let e = B64URL.decode(encPub),
              PublicKeys.validPair(signPub: s, encPub: e), pid.matches(signPub: s, encPub: e) else { return nil }
        return (pid, s, e)
    }
}
