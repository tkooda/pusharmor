import assert from "node:assert/strict";
import { test } from "node:test";
import { Rpc } from "../src/core/rpc.ts";
import { Clock, MockWorker, device } from "./harness.ts";

test("refused push updates from popup opens do not count toward the relay notice; only the retry alarm does", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  w.inject.push({ match: /PATCH \/v1\/peers\//, status: 400, body: { error: "bad request" }, times: 99 });
  a.p.sub = null;
  const first = clock.t + 30_000;
  for (let i = 0; i < 4; i++) {
    await a.e.onPopupOpen();
    clock.t += 1000;
  }
  assert.equal((await new Rpc(a.e).state()).pushIssue, null);
  assert.equal(a.p.alarms.get("pushretry"), first); // later opens do not move the first retry
  clock.t = first;
  for (const wait of [60_000, 120_000, 240_000, 480_000, 960_000, 1_710_000]) { // the last wait is cut so the last try runs at 1 hour
    a.p.alarms.delete("pushretry");
    await a.e.onPushRetryAlarm();
    assert.equal(a.p.alarms.get("pushretry"), clock.t + wait);
    assert.equal((await new Rpc(a.e).state()).pushIssue, null);
    clock.t += wait;
  }
  a.p.alarms.delete("pushretry");
  await a.e.onPushRetryAlarm();
  assert.equal((await new Rpc(a.e).state()).pushIssue, "relay");
});

test("a Retry-After shorter than the first push retry delay sets the retry alarm at the wait end", async () => {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  w.inject.push({ match: /PATCH \/v1\/peers\//, status: 503, body: { error: "busy" }, headers: { "Retry-After": "5" }, times: 99 });
  const hints: Record<string, number> = {};
  const deps = (a.e as unknown as { api: { d: Record<string, unknown> } }).api.d; // the shell stores hints; the harness does not
  deps.getHints = async () => ({ ...hints });
  deps.setHints = async (h: Record<string, number>) => void Object.assign(hints, h);
  a.p.sub = null;
  await a.e.onPopupOpen();
  assert.equal(a.p.alarms.get("pushretry"), clock.t + 5_000);
});

test("a refused push PATCH is tried once at once; the first wait is 5 s on Firefox and 30 s on Chrome; then it doubles", async () => {
  for (const [name, first] of [["firefox", 5_000], ["chrome", 30_000]] as const) {
    const clock = new Clock();
    const w = new MockWorker(clock);
    const a = await device(w, clock, name);
    w.inject.push({ match: /PATCH \/v1\/peers\//, status: 400, body: { error: "bad request" }, times: 99 });
    a.p.sub = null;
    const patches = () => w.calls.filter((c) => c.method === "PATCH" && /\/v1\/peers\//.test(c.path)).length;
    const p0 = patches();
    await a.e.onPopupOpen();
    const p1 = patches();
    assert.equal(p1 - p0, 2); // the failure and the one retry at once
    assert.equal(a.p.alarms.get("pushretry"), clock.t + first);
    for (const k of [1, 2, 3]) {
      clock.t += first * 2 ** (k - 1);
      a.p.alarms.delete("pushretry");
      await a.e.onPushRetryAlarm();
      assert.equal(a.p.alarms.get("pushretry"), clock.t + first * 2 ** k);
    }
    assert.equal(patches() - p1, 3); // no extra tries: one per alarm
  }
});
