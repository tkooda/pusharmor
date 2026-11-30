import assert from "node:assert/strict";
import { test } from "node:test";
import { getEntry } from "../src/core/state.ts";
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
