import assert from "node:assert/strict";
import { test } from "node:test";
import { getEntry } from "../src/core/state.ts";
import { peerLabel, quoted } from "../src/core/texts.ts";
import { Clock, MockWorker, deliver, device, refresh } from "./harness.ts";

const HOUR = 3_600_000;

async function setup(bName: "chrome" | "firefox") {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  const b = await device(w, clock, bName);
  await refresh(a, b);
  await a.e.pairStart(b.id);
  return { clock, w, a, b };
}

for (const platform of ["chrome", "firefox"] as const) {
  test(`${platform}: the last automatic reply resend runs at the end of the hour, not after it`, async () => {
    const { w, a, b, clock } = await setup(platform);
    w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 100 });
    await deliver(w, b);
    const end = (await getEntry(b.p.storageLocal, a.id))!.reply_fail_at! + HOUR;
    const key = "pair:" + a.id;
    let last = 0;
    while (b.p.alarms.has(key)) {
      const at = b.p.alarms.get(key)!;
      assert.ok(at <= end, `resend at ${at - end} ms past the end`);
      clock.t = at;
      b.p.alarms.delete(key); // the alarm fires
      await b.e.sendReply(a.id);
      last = at;
    }
    assert.equal(last, end); // the final wait was cut to the end; the failure there gives up
  });
}

test("a server wait that ends after the hour stops automatic reply resends; a shorter one is kept", async () => {
  const { w, a, b, clock } = await setup("chrome");
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 2 });
  await deliver(w, b);
  const t0 = (await getEntry(b.p.storageLocal, a.id))!.reply_fail_at!;
  const key = "pair:" + a.id;
  clock.t = t0 + HOUR - 100_000;
  b.p.alarms.delete(key);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 429, body: { error: "rate limited", retry_after: 50 }, headers: { "Retry-After": "50" }, times: 1 });
  await b.e.sendReply(a.id);
  assert.equal(b.p.alarms.get(key), clock.t + 50_000); // ends before the hour: the resend waits for it
  clock.t += 50_000;
  b.p.alarms.delete(key);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 429, body: { error: "rate limited", retry_after: 200 }, headers: { "Retry-After": "200" }, times: 1 });
  await b.e.sendReply(a.id);
  assert.equal((await getEntry(b.p.storageLocal, a.id))!.not_before, clock.t + 200_000); // the wait is still kept
  assert.equal(b.p.alarms.has(key), false); // ends after the hour: no resend past it
});

/** The device's name as the pairing error names it. */
async function nameOf(b: Awaited<ReturnType<typeof setup>>["b"], id: string): Promise<string> {
  return quoted(peerLabel(await b.db.peer(id)));
}

test("the reply gives up at the end of the hour: Unable to pair, with the last error; Reply stays", async () => {
  const { w, a, b, clock } = await setup("chrome");
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 100 });
  await deliver(w, b);
  const key = "pair:" + a.id;
  const note = "d:" + a.id;
  while (b.p.alarms.has(key)) {
    assert.equal(b.p.notes.has(note), false); // no error while resends remain
    clock.t = b.p.alarms.get(key)!;
    b.p.alarms.delete(key);
    await b.e.sendReply(a.id);
  }
  const name = await nameOf(b, a.id);
  assert.equal(b.p.notes.get(note)?.body, "Unable to pair with " + name + ".\nIt has not finished turning on notifications. Open PushArmor on it.");
  assert.deepEqual((await b.e.pairRowView(a.id))?.actions.includes("reply"), true); // still listed with Reply
  b.p.notes.delete(note);
  await b.e.sendReply(a.id); // a later resend (popup open, Reply) fails again: no second error
  assert.equal(b.p.notes.has(note), false);
});

test("a server wait that ends after the hour gives up: Unable to pair, with the wait", async () => {
  const { w, a, b, clock } = await setup("chrome");
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 2 });
  await deliver(w, b);
  const t0 = (await getEntry(b.p.storageLocal, a.id))!.reply_fail_at!;
  const key = "pair:" + a.id;
  const note = "d:" + a.id;
  clock.t = t0 + HOUR - 100_000;
  b.p.alarms.delete(key);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 429, body: { error: "rate limited", retry_after: 50 }, headers: { "Retry-After": "50" }, times: 1 });
  await b.e.sendReply(a.id);
  assert.equal(b.p.notes.has(note), false); // ends before the hour: no error yet
  clock.t += 50_000;
  b.p.alarms.delete(key);
  w.inject.push({ match: /POST \/v1\/pair\//, status: 429, body: { error: "rate limited", retry_after: 200 }, headers: { "Retry-After": "200" }, times: 1 });
  await b.e.sendReply(a.id);
  const name = await nameOf(b, a.id);
  assert.equal(b.p.notes.get(note)?.body, "Unable to pair with " + name + ".\nToo many tries. Try again in 4 minutes.");
  assert.ok(await getEntry(b.p.storageLocal, a.id)); // still listed
});

test("a server wait of more than an hour gives up with the time to try again after", async () => {
  const { w, a, b } = await setup("firefox");
  w.inject.push({ match: /POST \/v1\/pair\//, status: 429, body: { error: "rate limited", retry_after: 7200 }, headers: { "Retry-After": "7200" }, times: 1 });
  await deliver(w, b);
  const name = await nameOf(b, a.id);
  const body = b.p.notes.get("d:" + a.id)?.body ?? "";
  assert.ok(body.startsWith("Unable to pair with " + name + ".\nThe relay server asked to wait. Try again after "), body);
  assert.equal(b.p.alarms.has("pair:" + a.id), false);
});

test("a Reply tap that gives up shows the error in the popup only; a background give-up still notifies", async () => {
  const { w, a, b, clock } = await setup("chrome");
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 2 });
  await deliver(w, b);
  const t0 = (await getEntry(b.p.storageLocal, a.id))!.reply_fail_at!;
  const note = "d:" + a.id;
  clock.t = t0 + HOUR + 1000;
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 1 });
  await assert.rejects(b.e.pairReplyTap(a.id)); // the popup shows the error
  assert.equal(b.p.notes.has(note), false); // no notification as well
  assert.equal((await getEntry(b.p.storageLocal, a.id))!.reply_gave_up, true);
});

test("a Reply tap that joins a running reply send that gives up shows the error once, in the popup", async () => {
  const { w, a, b, clock } = await setup("chrome");
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 2 });
  await deliver(w, b);
  const t0 = (await getEntry(b.p.storageLocal, a.id))!.reply_fail_at!;
  clock.t = t0 + HOUR + 1000;
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 1 });
  const running = b.e.sendReply(a.id); // an alarm resend, no tap
  await assert.rejects(b.e.pairReplyTap(a.id)); // the popup shows the error
  await running;
  assert.equal(b.p.noteLog.filter((n) => n.id === "d:" + a.id).length, 0); // no notification as well
  assert.equal((await getEntry(b.p.storageLocal, a.id))!.reply_gave_up, true);
});

test("a Reply tap that gives up after its popup closed notifies the error once", async () => {
  const { w, a, b, clock } = await setup("firefox");
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 2 });
  await deliver(w, b);
  const t0 = (await getEntry(b.p.storageLocal, a.id))!.reply_fail_at!;
  clock.t = t0 + HOUR + 1000;
  w.inject.push({ match: /POST \/v1\/pair\//, status: 200, body: { r: "failed" }, times: 1 });
  const asked: (number | undefined)[] = [];
  b.p.viewOpen = async (tab) => (asked.push(tab), false); // the popup closed
  await b.e.pairReplyTap(a.id, 7); // nothing left to show it there
  assert.deepEqual(asked, [7]);
  const name = await nameOf(b, a.id);
  const notes = b.p.noteLog.filter((n) => n.id === "d:" + a.id);
  assert.deepEqual(
    notes.map((n) => n.body),
    ["Unable to pair with " + name + ".\nIt has not finished turning on notifications. Open PushArmor on it."],
  );
});
