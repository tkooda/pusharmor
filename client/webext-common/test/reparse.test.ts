// Unknown rows keep their JSON; after a version change the understood ones are re-parsed once, silently.
import assert from "node:assert/strict";
import { test } from "node:test";
import { DOWNLOAD_TRIES } from "../src/api/file.ts";
import { b64urlDecode } from "../src/crypto/b64url.ts";
import { encodeInner } from "../src/model/message.ts";
import type { HistoryRow } from "../src/store/db.ts";
import { Clock, MockWorker, device, pairAndApprove } from "./harness.ts";

type Dev = Awaited<ReturnType<typeof device>>;

async function mkMsg(a: Dev, b: Dev, json: string) {
  const self = (await a.e.self())!;
  const peer = (await a.db.peer(b.id))!;
  return encodeInner({ signKey: self.sign.privateKey, fromId: b64urlDecode(a.id), pairingId: peer.pairing_id!, json, recipientId: b.id, recipientEncPub: peer.enc_pub });
}

async function setup() {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  const b = await device(w, clock, "firefox");
  await pairAndApprove(w, a, b);
  return { a, b };
}

const row = async (b: Dev, mid: string) => (await b.db.history()).find((r) => r.mid === mid)!;

test("an unknown row keeps the decrypted message JSON", async () => {
  const { a, b } = await setup();
  const j = '{"n":5,"id":"u1","show":true,"future":{"x":1}}';
  await b.e.receive(await mkMsg(a, b, j), "push");
  assert.equal((await row(b, "u1")).json, j);
  const j2 = '{"v":2,"n":6,"id":"u2","show":true,"text":"hi"}';
  await b.e.receive(await mkMsg(a, b, j2), "push");
  assert.equal((await row(b, "u2")).json, j2);
});

test("after a version change an understood unknown row becomes the normal row, silently; once per version", async () => {
  const { a, b } = await setup();
  await b.e.receive(await mkMsg(a, b, '{"n":5,"id":"u1","show":true,"future":"x"}'), "push");
  await b.e.start(); // records the current version
  const old = await row(b, "u1");
  // a newer client knows this type: the stored JSON now holds a text message
  const t = '{"n":5,"id":"u1","show":true,"text":"hello"}';
  await b.db.put("history", { ...old, json: t, received: old.received - 1000 });
  await b.e.start(); // same version: nothing changes
  assert.equal((await row(b, "u1")).type, "unknown");
  b.p.notes.clear();
  b.p.appVersion = "9.9.9";
  const badge = b.p.badge;
  await b.e.start();
  const r = await row(b, "u1");
  assert.equal(r.type, "text");
  assert.equal(r.content, "hello");
  assert.equal(r.id, old.id);
  assert.equal(r.received, old.received - 1000);
  assert.equal(r.peer, old.peer);
  assert.equal(r.dir, "in");
  assert.equal(r.n, 5);
  assert.equal(r.pairing_id, old.pairing_id);
  assert.equal(r.read, false);
  assert.equal(r.utype, undefined);
  assert.equal(r.json, undefined);
  assert.equal(b.p.notes.size, 0);
  assert.equal(b.p.badge, badge);
  // runs once: a row made unknown-with-text again is left alone until the next change
  await b.db.put("history", { ...r, type: "unknown", utype: "text", content: "", json: t } as HistoryRow);
  await b.e.start();
  assert.equal((await row(b, "u1")).type, "unknown");
});

test("a still-unknown row stays unknown with its JSON; a row without JSON is untouched; read state kept", async () => {
  const { a, b } = await setup();
  await b.e.receive(await mkMsg(a, b, '{"n":5,"id":"u1","show":true,"future":"x"}'), "push");
  await b.e.receive(await mkMsg(a, b, '{"n":6,"id":"u2","show":true,"future":"y"}'), "push");
  await b.e.receive(await mkMsg(a, b, '{"n":7,"id":"u3","show":true,"future":"z"}'), "push");
  const u2 = await row(b, "u2");
  const u3 = await row(b, "u3");
  const { json: _j, ...plain } = u2;
  await b.db.put("history", plain); // an old row: no JSON
  await b.db.put("history", { ...u3, read: true, json: '{"n":7,"id":"u3","show":true,"text":"seen"}' });
  b.p.appVersion = "9.9.9";
  await b.e.start();
  const u1 = await row(b, "u1");
  assert.equal(u1.type, "unknown");
  assert.equal(u1.json, '{"n":5,"id":"u1","show":true,"future":"x"}');
  assert.deepEqual(await row(b, "u2"), plain);
  const n3 = await row(b, "u3");
  assert.equal(n3.type, "text");
  assert.equal(n3.read, true);
});

test("a re-parsed file row is the normal file row and starts no automatic download", async () => {
  const { a, b } = await setup();
  await b.e.receive(await mkMsg(a, b, '{"n":5,"id":"u1","show":true,"future":"x"}'), "push");
  const old = await row(b, "u1");
  const k = "A".repeat(43);
  const f = '{"url":"https://b2file.pusharmor.com/v1/202611230347/3f9a1c5e7b2d4a60/202611230347-0123456789abcdef0123456789abcdef","expires":1795405632,"key":"' + k + '","name":"a.pdf","size":10,"sha256":"' + k + '"}';
  await b.db.put("history", { ...old, json: '{"n":5,"id":"u1","show":true,"file":' + f + "}" });
  b.p.appVersion = "9.9.9";
  await b.e.start();
  const r = await row(b, "u1");
  assert.equal(r.type, "file");
  assert.equal(r.content, "a.pdf");
  assert.equal(r.id, old.id);
  assert.equal(r.received, old.received);
  assert.deepEqual(r.fs, { tries: DOWNLOAD_TRIES }); // no automatic download now or on a later catch-up
});

test("a delete or mark-read during the re-parse is kept", async () => {
  const { a, b } = await setup();
  await b.e.receive(await mkMsg(a, b, '{"n":5,"id":"u1","show":true,"future":"x"}'), "push");
  await b.e.receive(await mkMsg(a, b, '{"n":6,"id":"u2","show":true,"future":"y"}'), "push");
  const u1 = await row(b, "u1");
  const u2 = await row(b, "u2");
  await b.db.put("history", { ...u1, json: '{"n":5,"id":"u1","show":true,"text":"gone"}' });
  await b.db.put("history", { ...u2, json: '{"n":6,"id":"u2","show":true,"text":"seen"}' });
  // a Sync delete of u1 and a mark-read of u2 land after the re-parse read the rows
  const history = b.db.history.bind(b.db);
  let once = true;
  b.db.history = async () => {
    const rows = await history();
    if (once) {
      once = false;
      await b.db.deleteHistoryWhere((r) => r.mid === "u1");
      await b.db.put("history", { ...(await row(b, "u2")), read: true });
    }
    return rows;
  };
  b.p.appVersion = "9.9.9";
  await b.e.start();
  b.db.history = history;
  assert.equal(await row(b, "u1"), undefined);
  const n2 = await row(b, "u2");
  assert.equal(n2.type, "text");
  assert.equal(n2.read, true);
});
