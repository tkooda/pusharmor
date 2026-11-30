import assert from "node:assert/strict";
import { test } from "node:test";
import { Rpc } from "../src/core/rpc.ts";
import { Clock, MockWorker, device } from "./harness.ts";

async function setup() {
  const clock = new Clock();
  const w = new MockWorker(clock);
  const a = await device(w, clock);
  const hints: Record<string, number> = {};
  const deps = (a.e as unknown as { api: { d: Record<string, unknown> } }).api.d; // the shell stores hints; the harness does not
  deps.getHints = async () => ({ ...hints });
  deps.setHints = async (h: Record<string, number>) => void Object.assign(hints, h);
  w.inject.push({ match: /PATCH \/v1\/peers\//, status: 400, body: { error: "bad request" }, times: 2 });
  a.p.sub = null;
  const t0 = clock.t;
  await a.e.onPopupOpen(); // the refusal and the one retry at once
  return { clock, w, a, t0 };
}

for (const [retryAfter, past] of [[200, true], [50, false]] as const) {
  test(`a relay server wait on a push retry that ends ${past ? "after" : "before"} the hour ${past ? "shows the issue at once" : "is kept"}`, async () => {
    const { clock, w, a, t0 } = await setup();
    clock.t = t0 + 3_500_000;
    a.p.alarms.delete("pushretry"); // the alarm fires
    w.inject.push({ match: /PATCH \/v1\/peers\//, status: 503, body: { error: "busy" }, headers: { "Retry-After": String(retryAfter) }, times: 1 });
    await a.e.onPushRetryAlarm();
    if (past) {
      assert.equal((await new Rpc(a.e).state()).pushIssue, "relay");
      assert.equal(a.p.alarms.has("pushretry"), false);
    } else {
      assert.equal((await new Rpc(a.e).state()).pushIssue, null);
      assert.equal(a.p.alarms.get("pushretry"), clock.t + retryAfter * 1000);
    }
  });
}
