import XCTest
@testable import PushArmorCore

/// Unknown rows keep the received JSON; once after an app update the rows this version reads
/// become their usual rows, quietly.
final class UnknownReparseTests: XCTestCase {
    var w: FakeWorker!
    var clock: TestClock!

    override func setUp() {
        w = FakeWorker()
        clock = TestClock()
    }

    func dev(_ name: String) throws -> Device { try Device(worker: w, clock: clock, name: name) }

    static let fileRef = FileRef(url: "https://b2file.pusharmor.com/v1/202611230347/3f9a1c5e7b2d4a60/202611230347-0123456789abcdef0123456789abcdef",
                                 expires: 4_000_000_000, key: String(repeating: "A", count: 43), name: "report (1).pdf",
                                 size: 1234567, sha256: "n4bQgYhMfWWaL-qgxVrQFaO_TxsrC4Is0V1sFbDwCgg")

    func rawJSON(_ s: Store, _ rowid: Int64) throws -> String? {
        try s.db.one("SELECT raw_json FROM history WHERE rowid = ?", [.int(rowid)])?.text("raw_json")
    }

    /// An unknown row as an older version stored it, with the received JSON.
    func addUnknown(_ x: Device, from: PeerId, key: String, json: String?, n: UInt64, read: Bool = false, at: Int64 = 1000,
                    msgId: String? = "m1") throws -> Int64 {
        try x.core.store.addMessage(dir: .incoming, peer: from, type: "unknown", content: key, n: n, pairingId: Data([1, 2]),
                                    read: read, results: nil, now: at, msgId: msgId, rawJSON: json)
    }

    func json(_ j: InnerJSON) -> String { String(decoding: j.encode(), as: UTF8.self) }

    /// a received unknown type with "show", and a newer format version with "show", keep the JSON in the row.
    func testUnknownRowKeepsJSON() async throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try await Scenario.pairFully(w, n, x)
        for t in ["{\"v\":1,\"n\":N,\"id\":\"abc_DEF-123\",\"show\":true,\"zzz\":\"v\"}",
                  "{\"v\":2,\"n\":N,\"id\":\"m2\",\"show\":true,\"text\":\"hi\"}"] {
            let pin = try n.core.store.reserveCounter(x.id)
            let sent = t.replacingOccurrences(of: "N", with: String(pin.n))
            let m = try InnerMessage.seal(raw: Data(sent.utf8), approve: false, signer: n.keys.signer, from: n.id, to: x.id,
                                          toEncPub: pin.encPub, pairingId: pin.pairingId, keys: nil)
            let r = await x.core.receive(m, mode: .nse)
            let rowid = try XCTUnwrap(r.rowid, t)
            XCTAssertEqual(try x.core.store.historyRow(rowid)?.type, "unknown", t)
            XCTAssertEqual(try rawJSON(x.core.store, rowid), sent, t)
        }
        // a text row stores no JSON
        let rep = try await n.core.send("plain", as: .text, to: [x.id], allCount: 1)
        XCTAssertTrue(rep.allSent)
        let r = await x.drainInbox(w)
        let rowid = try XCTUnwrap(r.compactMap { $0.rowid }.last)
        XCTAssertEqual(try x.core.store.historyRow(rowid)?.type, "text")
        XCTAssertNil(try rawJSON(x.core.store, rowid))
    }

    /// after an app update, an unknown row whose JSON is a text message becomes the text row a
    /// receive stores, in place, with no request, no file, no flag and its read state kept.
    func testReparseMakesTextRowQuietly() throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let unread = try addUnknown(x, from: n.id, key: "text", json: json(InnerJSON(n: 5, content: .text("hi"), id: "m1")), n: 5)
        let read = try addUnknown(x, from: n.id, key: "url", json: json(InnerJSON(n: 6, content: .url("https://example.com/a"), id: "m2")),
                                  n: 6, read: true, at: 1001, msgId: "m2")
        let before = try XCTUnwrap(try x.core.store.historyRow(unread))
        let calls = w.calls.count
        try x.core.reparseUnknownRows(version: "0.0.99+1")
        let row = try XCTUnwrap(try x.core.store.historyRow(unread))
        XCTAssertEqual(row.type, "text")
        XCTAssertEqual(row.content, "hi")
        XCTAssertEqual(row.rowid, before.rowid)
        XCTAssertEqual(row.createdLocal, 1000)
        XCTAssertEqual(row.peerId, n.id.text)
        XCTAssertEqual(row.dir, .incoming)
        XCTAssertEqual(row.n, 5)
        XCTAssertEqual(row.pairingId, Data([1, 2]))
        XCTAssertEqual(row.msgId, "m1")
        XCTAssertFalse(row.read)
        XCTAssertNil(try rawJSON(x.core.store, unread))
        let u = try XCTUnwrap(try x.core.store.historyRow(read))
        XCTAssertEqual(u.type, "url")
        XCTAssertEqual(u.content, "https://example.com/a")
        XCTAssertTrue(u.read)
        XCTAssertEqual(try x.core.store.history().count, 2)
        XCTAssertEqual(w.calls.count, calls)
        XCTAssertTrue(w.take(n.id).isEmpty)
        XCTAssertTrue(try x.core.store.allFiles().isEmpty)
        XCTAssertFalse(try x.core.takeNewerVersionSeen())
    }

    /// a row this version still does not read stays unknown with its JSON; a row with no JSON is untouched.
    func testReparseKeepsUnreadRows() throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let zzz = "{\"v\":1,\"n\":5,\"id\":\"m1\",\"show\":true,\"zzz\":1}"
        let newer = "{\"v\":2,\"n\":6,\"id\":\"m2\",\"show\":true,\"text\":\"hi\"}"
        let a = try addUnknown(x, from: n.id, key: "zzz", json: zzz, n: 5)
        let b = try addUnknown(x, from: n.id, key: "text", json: newer, n: 6, msgId: "m2")
        let c = try addUnknown(x, from: n.id, key: "text", json: nil, n: 7, msgId: "m3")
        try x.core.reparseUnknownRows(version: "0.0.99+1")
        let cases: [(Int64, String, String?)] = [(a, "zzz", zzz), (b, "text", newer), (c, "text", nil)]
        for (rowid, key, j) in cases {
            let row = try XCTUnwrap(try x.core.store.historyRow(rowid))
            XCTAssertEqual(row.type, "unknown")
            XCTAssertEqual(row.content, key)
            XCTAssertEqual(try rawJSON(x.core.store, rowid), j)
        }
        XCTAssertEqual(try x.core.store.setting(Core.reparsedVersionKey), "0.0.99+1")
    }

    /// the parse runs once per version: a row added later waits for the next version change.
    func testReparseRunsOncePerVersion() throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        try x.core.reparseUnknownRows(version: "0.0.99+1")
        let rowid = try addUnknown(x, from: n.id, key: "text", json: json(InnerJSON(n: 5, content: .text("hi"), id: "m1")), n: 5)
        try x.core.reparseUnknownRows(version: "0.0.99+1")
        XCTAssertEqual(try x.core.store.historyRow(rowid)?.type, "unknown")
        try x.core.reparseUnknownRows(version: "0.0.99+2")
        XCTAssertEqual(try x.core.store.historyRow(rowid)?.type, "text")
        let later = try addUnknown(x, from: n.id, key: "text", json: json(InnerJSON(n: 6, content: .text("yo"), id: "m2")), n: 6,
                                   msgId: "m2")
        try x.core.reparseUnknownRows(version: "0.0.99+2")
        XCTAssertEqual(try x.core.store.historyRow(later)?.type, "unknown")
    }

    /// a file message becomes the file row named at its arrival time, with a files record that
    /// waits (pending, no task, no attempt) and no request; an expired one is stored expired.
    func testReparseFileRowStartsNoDownload() throws {
        let n = try dev("Ndev"), x = try dev("Xdev")
        let f = UnknownReparseTests.fileRef
        let rowid = try addUnknown(x, from: n.id, key: "file", json: json(InnerJSON(n: 5, content: .file(f), id: "m1")), n: 5)
        let old = FileRef(url: f.url, expires: 1000, key: f.key, name: f.name, size: f.size, sha256: f.sha256)
        let gone = try addUnknown(x, from: n.id, key: "file", json: json(InnerJSON(n: 6, content: .file(old), id: "m2")), n: 6,
                                  msgId: "m2")
        let calls = w.calls.count
        try x.core.reparseUnknownRows(version: "0.0.99+1")
        let row = try XCTUnwrap(try x.core.store.historyRow(rowid))
        XCTAssertEqual(row.type, "file")
        XCTAssertEqual(row.content, FileFlow.name(f.name, timeSec: 1000))
        XCTAssertEqual(row.createdLocal, 1000)
        let rec = try XCTUnwrap(try x.core.store.file(historyRowid: rowid))
        XCTAssertEqual(rec.state, "pending")
        XCTAssertEqual(rec.name, row.content)
        XCTAssertNil(rec.task)
        XCTAssertEqual(rec.attempts, 0)
        XCTAssertEqual(rec.url, f.url)
        XCTAssertEqual(try x.core.store.file(historyRowid: gone)?.state, "failed")
        XCTAssertEqual(try x.core.store.file(historyRowid: gone)?.code, FileRules.FinalCode.expired.rawValue)
        XCTAssertEqual(w.calls.count, calls)
        // catch-up skips it on any network; the Download button still starts it
        XCTAssertTrue(try x.core.fileCatchUp(network: .wifi, lowData: false, free: nil).isEmpty)
        XCTAssertTrue(try x.core.fileCatchUp(network: .mobile, lowData: false, free: nil).isEmpty)
        XCTAssertEqual(try x.core.store.file(historyRowid: rowid)?.state, "pending")
        let plainRec = { () -> FileRecord in var g = rec; g.code = nil; return g }()
        XCTAssertEqual(FileUi.status(rec, plainThere: false, received: nil, nowSec: clock.now),
                       FileUi.status(plainRec, plainThere: false, received: nil, nowSec: clock.now))
        XCTAssertTrue(try x.core.fileDownloadStarts(rec.id, task: "s 1", manual: true))
        let started = try XCTUnwrap(try x.core.store.file(historyRowid: rowid))
        XCTAssertEqual(started.state, "loading")
        XCTAssertNil(started.code)
    }

    /// a version 9 file with History rows opens at version 10; the rows load and have no JSON.
    func testDBMigration9To10KeepsHistory() throws {
        let path = NSTemporaryDirectory() + "pa-mig9-\(UUID().uuidString).sqlite"
        do {
            let db = try DB(path: path)
            try db.exec("ALTER TABLE history DROP COLUMN raw_json")
            try db.exec("PRAGMA user_version = 9")
            try db.exec("INSERT INTO history (rowid, dir, peer_id, type, content, created_local, msg_id) VALUES (1, 'in', 'p', 'text', 'kept', 10, 'm1')")
            try db.exec("INSERT INTO history (rowid, dir, peer_id, type, content, created_local) VALUES (2, 'in', 'p', 'unknown', 'zzz', 11)")
        }
        let s = try Store(path: path)
        XCTAssertEqual(try s.db.one("PRAGMA user_version")?.int("user_version"), 10)
        let rows = Dictionary(uniqueKeysWithValues: try s.history().map { ($0.rowid, $0) })
        XCTAssertEqual(rows[1]?.content, "kept")
        XCTAssertEqual(rows[1]?.msgId, "m1")
        XCTAssertEqual(rows[2]?.type, "unknown")
        XCTAssertEqual(rows[2]?.content, "zzz")
        XCTAssertNil(try rawJSON(s, 2))
    }
}
