import XCTest
@testable import PushArmorCore

/// tests/vectors/file-v1.json (names, collision, auto_download, sha256, file_sig, download_sig, upload_request),
/// the status table, the attempt count, the file message, and the send and receive state machine
/// over two devices and the fake Worker.
final class FileTests: XCTestCase {
    typealias J = [String: Any]

    static let vectors: J = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("tests/vectors/file-v1.json")
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! J
    }()

    static func section(_ k: String) -> J { vectors[k] as! J }
    static func cases(_ k: String) -> [J] { section(k)["cases"] as! [J] }
    func i64(_ v: Any?) -> Int64 { (v as! NSNumber).int64Value }
    func b(_ v: Any?) -> Data { B64URL.decode(v as! String)! }

    // MARK: vectors

    func testNameVectors() {
        let time = i64(Self.section("names")["time"])
        let cases = Self.cases("names")
        XCTAssertGreaterThanOrEqual(cases.count, 40)
        for c in cases {
            let t = (c["time"] as? NSNumber)?.int64Value ?? time
            XCTAssertEqual(FileName.sanitize(c["input"] as! String, timeSec: t, image: c["image"] as! Bool), c["output"] as! String,
                           "\(c)")
        }
    }

    func testCollisionVectors() {
        // the app saves through the system picker and matches no names itself; FileName.collide is the ignore_case mode
        for c in Self.cases("collision") where c["mode"] as! String == "ignore_case" {
            XCTAssertEqual(FileName.collide(c["input"] as! String, existing: c["existing"] as! [String]), c["output"] as! String,
                           c["name"] as! String)
        }
    }

    /// The catch-up table: network x picker x size -> download, for phones (both pickers), browsers and the command line.
    func testAutoDownloadVectors() {
        let cases = Self.cases("auto_download")
        XCTAssertGreaterThanOrEqual(cases.count, 100)
        for c in cases {
            let size = i64(c["size"])
            let got: Bool
            switch c["client"] as! String {
            case "phone":
                let net: FileRules.Network = c["network"] as! String == "wifi" ? .wifi : .mobile
                let p = i64(c["picker"])
                let other = FileRules.pickerSizes.last! - p   // the other picker must not matter
                let lowData = c["data_saver"] as! Bool
                let picker = net == .wifi ? FileRules.pickerFor(net, wifi: p, mobile: other, lowData: lowData)
                    : FileRules.pickerFor(net, wifi: other, mobile: p, lowData: lowData)
                got = FileRules.autoDownload(picker: picker, size: size)
                    && FileRules.catchUpDue(size: size, expires: 2000, picker: picker, localNowSec: 1999)
            case "browser": got = FileRules.autoDownload(picker: i64(c["picker"]), size: size)
            default: got = FileRules.autoDownload(picker: FileRules.pickerSizes.last!, size: size)
            }
            XCTAssertEqual(got, c["download"] as! Bool, "\(c)")
        }
    }

    func testSHA256Vectors() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("filehash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for c in Self.cases("sha256") {
            let d = b(c["input"])
            XCTAssertEqual(FileHash.of(d), c["sha256"] as! String, c["name"] as! String)
            let f = dir.appendingPathComponent(c["name"] as! String)
            try d.write(to: f)
            XCTAssertEqual(FileHash.of(file: f), c["sha256"] as! String, c["name"] as! String)
        }
    }

    func testFileSigVectors() {
        let cases = Self.cases("file_sig")
        XCTAssertEqual(cases.count, 5)
        for c in cases {
            let name = c["name"] as! String
            let signed: Data
            if c["method"] as! String == "POST" {
                signed = FileSig.postBytes(paTime: c["pa_time"] as! String, contentLength: i64(c["content_length"]),
                                           sha256: c["file_sha256"] as! String, sendId: c["send_id"] as! String)
            } else {
                XCTAssertEqual(c["path"] as! String, "/v1/file/" + (c["id"] as! String), name)
                signed = FileSig.deleteBytes(id: c["id"] as! String, paTime: c["pa_time"] as! String)
            }
            XCTAssertEqual(signed, b(c["signed_bytes"]), name)
            XCTAssertEqual(String(decoding: signed, as: UTF8.self), c["signed_text"] as! String, name)
            XCTAssertEqual(Signatures.verify(b(c["sig"]), data: signed, publicKey: b(c["sign_pub"])), c["verifies"] as! Bool, name)
        }
    }

    /// PA-DL1: the signed bytes from path and PA-Time, the path is the URL pathname, every header
    /// from the fields, and PA-Sig verifies exactly when the row says so. Signer X signs the same
    /// headers again (only PA-Sig differs: ECDSA is randomized), and that PA-Sig verifies too.
    func testDownloadSigVectors() throws {
        let cases = Self.cases("download_sig")
        XCTAssertEqual(cases.count, 3)
        let x = (GoldenTests.golden["keys"] as! J)["peers"] as! [String: J]
        for c in cases {
            let name = c["name"] as! String
            let path = c["path"] as! String, t = c["pa_time"] as! String
            XCTAssertEqual(c["method"] as! String, "GET", name)
            let url = try XCTUnwrap(URL(string: c["url"] as! String), name)
            XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath, path, name)
            let signed = FileSig.downloadBytes(path: path, paTime: t)
            XCTAssertEqual(signed, b(c["signed_bytes"]), name)
            XCTAssertEqual(String(decoding: signed, as: UTF8.self), c["signed_text"] as! String, name)
            let h = c["headers"] as! [String: String]
            let p = try XCTUnwrap(x[c["signer"] as! String], name)
            XCTAssertEqual(Set(h.keys), ["PA-ID", "PA-Time", "PA-Sign-Pub", "PA-Enc-Pub", "PA-Sig"], name)
            XCTAssertEqual(h["PA-ID"], p["id"] as? String, name)
            XCTAssertEqual(h["PA-Time"], t, name)
            XCTAssertEqual(h["PA-Sign-Pub"], c["sign_pub"] as? String, name)
            XCTAssertEqual(h["PA-Sign-Pub"], p["sign_pub"] as? String, name)
            XCTAssertEqual(h["PA-Enc-Pub"], c["enc_pub"] as? String, name)
            XCTAssertEqual(h["PA-Enc-Pub"], p["enc_pub"] as? String, name)
            XCTAssertEqual(h["PA-Sig"], c["sig"] as? String, name)
            XCTAssertEqual(h["PA-Sign-Pub"]?.count, 87, name)
            XCTAssertEqual(h["PA-Enc-Pub"]?.count, 87, name)
            XCTAssertEqual(h["PA-Sig"]?.count, 86, name)
            XCTAssertEqual(Signatures.verify(b(c["sig"]), data: signed, publicKey: b(c["sign_pub"])), c["verifies"] as! Bool, name)
            guard c["verifies"] as! Bool else { continue }
            let signer = try SoftwareSigner(raw: b(p["sign_priv"]))
            let id = try XCTUnwrap(PeerId(text: p["id"] as! String), name)
            let ours = try FileSig.downloadHeaders(signer: signer, encPub: b(p["enc_pub"]), peerId: id,
                                                   timeMs: Int64(t)!, path: path)
            XCTAssertEqual(ours.filter { $0.key != "PA-Sig" }, h.filter { $0.key != "PA-Sig" }, name)
            XCTAssertEqual(ours["PA-Sig"]?.count, 86, name)
            XCTAssertTrue(Signatures.verify(b(ours["PA-Sig"]), data: signed, publicKey: b(c["sign_pub"])), name)
        }
    }

    func testUploadRequestVector() throws {
        let v = Self.section("upload_request")
        let h = v["headers"] as! [String: String]
        let body = b(v["body"])
        XCTAssertEqual(v["path"] as! String, "/v1/file")
        XCTAssertEqual(h["Content-Length"], String(body.count))
        XCTAssertEqual(h["PA-File-SHA256"], FileHash.of(body))
        let signed = FileSig.postBytes(paTime: h["PA-Time"]!, contentLength: Int64(body.count), sha256: h["PA-File-SHA256"]!,
                                       sendId: h["PA-Send-ID"]!)
        XCTAssertEqual(signed, b(v["signed_bytes"]))
        XCTAssertTrue(Signatures.verify(b(h["PA-Sig"]), data: signed, publicKey: b(v["sign_pub"])))
        // the body opens with the key to the plaintext
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fileup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("blob"), out = dir.appendingPathComponent("plain")
        try body.write(to: input)
        try FileCrypto.decrypt(input: input, output: out, key: b(v["key"]))
        XCTAssertEqual(try Data(contentsOf: out), b(v["plaintext"]))
        XCTAssertEqual(i64(Self.section("constants")["MAX_FILE"]), FileRules.maxFile)
        XCTAssertEqual(i64(Self.section("constants")["BLOB_OVERHEAD"]), Int64(FileCrypto.overhead))
    }

    // MARK: rules

    func testCatchUpNeverStartsAtOrAfterExpires() {
        XCTAssertTrue(FileRules.catchUpDue(size: 1, expires: 100, picker: FileRules.defaultPicker, localNowSec: 99))
        XCTAssertFalse(FileRules.catchUpDue(size: 1, expires: 100, picker: FileRules.defaultPicker, localNowSec: 100))
        XCTAssertFalse(FileRules.catchUpDue(size: 1, expires: 100, picker: 0, localNowSec: 0))
    }

    func testFreeSpace() {
        XCTAssertTrue(FileRules.enoughStorage(free: nil, size: 100_000_000))
        XCTAssertTrue(FileRules.enoughStorage(free: 2 * 1000 + 10_000_000, size: 1000))
        XCTAssertFalse(FileRules.enoughStorage(free: 2 * 1000 + 10_000_000 - 1, size: 1000))
        XCTAssertEqual(FileRules.storageFullText(upload: false, name: "a.pdf"), "Not enough storage to download \"a.pdf\"")
        XCTAssertEqual(FileRules.storageFullText(upload: true, name: "a.pdf"), "Not enough storage to send \"a.pdf\"")
    }

    func testStatusTable() {
        func up(_ s: Int, _ e: String? = nil, _ ra: Int64? = nil) -> FileRules.Outcome {
            FileRules.fileStatus(upload: true, status: s, error: e, retryAfter: ra)
        }
        func down(_ s: Int, _ e: String? = nil, _ ra: Int64? = nil, now: Int64 = 0, exp: Int64 = 0) -> FileRules.Outcome {
            FileRules.fileStatus(upload: false, status: s, error: e, retryAfter: ra, nowSec: now, expires: exp)
        }
        XCTAssertEqual(up(429, "file quota", 3601), .final(.quota, "You reached your file limit. Try again in 2 hours"))
        XCTAssertEqual(up(429, "file quota"), .final(.quota, "You reached your file limit. Try again later"))
        XCTAssertEqual(up(429, "rate limited", 30), .retry(30))
        XCTAssertEqual(down(503, "files paused", 300), .final(.paused, "File sending is over quota and paused for 5 minutes"))
        XCTAssertEqual(up(503, "files paused"), .final(.paused, "File sending is paused. Try again later"))
        XCTAssertEqual(up(0), .retry(nil))
        XCTAssertEqual(down(502), .retry(nil))
        XCTAssertEqual(up(500, "x", 0), .retry(nil))
        XCTAssertEqual(up(426), .final(.update, nil))
        XCTAssertEqual(up(413), .final(.tooLarge, nil))
        XCTAssertEqual(up(403, "unapproved"), .final(.failed, nil))
        XCTAssertEqual(down(410), .final(.expired, "Expired"))
        XCTAssertEqual(down(404, "update required"), .final(.update, "Update the app"))
        XCTAssertEqual(down(404, now: 99, exp: 100), .final(.deleted, "Deleted"))
        XCTAssertEqual(down(404, now: 100, exp: 100), .final(.expired, "Expired"))
        XCTAssertEqual(down(403), .final(.failed, "Download failed"))
    }

    func testWaits() {
        XCTAssertEqual(FileRules.fileWait(1), "1 minute")
        XCTAssertEqual(FileRules.fileWait(3540), "59 minutes")
        XCTAssertEqual(FileRules.fileWait(3599), "1 hour")
        XCTAssertEqual(FileRules.fileWait(3600), "1 hour")
        XCTAssertEqual(FileRules.fileWait(3601), "2 hours")
        XCTAssertEqual(FileRules.fileWait(47 * 3600), "47 hours")
        XCTAssertEqual(FileRules.fileWait(47 * 3600 + 1), "2 days")
        XCTAssertEqual(FileRules.fileWait(2 * 86400 + 1), "3 days")
    }

    /// Automatic attempts go on past five failed runs; a run still starts at or past 1 hour after
    /// the first one (its failure gives up: Store.fileTaskEnded), but a killed run does not.
    func testAttemptsGiveUpAnHourAfterFirstFailure() {
        let t0: Int64 = 1_761_300_000
        var a = FileRules.Attempts().start(have: 0, nowSec: t0)!.failed(nowSec: t0)
        XCTAssertEqual(a.failFrom, t0)
        for i in 1 ..< 10 {
            let t = t0 + Int64(i) * 300
            a = a.start(have: 0, nowSec: t)!.failed(nowSec: t)
        }
        XCTAssertEqual(a.used, 10)
        XCTAssertEqual(a.failFrom, t0)
        XCTAssertNotNil(a.start(have: 0, nowSec: t0 + 3599))
        XCTAssertNotNil(a.start(have: 0, nowSec: t0 + 3600))
        XCTAssertNotNil(a.start(have: 0, nowSec: t0 + 7200))
        // a run killed with no bytes gained is a failure at its next start
        let killed = a.start(have: 0, nowSec: t0 + 3500)!
        XCTAssertNotNil(killed.start(have: 0, nowSec: t0 + 3599))
        XCTAssertNil(killed.start(have: 0, nowSec: t0 + 3600))
        // a run that ends with the file keeps the time; no failed run means no end
        XCTAssertEqual(a.end().failFrom, t0)
        XCTAssertNotNil(FileRules.Attempts(used: 50).start(have: 0, nowSec: t0))
    }

    func testDownloadGivesUp() {
        XCTAssertEqual(FileRules.downloadRetryFor, 3600)
        XCTAssertFalse(FileRules.downloadGivesUp(failFrom: nil, nowSec: 10_000_000))
        XCTAssertFalse(FileRules.downloadGivesUp(failFrom: 1000, nowSec: 4599))
        XCTAssertTrue(FileRules.downloadGivesUp(failFrom: 1000, nowSec: 4600))
    }

    /// Background retries: the first at once, then 5 s doubling, at most 1 hour apart.
    func testBackgroundRetryWaits() {
        XCTAssertEqual((0 ..< 13).map { BackgroundRetry.wait($0) },
                       [0, 5, 10, 20, 40, 80, 160, 320, 640, 1280, 2560, 3600, 3600])
        XCTAssertEqual(BackgroundRetry.wait(-1), 0)
        XCTAssertEqual(BackgroundRetry.wait(10_000), 3600)
    }

    /// The automatic download attempts after a failed one: at once, then 5 s doubling, at most 1 hour apart.
    func testDownloadRetryWaits() {
        XCTAssertEqual((Int64(1) ... 13).map { FileRules.downloadRetryWait(used: $0) },
                       [0, 5, 10, 20, 40, 80, 160, 320, 640, 1280, 2560, 3600, 3600])
        XCTAssertEqual(FileRules.downloadRetryWait(used: 0), 0)
    }

    /// A system stop that gained bytes does not count; one that gained none does.
    func testSystemStopWithBytesDoesNotCount() {
        var a = FileRules.Attempts()
        for i in 0 ..< 10 { a = a.start(have: Int64(i) * 100, nowSec: 0)!.stopped(have: Int64(i) * 100 + 50, nowSec: Int64(i)) }
        XCTAssertEqual(a.used, 0)
        XCTAssertNil(a.failFrom)
        a = a.start(have: 1000, nowSec: 20)!.stopped(have: 1000, nowSec: 30)
        XCTAssertEqual(a.used, 1)
        XCTAssertEqual(a.failFrom, 30)
    }

    /// A system stop that kept 1 MB or more starts the waits over and keeps the first failure time;
    /// one that kept less leaves the count as it was.
    func testSystemStopWithAMegabyteResetsWaits() {
        let mb = FileRules.downloadResetBytes
        XCTAssertEqual(mb, 1_048_576)
        var a = FileRules.Attempts()
        for i in 0 ..< 4 { a = a.start(have: 0, nowSec: Int64(i))!.failed(nowSec: Int64(i)) }
        XCTAssertEqual(a.used, 4)
        XCTAssertEqual(a.failFrom, 0)
        a = a.start(have: 0, nowSec: 10)!.stopped(have: mb - 1, nowSec: 11)
        XCTAssertEqual(a.used, 4)
        a = a.start(have: mb - 1, nowSec: 12)!.stopped(have: 2 * mb - 1, nowSec: 13)
        XCTAssertEqual(a.used, 0)
        XCTAssertEqual(a.failFrom, 0)
    }

    /// After a run that kept new bytes the next attempt waits 1 s; no wait ends past 1 hour after
    /// the first failure, so the last attempt runs at that mark.
    func testDownloadNextWait() {
        XCTAssertEqual(FileRules.downloadResumeWait, 1)
        XCTAssertEqual(FileRules.downloadNextWait(used: 1, progressed: true, failFrom: nil, nowSec: 0), 1)
        XCTAssertEqual(FileRules.downloadNextWait(used: 5, progressed: true, failFrom: 0, nowSec: 100), 1)
        XCTAssertEqual(FileRules.downloadNextWait(used: 5, progressed: false, failFrom: nil, nowSec: 100), 40)
        XCTAssertEqual(FileRules.downloadNextWait(used: 5, progressed: false, failFrom: 1000, nowSec: 1100), 40)
        XCTAssertEqual(FileRules.downloadNextWait(used: 11, progressed: false, failFrom: 1000, nowSec: 3000), 1600)
        XCTAssertEqual(FileRules.downloadNextWait(used: 2, progressed: false, failFrom: 1000, nowSec: 4598), 2)
        XCTAssertEqual(FileRules.downloadNextWait(used: 1, progressed: false, failFrom: 1000, nowSec: 4598), 0)
        XCTAssertEqual(FileRules.downloadNextWait(used: 2, progressed: true, failFrom: 1000, nowSec: 4600), 0)
        XCTAssertEqual(FileRules.downloadNextWait(used: 2, progressed: false, failFrom: 1000, nowSec: 5000), 0)
    }

    /// A failure gives up at or past 1 hour after the first one, or when its Retry-After wait
    /// ends past that mark; a wait that ends at the mark still gets its try there.
    func testDownloadFailureGivesUpOnRetryAfterPastTheMark() {
        XCTAssertFalse(FileRules.downloadFailureGivesUp(failFrom: nil, nowSec: 5000, retryAfter: 9999))
        XCTAssertFalse(FileRules.downloadFailureGivesUp(failFrom: 1000, nowSec: 4599, retryAfter: nil))
        XCTAssertTrue(FileRules.downloadFailureGivesUp(failFrom: 1000, nowSec: 4600, retryAfter: nil))
        XCTAssertTrue(FileRules.downloadFailureGivesUp(failFrom: 1000, nowSec: 4600, retryAfter: 0))
        XCTAssertFalse(FileRules.downloadFailureGivesUp(failFrom: 1000, nowSec: 4000, retryAfter: 600))
        XCTAssertTrue(FileRules.downloadFailureGivesUp(failFrom: 1000, nowSec: 4000, retryAfter: 601))
        XCTAssertTrue(FileRules.downloadFailureGivesUp(failFrom: 1000, nowSec: 1000, retryAfter: 3601))
    }

    /// A killed process leaves its run open: the next start takes it back when it gained bytes, else keeps it.
    func testKilledRunSettlesAtNextStart() {
        let open = FileRules.Attempts().start(have: 0, nowSec: 0)!.end().start(have: 10, nowSec: 0)!
        XCTAssertEqual(open.used, 2)
        XCTAssertEqual(open.start(have: 500, nowSec: 0)!.used, 2)
        XCTAssertEqual(open.start(have: 10, nowSec: 0)!.used, 3)
        XCTAssertEqual(FileRules.Attempts(used: 4, openAt: 10).start(have: 500, nowSec: 0)!.used, 4)
        XCTAssertEqual(FileRules.Attempts(used: 5, openAt: 10).start(have: 500, nowSec: 0)!.used, 5)
        XCTAssertEqual(FileRules.Attempts(used: 5, openAt: 10).start(have: 10, nowSec: 0)!.used, 6)
        XCTAssertNil(FileRules.Attempts(used: 5, openAt: 10, failFrom: 0).start(have: 10, nowSec: 3600))
        XCTAssertNotNil(FileRules.Attempts(used: 5, openAt: 10, failFrom: 0).start(have: 500, nowSec: 3600))
        XCTAssertNotNil(FileRules.Attempts(used: 5, openAt: -1, failFrom: 0).start(have: 10, nowSec: 3600))
        XCTAssertNotNil(FileRules.Attempts(used: 5, openAt: 10).start(have: 10, nowSec: 3600))
    }

    func testFileURLRule() {
        XCTAssertTrue(FileRules.fileURLOK("https://b2file.pusharmor.com/v1/a"))
        XCTAssertTrue(FileRules.fileURLOK("https://b2file.pusharmor.com:443/v1/a"))
        XCTAssertFalse(FileRules.fileURLOK("http://b2file.pusharmor.com/v1/a"))
        XCTAssertFalse(FileRules.fileURLOK("https://b2file.pusharmor.com:8443/v1/a"))
        XCTAssertFalse(FileRules.fileURLOK("https://user@b2file.pusharmor.com/v1/a"))
        XCTAssertFalse(FileRules.fileURLOK("https://pusharmor.com.example.net/v1/a"))
        XCTAssertFalse(FileRules.fileURLOK("https://example.com/v1/a"))
    }

    /// The file id of a file URL for DELETE /v1/file/<id>: 12 digits, "-", 32 lowercase hex.
    func testFileDeleteId() {
        XCTAssertEqual(FileSig.deleteId(url: Self.ref.url), "202611230347-0123456789abcdef0123456789abcdef")
        XCTAssertNil(FileSig.deleteId(url: "https://b2file.pusharmor.com/v1/m/h/202611230347-0123456789ABCDEF0123456789abcdef"))
        XCTAssertNil(FileSig.deleteId(url: "https://b2file.pusharmor.com/v1/m/h/20261123034-70123456789abcdef0123456789abcdef"))
        XCTAssertNil(FileSig.deleteId(url: "https://b2file.pusharmor.com/v1/m/h/202611230347-0123456789abcdef0123456789abcde"))
        XCTAssertNil(FileSig.deleteId(url: "https://b2file.pusharmor.com/v1/m/h/202611230347-0123456789abcdef0123456789abcdeg"))
        XCTAssertNil(FileSig.deleteId(url: Self.ref.url + "/"))
        XCTAssertNil(FileSig.deleteId(url: ""))
    }

    // MARK: the file message

    /// The b64url of the 32 ASCII bytes "0123456789abcdef0123456789abcdef" (the plan example).
    static let sample32 = "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY"
    static let ref = FileRef(url: "https://b2file.pusharmor.com/v1/202611230347/3f9a1c5e7b2d4a60/202611230347-0123456789abcdef0123456789abcdef",
                             expires: 1795405632, key: sample32, name: "report (1).pdf",
                             size: 1234567, sha256: "n4bQgYhMfWWaL-qgxVrQFaO_TxsrC4Is0V1sFbDwCgg")

    func testFileMessageJSON() throws {
        let j = InnerJSON(n: 44, content: .file(Self.ref), id: "dG9wc2VjcmV0aWQxMjM0NQ")
        let text = String(decoding: j.encode(), as: UTF8.self)
        XCTAssertEqual(text, "{\"v\":1,\"n\":44,\"id\":\"dG9wc2VjcmV0aWQxMjM0NQ\",\"show\":true,\"file\":{\"url\":\"https://b2file.pusharmor.com/v1/202611230347/3f9a1c5e7b2d4a60/202611230347-0123456789abcdef0123456789abcdef\",\"expires\":1795405632,\"key\":\"MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY\",\"name\":\"report (1).pdf\",\"size\":1234567,\"sha256\":\"n4bQgYhMfWWaL-qgxVrQFaO_TxsrC4Is0V1sFbDwCgg\"}}")
        XCTAssertEqual(try InnerJSON.parse(j.encode()), j)
        XCTAssertTrue(MessageContent.file(Self.ref).isContent)
        XCTAssertFalse(ReceivePipeline.isControl(.file(Self.ref)))
    }

    func testFileMessageParse() throws {
        func parse(_ file: String) throws -> MessageContent {
            try InnerJSON.parse(Data(("{\"n\":1,\"show\":true,\"file\":" + file + "}").utf8)).content
        }
        let ok = Self.ref.json
        XCTAssertEqual(try parse(ok), .file(Self.ref))
        // unknown fields are ignored; size 0 is a file
        XCTAssertEqual(try parse(String(ok.dropLast()) + ",\"type\":\"x\"}"), .file(Self.ref))
        let zero = FileRef(url: Self.ref.url, expires: Self.ref.expires, key: Self.ref.key, name: Self.ref.name, size: 0,
                           sha256: Self.ref.sha256)
        XCTAssertEqual(try parse(ok.replacingOccurrences(of: "\"size\":1234567", with: "\"size\":0")), .file(zero))
        let bad = [
            "\"x\"", "1", "[]",
            ok.replacingOccurrences(of: "\"size\":1234567", with: "\"size\":-1"),
            ok.replacingOccurrences(of: "\"size\":1234567", with: "\"size\":1.5"),
            ok.replacingOccurrences(of: "\"size\":1234567", with: "\"size\":01"),
            ok.replacingOccurrences(of: "\"size\":1234567", with: "\"size\":9007199254740992"),
            ok.replacingOccurrences(of: "\"size\":1234567", with: "\"size\":\"5\""),
            ok.replacingOccurrences(of: ",\"size\":1234567", with: ""),
            ok.replacingOccurrences(of: "\"expires\":1795405632", with: "\"expires\":null"),
            ok.replacingOccurrences(of: "MDEyMzQ1Njc4OWFiY2RlZjAxMjM0NTY3ODlhYmNkZWY", with: "MDEy"),
            ok.replacingOccurrences(of: "n4bQgYhMfWWaL-qgxVrQFaO_TxsrC4Is0V1sFbDwCgg", with: "n4bQgYhMfWWaL+qgxVrQFaO_TxsrC4Is0V1sFbDwCgg"),
            ok.replacingOccurrences(of: "\"name\":\"report (1).pdf\"", with: "\"name\":7"),
            ok.replacingOccurrences(of: "\"name\":\"report (1).pdf\"", with: "\"name\":\"" + String(repeating: "a", count: 2049) + "\""),
        ]
        for x in bad { XCTAssertThrowsError(try parse(x), x) }
    }

    // MARK: the steps after a transfer

    func testAfterDownloadChecksStatusBeforeHash() {
        let r = Self.ref
        let size = r.size + 28
        func after(_ s: Int, _ e: String? = nil, size: Int64? = nil, sha: String? = nil, again: Bool = false, now: Int64 = 0) -> FileFlow.DownloadNext {
            FileFlow.afterDownload(status: s, error: e, retryAfter: nil, blobSize: size, blobSHA: sha, ref: r, again: again, nowSec: now)
        }
        XCTAssertEqual(after(200, size: size, sha: r.sha256), .ready)
        XCTAssertEqual(after(206, size: size, sha: r.sha256), .ready)
        XCTAssertEqual(after(200, size: size - 1, sha: r.sha256), .again)
        XCTAssertEqual(after(200, size: size, sha: "x"), .again)
        XCTAssertEqual(after(200, size: size, sha: "x", again: true), .final(.damaged, FileRules.fileDamaged))
        // a 404 or 410 is never "damaged", whatever arrived
        XCTAssertEqual(after(404, size: 10, sha: "x", now: r.expires - 1), .final(.deleted, "Deleted"))
        XCTAssertEqual(after(404, now: r.expires), .final(.expired, "Expired"))
        XCTAssertEqual(after(410, size: 10, sha: "x", again: true), .final(.expired, "Expired"))
        XCTAssertEqual(after(0), .retry(nil))
        XCTAssertEqual(after(502), .retry(nil))
        XCTAssertEqual(after(403), .final(.failed, FileRules.downloadFailed))
    }

    func testAfterUploadResubmitsAtMostTwice() throws {
        func j(_ s: String) -> JSONValue? { try? StrictJSON.parse(Data(s.utf8)) }
        let reply = j("{\"id\":\"202611230347-0123456789abcdef0123456789abcdef\",\"expires\":1795405632,\"url\":\"\(Self.ref.url)\",\"quota\":{}}")
        XCTAssertEqual(FileFlow.afterUpload(status: 201, json: reply, tries: 1),
                       .uploaded(UploadReply(id: "202611230347-0123456789abcdef0123456789abcdef", expires: 1795405632, url: Self.ref.url)))
        XCTAssertEqual(FileFlow.afterUpload(status: 201, json: j("{\"id\":\"a\",\"expires\":1,\"url\":\"https://example.com/a\"}"), tries: 1),
                       .final(.failed, nil))
        XCTAssertEqual(FileFlow.afterUpload(status: 401, json: j("{\"error\":\"clock skew\"}"), tries: 1), .resubmit(nil))
        XCTAssertEqual(FileFlow.afterUpload(status: 0, json: nil, tries: 2), .resubmit(nil))
        XCTAssertEqual(FileFlow.afterUpload(status: 0, json: nil, tries: 3), .final(.failed, nil))
        XCTAssertEqual(FileFlow.afterUpload(status: 401, json: j("{\"error\":\"clock skew\"}"), tries: 3), .final(.failed, nil))
        XCTAssertEqual(FileFlow.afterUpload(status: 429, json: j("{\"error\":\"rate limited\"}"), tries: 1, retryHeader: 20), .resubmit(20))
        // a JSON-only retry_after is not read
        XCTAssertEqual(FileFlow.afterUpload(status: 429, json: j("{\"error\":\"rate limited\",\"retry_after\":20}"), tries: 1), .resubmit(nil))
        XCTAssertEqual(FileFlow.afterUpload(status: 429, json: j("{\"error\":\"file quota\"}"), tries: 1, retryHeader: 120),
                       .final(.quota, "You reached your file limit. Try again in 2 minutes"))
        XCTAssertEqual(FileFlow.afterUpload(status: 401, json: j("{\"error\":\"logged out\"}"), tries: 1), .final(.failed, nil))
        XCTAssertEqual(FileFlow.afterUpload(status: 413, json: nil, tries: 1), .final(.tooLarge, nil))
    }

    func testNameFallbackForImages() {
        XCTAssertEqual(FileFlow.name("???.png", timeSec: 0), "image-19700101-000000.png")
        XCTAssertEqual(FileFlow.name("???.pdf", timeSec: 0), "file-19700101-000000.pdf")
        XCTAssertEqual(FileFlow.name("dir/a b.PDF", timeSec: 0), "a b.PDF")
    }

    // MARK: send and receive over two devices

    func testFileSendAndReceiveStateMachine() async throws {
        let w = FakeWorker(), clock = TestClock()
        let n = try Device(worker: w, clock: clock, name: "Ndev"), x = try Device(worker: w, clock: clock, name: "Xdev")
        try await Scenario.pairFully(w, n, x)
        await n.core.fetchPeers(force: true)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        let nDir = tmp.appendingPathComponent("n"), xDir = tmp.appendingPathComponent("x")
        try FileManager.default.createDirectory(at: xDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let plain = Data((0 ..< 70_000).map { UInt8($0 % 251) })
        let input = tmp.appendingPathComponent("picked")
        try plain.write(to: input)

        // too large and no room fail before anything is kept
        XCTAssertThrowsError(try n.core.fileSendPrepare(input: input, rawName: "a.bin", to: [], allCount: 1, dir: nDir, free: nil))
        XCTAssertThrowsError(try n.core.fileSendPrepare(input: input, rawName: "a.bin", to: [x.id], allCount: 1, dir: nDir, free: 1)) {
            XCTAssertEqual($0 as? Core.FileSendError, .storage("Not enough storage to send \"a.bin\""))
        }
        XCTAssertEqual(try n.core.store.allFiles().count, 0)

        // prepare: name rule, blob = plaintext + 28 encrypted with the kept key, its sha256
        var f = try n.core.fileSendPrepare(input: input, rawName: "dir/re port?.bin", to: [x.id], allCount: 1, dir: nDir, free: nil)
        XCTAssertEqual(f.name, "re port_.bin")
        XCTAssertEqual(f.state, "uploading")
        let blob = nDir.appendingPathComponent(f.blobName)
        let blobData = try Data(contentsOf: blob)
        XCTAssertEqual(blobData.count, plain.count + 28)
        XCTAssertEqual(f.sha256, FileHash.of(blobData))
        let check = tmp.appendingPathComponent("check")
        try FileCrypto.decrypt(input: blob, output: check, key: B64URL.decode(f.key)!)
        XCTAssertEqual(try Data(contentsOf: check), plain)

        // try 1, signed with PA-FILE1; a transport error resubmits with the same send id, signed again
        let t1 = try XCTUnwrap(try n.core.fileUploadTry(f.id))
        XCTAssertEqual(t1.url.path, "/v1/file")
        XCTAssertEqual(t1.headers["Content-Length"], String(plain.count + 28))
        XCTAssertEqual(t1.headers["PA-ID"], n.id.text)
        XCTAssertEqual(t1.headers["PA-File-SHA256"], f.sha256)
        let signed = FileSig.postBytes(paTime: t1.headers["PA-Time"]!, contentLength: Int64(plain.count + 28),
                                       sha256: f.sha256!, sendId: t1.headers["PA-Send-ID"]!)
        XCTAssertTrue(Signatures.verify(B64URL.decode(t1.headers["PA-Sig"]!)!, data: signed, publicKey: n.keys.signer.publicKey))
        XCTAssertEqual(try n.core.fileUploadEnded(f.id, status: 0, body: nil, epoch: nil), .resubmit(nil))
        let t2 = try XCTUnwrap(try n.core.fileUploadTry(f.id))
        XCTAssertEqual(t2.headers["PA-Send-ID"], t1.headers["PA-Send-ID"])
        let reply = "{\"id\":\"209611230347-0123456789abcdef0123456789abcdef\",\"expires\":4000000000,\"url\":\"https://b2file.pusharmor.com/v1/209611230347/3f9a1c5e7b2d4a60/209611230347-0123456789abcdef0123456789abcdef\",\"quota\":{}}"
        guard case .uploaded? = try n.core.fileUploadEnded(f.id, status: 201, body: Data(reply.utf8), epoch: nil) else {
            return XCTFail("not uploaded")
        }
        f = try XCTUnwrap(try n.core.store.file(f.id))
        XCTAssertEqual(f.state, "uploaded")
        XCTAssertEqual(f.tries, 2)

        // the file message goes to the device; the blob waits for the decrypt into the sent row's
        // local copy; the sent row is the file row, named
        let rep = try await n.core.fileSendMessage(f.id, dir: nDir)
        XCTAssertTrue(rep.allSent)
        // a second caller (app open, a session event) sends nothing more
        do {
            _ = try await n.core.fileSendMessage(f.id, dir: nDir)
            XCTFail("sent twice")
        } catch {}
        XCTAssertTrue(FileManager.default.fileExists(atPath: blob.path))
        f = try XCTUnwrap(try n.core.store.file(f.id))
        XCTAssertEqual(f.state, "ready")
        let sentRow = try XCTUnwrap(try n.core.store.historyRow(f.historyRowid!))
        XCTAssertEqual(sentRow.type, "file")
        XCTAssertEqual(sentRow.content, f.name)
        XCTAssertEqual(sentRow.msgId, f.msgId)

        // receive: a file History row with the cleaned name, and a pending files record
        let pushed = w.take(x.id)
        XCTAssertEqual(pushed.count, 1)
        let r = await x.core.receive(pushed[0], mode: .nse)
        let fid = try XCTUnwrap(r.fileId)
        XCTAssertTrue(r.newMessage)
        let row = try XCTUnwrap(try x.core.store.historyRow(r.rowid!))
        XCTAssertEqual(row.type, "file")
        XCTAssertEqual(row.content, "re port_.bin")
        var g = try XCTUnwrap(try x.core.store.file(fid))
        XCTAssertEqual(g.state, "pending")
        XCTAssertEqual(g.name, "re port_.bin")
        XCTAssertEqual(g.size, Int64(plain.count))
        XCTAssertEqual(g.sha256, f.sha256)
        // a Worker retry duplicate adds no second record
        _ = await x.core.receive(pushed[0], mode: .nse)
        XCTAssertEqual(try x.core.store.allFiles().count, 1)

        // catch-up follows the picker for the current network
        try x.core.store.setSetting(FileSettingKey.wifi, "0")
        XCTAssertEqual(try x.core.fileCatchUp(network: .wifi, lowData: false, free: nil).map { $0.id }, [])
        XCTAssertEqual(try x.core.fileCatchUp(network: .mobile, lowData: true, free: nil).map { $0.id }, [])
        XCTAssertEqual(try x.core.fileCatchUp(network: .mobile, lowData: false, free: nil).map { $0.id }, [fid])
        try x.core.store.setSetting(FileSettingKey.wifi, nil)
        XCTAssertEqual(try x.core.fileCatchUp(network: .wifi, lowData: false, free: nil).map { $0.id }, [fid])

        // download: the blob arrives, its status and hash are checked, then the decrypt
        XCTAssertTrue(try x.core.fileDownloadStarts(fid, task: "s 1"))
        XCTAssertEqual(try x.core.store.file(fid)?.state, "loading")
        try blobData.write(to: xDir.appendingPathComponent(g.blobName))
        try x.core.fileTaskEnded(fid, task: "s 1", status: 200, body: nil, blobArrived: true)
        XCTAssertEqual(try x.core.fileCheck(fid, dir: xDir), .ready)
        // a second or stale completion never moves a ready file back, and a ready file takes no new task
        try x.core.fileTaskEnded(fid, task: "s 1", status: 0, body: nil, blobArrived: false)
        XCTAssertEqual(try x.core.store.file(fid)?.state, "ready")
        XCTAssertFalse(try x.core.fileDownloadStarts(fid, task: "s 2"))
        XCTAssertEqual(try x.core.fileDecrypt(fid, dir: xDir, freeMemory: 1, manual: false), .noMemory)
        g = try XCTUnwrap(try x.core.store.file(fid))
        XCTAssertEqual(g.error, "Not enough memory to decrypt")
        XCTAssertNil(g.decryptMark)
        // a cancelled decrypt (History left) leaves the file ready with no error
        XCTAssertEqual(try x.core.fileDecrypt(fid, dir: xDir, freeMemory: nil, manual: true, cancelled: { true }), .cancelled)
        g = try XCTUnwrap(try x.core.store.file(fid))
        XCTAssertEqual(g.state, "ready")
        XCTAssertNil(g.code)
        XCTAssertNil(g.decryptMark)
        // a decrypt that cannot run (its folder is taken by a file) keeps the blob and shows the
        // error with a Decrypt button; it is not tried again by itself
        let taken = xDir.appendingPathComponent(g.plainDirName)
        try? FileManager.default.removeItem(at: taken)
        try Data().write(to: taken)
        XCTAssertEqual(try x.core.fileDecrypt(fid, dir: xDir, freeMemory: nil, manual: true), .failed(FileUi.openFailed(g.name)))
        g = try XCTUnwrap(try x.core.store.file(fid))
        XCTAssertEqual(g.state, "ready")
        XCTAssertEqual(g.code, "failed")
        XCTAssertNil(g.decryptMark)
        XCTAssertTrue(FileManager.default.fileExists(atPath: xDir.appendingPathComponent(g.blobName).path))
        XCTAssertEqual(FileUi.status(g, plainThere: false, received: nil, nowSec: 0), .decryptFailed(text: FileUi.openFailed(g.name)))
        try FileManager.default.removeItem(at: taken)
        guard case .done(let out) = try x.core.fileDecrypt(fid, dir: xDir, freeMemory: 1, manual: true) else { return XCTFail("decrypt") }
        XCTAssertEqual(out.lastPathComponent, "re port_.bin")
        XCTAssertEqual(try Data(contentsOf: out), plain)
        g = try XCTUnwrap(try x.core.store.file(fid))
        XCTAssertEqual(g.state, "done")
        XCTAssertNil(g.decryptMark)
        XCTAssertFalse(FileManager.default.fileExists(atPath: xDir.appendingPathComponent(g.blobName).path))

        // a decrypt mark left at app start (the app closed during it) shows that the decrypt
        // was interrupted, with a Decrypt button
        g.state = "ready"
        g.decryptMark = 5
        try x.core.store.saveFile(g)
        try x.core.settleDecryptMarks()
        g = try XCTUnwrap(try x.core.store.file(fid))
        XCTAssertNil(g.decryptMark)
        XCTAssertEqual(g.code, "failed")
        XCTAssertEqual(g.error, "Decryption was interrupted")
        XCTAssertEqual(FileUi.status(g, plainThere: false, received: nil, nowSec: 0), .decryptFailed(text: "Decryption was interrupted"))
        // with a low-memory warning during that decrypt, it shows the memory error
        g.code = nil
        g.error = nil
        g.decryptMark = 5
        try x.core.store.saveFile(g)
        try x.core.markDecryptLowMemory()
        XCTAssertEqual(try x.core.store.file(fid)?.decryptMark, -1)
        try x.core.settleDecryptMarks()
        g = try XCTUnwrap(try x.core.store.file(fid))
        XCTAssertNil(g.decryptMark)
        XCTAssertEqual(g.code, "memory")
        XCTAssertEqual(g.error, "Not enough memory to decrypt")
        XCTAssertEqual(FileUi.status(g, plainThere: false, received: nil, nowSec: 0), .noMemory)
        // a warning with no decrypt running marks nothing
        try x.core.markDecryptLowMemory()
        XCTAssertNil(try x.core.store.file(fid)?.decryptMark)
        g.state = "done"
        g.code = nil
        g.error = nil
        try x.core.store.saveFile(g)

        // the History row goes: the record and its local files go too
        try x.core.store.db.exec("DELETE FROM history WHERE rowid = ?", [.int(r.rowid!)])
        try x.core.pruneFiles(dir: xDir)
        XCTAssertNil(try x.core.store.file(fid))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    /// A sent file that reached a device keeps a local copy as a downloaded received file does: the
    /// same decrypt, row states, storage limit, removal, and Download; never downloaded by catch-up.
    /// A failed send keeps nothing.
    func testSentFileKeepsACopy() async throws {
        let w = FakeWorker(), clock = TestClock()
        let n = try Device(worker: w, clock: clock, name: "Ndev"), x = try Device(worker: w, clock: clock, name: "Xdev")
        try await Scenario.pairFully(w, n, x)
        await n.core.fetchPeers(force: true)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = Data((0 ..< 70_000).map { UInt8($0 % 251) })
        let input = dir.appendingPathComponent("picked")
        try plain.write(to: input)
        let reply = Data("{\"id\":\"209611230347-0123456789abcdef0123456789abcdef\",\"expires\":4000000000,\"url\":\"https://b2file.pusharmor.com/v1/209611230347/3f9a1c5e7b2d4a60/209611230347-0123456789abcdef0123456789abcdef\",\"quota\":{}}".utf8)
        func prepared(_ name: String) throws -> FileRecord {
            let f = try n.core.fileSendPrepare(input: input, rawName: name, to: [x.id], allCount: 1, dir: dir, free: nil)
            XCTAssertNotNil(try n.core.fileUploadTry(f.id))
            return f
        }
        func sent(_ name: String) async throws -> FileRecord {
            let f = try prepared(name)
            _ = try n.core.fileUploadEnded(f.id, status: 201, body: reply, epoch: nil)
            let rep = try await n.core.fileSendMessage(f.id, dir: dir)
            XCTAssertEqual(rep.sent, 1)
            return try XCTUnwrap(try n.core.store.file(f.id))
        }
        func status(_ f: FileRecord) throws -> FileUi.Status {
            let g = try XCTUnwrap(try n.core.store.file(f.id))
            let there = FileManager.default.fileExists(atPath: dir.appendingPathComponent(g.plainDirName).appendingPathComponent(g.name).path)
            return FileUi.status(g, plainThere: g.state == "done" && there, received: nil, nowSec: clock.now)
        }

        // a failed send keeps nothing
        let bad = try prepared("bad.bin")
        guard case .final(let c, let t)? = try n.core.fileUploadEnded(bad.id, status: 400, body: nil, epoch: nil) else { return XCTFail("final") }
        try n.core.fileSendFailed(bad.id, dir: dir, code: c, text: t)
        let badRec = try XCTUnwrap(try n.core.store.file(bad.id))
        XCTAssertEqual(badRec.state, "failed")
        XCTAssertNil(badRec.historyRowid)
        XCTAssertFalse(badRec.asReceived)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(badRec.blobName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(badRec.plainDirName).path))

        // sent: the copy is kept by the decrypt of a received file, after the result
        var a = try await sent("a.bin")
        XCTAssertTrue(a.asReceived)
        XCTAssertEqual(try status(a), .decrypting)
        let uploaded = dir.appendingPathComponent("uploaded")
        try FileManager.default.copyItem(at: dir.appendingPathComponent(a.blobName), to: uploaded)
        guard case .done(let out) = try n.core.fileDecrypt(a.id, dir: dir, freeMemory: nil, manual: false) else { return XCTFail("copy") }
        XCTAssertEqual(try Data(contentsOf: out), plain)
        a = try XCTUnwrap(try n.core.store.file(a.id))
        XCTAssertEqual(a.state, "done")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(a.blobName).path))
        XCTAssertEqual(try status(a), .ready)
        // a failure on a later step of the send never touches it
        try n.core.fileSendFailed(a.id, dir: dir, code: .failed, text: nil)
        XCTAssertEqual(try n.core.store.file(a.id)?.state, "done")

        // storage full and other write errors: the received row states, with a Decrypt button
        var b = try await sent("b.bin")
        let taken = dir.appendingPathComponent(b.plainDirName)
        try Data().write(to: taken)
        let size = b.size
        b.size = 1 << 60
        try n.core.store.saveFile(b)
        let full = FileRules.storageFullText(upload: false, name: "b.bin")
        XCTAssertEqual(try n.core.fileDecrypt(b.id, dir: dir, freeMemory: nil, manual: false), .failed(full))
        XCTAssertEqual(try status(b), .decryptFailed(text: full))
        b = try XCTUnwrap(try n.core.store.file(b.id))
        b.size = size
        try n.core.store.saveFile(b)
        XCTAssertEqual(try n.core.fileDecrypt(b.id, dir: dir, freeMemory: nil, manual: true), .failed(FileUi.openFailed("b.bin")))
        XCTAssertEqual(try status(b), .decryptFailed(text: FileUi.openFailed("b.bin")))
        // the app closed during the copy: the received row state, never stuck
        b = try XCTUnwrap(try n.core.store.file(b.id))
        b.decryptMark = 5
        try n.core.store.saveFile(b)
        try n.core.settleDecryptMarks()
        XCTAssertEqual(try status(b), .decryptFailed(text: "Decryption was interrupted"))
        try FileManager.default.removeItem(at: taken)
        guard case .done = try n.core.fileDecrypt(b.id, dir: dir, freeMemory: nil, manual: true) else { return XCTFail("decrypt") }

        // the storage limit counts sent copies: the oldest is removed, with a Download button
        try n.core.fileEnforceLimit(dir: dir, limit: Int64(plain.count))
        let exp = FileUi.expiresText(4_000_000_000, nowSec: clock.now)
        XCTAssertEqual(try status(a), .failed(text: FileUi.removed, download: true, expires: exp))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        XCTAssertEqual(try status(b), .ready)

        // catch-up never downloads a sent file, even one waiting for a download
        XCTAssertTrue(try n.core.fileDownloadStarts(a.id, task: "s 1", manual: true))
        try n.core.fileTaskEnded(a.id, task: "s 1", status: 0, body: nil, blobArrived: false)
        XCTAssertEqual(try n.core.store.file(a.id)?.state, "pending")
        XCTAssertEqual(try n.core.fileCatchUp(network: .wifi, lowData: false, free: nil).map { $0.id }, [])

        // Download: the received download, check, and decrypt
        XCTAssertTrue(try n.core.fileDownloadStarts(a.id, task: "s 2", manual: true))
        a = try XCTUnwrap(try n.core.store.file(a.id))
        try FileManager.default.moveItem(at: uploaded, to: dir.appendingPathComponent(a.blobName))
        try n.core.fileTaskEnded(a.id, task: "s 2", status: 200, body: nil, blobArrived: true)
        XCTAssertEqual(try n.core.fileCheck(a.id, dir: dir), .ready)
        guard case .done(let again) = try n.core.fileDecrypt(a.id, dir: dir, freeMemory: nil, manual: false) else { return XCTFail("download") }
        XCTAssertEqual(try Data(contentsOf: again), plain)

        // the History row goes: the copy goes too
        try n.core.store.db.exec("DELETE FROM history WHERE rowid = ?", [.int(a.historyRowid!)])
        try n.core.pruneFiles(dir: dir)
        XCTAssertNil(try n.core.store.file(a.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: again.path))
    }

    /// the wait of a 429 file reply is its Retry-After header; a JSON retry_after is not read.
    func testDownloadWaitIsTheHeaderOnly() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ref = FileRef(url: Self.ref.url, expires: 4_000_000_000, key: Self.ref.key, name: Self.ref.name, size: 1000,
                          sha256: Self.ref.sha256)
        let a = try x.core.store.addFile(Core.receivedFile(ref, historyRowid: 1, now: clock.now))
        XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s 0"))
        try x.core.fileTaskEnded(a, task: "s 0", status: 429, body: Data("{\"retry_after\":50}".utf8), blobArrived: false)
        XCTAssertEqual(try x.core.fileCheck(a, dir: dir), .retry(nil))
        XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s 1"))
        try x.core.fileTaskEnded(a, task: "s 1", status: 429, body: Data("{\"retry_after\":50}".utf8), blobArrived: false,
                                 retryHeader: 30)
        XCTAssertEqual(try x.core.fileCheck(a, dir: dir), .retry(30))
    }

    func testDownloadAttemptsDamagedAndStorage() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func add(_ size: Int64 = 1000) throws -> Int64 {
            var ref = Self.ref
            ref = FileRef(url: ref.url, expires: 4_000_000_000, key: ref.key, name: ref.name, size: size, sha256: ref.sha256)
            return try x.core.store.addFile(Core.receivedFile(ref, historyRowid: 1, now: clock.now))
        }

        // automatic attempts go on past five failed runs; the try at 1 hour after the first one
        // ended (kept in the store) still runs, and its failure is "Download failed"; the
        // Download button still starts
        let a = try add()
        let first = clock.now
        for i in 0 ..< 8 {
            XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s \(i)"), "\(i)")
            try x.core.fileTaskEnded(a, task: "s \(i)", status: 502, body: nil, blobArrived: false)
            XCTAssertEqual(try x.core.fileCheck(a, dir: dir), .retry(nil))
            XCTAssertEqual(try x.core.store.file(a)?.failFrom, first, "\(i)")
            clock.now += 300
        }
        clock.now = first + 3599
        XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s 8"))
        try x.core.fileTaskEnded(a, task: "s 8", status: 502, body: nil, blobArrived: false)
        XCTAssertEqual(try x.core.fileCheck(a, dir: dir), .retry(nil))
        clock.now = first + 3600
        XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s 9"))
        try x.core.fileTaskEnded(a, task: "s 9", status: 502, body: nil, blobArrived: false)
        XCTAssertEqual(try x.core.store.file(a)?.state, "failed")
        XCTAssertEqual(try x.core.store.file(a)?.error, "Download failed")
        XCTAssertFalse(try x.core.fileDownloadStarts(a, task: "s 9b"))
        XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s 10", manual: true))
        XCTAssertNil(try x.core.store.file(a)?.failFrom)

        // a blob that fails its check is downloaded once more, then is damaged
        let d = try add()
        for (i, want) in [FileFlow.DownloadNext.again, .final(.damaged, FileRules.fileDamaged)].enumerated() {
            XCTAssertTrue(try x.core.fileDownloadStarts(d, task: "d \(i)"))
            let rec = try XCTUnwrap(try x.core.store.file(d))
            try Data(count: 1028).write(to: dir.appendingPathComponent(rec.blobName))
            try x.core.fileTaskEnded(d, task: "d \(i)", status: 200, body: nil, blobArrived: true)
            XCTAssertEqual(try x.core.fileCheck(d, dir: dir), want)
        }
        XCTAssertEqual(try x.core.store.file(d)?.state, "failed")

        // a 410 reply is "Expired", read from the reply body
        let e = try add()
        XCTAssertTrue(try x.core.fileDownloadStarts(e, task: "e"))
        try x.core.fileTaskEnded(e, task: "e", status: 410, body: Data("{\"error\":\"expired\"}".utf8), blobArrived: false)
        XCTAssertEqual(try x.core.fileCheck(e, dir: dir), .final(.expired, "Expired"))

        // no room: the storage error, final, and no download starts
        let s = try add(50_000_000)
        XCTAssertEqual(try x.core.fileCatchUp(network: .wifi, lowData: false, free: 100_000_000).map { $0.id }, [])
        let rec = try XCTUnwrap(try x.core.store.file(s))
        XCTAssertEqual(rec.state, "failed")
        XCTAssertEqual(rec.error, "Not enough storage to download \"report (1).pdf\"")
    }

    /// Every file GET is signed with this device's keys and a fresh PA-Time: a retry minutes later
    /// carries the new time and a new PA-Sig over it; Range is never among the signed headers.
    func testDownloadHeadersFreshForEachRequest() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let url = URL(string: Self.ref.url)!
        let path = "/v1/202611230347/3f9a1c5e7b2d4a60/202611230347-0123456789abcdef0123456789abcdef"
        func check(_ h: [String: String]?) throws -> String {
            let h = try XCTUnwrap(h)
            XCTAssertEqual(Set(h.keys), ["PA-ID", "PA-Time", "PA-Sign-Pub", "PA-Enc-Pub", "PA-Sig"])
            XCTAssertEqual(h["PA-ID"], x.id.text)
            XCTAssertEqual(h["PA-Sign-Pub"], B64URL.encode(x.keys.signer.publicKey))
            XCTAssertEqual(h["PA-Enc-Pub"], B64URL.encode(x.keys.decryptor.publicKey))
            XCTAssertEqual(h["PA-Sign-Pub"]?.count, 87)
            XCTAssertEqual(h["PA-Enc-Pub"]?.count, 87)
            XCTAssertEqual(h["PA-Sig"]?.count, 86)
            let t = try XCTUnwrap(h["PA-Time"])
            XCTAssertTrue(Signatures.verify(B64URL.decode(h["PA-Sig"]!)!, data: FileSig.downloadBytes(path: path, paTime: t),
                                            publicKey: x.keys.signer.publicKey))
            return t
        }
        let t1 = try check(x.core.fileDownloadHeaders(url))
        XCTAssertEqual(t1, String(clock.now * 1000))
        // a retry after a wait past the 5 minute window: signed again with the time of that request
        clock.now += 400
        let t2 = try check(x.core.fileDownloadHeaders(url))
        XCTAssertEqual(t2, String(clock.now * 1000))
        XCTAssertNotEqual(t1, t2)
        // the relay server's clock offset (PA-Epoch) is in PA-Time
        x.core.api.setOffset(-60)
        XCTAssertEqual(try check(x.core.fileDownloadHeaders(url)), String((clock.now - 60) * 1000))
        // no peer id: nothing to sign with
        try x.core.store.setMe("id", .null)
        XCTAssertNil(x.core.fileDownloadHeaders(url))
    }

    /// A 401 "clock skew" (a stale PA-Time) starts again at once, signed again, and is not an
    /// attempt; a second one in a row, a 403 and any other 401 end in "Download failed".
    func testDownloadClockSkewSignsAgainOnce() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ref = FileRef(url: Self.ref.url, expires: 4_000_000_000, key: Self.ref.key, name: "a.bin", size: 1000,
                          sha256: Self.ref.sha256)
        func add() throws -> Int64 { try x.core.store.addFile(Core.receivedFile(ref, historyRowid: 1, now: clock.now)) }
        let skew = Data("{\"error\":\"clock skew\"}".utf8)

        XCTAssertEqual(FileFlow.afterDownload(status: 401, error: "clock skew", retryAfter: nil, blobSize: nil, blobSHA: nil,
                                              ref: ref, again: false, nowSec: 0, skewFirst: true), .signAgain)
        XCTAssertEqual(FileFlow.afterDownload(status: 401, error: "clock skew", retryAfter: nil, blobSize: nil, blobSHA: nil,
                                              ref: ref, again: false, nowSec: 0), .final(.failed, FileRules.downloadFailed))

        let a = try add()
        XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s 1"))
        XCTAssertEqual(try x.core.store.file(a)?.attempts, 1)
        try x.core.fileTaskEnded(a, task: "s 1", status: 401, body: skew, blobArrived: false)
        var f = try XCTUnwrap(try x.core.store.file(a))
        XCTAssertEqual(f.state, "pending")
        XCTAssertEqual(f.attempts, 0)
        XCTAssertEqual(try x.core.fileCheck(a, dir: dir), .signAgain)
        XCTAssertEqual(try x.core.store.file(a)?.state, "pending")
        // the second skew in a row is an attempt and ends in "Download failed"
        XCTAssertTrue(try x.core.fileDownloadStarts(a, task: "s 2"))
        try x.core.fileTaskEnded(a, task: "s 2", status: 401, body: skew, blobArrived: false)
        f = try XCTUnwrap(try x.core.store.file(a))
        XCTAssertEqual(f.attempts, 1)
        XCTAssertEqual(try x.core.fileCheck(a, dir: dir), .final(.failed, FileRules.downloadFailed))
        f = try XCTUnwrap(try x.core.store.file(a))
        XCTAssertEqual(f.state, "failed")
        XCTAssertEqual(f.error, "Download failed")

        // a skew after another error is again the first in a row
        let c = try add()
        XCTAssertTrue(try x.core.fileDownloadStarts(c, task: "c 1"))
        try x.core.fileTaskEnded(c, task: "c 1", status: 401, body: skew, blobArrived: false)
        XCTAssertEqual(try x.core.fileCheck(c, dir: dir), .signAgain)
        XCTAssertTrue(try x.core.fileDownloadStarts(c, task: "c 2"))
        try x.core.fileTaskEnded(c, task: "c 2", status: 503, body: nil, blobArrived: false)
        XCTAssertEqual(try x.core.fileCheck(c, dir: dir), .retry(nil))
        XCTAssertTrue(try x.core.fileDownloadStarts(c, task: "c 3"))
        try x.core.fileTaskEnded(c, task: "c 3", status: 401, body: skew, blobArrived: false)
        XCTAssertEqual(try x.core.store.file(c)?.attempts, 1)
        XCTAssertEqual(try x.core.fileCheck(c, dir: dir), .signAgain)

        // 403 and any other 401: "Download failed" at once
        for (i, reply) in [(403, "{\"error\":\"wrong account\"}"), (401, "{\"error\":\"invalid client signature\"}"),
                           (401, "{\"error\":\"bad id\"}")].enumerated() {
            let d = try add()
            XCTAssertTrue(try x.core.fileDownloadStarts(d, task: "d \(i)"))
            try x.core.fileTaskEnded(d, task: "d \(i)", status: reply.0, body: Data(reply.1.utf8), blobArrived: false)
            XCTAssertEqual(try x.core.fileCheck(d, dir: dir), .final(.failed, FileRules.downloadFailed), reply.1)
            XCTAssertEqual(try x.core.store.file(d)?.error, "Download failed")
        }
    }

    func testOneTaskPerFileManualMarkAndKeptBytes() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let ref = FileRef(url: Self.ref.url, expires: 4_000_000_000, key: Self.ref.key, name: "a.bin", size: 1000,
                          sha256: Self.ref.sha256)
        let id = try x.core.store.addFile(Core.receivedFile(ref, historyRowid: 1, now: clock.now))
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t 1"))
        // loading: no second task, not even from the button
        XCTAssertFalse(try x.core.fileDownloadStarts(id, task: "t 2"))
        XCTAssertFalse(try x.core.fileDownloadStarts(id, task: "t 2", manual: true))
        // only the running task's completion applies
        try x.core.fileTaskEnded(id, task: "t 9", status: 0, body: nil, blobArrived: false)
        XCTAssertEqual(try x.core.store.file(id)?.state, "loading")
        // a run that kept bytes in resume data is not an attempt; the kept bytes carry to the next run
        try x.core.fileTaskEnded(id, task: "t 1", status: 0, body: nil, blobArrived: false, received: 400, resumable: true)
        var f = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(f.state, "pending")
        XCTAssertEqual(f.attempts, 0)
        XCTAssertEqual(f.have, 400)
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t 3"))
        try x.core.fileTaskEnded(id, task: "t 3", status: 0, body: nil, blobArrived: false, received: 0, resumable: true)
        f = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(f.attempts, 1)
        XCTAssertEqual(f.have, 400)
        // the button mark stays for the later automatic tries
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t 4", manual: true))
        try x.core.fileTaskEnded(id, task: "t 4", status: 0, body: nil, blobArrived: false)
        f = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertTrue(f.manual)
        XCTAssertEqual(f.have, 0)
        // a take-over keeps the bytes in resume data and uses no attempt
        let used = f.attempts
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t 5"))
        try x.core.store.fileTaskEnded(id, task: "t 5", status: 0, body: nil, blobArrived: false, received: 0, resumable: true,
                                       notCounted: true)
        f = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(f.attempts, used)
        XCTAssertEqual(f.state, "pending")
    }

    /// A run that keeps 1 MB or more starts the waits over; one that keeps less does not. The first
    /// failure time stays, so the automatic attempts still stop 1 hour after it.
    func testDownloadProgressResetKeepsFailureClock() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let mb = FileRules.downloadResetBytes
        let ref = FileRef(url: Self.ref.url, expires: 4_000_000_000, key: Self.ref.key, name: "a.bin", size: 3_000_000,
                          sha256: Self.ref.sha256)
        let id = try x.core.store.addFile(Core.receivedFile(ref, historyRowid: 1, now: clock.now))
        let first = clock.now
        for i in 0 ..< 3 {
            XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t \(i)"), "\(i)")
            try x.core.fileTaskEnded(id, task: "t \(i)", status: 0, body: nil, blobArrived: false)
            clock.now += 10
        }
        XCTAssertEqual(try x.core.store.file(id)?.attempts, 3)
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t 3"))
        try x.core.fileTaskEnded(id, task: "t 3", status: 0, body: nil, blobArrived: false, received: mb - 1, resumable: true)
        var f = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(f.attempts, 3)
        XCTAssertEqual(f.have, mb - 1)
        clock.now += 10
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t 4"))
        try x.core.fileTaskEnded(id, task: "t 4", status: 0, body: nil, blobArrived: false, received: mb, resumable: true)
        f = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(f.attempts, 0)
        XCTAssertEqual(f.have, 2 * mb - 1)
        XCTAssertEqual(f.failFrom, first)
        clock.now = first + 3600
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "t 5"))
        try x.core.fileTaskEnded(id, task: "t 5", status: 0, body: nil, blobArrived: false)
        f = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(f.state, "failed")
        XCTAssertEqual(f.error, "Download failed")
        XCTAssertFalse(try x.core.fileDownloadStarts(id, task: "t 6"))
    }

    /// The last automatic try runs at 1 hour after the first failure and its failure gives up;
    /// a failure just before that mark waits for one more try, and a final reply at the mark
    /// keeps its own text.
    func testLastDownloadTryRunsAtTheMark() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ref = FileRef(url: Self.ref.url, expires: 4_000_000_000, key: Self.ref.key, name: "a.bin", size: 1000,
                          sha256: Self.ref.sha256)
        func add() throws -> Int64 { try x.core.store.addFile(Core.receivedFile(ref, historyRowid: 1, now: clock.now)) }

        let id = try add(), d = try add()
        let first = clock.now
        for f in [id, d] {
            XCTAssertTrue(try x.core.fileDownloadStarts(f, task: "a \(f)"))
            try x.core.fileTaskEnded(f, task: "a \(f)", status: 503, body: nil, blobArrived: false)
            XCTAssertEqual(try x.core.store.file(f)?.failFrom, first)
        }
        // just before the mark: the failure waits for the try at the mark
        clock.now = first + 3599
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "b"))
        try x.core.fileTaskEnded(id, task: "b", status: 0, body: nil, blobArrived: false)
        let p = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(p.state, "pending")
        XCTAssertEqual(FileRules.downloadNextWait(used: Int64(p.attempts), progressed: false, failFrom: p.failFrom,
                                                  nowSec: clock.now), 1)
        // at the mark: the try starts, and its failure is the last one
        clock.now = first + 3600
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "c"))
        try x.core.fileTaskEnded(id, task: "c", status: 0, body: nil, blobArrived: false)
        let g = try XCTUnwrap(try x.core.store.file(id))
        XCTAssertEqual(g.state, "failed")
        XCTAssertEqual(g.code, FileRules.FinalCode.failed.rawValue)
        XCTAssertEqual(g.error, "Download failed")
        XCTAssertNil(g.task)
        XCTAssertNil(try x.core.fileCheck(id, dir: dir))
        XCTAssertFalse(try x.core.fileDownloadStarts(id, task: "d"))
        XCTAssertEqual(try x.core.fileCatchUp(network: .wifi, lowData: false, free: nil).map { $0.id }.filter { $0 == id }, [])
        // a 404 at the mark is still "Deleted"
        XCTAssertTrue(try x.core.fileDownloadStarts(d, task: "e"))
        try x.core.fileTaskEnded(d, task: "e", status: 404, body: nil, blobArrived: false)
        XCTAssertEqual(try x.core.fileCheck(d, dir: dir), .final(.deleted, "Deleted"))
    }

    /// A Retry-After that ends past 1 hour after the first failure gives up when that failure is
    /// seen, with no try past the mark; one that ends at the mark still waits for its try there.
    func testRetryAfterPastTheMarkGivesUp() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ref = FileRef(url: Self.ref.url, expires: 4_000_000_000, key: Self.ref.key, name: "a.bin", size: 1000,
                          sha256: Self.ref.sha256)
        func add() throws -> Int64 { try x.core.store.addFile(Core.receivedFile(ref, historyRowid: 1, now: clock.now)) }

        let id = try add(), d = try add()
        let first = clock.now
        for f in [id, d] {
            XCTAssertTrue(try x.core.fileDownloadStarts(f, task: "a \(f)"))
            try x.core.fileTaskEnded(f, task: "a \(f)", status: 503, body: nil, blobArrived: false)
            XCTAssertEqual(try x.core.store.file(f)?.failFrom, first)
        }
        clock.now = first + 3000
        // the wait ends at the mark: the try there still runs
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "b"))
        try x.core.fileTaskEnded(id, task: "b", status: 429, body: nil, blobArrived: false, retryHeader: 600)
        XCTAssertEqual(try x.core.store.file(id)?.state, "pending")
        XCTAssertEqual(try x.core.fileCheck(id, dir: dir), .retry(600))
        // the wait ends 1 s past the mark: this failure is the last one
        XCTAssertTrue(try x.core.fileDownloadStarts(d, task: "c"))
        try x.core.fileTaskEnded(d, task: "c", status: 503, body: nil, blobArrived: false, retryHeader: 601)
        let g = try XCTUnwrap(try x.core.store.file(d))
        XCTAssertEqual(g.state, "failed")
        XCTAssertEqual(g.code, FileRules.FinalCode.failed.rawValue)
        XCTAssertEqual(g.error, "Download failed")
        XCTAssertNil(try x.core.fileCheck(d, dir: dir))
        XCTAssertFalse(try x.core.fileDownloadStarts(d, task: "e"))
    }

    func testPruneKeepsHeldCompletions() throws {
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for n in ["held-a.json", "claimed-b.json", "in-99.blob"] { try Data([1]).write(to: dir.appendingPathComponent(n)) }
        try x.core.pruneFiles(dir: dir)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["claimed-b.json", "held-a.json"])
    }

    func testExpiredOnArrivalHasGenericBannerAndNoDownload() async throws {
        let w = FakeWorker(), clock = TestClock()
        let n = try Device(worker: w, clock: clock, name: "Ndev"), x = try Device(worker: w, clock: clock, name: "Xdev")
        try await Scenario.pairFully(w, n, x)
        await n.core.fetchPeers(force: true)
        let old = FileRef(url: Self.ref.url, expires: clock.now - 1, key: Self.ref.key, name: "a.bin", size: 10, sha256: Self.ref.sha256)
        _ = try await n.core.sendContent(.file(old), rowType: "unknown", rowContent: "file", msgId: InnerJSON.newId(), to: [x.id], allCount: 1)
        let pushed = w.take(x.id)
        XCTAssertEqual(pushed.count, 1)
        let r = await x.core.receive(pushed[0], mode: .nse)
        XCTAssertEqual(r.banner?.body, S.fallback)
        let f = try XCTUnwrap(try x.core.store.file(r.fileId!))
        XCTAssertEqual(f.state, "failed")
        XCTAssertEqual(f.error, "Expired")
        XCTAssertEqual(try x.core.fileCatchUp(network: .wifi, lowData: false, free: nil).count, 0)
    }

    func testLogoutWipesFilesAndSettleSends() throws {
        final class Hooks: PlatformHooks {
            var wiped: [[String]] = []
            func wipeKeys() {}
            func removeLockedInbox() {}
            func removeDeliveredNotifications() {}
            func isProtectedDataLocked() -> Bool { false }
            func wipeFiles(tasks: [String]) { wiped.append(tasks) }
        }
        let w = FakeWorker(), clock = TestClock()
        let x = try Device(worker: w, clock: clock, name: "Xdev")
        let hooks = Hooks()
        x.core.hooks = hooks
        let id = try x.core.store.addFile(Core.receivedFile(Self.ref, historyRowid: 1, now: clock.now))
        XCTAssertTrue(try x.core.fileDownloadStarts(id, task: "s 7"))
        var out = FileRecord(dir: .outgoing, key: Self.ref.key, name: "b.bin", size: 1, state: "sending", created: clock.now)
        out.id = try x.core.store.addFile(out)
        try x.core.settleSends(except: [out.id])
        XCTAssertEqual(try x.core.store.file(out.id)?.state, "sending")
        try x.core.settleSends()
        XCTAssertEqual(try x.core.store.file(out.id)?.state, "failed")
        try x.core.logoutLocal()
        XCTAssertEqual(try x.core.store.allFiles().count, 0)
        XCTAssertEqual(hooks.wiped, [["s 7"]])
    }
}
