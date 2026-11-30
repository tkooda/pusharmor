import assert from "node:assert/strict";
import { test } from "node:test";
import { Autopush, type SocketLike } from "../../firefox/src/autopush/client.ts";

const DAY = 24 * 60 * 60_000;
const tick = () => new Promise((r) => setTimeout(r, 1));

test("reconnect backoff never schedules past the 24 h give-up mark, and gives up there", async () => {
  const sockets: SocketLike[] = [];
  const timers: { fn: () => void; ms: number; at: number }[] = [];
  let t = 1_000_000;
  const ap = new Autopush({
    socket: () => {
      const s: SocketLike = { send: () => undefined, close: () => undefined, onopen: null, onmessage: null, onclose: null, onerror: null };
      sockets.push(s);
      return s;
    },
    vapidPub: new Uint8Array(65).fill(4),
    loadState: async () => ({ uaid: null, channelID: null, endpoint: null }),
    saveState: async () => undefined,
    loadKeys: async () => ({}) as never,
    saveKeys: async () => undefined,
    deliver: async () => undefined,
    onEndpoint: async () => undefined,
    onMode: async () => undefined,
    loadMode: async () => "direct",
    workerReachable: async () => false,
    now: () => t,
    setTimer: (fn, ms) => {
      const x = { fn, ms, at: t + ms };
      timers.push(x);
      return x;
    },
    clearTimer: (x) => {
      const i = timers.indexOf(x as (typeof timers)[number]);
      if (i >= 0) timers.splice(i, 1);
    },
    uuid: () => "c",
  });
  const start = t;
  await ap.start();
  let guard = 0;
  for (;;) {
    assert.ok(++guard < 200, "loop runs away");
    const before = sockets.length;
    sockets[before - 1]!.onclose!({ code: 1006 });
    await tick();
    await tick();
    const next = timers.pop();
    if (!next) {
      if (sockets.length > before) continue; // the first retry is at once
      break;
    }
    // the first failure happened at `start`; no retry may be scheduled after the mark
    assert.ok(next.at <= start + DAY, "retry scheduled past the give-up mark");
    t = next.at;
    next.fn();
  }
  assert.ok(t - start <= DAY, "last retry ran after the mark");
  assert.ok(t - start >= DAY - 1, "final retry ran at the mark");
});
