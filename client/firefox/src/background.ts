// Firefox persistent background page entry (MV2). Every listener is
// registered at the top level, synchronously; lazy init runs in handlers.
import { b64urlTryDecode } from "../../webext-common/src/crypto/b64url.ts";
import type { PushFields } from "../../webext-common/src/crypto/labels.ts";
import { MENU_SEL, selectionTitle } from "../../webext-common/src/core/actions.ts";
import { lazyBoot, onMenuClick, onNotificationClick, onRuntimeMessage, tellViews } from "../../webext-common/src/shellkit.ts";
import { type SaveOut, octetUrl, openWorker } from "../../webext-common/src/core/fileworker.ts";
import { HostFailed } from "../../webext-common/src/core/files.ts";
import { onImagePort } from "../../webext-common/src/model/imgfetch.ts";
import type { Req } from "../../webext-common/src/core/rpc.ts";
import type { MessageSender } from "../../webext-common/src/shim-types.ts";
import { Db, openDb } from "../../webext-common/src/store/db.ts";
import type { WebPushKeys } from "../../webext-common/src/crypto/rfc8291.ts";
import { Autopush, type ApState } from "./autopush/client.ts";
import { fromPrivate, fxSubFields, senderAllowed } from "./gate.ts";
import { FWD_URL, firefoxPlatform, openSetup } from "./platform-firefox.ts";
import { bridgeMsg, fwdAllowed, fwdSeen, fxShowView, onForward, readSub, type Seen } from "./sitefwd/fwd.ts";
import { browser } from "./shim.ts";

declare const VAPID_PUBLIC_KEY: string;
const vapid = b64urlTryDecode(VAPID_PUBLIC_KEY) ?? new Uint8Array(0);

// known at once from the user agent: a message that boots the engine before init() runs gets the right platform
let isAndroid = /Android/i.test(navigator.userAgent);
let autopush: Autopush | null = null;
let dbp: Promise<Db> | null = null;
const db = () =>
  (dbp ??= openDb().then(
    (d) => new Db(d),
    (e) => {
      dbp = null; // a failed open is not cached
      throw e;
    },
  ));

const seen = fwdSeen(
  async () => (await db()).meta<Seen>("fx_seen"),
  async (s) => (await db()).setMeta("fx_seen", s),
  () => Date.now(),
);

// file transfers run right here (the persistent background page), never in the popup
const boot = lazyBoot(() => firefoxPlatform({ isAndroid, autopush: () => autopush, db }), vapid, {
  host(progress) {
    const worker = openWorker("firefox/" + browser.runtime.getManifest().version, progress, saveDownload);
    return {
      async run(req) {
        try {
          return await (await worker()).run(req);
        } catch {
          throw new HostFailed();
        }
      },
    };
  },
  tell: tellViews(browser),
});

async function init(): Promise<void> {
  isAndroid = (await browser.runtime.getPlatformInfo()).os === "android";
  const { engine } = await boot();
  if (!isAndroid && !autopush) {
    const d = await db();
    autopush = new Autopush({
      socket: (url) => new WebSocket(url) as unknown as ReturnType<ConstructorParameters<typeof Autopush>[0]["socket"]>,
      vapidPub: vapid,
      loadState: async () => (await d.meta<ApState>("autopush")) ?? { uaid: null, channelID: null, endpoint: null },
      saveState: (s) => d.setMeta("autopush", s),
      loadKeys: async () => (await d.get<WebPushKeys>("keys", "wp")) ?? null,
      saveKeys: (k) => d.put("keys", k, "wp"),
      deliver: (m) => engine.receive(m, "push"),
      onEndpoint: async () => {
        if ((await engine.regState()) === "registered") await engine.pushReconcile(true);
      },
      onMode: async (mode) => {
        await d.setMeta("receive_mode", mode);
        await d.del("meta", "setup_opened"); // a new mode may open setup once again
        if ((await engine.regState()) === "registered") await engine.pushReconcile(true).catch(() => undefined);
      },
      loadMode: async () => ((await d.meta<string>("receive_mode")) === "fallback" ? "fallback" : "direct"),
      workerReachable: async () => {
        if (!(await engine.canFetchNow())) return false;
        try {
          await engine.fetchPeersNow();
          return true;
        } catch {
          return false;
        }
      },
      now: () => Date.now(),
      setTimer: (fn, ms) => setTimeout(fn, ms),
      clearTimer: (t) => clearTimeout(t as ReturnType<typeof setTimeout>),
      uuid: () => crypto.randomUUID(),
    });
    try {
      await autopush.start();
    } catch (e) {
      // a failed start is not kept: the next init() builds and starts a new client
      autopush.stop();
      autopush = null;
      throw e;
    }
  }
  await engine.start();
}

let ready = init();
// a failed start is tried again by the next use (message, alarm or push)
const whenReady = () => {
  autopush?.wake();
  return (ready = ready.catch(() => init()));
};

// timer drift above 60 s (laptop sleep) or "online": reconnect at once
let lastTick = Date.now();
setInterval(() => {
  const t = Date.now();
  if (t - lastTick > 30_000 + 60_000) autopush?.reconnectNow();
  lastTick = t;
}, 30_000);
addEventListener("online", () => {
  autopush?.reconnectNow();
  void boot().then(({ engine }) => engine.files?.catchUp()).catch(() => undefined); // waiting files the picker allows
});

/**
 * Save: downloads.download with the Save-as dialog (the popup asked for the optional "downloads" permission
 * in its click). The blob URL lives here and goes when the download ends, so a popup that closes does not end it.
 */
async function saveDownload(blob: Blob, name: string): Promise<SaveOut> {
  const d = browser.downloads;
  if (!d) throw new Error("downloads unavailable");
  const url = octetUrl(blob);
  let id: number;
  try {
    id = await d.download({ url, filename: name, saveAs: true });
  } catch (e) {
    URL.revokeObjectURL(url);
    if (/cancel/i.test((e as Error).message ?? "")) return { path: null };
    throw e;
  }
  const ended = (x: { id: number; state?: { current?: string } }) => {
    if (x.id !== id || !x.state?.current || x.state.current === "in_progress") return;
    URL.revokeObjectURL(url);
    d.onChanged?.removeListener(ended);
  };
  d.onChanged?.addListener(ended);
  return { path: (await d.search({ id }))[0]?.filename || name };
}

/** A site push subscription (from /fx/setup, or the site SW after a subscription change): stored, then PATCHed in fallback mode. */
async function storeFallback(a: unknown): Promise<boolean> {
  const { engine } = await boot();
  const f = fxSubFields(a);
  if (!f) return false;
  const p: PushFields = { type: "webpush", ...f };
  const k = b64urlTryDecode(p.p256dh);
  const au = b64urlTryDecode(p.auth);
  if (!k || k.length !== 65 || !au || au.length !== 16) return false;
  const d = await db();
  await d.setMeta("fallback_push", p);
  const mode = isAndroid ? "fallback" : ((await d.meta<string>("receive_mode")) ?? "direct");
  if (mode === "fallback" && (await engine.regState()) === "registered") await engine.pushReconcile(true).catch(() => undefined);
  return true;
}

async function extra(msg: Req, sender: MessageSender): Promise<unknown> {
  if (msg.op === "fx-open-setup") {
    await openSetup();
    return { ok: true };
  }
  if (msg.op === "fx-close") {
    // the setup page's Close this tab button
    if (sender.tab?.id === undefined) return { ok: false };
    await browser.tabs.remove(sender.tab.id);
    return { ok: true };
  }
  await whenReady();
  const { engine } = await boot();
  const a = msg.args ?? {};
  // a private tab's subscription gets no pushes: refused, the page asks for a normal tab
  if (msg.op === "fx-sub") return fromPrivate(sender) ? { ok: false, private: true } : { ok: await storeFallback(a) };
  if (msg.op === "fx-msg") {
    if (!fwdAllowed(a.m)) return { ok: false };
    return bridgeMsg(a.m, seen, (m) => engine.receive(m, "bridge"));
  }
  if (msg.op === "fx-show") {
    // a site notification click opened /fx/open: that tab shows the add-on's tabs on History
    if (sender.tab?.id === undefined) return { ok: false };
    await browser.tabs.update(sender.tab.id, { url: browser.runtime.getURL("page.html" + fxShowView(await engine.db.history())) });
    return { ok: true };
  }
  return { ok: false };
}

browser.runtime.onMessage.addListener(
  onRuntimeMessage(boot, (msg, sender) => {
    if (!senderAllowed(msg.op, sender, browser.runtime.id, browser.runtime.getURL(""))) return Promise.resolve({ ok: false });
    if (msg.op === "fx-sub" || msg.op === "fx-msg" || msg.op === "fx-show" || msg.op === "fx-close" || msg.op === "fx-open-setup") return extra(msg, sender);
    return null;
  }),
);
browser.runtime.onConnect?.addListener(onImagePort);
browser.notifications.onClicked.addListener(onNotificationClick(browser, boot));
browser.alarms.onAlarm.addListener((a) => {
  void whenReady().then(boot).then(async ({ engine }) => {
    if (a.name === "fetch") await engine.onFetchAlarm();
    else if (a.name === "pushretry") await engine.onPushRetryAlarm();
    else if (a.name.startsWith("pair:")) {
      const id = a.name.slice(5);
      await engine.sendReply(id);
      await engine.pairSendAgain(id);
    }
  });
});
browser.runtime.onStartup.addListener(() => void whenReady());
browser.runtime.onInstalled.addListener((d) => {
  // the site SW fallback is set up at install, on desktop and on Android
  if (d.reason === "install") void openSetup();
});
browser.webRequest?.onBeforeRequest.addListener(
  (d) =>
    onForward(d, async (m) => {
      await whenReady();
      const sub = readSub(m);
      // a renewed subscription from a private browsing site SW gets no pushes: not stored
      if (sub !== undefined) return void (fromPrivate(d) ? undefined : await storeFallback(sub));
      const { engine } = await boot();
      await engine.receive(m, "push");
      await seen.add(m);
    }),
  { urls: [FWD_URL] },
  ["blocking", "requestBody"],
);
if (browser.menus) {
  browser.menus.onClicked.addListener(onMenuClick(browser, boot, async (_tab, text) => text));
  browser.menus.onShown.addListener((info) => {
    if (!info.contexts?.includes("selection") || !info.selectionText) return;
    void browser.menus!.update(MENU_SEL, { title: selectionTitle(info.selectionText) }).then(() => browser.menus!.refresh())
      .catch(() => undefined); // the item may not exist yet (a rebuild is running)
  });
}

