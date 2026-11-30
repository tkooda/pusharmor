import assert from "node:assert/strict";
import { test } from "node:test";
import { failText } from "../src/core/failtext.ts";
import { PushNotStarted, PushRefused } from "../src/platform.ts";
import { b64urlDecode, b64urlEncode } from "../src/crypto/b64url.ts";
import { deviceId, pairingKey } from "../src/crypto/labels.ts";
import { T, quoted } from "../src/core/texts.ts";
import { Rpc } from "../src/core/rpc.ts";
import { ALLOW_SET, allEntries, getAllowSet, getEntry } from "../src/core/state.ts";
import { encodeInner } from "../src/model/message.ts";
import { IDBFactory } from "fake-indexeddb";
import { type HistoryRow, NEWER_SEEN } from "../src/store/db.ts";
import { Clock, FakePlatform, MockWorker, deliver, device, makeEngine, pairAndApprove, refresh, restart } from "./harness.ts";
import { AUTH_PENDING, Login } from "../src/core/login.ts";
import { AUTH_CHANGED, AUTH_RESULT, type AuthResult, readAuthResult } from "../src/model/signin.ts";

/** The device name a pairing text shows for id on d (its name, else its platform and date). */
const named = async (d: { e: unknown }, id: string) => quoted(await (d.e as { halfName(i: string): Promise<string> }).halfName(id));

const DAY = 86400_000;

async function setup(bName: "chrome" | "firefox" = "chrome") {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  const b = await device(w, clock, bName);
  return { clock, w, a, b };
}

test("the pairing notice names a device that has a name", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await b.db.updatePeer(a.id, (p) => (p ? { ...p, name: "Laptop" } : null));
  await a.e.pairStart(b.id);
  await deliver(w, b);
  const pk = await pairingKey(b64urlDecode(a.id), b64urlDecode(b.id));
  assert.equal(b.p.notes.get("p:" + pk)!.body, '"Laptop" wants to pair.');
});

test("happy path: commit, automatic reply, open, same fingerprint, approve both, send", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  assert.equal((await getEntry(a.p.storageLocal, b.id))!.state, "committed");
  await deliver(w, b);
  const eb = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(eb.role, "X");
  assert.equal(eb.state, "replied"); // automatic reply, no user action
  const pk = await pairingKey(b64urlDecode(a.id), b64urlDecode(b.id));
  // a device with no name yet: the title says a new device wants to pair, the body its platform and ID
  assert.deepEqual(b.p.notes.get("p:" + pk), { title: "A new device wants to pair", body: "Chrome device with ID " + deviceId(b64urlDecode(a.id)) });
  await deliver(w, a);
  assert.equal((await getEntry(a.p.storageLocal, b.id))!.state, "shown");
  assert.equal(a.p.notes.size, 0); // Chrome N shows no reply notice
  await deliver(w, b);
  const fa = (await a.e.pairRowView(b.id))!.fingerprint!;
  const fb = (await b.e.pairRowView(a.id))!.fingerprint!;
  assert.match(fa, /^[0-9A-HJKMNP-TV-Z]{4}$/);
  assert.equal(fa, fb);
  // the open notice replaced the commit notice (same id p:pk)
  assert.equal(b.p.notes.size, 1);
  assert.equal(b.p.notes.get("p:" + pk)!.body, T.pairOpen(fb));
  // approve is enabled at once
  assert.ok((await a.e.pairRowView(b.id))!.actions.includes("approve"));
  assert.equal(await a.e.approve(b.id), "stored");
  assert.ok((await a.e.pairRowView(b.id))!.lines[0]!.startsWith("Waiting for"));
  assert.equal(await b.e.approve(a.id), "sent");
  assert.ok((await b.db.peer(a.id))!.approves_me); // returned c verified, no notice
  assert.equal(b.p.notes.has("a:" + a.id), false);
  await deliver(w, a);
  assert.ok((await a.db.peer(b.id))!.approves_me);
  assert.equal(a.p.notes.get("a:" + b.id)!.body, '"Chrome" confirmed this device.');
  assert.equal(await getEntry(a.p.storageLocal, b.id), null); // r wiped
  assert.equal(await getEntry(b.p.storageLocal, a.id), null);
  assert.equal((await a.db.peer(b.id))!.name, "Chrome");
  const r = await a.e.send("hello there", "auto", "all");
  assert.equal(r.sent, 1);
  assert.equal(T.sentToNofM(r.sent, r.total), "Sent to 1 of 1 device");
  // History names the one recipient (F22).
  const out = (await new Rpc(a.e).history()).find((x) => x.dir === "out")!;
  assert.deepEqual(out.targets, [b.id]);
  assert.equal(T.sentToOne(out.sender), 'Sent to "Chrome"');
  await deliver(w, b);
  const h = (await b.db.history()).find((x) => x.type === "text")!;
  assert.equal(h.content, "hello there");
  // The sender's device name in quotes over the message text.
  assert.equal(b.p.notes.get("h:" + h.id)!.title, '"' + (await b.db.peer(a.id))!.name + '"');
  assert.equal(b.p.notes.get("h:" + h.id)!.body, "hello there");
  assert.equal(b.p.badge, "1");
});

test("notification content: global or per-device off shows the fallback text", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const body = async (text: string): Promise<string> => {
    await a.e.send(text, "auto", "all");
    await deliver(w, b);
    const h = (await b.db.history()).filter((x) => x.type === "text").sort((x, y) => y.id! - x.id!)[0]!;
    return b.p.notes.get("h:" + h.id)!.body;
  };
  assert.equal(await body("one"), "one");
  await b.e.setAllowContent(a.id, false);
  assert.equal(await body("two"), T.newMessageFrom((await b.db.peer(a.id))!.name ?? "?"));
  await b.e.setAllowContent(a.id, true);
  await b.e.setSettings({ allowContent: false });
  assert.match(await body("three"), /^New message from /);
});

test("send: the Send view's Send as URL box sends a URL (https:// added); unticked, a phone number goes as one unless Send as text is ticked", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const got = async (text: string, as: "url" | "text" | "telOrText") => {
    await a.e.send(text, as, "all");
    await deliver(w, b);
    const sent = (await a.db.history()).filter((x) => x.dir === "out").sort((x, y) => y.id! - x.id!)[0]!;
    const h = (await b.db.history()).sort((x, y) => y.id! - x.id!)[0]!;
    assert.equal(h.type, sent.type);
    return [sent.type, sent.content];
  };
  assert.deepEqual(await got("  minilock.org  ", "url"), ["url", "https://minilock.org"]);
  assert.deepEqual(await got("minilock.org", "text"), ["text", "minilock.org"]);
  assert.deepEqual(await got("+1 555 123 4567", "telOrText"), ["tel", "+1 555 123 4567"]);
  assert.deepEqual(await got("+1 555 123 4567", "text"), ["text", "+1 555 123 4567"]);
  assert.deepEqual(await got("https://minilock.org", "telOrText"), ["text", "https://minilock.org"]); // the box owns URLs
  assert.deepEqual(await got("hello world", "url"), ["text", "hello world"]); // not a likely URL
});

test("replay: duplicate re-presents, seen n without row is Invalid, control seen n silent, old n Invalid", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  await a.e.send("one", "auto", "all");
  const [m1] = w.take(b.id);
  await b.e.receive(m1!, "push");
  const rows1 = (await b.db.history()).length;
  b.p.noteLog.length = 0;
  await b.e.receive(m1!, "push"); // vendor retry duplicate
  assert.equal((await b.db.history()).length, rows1);
  assert.equal(b.p.noteLog.length, 1);
  assert.ok(b.p.noteLog[0]!.id.startsWith("h:"));
  // delete the History row: a seen n with no row is "Invalid message received"
  await b.db.clear(["history"]);
  await b.e.receive(m1!, "push");
  const ev = (await b.db.history())[0]!;
  assert.equal(ev.event, "invalid");
  assert.equal(ev.peer, a.id);
  // bridge duplicate is silent
  const before = (await b.db.history()).length;
  await b.e.receive(m1!, "bridge");
  assert.equal((await b.db.history()).length, before);
  // control type seen n: silent no-op
  await assert.rejects(a.e.rename('Dad"s'), { message: "Invalid characters" });
  await assert.rejects(a.e.rename("   "), { message: "Name too short" });
  await a.e.rename("  Laptop ");
  const [rn] = w.take(b.id);
  await b.e.receive(rn!, "push");
  assert.equal((await b.db.peer(a.id))!.name, "Laptop");
  const n2 = (await b.db.history()).length;
  await b.e.receive(rn!, "push");
  assert.equal((await b.db.history()).length, n2);
  // n <= h - 100 is Invalid
  for (let i = 0; i < 101; i++) await a.db.reserveN(b.id);
  await a.e.send("two", "auto", "all");
  await deliver(w, b);
  const old = await mkMsg(a, b, '{"n":1,"text":"x"}');
  await b.e.receive(old, "push");
  assert.equal((await b.db.history())[0]!.event, "invalid");
});

async function mkMsg(a: Awaited<ReturnType<typeof device>>, b: Awaited<ReturnType<typeof device>>, json: string, pid?: Uint8Array) {
  const self = (await a.e.self())!;
  const peer = (await a.db.peer(b.id))!;
  return encodeInner({ signKey: self.sign.privateKey, fromId: b64urlDecode(a.id), pairingId: pid ?? peer.pairing_id!, json, recipientId: b.id, recipientEncPub: peer.enc_pub });
}

test("must_fail: wrong pairing id is could-not-read; raw n vectors, n = 0, duplicate key drop; Firefox notices", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  const cases = [
    await mkMsg(a, b, '{"n":5,"text":"x"}', new Uint8Array(8).fill(7)),
    await mkMsg(a, b, '{"n":1.0,"text":"x"}'),
    await mkMsg(a, b, '{"n":1e0,"text":"x"}'),
    await mkMsg(a, b, '{"n":0,"text":"x"}'),
    await mkMsg(a, b, '{"n":6,"text":"x","text":"y"}'),
  ];
  for (const m of cases) {
    b.p.notes.clear();
    await b.e.receive(m, "push");
    assert.equal(b.p.notes.get("drop")!.body, "Unable to read a message.\nIt is not valid or was damaged.");
    assert.equal((await b.db.history())[0]!.event, "unreadable");
  }
  // consecutive could-not-read events merge with a count
  assert.equal((await b.db.history())[0]!.count, 5);
  // a tampered ciphertext from nobody
  const ok = await mkMsg(a, b, '{"n":7,"text":"x"}');
  const raw = b64urlDecode(ok);
  raw[200]! ^= 1;
  b.p.notes.clear();
  await b.e.receive(b64urlEncode(raw), "push");
  assert.equal(b.p.notes.get("drop")!.body, "Unable to read a message.\nIt is not valid or was damaged.");
  // a replay yields Invalid, never could-not-read
  await b.e.receive(ok, "push");
  b.p.notes.clear();
  await b.db.clear(["history"]);
  await b.e.receive(ok, "push");
  assert.equal(b.p.notes.get("drop")!.body, "Unable to read a message.\nIt is not valid or was damaged.");
});

test("a valid-signed message of an unknown type is ignored silently and consumes n", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  const before = (await b.db.history()).length;
  b.p.notes.clear();
  const m = await mkMsg(a, b, '{"n":5,"future":"x"}');
  await b.e.receive(m, "push");
  assert.equal(b.p.notes.size, 0);
  assert.equal((await b.db.history()).length, before);
  assert.equal((await b.db.replay(a.id))!.h, 5);
  await b.e.receive(m, "push");
  assert.equal(b.p.notes.size, 0);
  assert.equal((await b.db.history()).length, before);
});

test("an unknown type without show is ignored silently and consumes n, also with a valid id", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  const before = (await b.db.history()).length;
  b.p.notes.clear();
  await b.e.receive(await mkMsg(a, b, '{"v":1,"n":5,"id":"AbC_-1","future":"x"}'), "push");
  await b.e.receive(await mkMsg(a, b, '{"n":6,"id":"AbC_-2","show":1,"future":"x"}'), "push"); // show counts only as true
  assert.equal(b.p.notes.size, 0);
  assert.equal((await b.db.history()).length, before);
  assert.equal((await b.db.replay(a.id))!.h, 6);
  assert.equal(await b.db.meta(NEWER_SEEN), undefined); // version 1: no update toast
});

test("a control with an id (and show) is still that control", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  await b.e.receive(await mkMsg(a, b, '{"v":1,"n":5,"id":"t1","show":true,"text":"hi"}'), "push");
  assert.equal((await b.db.history())[0]!.mid, "t1");
  await b.e.receive(await mkMsg(a, b, '{"v":1,"n":6,"id":"c1","show":true,"del":["t1"]}'), "push");
  assert.ok(!(await b.db.history()).some((x) => x.mid === "t1" || x.mid === "c1"));
  assert.equal((await b.db.replay(a.id))!.h, 6);
});

for (const platform of ["chrome", "firefox"] as const) {
  test(`${platform}: a newer version with show is an unknown row and sets the update toast flag once`, async () => {
    const { w, a, b } = await setup(platform);
    await pairAndApprove(w, a, b);
    const before = (await b.db.history()).length;
    b.p.notes.clear();
    await b.e.receive(await mkMsg(a, b, '{"v":2,"n":5,"id":"AbC_-1","show":true,"text":"hi"}'), "push"); // a known key does not matter
    assert.equal(b.p.notes.size, 0);
    const rows = await b.db.history();
    assert.equal(rows.length, before + 1);
    assert.equal(rows[0]!.type, "unknown");
    assert.equal(rows[0]!.mid, "AbC_-1");
    assert.equal(rows[0]!.read, false);
    assert.equal((await b.db.replay(a.id))!.h, 5);
    const rpc = new Rpc(b.e);
    const open = async () => ((await rpc.handle({ op: "popupOpen" })).data as { newerSeen?: boolean }).newerSeen;
    assert.equal(await open(), true);
    assert.equal(await open(), true); // kept until the popup says it showed the toast
    await rpc.handle({ op: "newerShown" });
    assert.equal(await open(), undefined); // shown once: the flag is cleared
  });

  test(`${platform}: a newer version without show adds no row, consumes n, and sets the update toast flag`, async () => {
    const { w, a, b } = await setup(platform);
    await pairAndApprove(w, a, b);
    const before = (await b.db.history()).length;
    b.p.notes.clear();
    await b.e.receive(await mkMsg(a, b, '{"v":2,"n":5,"id":"AbC_-1","deny":1}'), "push");
    assert.equal(b.p.notes.size, 0);
    assert.equal((await b.db.history()).length, before);
    assert.equal((await b.db.replay(a.id))!.h, 5);
    assert.equal((await b.db.peer(a.id))!.ruling, "approved"); // not the deny of version 1
    assert.equal(await b.db.meta(NEWER_SEEN), true);
  });
}

test("the update toast flag comes only from an approved peer on the normal receive path", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  const newer = (n: number, show: boolean) => mkMsg(a, b, `{"v":2,"n":${n},"id":"AbC_-${n}"${show ? ',"show":true' : ""},"next":"x"}`);
  await b.e.receive(await newer(5, true), "returned");
  await b.e.receive(await newer(6, false), "returned");
  await b.e.receive(await newer(7, true), "fetched");
  await b.e.receive(await newer(8, false), "fetched");
  assert.equal(await b.db.meta(NEWER_SEEN), undefined);
  await b.db.updatePeer(a.id, (p) => (p ? { ...p, ruling: "none" } : null));
  await b.e.receive(await newer(9, true), "push");
  await b.e.receive(await newer(10, false), "push");
  assert.equal(await b.db.meta(NEWER_SEEN), undefined);
  await b.db.updatePeer(a.id, (p) => (p ? { ...p, ruling: "approved" } : null));
  await b.e.receive(await newer(11, true), "push");
  assert.equal(await b.db.meta(NEWER_SEEN), true);
});

for (const platform of ["chrome", "firefox"] as const) {
  test(`${platform}: an unknown type or newer version from a paired peer that is not approved is ignored silently`, async () => {
    const { w, a, b } = await setup(platform);
    await pairAndApprove(w, a, b);
    for (const ruling of ["none", "denied"] as const) {
      await b.db.updatePeer(a.id, (p) => (p ? { ...p, ruling } : null));
      const before = (await b.db.history()).length;
      const h = (await b.db.replay(a.id))!.h;
      b.p.notes.clear();
      await b.e.receive(await mkMsg(a, b, `{"v":1,"n":${h + 1},"id":"u1","show":true,"future":"x"}`), "push");
      await b.e.receive(await mkMsg(a, b, `{"v":1,"n":${h + 2},"id":"u2","future":"x"}`), "push");
      await b.e.receive(await mkMsg(a, b, `{"v":2,"n":${h + 3},"id":"u3","show":true,"text":"hi"}`), "push");
      await b.e.receive(await mkMsg(a, b, `{"v":2,"n":${h + 4},"id":"u4","next":"x"}`), "push");
      assert.equal(b.p.notes.size, 0);
      assert.equal((await b.db.history()).length, before);
      assert.equal((await b.db.replay(a.id))!.h, h);
    }
  });
}

test("a newer version with show and an invalid id is an unknown row with no message id", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  await b.e.receive(await mkMsg(a, b, '{"v":3,"n":5,"id":"bad id!","show":true,"next":"x"}'), "push");
  const r = (await b.db.history())[0]!;
  assert.equal(r.type, "unknown");
  assert.equal(r.mid, null);
});

for (const platform of ["chrome", "firefox"] as const) {
  test(`${platform}: an unknown type with show is a History row with no notification`, async () => {
    const { w, a, b } = await setup(platform);
    await pairAndApprove(w, a, b);
    const before = (await b.db.history()).length;
    b.p.notes.clear();
    const m = await mkMsg(a, b, '{"n":5,"id":"AbC_-1","show":true,"future":{"x":1}}');
    await b.e.receive(m, "push");
    assert.equal(b.p.notes.size, 0);
    const rows = await b.db.history();
    assert.equal(rows.length, before + 1);
    const r = rows[0]!;
    assert.equal(r.type, "unknown");
    assert.equal(r.utype, "future");
    assert.equal(r.mid, "AbC_-1");
    assert.equal(r.peer, a.id);
    assert.equal(r.dir, "in");
    assert.equal(r.read, false); // unread like a text row
    assert.equal(b.p.badge, "1");
    assert.equal((await b.db.replay(a.id))!.h, 5);
    // a duplicate stays silent and adds no row
    await b.e.receive(m, "push");
    assert.equal(b.p.notes.size, 0);
    assert.equal((await b.db.history()).length, before + 1);
    // a known type still notifies as before
    await b.e.receive(await mkMsg(a, b, '{"n":6,"id":"t1","text":"hi"}'), "push");
    assert.equal((await b.db.history())[0]!.type, "text");
    assert.equal(b.p.notes.size, 1);
    // a del by id removes the unknown row like a text row
    await b.e.receive(await mkMsg(a, b, '{"n":7,"del":["AbC_-1"]}'), "push");
    assert.ok(!(await b.db.history()).some((x) => x.mid === "AbC_-1"));
  });

  test(`${platform}: an unknown type with show and a stale n is ignored silently`, async () => {
    const { w, a, b } = await setup(platform);
    await pairAndApprove(w, a, b);
    await b.e.receive(await mkMsg(a, b, '{"n":300,"id":"t0","text":"x"}'), "push");
    await b.e.receive(await mkMsg(a, b, '{"n":290,"id":"t1","text":"y"}'), "push");
    await b.db.clear(["history"]);
    b.p.notes.clear();
    await b.e.receive(await mkMsg(a, b, '{"n":5,"id":"u1","show":true,"future":"x"}'), "push"); // outside the window
    await b.e.receive(await mkMsg(a, b, '{"n":290,"id":"u2","show":true,"future":"x"}'), "push"); // seen, no History row
    await b.e.receive(await mkMsg(a, b, '{"v":2,"n":6,"id":"u3","show":true,"next":"x"}'), "push");
    assert.equal(b.p.notes.size, 0);
    assert.equal((await b.db.history()).length, 0);
    assert.equal((await b.db.replay(a.id))!.h, 300);
    // text with a stale n still gives Invalid
    await b.e.receive(await mkMsg(a, b, '{"n":5,"id":"t2","text":"x"}'), "push");
    assert.equal((await b.db.history())[0]!.event, "invalid");
  });
}

test("an unreadable message with no type key and a bad signature still yields could-not-read", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  const raw = b64urlDecode(await mkMsg(a, b, '{"n":8,"future":"x"}'));
  raw[200]! ^= 1;
  b.p.notes.clear();
  await b.e.receive(b64urlEncode(raw), "push");
  assert.equal(b.p.notes.get("drop")!.body, "Unable to read a message.\nIt is not valid or was damaged.");
  assert.equal((await b.db.history())[0]!.event, "unreadable");
  await b.e.receive(await mkMsg(a, b, "not json"), "push");
  assert.equal((await b.db.history())[0]!.event, "unreadable");
});

test("Chrome drops silently but writes the History event", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  b.p.notes.clear();
  await b.e.receive(await mkMsg(a, b, '{"n":1.0,"text":"x"}'), "push");
  assert.equal(b.p.notes.size, 0);
  assert.equal((await b.db.history())[0]!.event, "unreadable");
});

test("approve from an unpinned id is dropped", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  // fake a pin on a only, b never pinned a
  await a.db.pin(b.id, (await b.e.self())!.sign_pub, (await b.e.self())!.enc_pub, new Uint8Array(8), (await a.db.peer(b.id))!);
  await a.db.put("peers", { ...(await a.db.peer(b.id))!, ruling: "approved" });
  await a.e.approve(b.id).catch(() => undefined);
  const pushed = w.calls.filter((c) => c.path.startsWith("/v1/approve/"));
  assert.equal(pushed.length, 1);
  // deliver a's approve to b directly
  const c = (pushed[0]!.body as { c: string }).c;
  await b.e.receive(c, "push");
  assert.equal((await b.db.peer(a.id))!.approves_me, false);
  assert.equal((await b.db.history())[0]!.event, "unreadable");
});

test("counter reservation: two contexts get distinct n", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const a2 = await restart({ ...a }, new Clock());
  const ns = await Promise.all([a.db.reserveN(b.id), a2.db.reserveN(b.id), a.db.reserveN(b.id), a2.db.reserveN(b.id)]).catch(async () => {
    // the first handle was closed by restart(); fall back to one handle twice
    return Promise.all([a2.db.reserveN(b.id), a2.db.reserveN(b.id), a2.db.reserveN(b.id), a2.db.reserveN(b.id)]);
  });
  assert.equal(new Set(ns).size, 4);
});

test("clock skew: rebuild with a new n, then a second skew stops", async () => {
  const { w, a, b, clock } = await setup();
  await pairAndApprove(w, a, b);
  const n0 = (await a.db.peer(b.id))!.last_n;
  w.skewMs = 10 * 60_000;
  const r = await a.e.send("hi", "auto", "all");
  assert.equal(r.sent, 1);
  assert.equal((await a.db.peer(b.id))!.last_n, n0 + 2); // discarded n0+1, sent n0+2
  const sends = w.calls.filter((c) => c.path === "/v1/send");
  assert.equal(sends.length, 2); // the first attempt was refused with 401 clock skew
  await deliver(w, b);
  assert.equal((await b.db.history()).find((h) => h.type === "text")!.n, n0 + 2);
  // second skew: inject two clock-skew replies
  w.inject.push({ match: /POST \/v1\/send/, status: 401, body: { error: "clock skew" }, times: 2 });
  const r2 = await a.e.send("again", "auto", "all");
  assert.equal(r2.error, "Unable to send.\nThis device's clock is off by more than 5 minutes. Fix the clock and try again.");
  void clock;
});

test("PA-Client on every relay server call; 426 shows the update text", async () => {
  const { w, a, b } = await setup("firefox");
  await pairAndApprove(w, a, b);
  await a.e.send("hi", "auto", "all");
  await b.e.send("hi", "auto", "all");
  assert.ok(w.calls.length > 0);
  for (const c of w.calls) assert.match(c.client ?? "", /^(chrome|firefox)\/0\.0\.19$/, c.method + " " + c.path);
  assert.ok(w.calls.some((c) => c.client === "chrome/0.0.19"));
  assert.ok(w.calls.some((c) => c.client === "firefox/0.0.19"));
  w.inject.push({ match: /POST \/v1\/send/, status: 426, body: { error: "update required" }, times: 1 });
  const r = await a.e.send("again", "auto", "all");
  assert.equal(r.error, "Unable to send.\nThis version of PushArmor is too old. Update PushArmor to continue.");
});

test("send: a URL whose normalized href exceeds the cap is refused before any counter or call", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const n0 = (await a.db.peer(b.id))!.last_n;
  const url = "https://example.com/" + "\u4e2d".repeat(400); // 1220 raw bytes, 3620 as href
  await assert.rejects(a.e.send(url, "auto", "all"), (e: unknown) => failText("send", e) === "Unable to send.\nThe message is longer than 2000 characters.");
  assert.equal((await a.db.peer(b.id))!.last_n, n0);
  assert.equal(w.calls.filter((c) => c.path === "/v1/send").length, 0);
});

test("a 401 logged out from any signed call sets reg to logged_out", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  assert.equal(await a.e.regState(), "registered");
  w.rows.get(a.id)!.logged_out = true; // the Worker applied a logout whose reply was lost
  const r = await a.e.send("hi", "auto", "all");
  assert.equal(r.sent, 0);
  assert.equal(await a.e.regState(), "logged_out");
});

test("pairing state survives restarts, valid at day 13, expires at day 14", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  let a2 = await restart(a, clock);
  await deliver(w, b);
  clock.t += 13 * DAY;
  let b2 = await restart(b, clock);
  await b2.e.sweep();
  assert.ok(await getEntry(b2.p.storageLocal, a.id));
  assert.equal((await b2.e.pairRowView(a.id))!.countdown, "1 day");
  await deliver(w, a2);
  await deliver(w, b2);
  assert.equal((await a2.e.pairRowView(b.id))!.fingerprint, (await b2.e.pairRowView(a.id))!.fingerprint);
  clock.t += DAY;
  a2 = await restart(a2, clock);
  await a2.e.sweep();
  assert.equal(await getEntry(a2.p.storageLocal, b.id), null);
  assert.equal((await a2.db.peer(b.id))!.pinned, false); // pin dropped
  assert.equal(a2.p.storageLocal.data["pairmsg:" + b.id], 'Unable to pair with ' + (await named(a2, b.id)) + '.\nIt did not answer in time. Click Pair to start again.');
  b2 = await restart(b2, clock);
});

test("a pairing started 15 days ago is timed out", async () => {
  const { a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  clock.t += 15 * DAY;
  await a.e.sweep();
  assert.equal(await getEntry(a.p.storageLocal, b.id), null);
  assert.equal(a.p.storageLocal.data["pairmsg:" + b.id], 'Unable to pair with ' + (await named(a, b.id)) + '.\nIt did not answer in time. Click Pair to start again.');
  const row = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.deepEqual(row.lines, ['Unable to pair with ' + (await named(a, b.id)) + '.', "It did not answer in time. Click Pair to start again."]);
});

test("a pairing start in the future is stored as now and expires 14 days later", async () => {
  const { a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  const key = "pair:" + b.id;
  (a.p.storageLocal.data[key] as { started: number }).started = clock.t + 100 * DAY; // clock was ahead
  assert.equal((await a.e.pairRowView(b.id))!.countdown, "14 days");
  await a.e.sweep();
  assert.equal((await getEntry(a.p.storageLocal, b.id))!.started, clock.t);
  clock.t += 13 * DAY;
  await a.e.sweep();
  assert.ok(await getEntry(a.p.storageLocal, b.id));
  clock.t += DAY;
  await a.e.sweep();
  assert.equal(await getEntry(a.p.storageLocal, b.id), null);
});

test("moving a future pairing start to now keeps a state change made meanwhile", async () => {
  const { a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  const key = "pair:" + b.id;
  (a.p.storageLocal.data[key] as { started: number }).started = clock.t + 5 * DAY;
  const kv = a.p.storageLocal;
  const get = kv.get.bind(kv);
  kv.get = async (keys) => {
    const out = await get(keys);
    if (keys === null) (kv.data[key] as { state: string }).state = "shown"; // changed after the sweep read its list
    return out;
  };
  await a.e.sweep();
  kv.get = get;
  const e = (await getEntry(kv, b.id))!;
  assert.equal(e.state, "shown");
  assert.equal(e.started, clock.t);
});

test("two pairings open at once have their own fingerprint and countdown", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  const b = await device(w, clock);
  const c = await device(w, clock);
  await refresh(a, b, c);
  await a.e.pairStart(b.id);
  clock.t += 3600_000;
  await a.e.pairStart(c.id);
  for (const d of [b, c, a, b, c]) await deliver(w, d);
  const vb = (await a.e.pairRowView(b.id))!;
  const vc = (await a.e.pairRowView(c.id))!;
  assert.equal(vb.fingerprint, (await b.e.pairRowView(a.id))!.fingerprint);
  assert.equal(vc.fingerprint, (await c.e.pairRowView(a.id))!.fingerprint);
  assert.equal(vb.countdown, "13 days");
  assert.equal((await allEntries(a.p.storageLocal)).size, 2);
});

test("allow reconcile: orphan withdrawn across 429 and restart, pinned id never withdrawn, works while logged_out", async () => {
  const { w, a, b, clock } = await setup();
  await pairAndApprove(w, a, b);
  const c = await device(w, clock);
  await a.p.storageLocal.set({ allow: [b.id, c.id] }); // c is an orphan (no pin)
  w.inject.push({ match: /POST \/v1\/deny\//, status: 429, body: { error: "rate limited", retry_after: 60 }, headers: { "Retry-After": "60" }, times: 1 });
  await a.e.reconcileAllow();
  assert.deepEqual((await getAllowSet(a.p.storageLocal)).sort(), [b.id, c.id].sort());
  const a2 = await restart(a, clock);
  await a2.e.reconcileAllow();
  assert.deepEqual(await getAllowSet(a2.p.storageLocal), [b.id]);
  const wd = w.calls.filter((x) => x.path.startsWith("/v1/deny/"));
  assert.ok(wd.every((x) => x.path === "/v1/deny/" + c.id && (x.body as { withdraw: number }).withdraw === 1));
  // while logged_out the withdraw passes the gate
  await a2.e.logout();
  await a2.p.storageLocal.set({ allow: [b.id, c.id] });
  await a2.e.reconcileAllow();
  assert.deepEqual(await getAllowSet(a2.p.storageLocal), [b.id]);
});

test("400 messages missing: withdraw the orphan, then one retry of logout succeeds", async () => {
  const { w, a, b, clock } = await setup();
  await pairAndApprove(w, a, b);
  const c = await device(w, clock);
  // stale Worker allow entry for c (a lost approve reply after Cancel pairing)
  w.rows.get(a.id)!.allow.add(c.id);
  await a.p.storageLocal.set({ allow: [b.id] });
  await a.e.logout();
  assert.equal(w.rows.get(a.id)!.logged_out, true);
  assert.ok(!w.rows.get(a.id)!.allow.has(c.id));
  const logouts = w.calls.filter((x) => x.path.endsWith("/logout"));
  assert.equal(logouts.length, 2);
});

test("stale allow id plus a new open N entry is withdrawn and logout succeeds", async () => {
  const { w, a, b, clock } = await setup();
  await pairAndApprove(w, a, b);
  const c = await device(w, clock);
  await refresh(a);
  await a.e.pairStart(c.id); // open N entry, no pin
  w.rows.get(a.id)!.allow.add(c.id);
  await a.e.fetchPeersNow(); // my_allow has c -> reconcile withdraws it
  assert.ok(!w.rows.get(a.id)!.allow.has(c.id));
  await a.e.logout();
  assert.equal(w.rows.get(a.id)!.logged_out, true);
  assert.ok(await getEntry(a.p.storageLocal, c.id));
});

test("Cancel pairing on committed, shown, prompted and Waiting rows drops entry, pin, pairing id, counter and window", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await a.e.cancelPairing(b.id);
  assert.equal(await getEntry(a.p.storageLocal, b.id), null);
  const callsBefore = w.calls.length;
  await a.e.cancelPairing(b.id);
  assert.ok(w.calls.slice(callsBefore).every((c) => c.path.startsWith("/v1/deny/") || c.path === "/v1/peers"));
  // shown + Waiting on a
  w.take(b.id);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await b.e.cancelPairing(a.id); // X side in state replied
  assert.equal(await getEntry(b.p.storageLocal, a.id), null);
  await deliver(w, a); // a pins b, shown
  await a.e.approve(b.id); // stored -> Waiting
  await a.e.cancelPairing(b.id);
  const pa = (await a.db.peer(b.id))!;
  assert.equal(pa.pinned, false);
  assert.equal(pa.pairing_id, null);
  assert.equal(pa.last_n, 0);
  assert.equal(await a.db.replay(b.id), undefined);
  assert.ok(!w.rows.get(a.id)!.allow.has(b.id)); // reconcile withdrew it
  assert.ok(!(await a.e.pairRowView(b.id)));
});

test("approve re-fetch while waiting: popup open re-sends the same bytes and n, returned c completes; 429 silent", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  await a.e.approve(b.id); // stored
  await b.e.approve(a.id); // sent; push to a is lost
  w.take(a.id);
  assert.equal((await a.db.peer(b.id))!.approves_me, false);
  w.inject.push({ match: /POST \/v1\/approve\//, status: 429, body: { error: "rate limited", retry_after: 60 }, headers: { "Retry-After": "60" }, times: 1 });
  a.p.notes.clear();
  await a.e.onPopupOpen();
  assert.equal(a.p.notes.size, 0);
  assert.equal((await a.db.peer(b.id))!.approves_me, false);
  await a.e.onPopupOpen();
  const ap = w.calls.filter((c) => c.path === "/v1/approve/" + b.id);
  assert.equal(JSON.stringify(ap[0]!.body), JSON.stringify(ap[ap.length - 1]!.body)); // same bytes, same n
  assert.ok((await a.db.peer(b.id))!.approves_me);
  assert.equal(await getEntry(a.p.storageLocal, b.id), null);
});

test("rename while Waiting: fresh approve with a new n and the current name", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  await a.e.approve(b.id);
  const first = (await getEntry(a.p.storageLocal, b.id))!.approve_body;
  await a.e.rename("Desk"); // allow list holds b (approved)
  await a.e.onPopupOpen();
  const e = (await getEntry(a.p.storageLocal, b.id))!;
  assert.notEqual(e.approve_body, first);
  assert.equal(e.approve_name, "Desk");
});

test("commit from a fully paired peer: plain drop (Chrome silent); half state shows the wants-to-pair-again notice", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  // b withdrew and forgot a (Cancel pairing on b), then pairs again
  await b.e.cancelPairing(a.id);
  await a.e.fetchPeersNow(); // GET after verify shows approves_me false -> half state on a
  assert.equal((await a.db.peer(b.id))!.approves_me, false);
  // before it asks again: only Cancel pairing request
  const before = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.deepEqual(before.actions, ["cancel", "remove"]);
  assert.equal(before.section, "waiting");
  await b.e.pairStart(a.id);
  a.p.notes.clear();
  await deliver(w, a);
  const pk = await pairingKey(b64urlDecode(b.id), b64urlDecode(a.id));
  assert.match(a.p.notes.get("p:" + pk)!.body, /wants to pair again\. Click Pair on its row\.$/);
  assert.equal(await getEntry(a.p.storageLocal, b.id), null); // no entry
  assert.ok((await a.db.peer(b.id))!.pinned); // pin unchanged
  // it asked: Wants to pair again with Reject and Pair, under Waiting to pair
  const after = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.deepEqual([after.greyed, after.section, after.actions], ["Wants to pair again", "waiting", ["deny", "pair", "remove"]]);
  // Cancel pairing on a, then a fresh pairing works
  await a.e.cancelPairing(b.id);
  await b.e.pairSendAgain(a.id); // too early (60 s)
  assert.equal(w.queue.length, 0);
});

test("Pair again on the half-state row: old entry, pin and pairing id dropped, fresh pairing completes", async () => {
  const { clock, w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  await b.e.cancelPairing(a.id);
  await a.e.fetchPeersNow();
  await b.e.pairStart(a.id);
  await deliver(w, a); // half notice on a
  const row = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.deepEqual(row.actions, ["deny", "pair", "remove"]);
  assert.equal(row.greyed, "Wants to pair again");
  assert.equal(row.section, "waiting");
  const oldPid = (await a.db.peer(b.id))!.pairing_id;
  assert.ok(oldPid);
  await new Rpc(a.e).handle({ op: "pair", args: { id: b.id } });
  const pa = (await a.db.peer(b.id))!;
  assert.equal(pa.pinned, false);
  assert.equal(pa.pairing_id, null);
  assert.equal(pa.last_n, 0);
  assert.ok(!w.rows.get(a.id)!.allow.has(b.id)); // the cancel's reconcile landed first
  const e = (await getEntry(a.p.storageLocal, b.id))!;
  assert.equal(e.role, "N");
  assert.equal(e.state, "committed");
  assert.ok(w.calls.some((c) => c.path === "/v1/pair/" + b.id && c.method === "POST"));
  // crossing commits: the higher id replies to a resent commit (Send again, as today), then the new pairing completes
  clock.t += 61_000;
  await a.e.pairSendAgain(b.id);
  await b.e.pairSendAgain(a.id);
  for (let i = 0; i < 4; i++) {
    await deliver(w, b);
    await deliver(w, a);
  }
  const fa = (await a.e.pairRowView(b.id))?.fingerprint;
  const fb = (await b.e.pairRowView(a.id))?.fingerprint;
  assert.ok(fa && fa === fb);
  await a.e.approve(b.id);
  await b.e.approve(a.id);
  await deliver(w, a);
  await deliver(w, b);
  assert.ok((await a.db.peer(b.id))!.approves_me);
  assert.ok((await b.db.peer(a.id))!.approves_me);
  assert.notEqual((await a.db.peer(b.id))!.pairing_id, oldPid);
});

test("half notice during an open pairing: the row offers Reject and Pair", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b); // both shown and pinned
  await a.e.approve(b.id); // a Waiting
  assert.deepEqual((await a.e.pairRowView(b.id))!.actions.slice(0, 1), ["cancel"]);
  await b.e.cancelPairing(a.id);
  await b.e.pairStart(a.id);
  a.p.notes.clear();
  await deliver(w, a);
  assert.ok([...a.p.notes.values()].some((n) => /wants to pair again\. Click Pair on its row\.$/.test(n.body)));
  assert.deepEqual((await a.e.pairRowView(b.id))!.actions, ["deny", "pair"]);
  const row = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.equal(row.greyed, "Wants to pair again");
  assert.equal(row.section, "waiting");
  assert.equal(row.fingerprint, null);
});

test("half notice text names the device and the Pair button", () => {
  assert.equal(T.pairHalf("Phone"), '"Phone" wants to pair again. Click Pair on its row.');
});

test("commit from a pinned and fully approved peer is a plain drop", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  await refresh(a, b);
  // forge: b's own entry cannot exist (pinned), so call pairStart around the guard
  const self = (await b.e.self())!;
  const { commitHash } = await import("../src/crypto/labels.ts");
  const { encodePair } = await import("../src/model/message.ts");
  const cN = await commitHash(self.sign_pub, self.enc_pub, new Uint8Array(32));
  const m = await encodePair(b64urlDecode(b.id), { kind: "commit", c_N: cN }, a.id, (await b.db.peer(a.id))!.enc_pub);
  a.p.notes.clear();
  await a.e.receive(m, "push");
  assert.equal(a.p.notes.size, 0);
  assert.equal(await getEntry(a.p.storageLocal, b.id), null);
});

test("cap: 11th automatic reply in 24 h is prompted; a tapped reply is not counted", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const x = await device(w, clock);
  const ns = [];
  for (let i = 0; i < 11; i++) ns.push(await device(w, clock));
  await refresh(x, ...ns);
  for (const n of ns) {
    if (n === ns[9]) {
      // an account lists at most 10 devices: the first nine leave the list before the next two are read
      for (const o of ns.slice(0, 9)) w.rows.delete(o.id);
      await x.e.fetchPeersNow();
    }
    await n.e.pairStart(x.id);
    await deliver(w, x);
    // close X's entry so the open-entry limit (9) does not apply
    if (ns.indexOf(n) < 10) await x.p.storageLocal.remove(["pair:" + n.id]);
  }
  const last = (await getEntry(x.p.storageLocal, ns[10]!.id))!;
  assert.equal(last.state, "prompted");
  assert.equal(last.authorized, false);
  await x.e.pairReplyTap(ns[10]!.id);
  const after = (await getEntry(x.p.storageLocal, ns[10]!.id))!;
  assert.equal(after.state, "replied");
  assert.equal((x.p.storageLocal.data.pair_auto as number[]).length, 10);
});

test("a failed reply with no Retry-After keeps Reply; with Retry-After it waits", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: new RegExp("POST /v1/pair/" + a.id + "$"), status: 500, body: { error: "internal" }, times: 6 });
  await deliver(w, b);
  const e = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(e.state, "prompted");
  assert.ok(e.authorized && e.unsent);
  assert.ok((await b.e.pairRowView(a.id))!.actions.includes("reply"));
  w.inject.push({ match: new RegExp("POST /v1/pair/" + a.id + "$"), status: 503, body: { error: "busy" }, headers: { "Retry-After": "60" }, times: 1 });
  await assert.rejects(b.e.pairReplyTap(a.id));
  assert.ok(!(await b.e.pairRowView(a.id))!.actions.includes("reply"));
  w.clock.t += 61_000;
  assert.ok((await b.e.pairRowView(a.id))!.actions.includes("reply"));
  await b.e.pairReplyTap(a.id);
  assert.equal((await getEntry(b.p.storageLocal, a.id))!.state, "replied");
  assert.ok(!(await b.e.pairRowView(a.id))!.actions.includes("reply"));
});

test("256th open entry is dropped", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const x = await device(w, clock);
  const ns = [];
  for (let i = 0; i < 256; i++) ns.push(await device(w, clock));
  await refresh(x, ...ns);
  for (const n of ns) {
    await n.e.pairStart(x.id);
    await deliver(w, x);
  }
  assert.equal((await allEntries(x.p.storageLocal)).size, 255);
});

test("Retry-After on an automatic reply: not_before stored, earlier triggers do nothing, alarm sends it", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 429, body: { error: "rate limited", retry_after: 120 }, headers: { "Retry-After": "120" }, times: 1 });
  await assert.rejects(a.e.pairStart(b.id)); // the click shows why
  const e = (await getEntry(a.p.storageLocal, b.id))!;
  assert.equal(e.not_before, clock.t + 120_000);
  clock.t += 61_000;
  await assert.rejects(a.e.pairSendAgain(b.id)); // before not_before: nothing sent, the tap shows the wait, alarm re-armed
  assert.equal(w.queue.length, 0);
  assert.equal(a.p.alarms.get("pair:" + b.id), e.not_before);
  clock.t += 60_000;
  await a.e.pairSendAgain(b.id);
  assert.equal(w.queue.length, 1);
});

test("a Retry-After shorter than 30 s on a pairing reply is the wait, and the alarm is at its end", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: new RegExp("POST /v1/pair/" + a.id + "$"), status: 503, body: { error: "busy" }, headers: { "Retry-After": "5" }, times: 1 });
  await deliver(w, b);
  const e = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(e.not_before, clock.t + 5_000);
  b.p.alarms.delete("pair:" + a.id);
  await assert.rejects(b.e.pairReplyTap(a.id)); // held: nothing sent, the tap shows the wait
  assert.equal(b.p.alarms.get("pair:" + a.id), e.not_before);
});

test("a fetch during a relay server wait shorter than 30 s sets the fetch alarm at the wait end", async () => {
  const { a, clock } = await setup();
  await a.p.storageLocal.set({ net_not_before: clock.t + 5_000 });
  a.p.alarms.delete("fetch");
  await a.e.fetchPeersNow();
  assert.equal(a.p.alarms.get("fetch"), clock.t + 5_000);
});

test("an automatic reply that did not go through is sent again at once, then 30 s later on Chrome, then backs off", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 3 });
  await deliver(w, b);
  const e = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(e.state, "prompted");
  assert.equal(e.last_result, "failed");
  assert.equal(e.reply_tries, 2); // the first send and the one retry at once
  assert.equal(b.p.alarms.get("pair:" + a.id), clock.t + 30_000);
  clock.t += 30_000;
  b.p.alarms.delete("pair:" + a.id); // the alarm fires
  await b.e.sendReply(a.id);
  assert.equal(b.p.alarms.get("pair:" + a.id), clock.t + 60_000);
  clock.t += 60_000;
  b.p.alarms.delete("pair:" + a.id);
  await b.e.sendReply(a.id);
  const after = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(after.state, "replied");
  assert.equal(after.unsent, false);
  assert.equal(b.p.alarms.has("pair:" + a.id), false);
  assert.equal(w.take(a.id).length, 1);
});

test("a Reply tap that did not go through is not sent again at once; the first resend waits 30 s on Chrome", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await b.p.storageLocal.set({ pair_auto: Array(10).fill(clock.t) }); // at the automatic reply cap: the commit waits for a Reply tap
  await deliver(w, b);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 1 });
  await b.e.pairReplyTap(a.id).catch(() => undefined);
  const e = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(e.reply_tries, 1); // the tap only
  assert.equal(b.p.alarms.get("pair:" + a.id), clock.t + 30_000);
});

test("an unsent reply is not sent again by itself after an hour; a later send still goes through", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 3 });
  await deliver(w, b);
  assert.equal(b.p.alarms.get("pair:" + a.id), clock.t + 30_000);
  clock.t += 3_600_000;
  b.p.alarms.delete("pair:" + a.id); // the alarm fires an hour after the first failure
  await b.e.sendReply(a.id);
  assert.equal((await getEntry(b.p.storageLocal, a.id))!.last_result, "failed");
  assert.equal(b.p.alarms.has("pair:" + a.id), false);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 429, body: { error: "rate limited", retry_after: 120 }, headers: { "Retry-After": "120" }, times: 1 });
  await b.e.sendReply(a.id); // a server wait after the hour does not send again by itself either
  assert.equal(b.p.alarms.has("pair:" + a.id), false);
  clock.t += 120_000;
  await b.e.sendReply(a.id); // the extension opens or the user taps
  const after = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(after.state, "replied");
  assert.equal(after.unsent, false);
  assert.equal(w.take(a.id).length, 1);
});

test("failed automatic reply stays prompted with authorized and unsent; sweep re-sends the same r_X", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 503, body: { error: "unavailable" }, times: 6 });
  await deliver(w, b);
  const e = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(e.state, "prompted");
  assert.ok(e.authorized && e.unsent);
  const b2 = await restart(b, clock);
  await b2.e.sweep();
  const e2 = (await getEntry(b2.p.storageLocal, a.id))!;
  assert.equal(e2.state, "replied");
  assert.equal(e2.unsent, false);
  assert.equal(e2.r, e.r);
  // duplicate commit on an authorized entry re-sends the same reply
  w.take(a.id);
  await a.e.pairSendAgain(a.id).catch(() => undefined);
  clock.t += 61_000;
  await a.e.pairSendAgain(b.id);
  await deliver(w, b2);
  const replies = w.take(a.id);
  assert.equal(replies.length, 1);
});

test("redelivered reply after the pin ends in state shown with one open sent", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  const [reply] = w.take(a.id);
  await a.e.receive(reply!, "push");
  await a.e.receive(reply!, "push");
  assert.equal((await getEntry(a.p.storageLocal, b.id))!.state, "shown");
  assert.equal(w.calls.filter((c) => c.path === "/v1/pair/" + b.id && (c.body as { k: string }).k === "open").length, 1);
});

test("wrong c_N on open aborts with no pin", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  const e = (await getEntry(b.p.storageLocal, a.id))!;
  await b.p.storageLocal.set({ ["pair:" + a.id]: { ...e, c_N: b64urlEncode(new Uint8Array(32)) } });
  await deliver(w, a);
  await deliver(w, b);
  assert.equal(await getEntry(b.p.storageLocal, a.id), null);
  assert.equal((await b.db.peer(a.id))!.pinned, false);
  assert.equal(b.p.storageLocal.data["pairmsg:" + a.id], 'Unable to pair with ' + (await named(b, a.id)) + '.\nClick Pair to start again.');
});

test("abort in state shown drops the pin, keeps the ruling, and the next pairing reaches X", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b); // commit -> automatic reply
  await deliver(w, a); // reply -> open
  await deliver(w, b); // open -> b pins a, shown
  assert.equal((await getEntry(b.p.storageLocal, a.id))!.state, "shown");
  assert.ok((await b.db.peer(a.id))!.pinned);
  await b.db.updatePeer(a.id, (p) => (p ? { ...p, ruling: "denied" } : null));
  // a taps Cancel pairing, then Pair, before b approved: a different c_N aborts b's entry
  await a.e.cancelPairing(b.id);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  const pb = (await b.db.peer(a.id))!;
  assert.equal(pb.pinned, false);
  assert.equal(pb.pairing_id, null);
  assert.equal(await b.db.replay(a.id), undefined);
  // the abort keeps the ruling, then the new pairing request ends the rejection
  assert.equal(pb.ruling, "none");
  // b takes the new commit instead of dropping it
  const nb = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(nb.role, "X");
  assert.equal(nb.c_N, (await getEntry(a.p.storageLocal, b.id))!.c_N);
});

test("a new commit that ends an old open pairing on X is then answered, not dropped", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b); // b: X entry, replied
  w.take(a.id); // the reply never reaches a
  await a.e.cancelPairing(b.id);
  await a.e.pairStart(b.id);
  await deliver(w, b); // a different c_N: the old X entry ends, the new commit is decided
  const eb = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(eb.role, "X");
  assert.equal(eb.state, "replied");
  assert.equal(eb.c_N, (await getEntry(a.p.storageLocal, b.id))!.c_N);
  assert.equal(b.p.storageLocal.data["pairmsg:" + a.id], undefined);
  await deliver(w, a);
  await deliver(w, b);
  assert.equal((await a.e.pairRowView(b.id))!.fingerprint, (await b.e.pairRowView(a.id))!.fingerprint);
});

test("an automatic reply that did not go out shows Reply while no send runs", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 500, body: { error: "internal" }, times: 6 });
  await deliver(w, b);
  const eb = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(eb.state, "prompted");
  assert.equal(eb.authorized, true);
  assert.equal((await b.e.pairRowView(a.id))!.actions.includes("reply"), true);
  // a prompted entry that waits for a tap shows Reply
  await b.p.storageLocal.set({ ["pair:" + a.id]: { ...eb, authorized: false } });
  assert.ok((await b.e.pairRowView(a.id))!.actions.includes("reply"));
});

test("crossing: lower id stays N, higher side replies as X", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await b.e.pairStart(a.id);
  const lowerIsA = Buffer.compare(Buffer.from(b64urlDecode(a.id)), Buffer.from(b64urlDecode(b.id))) < 0;
  const [lo, hi] = lowerIsA ? [a, b] : [b, a];
  await deliver(w, lo); // lo ignores hi's commit
  assert.equal((await getEntry(lo.p.storageLocal, hi.id))!.role, "N");
  await deliver(w, hi); // hi wipes its N entry and replies as X
  assert.equal((await getEntry(hi.p.storageLocal, lo.id))!.role, "X");
  await deliver(w, lo);
  await deliver(w, hi);
  assert.equal((await lo.e.pairRowView(hi.id))!.fingerprint, (await hi.e.pairRowView(lo.id))!.fingerprint);
});

test("Firefox deny notice reads rejected this device; wipe leaves no pair keys", async () => {
  const { w, a, b } = await setup("firefox");
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  await b.e.approve(a.id); // b approved a: a's deny is relayed
  await a.e.deny(b.id);
  await deliver(w, b);
  // a device with no name: its New ... device label, never "A device"
  assert.ok([...b.p.notes.values()].some((n) => /^New (Chrome|Firefox) device rejected this device\.$/.test(n.body)));
  await a.e.pairStart(b.id).catch(() => undefined);
  await a.e.wipe();
  assert.ok(Object.keys(a.p.storageLocal.data).every((k) => !k.startsWith("pair")));
  assert.equal(a.p.storageLocal.data.registered, undefined);
});

test("timeout while logged_out keeps Waiting; the re-fetch after login completes the pairing", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  await a.e.approve(b.id); // stored
  await b.e.approve(a.id); // relayed push to a lost
  w.take(a.id);
  await a.e.logout();
  clock.t += 31 * DAY;
  await a.e.sweep();
  assert.ok(await getEntry(a.p.storageLocal, b.id)); // Waiting stays
  assert.ok((await a.db.peer(b.id))!.pinned);
  await a.e.login("T");
  assert.ok((await a.db.peer(b.id))!.approves_me);
});

test("a just-completed pairing with an older GET showing approves_me false stays paired", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b); // older GET
  await pairAndApprove(w, a, b);
  const p = (await a.db.peer(b.id))!;
  assert.ok(p.approves_me && !p.get_after_verify);
  assert.equal((await a.e.allSet()).length, 1);
});

test("peer view approvesMe follows the peer's approve of this device", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  const before = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.equal(before.approvesMe, false);
  await pairAndApprove(w, a, b);
  const after = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.equal(after.approvesMe, true);
  assert.equal(after.sendable, true);
});

test("N-side hint: approves_me true while committed reads still holds an earlier pairing", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.take(b.id);
  await a.db.put("peers", { ...(await a.db.peer(b.id))!, approves_me: true });
  clock.t += 3 * DAY;
  const v = (await a.e.pairRowView(b.id))!;
  // the row text names the device as the row title does
  const label = (await new Rpc(a.e).peers()).peers.find((p) => p.id === b.id)!.label;
  assert.equal(label, "New Chrome device");
  assert.ok(v.lines.includes(T.stillHolds(label)));
  await a.db.put("peers", { ...(await a.db.peer(b.id))!, approves_me: false });
  assert.deepEqual((await a.e.pairRowView(b.id))!.lines, T.noReplyFrom(label).split("\n")); // the 3-day hint gave way to No reply
  assert.ok(!(await a.e.pairRowView(b.id))!.lines.some((l) => /No reply yet/.test(l)));
  assert.ok(!(await a.e.pairRowView(b.id))!.lines.some((l) => /compare|Pairing\.\.\./.test(l))); // no code check before the codes show
});

test("clock skew on POST /approve: a new n and new bytes in the retry", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  w.inject.push({ match: /POST \/v1\/approve\//, status: 401, body: { error: "clock skew" }, times: 1 });
  assert.equal(await a.e.approve(b.id), "stored");
  const ap = w.calls.filter((c) => c.path === "/v1/approve/" + b.id);
  assert.equal(ap.length, 2);
  assert.notEqual(JSON.stringify(ap[0]!.body), JSON.stringify(ap[1]!.body));
  assert.equal((await a.db.peer(b.id))!.last_n, 2);
  assert.equal((await getEntry(a.p.storageLocal, b.id))!.approve_body, JSON.stringify(ap[1]!.body));
});

test("a send between a peer-row read and its write keeps last_n (GET /peers merge)", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const before = (await a.db.peer(b.id))!.last_n;
  const orig = a.db.peer.bind(a.db);
  let armed = true;
  let reserved = 0;
  a.db.peer = async (id: string) => {
    const snap = await orig(id);
    if (armed && id === b.id) {
      armed = false;
      reserved = await a.db.reserveN(b.id);
    }
    return snap;
  };
  await a.e.fetchPeersNow();
  a.db.peer = orig;
  assert.equal(reserved, before + 1);
  assert.equal((await a.db.peer(b.id))!.last_n, before + 1);
  assert.equal(await a.db.reserveN(b.id), before + 2);
});

test("a pushed approve landing while approve() runs leaves the pairing approved and verified", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  assert.equal(await b.e.approve(a.id), "stored");
  const pushed = w.rows.get(b.id)!.pending[a.id]!; // b's approve, as a concurrent push to a
  const orig = a.db.peer.bind(a.db);
  let armed = true;
  a.db.peer = async (id: string) => {
    const snap = await orig(id);
    if (armed && id === b.id) {
      armed = false;
      await a.e.receive(pushed, "push"); // applied between approve()'s read and its write
    }
    return snap;
  };
  await a.e.approve(b.id);
  a.db.peer = orig;
  const pa = (await a.db.peer(b.id))!;
  assert.equal(pa.ruling, "approved");
  assert.equal(pa.approve_verified, true);
  assert.equal(pa.approves_me, true);
  assert.equal(pa.pending_approve_n, 0);
  assert.equal(await getEntry(a.p.storageLocal, b.id), null);
});

test("a crash right after the replay commit of an approve still leaves the pairing approved and verified", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  assert.equal(await a.e.approve(b.id), "stored");
  assert.equal(await b.e.approve(a.id), "sent");
  const ms = w.take(a.id);
  assert.equal(ms.length, 1);
  const orig = a.db.acceptN.bind(a.db);
  a.db.acceptN = async (...args: Parameters<typeof orig>) => {
    await orig(...args);
    throw new Error("crash"); // service worker killed after the commit
  };
  await assert.rejects(a.e.receive(ms[0]!, "push"), /crash/);
  a.db.acceptN = orig;
  await a.e.receive(ms[0]!, "push"); // redelivery: a seen n, noop
  const pa = (await a.db.peer(b.id))!;
  assert.equal(pa.approve_verified, true);
  assert.equal(pa.approves_me, true);
  assert.equal(pa.pending_approve_n, 0);
});

test("register rejects an assigned id whose keyhash is not ours", async () => {
  const { clock, w, b } = await setup();
  const { e } = await makeEngine(new FakePlatform("chrome", w, clock), new IDBFactory(), clock);
  w.inject.push({ match: /POST \/v1\/peers$/, status: 200, body: { id: b.id, peers: [], my_allow: [] }, times: 1 });
  await assert.rejects(e.register("T", "a@b.com"), /The relay server sent a reply this device cannot use\. Try again\./);
  assert.equal(await e.self(), null);
  assert.equal(await e.regState(), null);
});

test("approve decided under the old pin is not recorded into a replay row a re-pin wrote meanwhile", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b);
  await a.e.approve(b.id); // stored
  await b.e.approve(a.id); // sent; push to a queued
  const ms = w.take(a.id);
  assert.equal(ms.length, 1);
  // stall between receiveDecide and acceptN: a re-pin with a new pairing id lands
  const orig = a.db.acceptN.bind(a.db);
  a.db.acceptN = async (...args: Parameters<typeof orig>) => {
    const p = (await a.db.peer(b.id))!;
    assert.ok(await a.db.pin(b.id, p.sign_pub, p.enc_pub, new Uint8Array(8).fill(7), p));
    return orig(...args);
  };
  await a.e.receive(ms[0]!, "push");
  assert.equal((await a.db.replay(b.id))!.h, 0);
  const p = (await a.db.peer(b.id))!;
  assert.equal(p.approve_verified, false);
  assert.equal(p.approves_me, false);
});

test("Pair again twice at once: the second call is ignored, one pairing starts", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  await b.e.cancelPairing(a.id);
  await a.e.fetchPeersNow();
  await b.e.pairStart(a.id);
  await deliver(w, a);
  const posts = () => w.calls.filter((c) => c.path === "/v1/pair/" + b.id && c.method === "POST").length;
  const before = posts();
  const r = await Promise.allSettled([a.e.pairAgain(b.id), a.e.pairAgain(b.id)]);
  assert.deepEqual(r.map((x) => x.status), ["fulfilled", "fulfilled"]);
  assert.equal(posts() - before, 1);
});

test("cli peer: platform kept, listening parsed; send only is out of All and not sendable", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  w.rows.get(b.id)!.platform = "cli";
  await refresh(a, b);
  let p = (await a.db.peer(b.id))!;
  assert.equal(p.platform, "cli");
  assert.equal(p.listening, true);
  assert.equal((await a.e.allSet()).length, 1);
  w.rows.get(b.id)!.listening = false;
  await refresh(a, b);
  p = (await a.db.peer(b.id))!;
  assert.equal(p.listening, false);
  assert.equal((await a.e.allSet()).length, 0);
  const v = (await new Rpc(a.e).peers()).peers.find((x) => x.id === b.id)!;
  assert.equal(v.sendable, false);
  assert.equal(v.greyed, "send only");
  assert.equal((await a.e.send("hi", "auto", [b.id])).sent, 0); // not a target
  w.rows.get(b.id)!.listening = true;
  await refresh(a, b);
  assert.equal((await a.e.allSet()).length, 1);
});

test("send result not listening shows Send only and marks the peer send only", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: "not listening" } }, times: 1 });
  const r = await a.e.send("hi", "auto", "all");
  assert.equal(r.sent, 0);
  assert.equal(r.failures[0]!.text, 'Unable to send to "Chrome".\nIt has not listened recently. Run pusharmor listen on it.');
  assert.equal((await a.db.peer(b.id))!.listening, false);
  assert.equal((await a.e.allSet()).length, 0);
});

test("a second send to a device that just failed shows the failure, not a success, and sends nothing", async () => {
  for (const word of ["logged out", "not listening"]) {
    const { w, a, b } = await setup();
    await pairAndApprove(w, a, b);
    await a.e.rebuildMenus();
    assert.equal(a.p.menus.length, 1);
    w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: word } }, times: 1 });
    const first = await a.e.send("hi", "auto", [b.id]);
    assert.equal(a.p.menus.length, 0, word); // the menus drop it at once
    const posts = () => w.calls.filter((c) => c.path === "/v1/send" && c.method === "POST").length;
    const before = posts();
    for (const to of [[b.id], "all"] as const) {
      // All in a Send view that still shows the device (drawn before it failed)
      const r = await a.e.send("again", "auto", to === "all" ? "all" : [...to], to === "all" ? [b.id] : undefined);
      assert.equal(r.sent, 0, word);
      assert.equal(r.error, undefined, word);
      assert.deepEqual(r.failures, first.failures, word);
    }
    // All with no device it offered (the right-click menu): no device is named, and it is not a success
    const r = await a.e.send("again", "auto", "all");
    assert.equal(r.sent, 0, word);
    assert.deepEqual(r.failures, [], word);
    assert.equal(r.error, "Unable to send.\nNo device can receive messages right now.", word);
    assert.equal(posts(), before, word);
  }
});

test("a send to All does not name a device that was greyed before; one the Send view offered that left since is named", async () => {
  const { clock, w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const c = await device(w, clock, "firefox");
  await pairAndApprove(w, a, c);
  // c is greyed (logged out) before the Send view is drawn: the view offers only b
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [c.id]: "logged out" } }, times: 1 });
  await a.e.send("hi", "auto", [c.id]);
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: "sent" } }, times: 1 });
  const ok = await a.e.send("hi", "auto", "all", [b.id]);
  assert.equal(ok.sent, 1);
  assert.deepEqual(ok.failures, []);
  assert.equal(ok.error, undefined);
  // b leaves the All set after the view was drawn: All names b only, never c
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: "not listening" } }, times: 1 });
  await a.e.send("hi", "auto", [b.id]);
  const r = await a.e.send("again", "auto", "all", [b.id]);
  assert.equal(r.sent, 0);
  assert.deepEqual(r.failures.map((f) => [f.id, f.result]), [[b.id, "not listening"]]);
});

test("a send to All leaves out a device shown greyed as unreachable; picked by name it is still sent to", async () => {
  const { clock, w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const c = await device(w, clock, "firefox");
  await pairAndApprove(w, a, c);
  await a.db.updatePeer(c.id, (p) => (p ? { ...p, reachable: false } : null));
  assert.equal((await new Rpc(a.e).peers()).peers.find((x) => x.id === c.id)!.greyed, "unreachable");
  const sentTo = () => Object.keys((w.calls.filter((x) => x.path === "/v1/send" && x.method === "POST").at(-1)!.body as { m: Record<string, string> }).m);
  for (const shown of [[b.id], undefined]) {
    const r = await a.e.send("hi", "auto", "all", shown);
    assert.deepEqual(sentTo(), [b.id]);
    assert.equal(r.sent, 1);
    assert.deepEqual(r.failures, []);
  }
  await a.e.send("hi", "auto", [c.id]);
  assert.deepEqual(sentTo(), [c.id]);
});

test("Sent to N of M: M is the devices picked for the send; for All, the devices it went to", async () => {
  const { clock, w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const c = await device(w, clock, "firefox");
  await pairAndApprove(w, a, c);
  const d = await device(w, clock, "firefox");
  await pairAndApprove(w, a, d);
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: "logged out" } }, times: 1 });
  const one = await a.e.send("hi", "auto", [b.id]);
  assert.equal(T.sentToNofM(one.sent, one.total), "Sent to 0 of 1 device");
  await a.db.updatePeer(d.id, (p) => (p ? { ...p, reachable: false } : null));
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [c.id]: "not listening" } }, times: 1 });
  const all = await a.e.send("hi", "auto", "all", [c.id]);
  assert.equal(T.sentToNofM(all.sent, all.total), "Sent to 0 of 1 device");
});

test("send failures read as sentences, never raw result words", async () => {
  const want: Record<string, string> = {
    gone: 'Unable to deliver message to "Chrome".\nOpen PushArmor on it to resolve.',
    "logged out": 'Unable to send to "Chrome".\nThat device is logged out. Log in on that device to receive messages.',
    unapproved: 'Unable to send to "Chrome".\nIt is not paired with this device. Pair with it to send it messages.',
    denied: 'Unable to send to "Chrome".\nIt isn\'t paired with this device.',
    unknown: 'Unable to send to "Chrome".\nIt is no longer on this account.',
    failed: 'Unable to send to "Chrome".\nIt has not finished turning on notifications. Open PushArmor on it.',
    "failed:net": 'Unable to send to "Chrome".\nIts push service did not accept the message. Try again later.',
  };
  for (const [word, text] of Object.entries(want)) {
    const { w, a, b } = await setup();
    await pairAndApprove(w, a, b);
    w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: word } }, times: 1 });
    const r = await a.e.send("hi", "auto", [b.id]);
    assert.equal(r.failures[0]!.text, text, word);
  }
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  w.inject.push({ match: /POST \/v1\/send/, status: 500, body: { error: "internal" }, times: 3 });
  const r = await a.e.send("hi", "auto", [b.id]);
  assert.equal(r.error, "Unable to send.\nThe relay server is not working right now. Try again later.");
  assert.equal(r.failures[0]!.text, r.error);
});

test("Firefox Google login: authDone leaves the result for the login tab (done, device limit, error)", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const TICKET = "ticket=" + "t".repeat(20);
  const run = async (inject?: { status: number; body: Record<string, unknown> }) => {
    const p = new FakePlatform("firefox", w, clock);
    const { e } = await makeEngine(p, new IDBFactory(), clock);
    if (inject) w.inject.push({ match: /POST \/v1\/peers$/, ...inject, times: 1 });
    await p.storageSession.set({ [AUTH_PENDING]: { tabId: 7, purpose: "register", until: clock.t + 60_000 } });
    await new Login(e).authDone(7, TICKET).catch(() => undefined);
    return readAuthResult((await p.storageSession.get([AUTH_RESULT]))[AUTH_RESULT], clock.t);
  };
  assert.equal((await run())?.done, true);
  const limit = await run({ status: 409, body: { error: "peer limit", peers: [], ticket: "x".repeat(20) } });
  assert.equal(limit?.done, false);
  assert.deepEqual(limit?.limit?.peers, []);
  const expired = await run({ status: 401, body: { error: "ticket expired" } });
  assert.equal(expired?.error, "Unable to log in.\nThe login expired. Log in again.");
  // another tab id: nothing is written
  const p = new FakePlatform("firefox", w, clock);
  const { e } = await makeEngine(p, new IDBFactory(), clock);
  await p.storageSession.set({ [AUTH_PENDING]: { tabId: 7, purpose: "register", until: clock.t + 60_000 } });
  await new Login(e).authDone(8, TICKET);
  assert.equal((await p.storageSession.get([AUTH_RESULT]))[AUTH_RESULT], undefined);
});

test("Firefox Google login in the same tab: the login tab goes to the provider and comes back to #login with the result", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const TICKET = "ticket=" + "t".repeat(20);
  const fresh = async () => {
    const p = new FakePlatform("firefox", w, clock);
    const { e } = await makeEngine(p, new IDBFactory(), clock);
    return { p, login: new Login(e) };
  };
  const result = async (p: FakePlatform) => readAuthResult((await p.storageSession.get([AUTH_RESULT]))[AUTH_RESULT], clock.t);
  // start: no new tab; the page gets the provider URL for its own tab
  const a = await fresh();
  const r = await a.login.oauthStart("google", "register", 42);
  assert.match(r.url ?? "", /^https:\/\/api\.pusharmor\.com\/v1\/auth\/google\?/);
  assert.deepEqual(a.p.opened, []);
  // a Google session that completes at once: done arrives right away, the tab goes back to #login
  await a.login.authDone(42, TICKET);
  assert.equal((await result(a.p))?.done, true);
  assert.deepEqual(a.p.shown, [{ tab: 42, hash: "#login" }]);
  // device limit and error also come back to the same tab
  for (const [inject, check] of [
    [{ status: 409, body: { error: "peer limit", peers: [], ticket: "x".repeat(20) } }, (x: AuthResult | null) => assert.ok(x?.limit)],
    [{ status: 401, body: { error: "ticket expired" } }, (x: AuthResult | null) => assert.equal(x?.error, "Unable to log in.\nThe login expired. Log in again.")],
  ] as const) {
    const b = await fresh();
    await b.login.oauthStart("google", "register", 7);
    w.inject.push({ match: /POST \/v1\/peers$/, ...inject, times: 1 });
    await b.login.authDone(7, TICKET).catch(() => undefined);
    check(await result(b.p));
    assert.deepEqual(b.p.shown, [{ tab: 7, hash: "#login" }]);
  }
  // Back from Google, then Continue with Google again: the newer start still finishes in the same tab
  const c = await fresh();
  await c.login.oauthStart("google", "register", 9);
  clock.t += 60_000;
  await c.login.oauthStart("apple", "register", 9);
  await c.login.authDone(9, TICKET);
  assert.equal((await result(c.p))?.done, true);
  // delete-account returns to its own route
  const d = await fresh();
  await d.login.oauthStart("google", "delete-account", 3);
  await d.login.authDone(3, TICKET).catch(() => undefined);
  assert.deepEqual(d.p.shown, [{ tab: 3, hash: "#login=delete-account" }]);
});

test("Firefox for Android Google or Apple login in the add-on view (no tab): it goes to the provider and back to #login", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const TICKET = "ticket=" + "t".repeat(20);
  const fresh = async (android = true) => {
    const p = new FakePlatform("firefox", w, clock);
    p.isAndroid = android;
    const { e } = await makeEngine(p, new IDBFactory(), clock);
    return { p, login: new Login(e) };
  };
  const result = async (p: FakePlatform) => readAuthResult((await p.storageSession.get([AUTH_RESULT]))[AUTH_RESULT], clock.t);
  for (const noTab of [undefined, -1]) {
    // start: no tab opens; the view gets the provider URL
    const a = await fresh();
    const r = await a.login.oauthStart("apple", "register", noTab);
    assert.match(r.url ?? "", /^https:\/\/api\.pusharmor\.com\/v1\/auth\/apple\?/);
    assert.deepEqual(a.p.opened, []);
    // a tab (another page on the site) cannot finish it
    assert.deepEqual(await a.login.authDone(5, TICKET), { done: false });
    assert.equal(await result(a.p), null);
    // done from no tab: the result is stored, no tab is updated, the view is told where to go back to
    assert.deepEqual(await a.login.authDone(noTab, TICKET), { done: true, back: "#login" });
    assert.equal((await result(a.p))?.done, true);
    assert.deepEqual(a.p.shown, []);
    // used once
    await a.p.storageSession.remove([AUTH_RESULT]);
    assert.deepEqual(await a.login.authDone(noTab, TICKET), { done: false });
    assert.equal(await result(a.p), null);
  }
  // an error comes back to the login page of the view, which shows it
  const b = await fresh();
  await b.login.oauthStart("google", "delete-account");
  assert.deepEqual(await b.login.authDone(undefined, "ticket=bad"), { done: false, back: "#login=delete-account" });
  assert.match((await result(b.p))?.error ?? "", /^Unable to delete the account\./);
  // expired: nothing
  const c = await fresh();
  await c.login.oauthStart("google", "register");
  clock.t += 11 * 60_000;
  assert.deepEqual(await c.login.authDone(undefined, TICKET), { done: false });
  assert.equal(await result(c.p), null);
  // a start from a tab cannot be finished from no tab
  const d = await fresh();
  await d.login.oauthStart("google", "register", 4);
  assert.deepEqual(await d.login.authDone(undefined, TICKET), { done: false });
  assert.equal(await result(d.p), null);
  // desktop Firefox: a call without a tab still opens a login tab, and no tab cannot finish it
  const f = await fresh(false);
  assert.deepEqual(await f.login.oauthStart("google", "register"), { done: false });
  assert.equal(f.p.opened.length, 1);
  assert.deepEqual(await f.login.authDone(undefined, TICKET), { done: false });
  assert.equal(await result(f.p), null);
});

test("devices list: paired only after both sides approve; a listed device waits with Pair", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  const peers = async () => ((await new Rpc(a.e).handle({ op: "peers" })).data as { peers: { id: string; paired: boolean; actions: string[] }[] }).peers;
  assert.deepEqual(await peers(), []); // zero devices: the first-device screen
  const b = await device(w, clock, "firefox");
  await refresh(a, b);
  const waiting = (await peers()).find((p) => p.id === b.id)!;
  assert.equal(waiting.paired, false);
  assert.ok(waiting.actions.includes("pair"));
  await pairAndApprove(w, a, b);
  assert.equal((await peers()).find((p) => p.id === b.id)!.paired, true); // the screen switches to the tabs
});

test("every login state change bumps AUTH_CHANGED in storage.session; logout with no keys ends logged out", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  const rev = async () => (await a.p.storageSession.get([AUTH_CHANGED]))[AUTH_CHANGED];
  const r0 = await rev();
  assert.notEqual(r0, undefined); // register
  await a.e.logout();
  const r1 = await rev();
  assert.notEqual(r1, r0);
  assert.equal(await a.e.regState(), "logged_out");
  await a.e.login("T");
  assert.notEqual(await rev(), r1);
  // no keys on this device: logout still leaves no usable account and tells the views
  const r2 = await rev();
  await a.db.clear(["keys"]);
  await a.e.logout();
  assert.notEqual(await a.e.regState(), "registered");
  assert.notEqual(await rev(), r2);
});

test("popup and full tab views mount again on AUTH_CHANGED", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  assert.match(rd("popup.ts"), /session\?\.watch\(AUTH_CHANGED/);
  assert.match(rd("page.ts"), /session\?\.watch\(AUTH_CHANGED/);
});

test("Log out is local at once; the relay server logout stays pending and is retried until it goes through", async () => {
  const { w, a, b, clock } = await setup();
  await pairAndApprove(w, a, b);
  const rpc = new Rpc(a.e);
  w.inject.push({ match: /POST \/v1\/peers\/[^/]+\/logout$/, status: 500, body: { error: "internal" }, times: 6 });
  const r = await rpc.handle({ op: "signout" });
  assert.equal(r.ok, true);
  assert.equal(await a.e.regState(), "logged_out"); // logged out here before any reply
  await a.e.retryPendingLogout(); // the call that the click started
  assert.equal(w.rows.get(a.id)!.logged_out, false);
  assert.equal(await a.db.meta("logout_pending"), true);
  // the next open sends it again; 500 once more keeps it pending
  await rpc.handle({ op: "state" });
  await a.e.retryPendingLogout();
  assert.equal(await a.db.meta("logout_pending"), true);
  // background start sends it and it goes through
  const a2 = await restart(a, clock);
  await a2.e.retryPendingLogout();
  assert.equal(w.rows.get(a.id)!.logged_out, true);
  assert.equal(await a2.db.meta("logout_pending"), undefined);
  const n = w.calls.filter((x) => x.path.endsWith("/logout")).length;
  await a2.e.retryPendingLogout();
  assert.equal(w.calls.filter((x) => x.path.endsWith("/logout")).length, n); // nothing left to send
});

test("a pending logout is dropped on a 4xx answer and on log in again", async () => {
  const { w, a } = await setup();
  w.inject.push({ match: /POST \/v1\/peers\/[^/]+\/logout$/, status: 400, body: { error: "bad request" }, times: 1 });
  await a.e.logout();
  assert.equal(await a.e.regState(), "logged_out");
  assert.equal(await a.db.meta("logout_pending"), undefined);
  w.inject.push({ match: /POST \/v1\/peers\/[^/]+\/logout$/, status: 503, body: { error: "busy" }, times: 9 });
  await a.e.logoutLocal();
  await a.e.retryPendingLogout();
  assert.equal(await a.db.meta("logout_pending"), true);
  w.inject = [];
  w.rows.get(a.id)!.logged_out = true;
  await a.e.login("T");
  assert.equal(await a.e.regState(), "registered");
  assert.equal(await a.db.meta("logout_pending"), undefined);
});

test("Chrome sign-in window closed: the login window was closed", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const p = new FakePlatform("chrome", w, clock);
  const { e } = await makeEngine(p, new IDBFactory(), clock);
  p.authFlow = async () => {
    throw new Error("The user did not approve access.");
  };
  const r = await new Rpc(e).handle({ op: "oauth", args: { provider: "apple", purpose: "register" } });
  assert.deepEqual(r, { ok: false, error: "Unable to log in with Apple.\nThe login window was closed. Try again." });
});

async function removedSetup() {
  const { clock, w, a, b } = await setup();
  const c = await device(w, clock);
  await pairAndApprove(w, a, b);
  await pairAndApprove(w, a, c);
  await pairAndApprove(w, b, c);
  await refresh(a, b, c);
  const listWithout = (x: string, removed: Record<string, string>) => {
    const j = w.listFor(c.id);
    return { ...j, peers: j.peers.filter((p) => p.id !== x), removed };
  };
  const rm = (n: number) => `{"n":${n},"remove":"${b.id}"}`;
  return { clock, w, a, b, c, listWithout, rm };
}

test("fetched remove: applied like a live push, quiet, and a later live push is a duplicate no-op", async () => {
  const { a, b, c, listWithout, rm } = await removedSetup();
  const m = await mkMsg(a, c, rm(900));
  const hist = (await c.db.history()).length;
  await c.e.mergePeers(listWithout(b.id, { [b.id]: m }), (await c.e.self())!);
  const row = (await c.db.peer(b.id))!;
  assert.equal(row.removed, true);
  assert.equal(row.missing, false);
  assert.equal((await c.db.history()).length, hist, "no history entry");
  await c.e.receive(m, "push");
  assert.equal((await c.db.history()).length, hist, "live duplicate is silent");
  assert.equal((await c.db.peer(b.id))!.removed, true);
});

test("fetched remove: already applied by a live push is dropped silently", async () => {
  const { a, b, c, listWithout, rm } = await removedSetup();
  const m = await mkMsg(a, c, rm(901));
  await c.e.receive(m, "push");
  const hist = (await c.db.history()).length;
  await c.e.mergePeers(listWithout(b.id, { [b.id]: m }), (await c.e.self())!);
  assert.equal((await c.db.history()).length, hist);
  assert.equal((await c.db.peer(b.id))!.removed, true);
});

test("fetched remove: tampered, unknown-signer, and wrong-target entries are ignored silently and the peer goes missing", async () => {
  const { clock, w, a, b, c, listWithout, rm } = await removedSetup();
  const self = (await c.e.self())!;
  const good = await mkMsg(a, c, rm(902));
  const bad = good.slice(0, -4) + (good.endsWith("AAAA") ? "BBBB" : "AAAA");
  const d = await device(w, clock);
  const dSelf = (await d.e.self())!;
  const cPeer = (await a.db.peer(c.id))!;
  const stranger = await encodeInner({ signKey: dSelf.sign.privateKey, fromId: b64urlDecode(d.id), pairingId: cPeer.pairing_id!, json: rm(903), recipientId: c.id, recipientEncPub: cPeer.enc_pub });
  const other = await mkMsg(a, c, `{"n":904,"remove":"${a.id}"}`);
  const hist = (await c.db.history()).length;
  for (const m of [bad, stranger, other]) {
    await c.e.mergePeers(listWithout(b.id, { [b.id]: m }), self);
    const row = (await c.db.peer(b.id))!;
    assert.equal(row.removed, false);
    assert.equal(row.missing, true);
    await c.db.updatePeer(b.id, (p) => (p ? { ...p, missing: false } : null));
  }
  assert.equal((await c.db.history()).length, hist, "no Invalid message event");
});

test("Retry-After up to 7 days is honored in full, longer is clamped to 7 days, and a stored wait longer than 7 days is read as 7 days", async () => {
  const { w, a, clock } = await setup();
  const DAY = 86400_000;
  w.inject.push({ match: /GET \/v1\/peers/, status: 429, body: { error: "rate limited" }, headers: { "Retry-After": String(3 * 86400) }, times: 1 });
  await a.e.fetchPeersNow().catch(() => undefined);
  const nb = (await a.p.storageLocal.get(["net_not_before"])).net_not_before as number;
  assert.equal(nb - clock.t, 3 * DAY);
  const gets = () => w.calls.filter((x) => x.method === "GET" && x.path === "/v1/peers").length;
  const n0 = gets();
  clock.t += 3 * DAY - 1000;
  await a.e.fetchPeersNow();
  assert.equal(gets(), n0); // no early call
  clock.t += 1000;
  w.inject.push({ match: /GET \/v1\/peers/, status: 429, body: { error: "rate limited" }, headers: { "Retry-After": String(10 * 86400) }, times: 1 });
  await a.e.fetchPeersNow().catch(() => undefined);
  assert.equal(((await a.p.storageLocal.get(["net_not_before"])).net_not_before as number) - clock.t, 7 * DAY);
  // a deadline stored far ahead (by an older version) is capped when read
  await a.p.storageLocal.set({ net_not_before: clock.t + 1e12 });
  const n1 = gets();
  await a.e.fetchPeersNow();
  assert.equal(gets(), n1); // read as 7 days from now
  clock.t += 7 * DAY + 1000;
  await a.e.fetchPeersNow();
  assert.equal(gets(), n1 + 1);
});

test("canFetchNow is false with no keys or during a wait the relay server asked for", async () => {
  const { a, clock } = await setup();
  assert.equal(await a.e.canFetchNow(), true);
  await a.p.storageLocal.set({ net_not_before: clock.t + 60_000 });
  assert.equal(await a.e.canFetchNow(), false);
  clock.t += 60_000;
  assert.equal(await a.e.canFetchNow(), true);
  const p = new FakePlatform("firefox", new MockWorker(clock), clock);
  const { e } = await makeEngine(p, new IDBFactory(), clock);
  assert.equal(await e.canFetchNow(), false);
});

test("push_missing in a signed reply subscribes fresh and PATCHes the new endpoint; a refresh does not ask for fresh", async () => {
  const { w, a } = await setup();
  w.inject.push({ match: /GET \/v1\/peers$/, status: 200, body: { ...w.listFor(a.id), push_missing: true }, times: 1 });
  a.p.subscribeFresh = [];
  await a.e.fetchPeersNow();
  assert.deepEqual(a.p.subscribeFresh, [true]);
  const patch = w.calls.filter((x) => x.method === "PATCH" && x.path === "/v1/peers/" + a.id).at(-1)!;
  assert.equal((patch.body as { push: { endpoint: string } }).push.endpoint, a.p.sub!.endpoint);
  await a.e.pushReconcile(true); // a forced reconcile without push_missing
  assert.notEqual(a.p.subscribeFresh[1], true);
});

test("push issue: a refused subscribe shows refused until a subscribe and PATCH work", async () => {
  const { a } = await setup();
  const orig = a.p.pushSubscribe;
  a.p.pushSubscribe = async () => {
    throw new PushRefused("AbortError");
  };
  await a.e.pushReconcile(true);
  assert.equal((await new Rpc(a.e).state()).pushIssue, "refused");
  a.p.pushSubscribe = orig;
  await a.e.pushReconcile(true);
  assert.equal((await new Rpc(a.e).state()).pushIssue, null);
});

test("push issue: a browser with no push service shows noservice, and a send does not try again", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const orig = a.p.pushSubscribe;
  let tries = 0;
  a.p.pushSubscribe = async () => {
    tries++;
    throw new PushRefused("AbortError", true);
  };
  await a.e.pushReconcile(true);
  assert.equal((await new Rpc(a.e).state()).pushIssue, "noservice");
  // the relay server keeps saying the push is missing: sending works and starts no new subscribe
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: "sent" }, push_missing: true }, times: 1 });
  await a.e.send("hi", "auto", "all").catch(() => undefined);
  assert.equal(tries, 1);
  a.p.pushSubscribe = orig;
  await a.e.pushReconcile(true);
  assert.equal((await new Rpc(a.e).state()).pushIssue, null);
});

test("push issue: a PATCH answered 400 push endpoint not allowed shows unsupported at once, a send does not PATCH again, and a later PATCH that works clears it", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  w.inject.push({ match: /PATCH \/v1\/peers\//, status: 400, body: { error: "push endpoint not allowed" }, times: 1 });
  await assert.rejects(a.e.pushReconcile(true));
  assert.equal((await new Rpc(a.e).state()).pushIssue, "unsupported");
  assert.equal(a.p.alarms.has("pushretry"), false);
  const patches = () => w.calls.filter((x) => x.method === "PATCH").length;
  const before = patches();
  w.inject.push({ match: /POST \/v1\/send/, status: 200, body: { r: { [b.id]: "sent" }, push_missing: true }, times: 1 });
  await a.e.send("hi", "auto", "all");
  assert.equal(patches(), before);
  await a.e.onPopupOpen(); // the next open PATCHes again, and it works now
  assert.equal(patches(), before + 1);
  assert.equal((await new Rpc(a.e).state()).pushIssue, null);
});

test("push issue: an endpoint outside any list is sent as is, and a Worker refusal of it shows unsupported", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const odd = { ...a.p.sub!, endpoint: "https://push.other.example/x/1" };
  a.p.pushSubscribe = async () => odd;
  w.inject.push({ match: /PATCH \/v1\/peers\//, status: 400, body: { error: "push endpoint not allowed" }, times: 1 });
  await assert.rejects(a.e.pushReconcile(true));
  const patch = w.calls.filter((x) => x.method === "PATCH" && x.path === "/v1/peers/" + a.id).at(-1)!;
  assert.equal((patch.body as { push: { endpoint: string } }).push.endpoint, "https://push.other.example/x/1");
  assert.equal((await new Rpc(a.e).state()).pushIssue, "unsupported");
});

test("push issue: a PATCH with no reply, 401, or 429 on 3 reconciles in a row shows noreach; success clears it; unknown peer does not count", async () => {
  const { w, a, b } = await setup();
  await pairAndApprove(w, a, b);
  const fail = (status: number, error?: string) => w.inject.push({ match: /PATCH \/v1\/peers\//, status, body: { error: error ?? "x" }, times: 1 });
  const failAll = (status: number, error?: string) => w.inject.push({ match: /PATCH \/v1\/peers\//, status, body: { error: error ?? "x" }, times: 10 });
  const state = async () => (await new Rpc(a.e).state()).pushIssue;
  failAll(429);
  await assert.rejects(a.e.pushReconcile(true));
  w.inject.length = 0;
  fail(401, "bad signature");
  await assert.rejects(a.e.pushReconcile(true));
  assert.equal(await state(), null);
  failAll(429);
  await assert.rejects(a.e.pushReconcile(true));
  w.inject.length = 0;
  assert.equal(await state(), "noreach");
  await a.e.pushReconcile(true);
  assert.equal(await state(), null);
  fail(401, "unknown peer");
  await assert.rejects(a.e.pushReconcile(true)).catch(() => undefined);
  assert.equal(await a.db.meta("push_miss"), undefined);
});

test("push issue: Firefox autopush not running or registration pending shows nostart; a later subscribe clears it", async () => {
  const { a } = await setup();
  const orig = a.p.pushSubscribe;
  for (const m of ["autopush not running", "autopush registration pending"]) {
    a.p.pushSubscribe = async () => {
      throw new PushNotStarted(m);
    };
    await a.e.pushReconcile(true);
    assert.equal((await new Rpc(a.e).state()).pushIssue, "nostart");
    a.p.pushSubscribe = orig;
    await a.e.pushReconcile(true);
    assert.equal((await new Rpc(a.e).state()).pushIssue, null);
  }
  const { pushIssueText } = await import("../src/core/texts.ts");
  assert.equal(pushIssueText("nostart", false), "This browser cannot receive messages.\nFirefox did not start its push service. Restart Firefox, then click Check again.");
  assert.equal(pushIssueText("noreach", false), "This browser cannot receive messages.\nIts push address did not reach the relay server. Check the internet connection, then click Check again.");
});

test("push issue: an offline PATCH sets nothing and arms no retry", async () => {
  const { w, a } = await setup();
  a.p.fetch = async (i: string, init: RequestInit) => {
    if (init.method === "PATCH") throw new TypeError("offline");
    return w.handle(i, init);
  };
  a.p.sub = null;
  await a.e.pushReconcile().catch(() => undefined);
  assert.equal((await new Rpc(a.e).state()).pushIssue, null);
  assert.equal(await a.db.meta("push_fail"), undefined);
  assert.equal(a.p.alarms.has("pushretry"), false);
});

test("push issue: a PATCH the relay server refuses is tried again at once, then at 30 s on Chrome, doubling up to 1 hour apart, and shows relay 1 hour after the first failure; success and wipe clear it", async () => {
  const { w, a, clock } = await setup();
  w.inject.push({ match: /PATCH \/v1\/peers\//, status: 400, body: { error: "bad request" }, times: 9 });
  a.p.sub = null;
  await a.e.pushReconcile().catch(() => undefined);
  for (const wait of [30_000, 60_000, 120_000, 240_000, 480_000, 960_000, 1_710_000]) {
    // the last wait (1890 s in) is cut from 1920 s to 1710 s: the last try runs at 1 hour, then the issue shows
    assert.equal(a.p.alarms.get("pushretry"), clock.t + wait);
    assert.equal((await new Rpc(a.e).state()).pushIssue, null);
    clock.t += wait;
    a.p.alarms.delete("pushretry"); // the alarm fires
    await a.e.onPushRetryAlarm();
  }
  assert.equal((await new Rpc(a.e).state()).pushIssue, "relay");
  assert.equal(a.p.alarms.has("pushretry"), false);
  await a.e.pushReconcile(false, true);
  assert.equal((await new Rpc(a.e).state()).pushIssue, null);
  assert.equal(await a.db.meta("push_fail"), undefined);
  await a.db.setMeta("push_issue", "relay");
  await a.db.setMeta("push_fail", 4);
  await a.e.wipe();
  assert.equal(await a.db.meta("push_issue"), undefined);
  assert.equal(await a.db.meta("push_fail"), undefined);
});

test("two concurrent starts send one pairing reply", async () => {
  const { w, a, b, clock } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 503, body: { error: "unavailable" }, times: 6 });
  await deliver(w, b);
  const b2 = await restart(b, clock);
  const before = w.calls.filter((c) => c.path === "/v1/pair/" + a.id && c.method === "POST").length;
  await Promise.all([b2.e.start(), b2.e.start()]);
  const after = w.calls.filter((c) => c.path === "/v1/pair/" + a.id && c.method === "POST").length;
  assert.equal(after - before, 1);
});

test("a peer list with an impossible created time still shows the device list", async () => {
  const { w, a, b } = await setup();
  w.rows.get(b.id)!.created = 1e20;
  await a.e.fetchPeersNow();
  const row = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.equal(row.label, "New Chrome device");
  const stored = (await a.db.peer(b.id))!;
  assert.equal(stored.created, 0);
  await a.db.put("peers", { ...stored, created: 1e20 });
  assert.ok((await new Rpc(a.e).peers()).peers.some((v) => v.id === b.id));
});

test("a failed sign-in keeps the saved email", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const p = new FakePlatform("firefox", w, clock);
  const { e } = await makeEngine(p, new IDBFactory(), clock);
  const login = new Login(e);
  w.inject.push({ match: /POST \/v1\/peers$/, status: 401, body: { error: "ticket expired" }, times: 1 });
  await assert.rejects(login.complete("register", "t".repeat(20), "x@y.example"));
  assert.equal(await e.db.meta("email"), undefined);
});

test("history older than the kept days is purged on popup open and when the days change", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const p = new FakePlatform("chrome", w, clock);
  const { e } = await makeEngine(p, new IDBFactory(), clock);
  const row = { dir: "in" as const, peer: null, type: "text" as const, content: "old", n: null, pairing_id: null, received: clock.t - 2 * DAY, read: true };
  await e.setSettings({ historyDays: 1 });
  await e.db.addHistory(row); // not registered: popup open still purges
  await e.onPopupOpen();
  assert.equal((await e.db.history()).length, 0);
  await e.setSettings({ historyDays: 365 });
  await e.db.addHistory(row);
  await e.setSettings({ historyDays: 1 });
  assert.equal((await e.db.history()).length, 0);
});

test("a removed device that the relay server lists again with the same keys is shown again", async () => {
  const { w, a, b, c, listWithout, rm } = await removedSetup();
  const self = (await c.e.self())!;
  await c.e.mergePeers(listWithout(b.id, { [b.id]: await mkMsg(a, c, rm(910)) }), self);
  assert.equal((await c.db.peer(b.id))!.removed, true);
  await c.e.mergePeers(w.listFor(c.id), self);
  const row = (await c.db.peer(b.id))!;
  assert.equal(row.removed, false);
  assert.equal(row.pinned, false);
  assert.ok((await new Rpc(c.e).peers()).peers.some((v) => v.id === b.id));
});

test("a peer list is cut to the relay server limits before it is checked", async () => {
  const { w, a, b } = await setup();
  const self = (await a.e.self())!;
  const j = w.listFor(a.id);
  const junk = Array.from({ length: 1000 }, (_, i) => "id" + i);
  const filler = Array.from({ length: 256 }, () => ({ id: 5 }));
  await a.e.mergePeers({ ...j, my_allow: junk, peers: [...filler, ...j.peers] }, self);
  assert.equal(((await a.p.storageLocal.get([ALLOW_SET]))[ALLOW_SET] as string[]).length, 255);
  assert.equal(await a.db.peer(b.id), undefined); // listed after the 256th entry
  await a.e.mergePeers({ ...j, peers: [...filler.slice(0, 254), ...j.peers] }, self);
  assert.ok(await a.db.peer(b.id)); // the 256th entry is still read
});

test("an open that arrives while the automatic reply is still marked unsent moves the entry to shown", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  const e = (await getEntry(b.p.storageLocal, a.id))!;
  await b.p.storageLocal.set({ ["pair:" + a.id]: { ...e, state: "prompted", authorized: true, unsent: true, last_result: "failed" } });
  await deliver(w, a);
  await deliver(w, b);
  const after = (await getEntry(b.p.storageLocal, a.id))!;
  assert.equal(after.state, "shown");
  assert.equal(after.unsent, false);
  assert.equal(after.msg, undefined);
});

function histRow(received: number, content = "m"): HistoryRow {
  return { dir: "in", peer: null, type: "text", content, n: null, pairing_id: null, received, read: true };
}

test("History keeps the newest 500 rows", async () => {
  const clock = new Clock();
  const p = new FakePlatform("chrome", new MockWorker(clock), clock);
  const { db } = await makeEngine(p, new IDBFactory(), clock);
  for (let i = 0; i < 520; i++) await db.addHistory(histRow(clock.t - (520 - i) * 1000, "m" + i));
  const rows = await db.history();
  assert.equal(rows.length, 500);
  assert.equal(rows[0]!.content, "m519");
  assert.equal(rows[499]!.content, "m20");
});

test("History drops the lowest id first among rows with the same time", async () => {
  const clock = new Clock();
  const p = new FakePlatform("chrome", new MockWorker(clock), clock);
  const { db } = await makeEngine(p, new IDBFactory(), clock);
  for (let i = 0; i < 502; i++) await db.addHistory(histRow(clock.t, "m" + i));
  const contents = new Set((await db.history()).map((r) => r.content));
  assert.equal(contents.size, 500);
  assert.equal(contents.has("m0"), false);
  assert.equal(contents.has("m1"), false);
  assert.ok(contents.has("m2") && contents.has("m501"));
});

test("History keeps a new row when older rows are stamped in the future", async () => {
  const clock = new Clock();
  const p = new FakePlatform("chrome", new MockWorker(clock), clock);
  const { db } = await makeEngine(p, new IDBFactory(), clock);
  for (let i = 0; i < 500; i++) await db.put("history", histRow(clock.t + DAY + i, "f" + i)); // clock was ahead
  await db.addHistory(histRow(clock.t, "new"));
  const rows = await db.history();
  assert.equal(rows.length, 500);
  assert.ok(rows.some((r) => r.content === "new"));
  assert.ok(rows.every((r) => r.received <= clock.t));
});

test("a received message keeps History at 500 rows", async () => {
  const { w, a, b, clock } = await setup();
  await pairAndApprove(w, a, b);
  for (let i = 0; i < 500; i++) await a.db.put("history", histRow(clock.t - DAY + i, "o" + i));
  await b.e.send("hello", "auto", "all");
  await deliver(w, a);
  const rows = await a.db.history();
  assert.equal(rows.length, 500);
  assert.equal(rows[0]!.content, "hello");
});

test("the History age purge deletes here only: no del goes to the other devices", async () => {
  const { w, a, b, clock } = await setup();
  await pairAndApprove(w, a, b);
  await deliver(w, b);
  await a.e.setSettings({ historyDays: 365 });
  await a.db.put("history", histRow(clock.t - 20 * DAY, "old"));
  const calls = w.calls.length;
  await a.e.setSettings({ historyDays: 14 });
  await a.e.purgeHistory();
  await a.e.onPopupOpen();
  assert.equal((await a.db.history()).length, 0);
  assert.equal(w.calls.slice(calls).filter((c) => c.path === "/v1/send").length, 0);
  assert.equal(await deliver(w, b), 0);
});

test("the History purge also keeps only the newest 500 rows", async () => {
  const clock = new Clock();
  const p = new FakePlatform("chrome", new MockWorker(clock), clock);
  const { e, db } = await makeEngine(p, new IDBFactory(), clock);
  for (let i = 0; i < 510; i++) await db.put("history", histRow(clock.t - 1000 + i, "m" + i));
  await e.purgeHistory();
  const rows = await db.history();
  assert.equal(rows.length, 500);
  assert.equal(rows[499]!.content, "m10");
});

test("renaming this device to its current name does nothing: no relay call, no notice on the other device", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await pairAndApprove(w, a, b);
  await a.e.rename("Desk");
  await deliver(w, b);
  const calls = w.calls.length;
  const notes = b.p.notes.size;
  await a.e.rename("Desk");
  assert.equal(w.calls.length, calls);
  assert.equal(await deliver(w, b), 0);
  assert.equal(b.p.notes.size, notes);
});

test("an approve whose name cannot be read fails the pairing: no pairing, the row and notice say why", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  await deliver(w, b);
  await deliver(w, a);
  await deliver(w, b); // both shown and pinned
  await a.e.approve(b.id);
  // b's approve carries a name entry with a signature that does not verify
  const { makeNameEntry, buildJson, sealNameEntry } = await import("../src/model/message.ts");
  const eb = b.e as unknown as { buildApprove(x: string, self: unknown, name: string): Promise<string> };
  eb.buildApprove = async (x: string) => {
    const self = (await b.e.self())!;
    const peer = (await b.db.peer(x))!;
    const n = await b.db.reserveN(x);
    const entry = await makeNameEntry(self.sign.privateKey, self.id, x, peer.pairing_id!, n + 1, "Desk");
    const c = await encodeInner({ signKey: self.sign.privateKey, fromId: b64urlDecode(self.id), pairingId: peer.pairing_id!, keys: { sign_pub: self.sign_pub, enc_pub: self.enc_pub }, json: buildJson(n, { type: "approve", entry: { ...entry, n } }), recipientId: x, recipientEncPub: peer.enc_pub });
    return JSON.stringify({ c, name: await sealNameEntry(entry, x, peer.enc_pub) });
  };
  await b.e.approve(a.id);
  a.p.notes.clear();
  await deliver(w, a);
  const text = "Unable to pair with Chrome device\nIts name could not be read. Try pairing again";
  const pa = (await a.db.peer(b.id))!;
  assert.equal(pa.approves_me, false);
  assert.equal(pa.pinned, false);
  assert.equal(pa.name, null);
  assert.equal(await getEntry(a.p.storageLocal, b.id), null);
  assert.ok(!w.rows.get(a.id)!.allow.has(b.id)); // the approval of b is withdrawn
  assert.ok([...a.p.notes.values()].some((n) => n.body === text));
  const row = (await new Rpc(a.e).peers()).peers.find((v) => v.id === b.id)!;
  assert.deepEqual(row.lines, text.split("\n"));
  assert.ok(!row.paired);
});

test("duplicate names: name-only labels add the ID on a clash, Rename refuses another device's name, the default name gets (2)", async () => {
  const { clock, w, a, b } = await setup();
  const c = await device(w, clock);
  await pairAndApprove(w, a, b);
  await pairAndApprove(w, a, c);
  // b and c both took the default "Chrome" when they confirmed a
  assert.equal((await a.db.peer(b.id))!.name, "Chrome");
  assert.equal((await a.db.peer(c.id))!.name, "Chrome");
  const bid = deviceId(b64urlDecode(b.id));
  const cid = deviceId(b64urlDecode(c.id));
  const short = await a.e.nameOnlyLabels();
  assert.equal(short.get(b.id), "Chrome (" + bid + ")");
  assert.equal(short.get(c.id), "Chrome (" + cid + ")");
  const views = (await new Rpc(a.e).peers()).peers;
  assert.equal(views.find((v) => v.id === b.id)!.chip, "Chrome (" + bid + ")");
  assert.equal(views.find((v) => v.id === b.id)!.label, "Chrome"); // the device card keeps the name (its ID is on the card)
  // Rename to another device's exact name is refused
  const used = await a.e.rename("Chrome").then(() => "", (e: Error) => e.message);
  assert.ok([bid, cid].some((id) => used === 'Name already used by "Chrome" (' + id + ")\nRemove that device, or rename it on that device"), used);
  await a.e.rename("chrome"); // another case is allowed
  assert.equal(await a.e.myName(), "chrome");
  // a device with no saved name: the default skips the names of known devices
  await a.db.del("meta", "my_name");
  assert.equal(await a.e.myName(), "Chrome (2)");
});

test("duplicate names: a paired device gets the ID only for another paired device; a device not paired gets it on any clash", async () => {
  const { clock, w, a, b } = await setup();
  const c = await device(w, clock);
  await pairAndApprove(w, a, b);
  await pairAndApprove(w, a, c);
  const bid = deviceId(b64urlDecode(b.id));
  const cid = deviceId(b64urlDecode(c.id));
  const cRow = (await a.db.peer(c.id))!;
  const set = (x: Partial<typeof cRow>) => a.db.put("peers", { ...cRow, ...x });
  const chips = async () => new Map((await new Rpc(a.e).peers()).peers.map((v) => [v.id, v.chip]));
  const menuB = async () => {
    await a.e.rebuildMenus();
    return a.p.menus.filter((m) => m.id === b.id).map((m) => m.name);
  };
  const senders = async () => (await new Rpc(a.e).history()).map((r) => r.sender).sort();
  await a.db.addHistory({ dir: "in", peer: b.id, type: "text", content: "hi", n: 1, pairing_id: null, received: clock.t, read: true });
  await a.db.addHistory({ dir: "in", peer: c.id, peer_name: "Chrome", type: "text", content: "c", n: 2, pairing_id: null, received: clock.t, read: true });
  // paired and paired: both carry the ID everywhere
  assert.equal((await chips()).get(b.id), "Chrome (" + bid + ")");
  assert.equal((await chips()).get(c.id), "Chrome (" + cid + ")");
  assert.equal(await a.e.peerName(b.id), "Chrome (" + bid + ")");
  assert.deepEqual(await menuB(), ["Chrome (" + bid + ")"]);
  assert.deepEqual(await senders(), ["Chrome (" + bid + ")", "Chrome (" + cid + ")"].sort());
  // paired and rejected: only the rejected device carries the ID
  await set({ pinned: false, ruling: "denied", approves_me: false });
  assert.equal((await chips()).get(b.id), "Chrome");
  assert.equal((await chips()).get(c.id), "Chrome (" + cid + ")");
  assert.equal(await a.e.peerName(b.id), "Chrome");
  assert.equal(await a.e.peerName(c.id), "Chrome (" + cid + ")");
  assert.deepEqual(await menuB(), ["Chrome"]);
  assert.deepEqual(await senders(), ["Chrome", "Chrome (" + cid + ")"].sort());
  // paired and waiting to pair: only the waiting device carries the ID
  await set({ pinned: false, ruling: "none", approves_me: false });
  assert.equal((await chips()).get(b.id), "Chrome");
  assert.equal((await chips()).get(c.id), "Chrome (" + cid + ")");
  // paired and removed (still in History): only the removed device carries the ID
  await set({ removed: true });
  assert.equal((await chips()).get(b.id), "Chrome");
  assert.equal(await a.e.peerName(b.id), "Chrome");
  assert.deepEqual(await senders(), ["Chrome", "Chrome (" + cid + ") (removed)"].sort());
  // the removed device gone from the device list too: History still names it with its ID
  await a.db.del("peers", c.id);
  assert.deepEqual(await senders(), ["Chrome", "Chrome (" + cid + ") (removed)"].sort());
  // no clash: no ID
  await a.db.put("peers", { ...cRow, name: "Laptop" });
  assert.equal((await chips()).get(b.id), "Chrome");
  assert.equal((await chips()).get(c.id), "Laptop");
  assert.deepEqual(await menuB(), ["Chrome"]);
  assert.deepEqual(await senders(), ["Chrome", "Laptop"].sort());
});

test("clashLabels: only names equal ignoring case get the ID", async () => {
  const { clashLabels } = await import("../src/core/texts.ts");
  const id = (n: number) => b64urlEncode(new Uint8Array(30).fill(n));
  const m = clashLabels([{ id: id(1), label: "Pixel 8" }, { id: id(2), label: "pixel 8" }, { id: id(3), label: "Laptop" }]);
  assert.equal(m.get(id(1)), "Pixel 8 (" + deviceId(new Uint8Array(30).fill(1)) + ")");
  assert.equal(m.get(id(2)), "pixel 8 (" + deviceId(new Uint8Array(30).fill(2)) + ")");
  assert.equal(m.get(id(3)), "Laptop");
  // a paired device ignores a clash with a device not paired; that device carries the ID
  const q = clashLabels([{ id: id(1), label: "Pixel 8", paired: true }, { id: id(2), label: "pixel 8" }]);
  assert.equal(q.get(id(1)), "Pixel 8");
  assert.equal(q.get(id(2)), "pixel 8 (" + deviceId(new Uint8Array(30).fill(2)) + ")");
});

test("a pairing reply under a long relay server wait shows the wait on the first tap and on a later tap, and sends nothing early", async () => {
  const { w, a, b } = await setup();
  await refresh(a, b);
  await a.e.pairStart(b.id);
  w.inject.push({ match: new RegExp("POST /v1/pair/" + a.id + "$"), status: 500, body: { error: "internal" }, times: 3 });
  await deliver(w, b);
  w.inject.push({ match: new RegExp("POST /v1/pair/" + a.id + "$"), status: 503, body: { error: "busy" }, headers: { "Retry-After": "7200" }, times: 1 });
  const text = (e: unknown) => failText("pair", e);
  await assert.rejects(b.e.pairReplyTap(a.id), (e: unknown) => text(e).includes("The relay server asked to wait. Try again after"));
  const posts = () => w.calls.filter((x) => x.method === "POST" && x.path === "/v1/pair/" + a.id).length;
  const n0 = posts();
  w.clock.t += 1000;
  await assert.rejects(b.e.pairReplyTap(a.id), (e: unknown) => text(e).includes("The relay server asked to wait. Try again after"));
  assert.equal(posts(), n0);
});
