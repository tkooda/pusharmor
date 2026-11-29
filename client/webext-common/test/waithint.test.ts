// The relay server's wait hint is the Retry-After header only (a JSON retry_after alone is ignored), on any
// status. A positive wait replaces the local retry delay, shorter or longer, and is kept across restarts;
// no call to the same path before it has passed. A zero, negative, or unparsable value is no hint, so the
// local retry delay applies.
import assert from "node:assert/strict";
import { test } from "node:test";
import { Api, ApiError } from "../src/api/client.ts";
import { uploadFile } from "../src/api/file.ts";
import { Autopush, type ApState, type SocketLike } from "../../firefox/src/autopush/client.ts";

function mk(replies: { status: number; body?: unknown; headers?: Record<string, string> }[], hints: Record<string, number> = {}) {
  let t = 1_000_000;
  let n = 0;
  const sleeps: number[] = [];
  const mkApi = () =>
    new Api({
      client: "chrome/0.0.1",
      fetch: async () => {
        const r = replies[Math.min(n++, replies.length - 1)]!;
        return new Response(JSON.stringify(r.body ?? {}), { status: r.status, headers: r.headers });
      },
      now: () => t,
      sleep: async (ms) => void sleeps.push(ms),
      getOffset: async () => 0,
      setOffset: async () => undefined,
      getHints: async () => structuredClone(hints),
      setHints: async (h) => {
        for (const k of Object.keys(hints)) delete hints[k];
        Object.assign(hints, h);
      },
    });
  return { mkApi, count: () => n, sleeps, advance: (ms: number) => (t += ms), hints };
}

test("the Retry-After header is the wait; a JSON retry_after alone is not", async () => {
  const t = mk([{ status: 400, body: { error: "x", retry_after: 90 }, headers: { "Retry-After": "120" } }]);
  await assert.rejects(t.mkApi().call("POST", "/send", { body: {} }), (e: unknown) => e instanceof ApiError && e.retryAfter === 120);
  const j = mk([{ status: 429, body: { error: "x", retry_after: 90 } }]);
  await assert.rejects(j.mkApi().call("POST", "/send", { body: {} }), (e: unknown) => e instanceof ApiError && e.retryAfter === null);
  assert.deepEqual(j.hints, {});
});

test("a Retry-After shorter than the local retry delay is the wait, on 429 and on 5xx", async () => {
  const busy = mk([{ status: 429, headers: { "Retry-After": "1" } }, { status: 429, headers: { "Retry-After": "1" } }, { status: 429, headers: { "Retry-After": "1" } }, { status: 200 }]);
  await busy.mkApi().call("GET", "/peers", {});
  assert.deepEqual(busy.sleeps, [1000, 1000, 1000]); // not the local 500, 1500, 3000 floor-raised
  const down = mk([{ status: 503, headers: { "Retry-After": "1" } }, { status: 503, headers: { "Retry-After": "1" } }, { status: 200 }]);
  await down.mkApi().call("GET", "/peers", {});
  assert.deepEqual(down.sleeps, [1000, 1000]); // not the local 3000 on the second try
});

test("a Retry-After of 0, negative, or garbage is no hint: the local retry delay is used", async () => {
  for (const v of ["0", "00", "-5", "abc", "1.5", ""]) {
    const m = mk([{ status: 429, headers: { "Retry-After": v } }, { status: 200 }]);
    await m.mkApi().call("GET", "/peers", {});
    assert.deepEqual(m.sleeps, [500], v);
    assert.deepEqual(m.hints, {}, v);
  }
  const m = mk([{ status: 503, headers: { "Retry-After": "0" } }, { status: 200 }]);
  await m.mkApi().call("GET", "/peers", {});
  assert.deepEqual(m.sleeps, [1000]);
});

test("a wait hint on any status keeps the path unused until it passes, also in a new Api (restart)", async () => {
  const t = mk([{ status: 500, headers: { "Retry-After": "600" } }, { status: 200 }]);
  await assert.rejects(t.mkApi().call("GET", "/peers", {}), (e: unknown) => e instanceof ApiError && e.status === 500 && e.retryAfter === 600);
  assert.equal(t.count(), 1); // a 500 with a long hint is not retried early
  const again = t.mkApi(); // a later run reads the stored hint
  await assert.rejects(again.call("GET", "/peers", {}), (e: unknown) => e instanceof ApiError && e.status === 429 && e.retryAfter === 600);
  assert.equal(t.count(), 1);
  await again.call("GET", "/other", {}); // another path is free
  assert.equal(t.count(), 2);
  t.advance(600_000);
  await again.call("GET", "/peers", {});
  assert.equal(t.count(), 3);
});

test("the file host wait hint (header only) is kept and honored", async () => {
  const hints: Record<string, number> = {};
  let n = 0;
  const now = () => 1_795_319_232_123;
  const slept: number[] = [];
  const d = {
    client: "chrome/0.0.55",
    fetch: async () => {
      n++;
      return new Response("{}", { status: 429, headers: { "Retry-After": "7" } });
    },
    now,
    sleep: async (ms: number) => void slept.push(ms),
    getOffset: async () => 0,
    setOffset: async () => undefined,
    getHints: async () => ({ ...hints }),
    setHints: async (h: Record<string, number>) => void Object.assign(hints, h),
  };
  const key = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const blob = new Blob([new Uint8Array(40)]);
  await assert.rejects(uploadFile(d, { id: "a", key: key.privateKey }, blob, "0".repeat(64), "I-xwGS2DtHwwWlinkK6-dQ"));
  assert.equal(n, 1); // the first reply stored the wait; the other tries did not reach the file host
  assert.equal(slept[0], 7000);
});

function apSetup() {
  const sockets: SocketLike[] = [];
  const timers: { fn: () => void; ms: number }[] = [];
  let t = 1_000_000;
  let state: ApState = { uaid: null, channelID: null, endpoint: null };
  const ap = new Autopush({
    socket: () => {
      const s = { send() {}, close() {}, onopen: null, onmessage: null, onclose: null, onerror: null } as SocketLike;
      sockets.push(s);
      return s;
    },
    vapidPub: new Uint8Array(65),
    loadState: async () => state,
    saveState: async (s) => void (state = s),
    loadKeys: async () => ({ p256dh: new Uint8Array(65), auth: new Uint8Array(16) }) as never,
    saveKeys: async () => undefined,
    deliver: async () => undefined,
    onEndpoint: async () => undefined,
    onMode: async () => undefined,
    loadMode: async () => "direct",
    workerReachable: async () => false,
    now: () => t,
    setTimer: (fn, ms) => {
      const x = { fn, ms };
      timers.push(x);
      return x;
    },
    clearTimer: (x) => void timers.splice(timers.indexOf(x as (typeof timers)[number]), 1),
    uuid: () => "c",
  });
  return { ap, sockets, timers, advance: (ms: number) => (t += ms) };
}

test("autopush reconnects stop 24 hours after the first failure, and wake() starts them again", async () => {
  const s = apSetup();
  await s.ap.start();
  const fail = async () => {
    s.sockets.at(-1)!.onclose!({ code: 1006 });
    await new Promise((r) => setTimeout(r, 5));
  };
  await fail();
  assert.equal(s.timers.length, 0); // the first retry is at once
  assert.equal(s.sockets.length, 2);
  await fail();
  assert.equal(s.timers.length, 1);
  s.timers.pop()!.fn(); // the reconnect
  assert.equal(s.sockets.length, 3);
  s.advance(24 * 3600_000);
  s.ap.wake(); // not given up yet: nothing happens
  assert.equal(s.sockets.length, 3);
  await fail();
  assert.equal(s.timers.length, 0); // gave up
  s.ap.wake();
  assert.equal(s.sockets.length, 4);
});

test("a wait hint on a 2xx reply is stored too, and a hold shows the wait text for a file send", async () => {
  const t = mk([{ status: 200, headers: { "Retry-After": "300" } }, { status: 200 }]);
  await t.mkApi().call("GET", "/peers", {});
  assert.equal(t.count(), 1);
  await assert.rejects(t.mkApi().call("GET", "/peers", {}), (e: unknown) => e instanceof ApiError && e.status === 429 && e.retryAfter === 300);
  assert.equal(t.count(), 1);
  // the file host: a 2xx header is stored, the clamp is 7 days, and a long hold reads as the wait text
  const hints: Record<string, number> = {};
  const now = 1_795_319_232_123;
  const d = {
    client: "chrome/0.0.55",
    fetch: async () => new Response("{}", { status: 500, headers: { "Retry-After": "9999999" } }),
    now: () => now,
    sleep: async () => undefined,
    getOffset: async () => 0,
    setOffset: async () => undefined,
    getHints: async () => ({ ...hints }),
    setHints: async (h: Record<string, number>) => void Object.assign(hints, h),
  };
  const key = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const blob = new Blob([new Uint8Array(40)]);
  await assert.rejects(uploadFile(d, { id: "a", key: key.privateKey }, blob, "0".repeat(64), "I-xwGS2DtHwwWlinkK6-dQ"), (e: Error & { text?: string }) => (e.text ?? "").startsWith("The relay server asked to wait. Try again after"));
  assert.equal(hints["https://api.pusharmor.com/v1/file"], now + 604800_000);
});
