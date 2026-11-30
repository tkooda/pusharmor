// The background engine (component-webext section 3): the one owner of keys,
// counters, replay state and Worker calls. Every operation reads state at
// start and commits before it returns, so a stopped service worker loses
// nothing.
import { type ApiReply, Api, ApiError, SERVER_RETRY_DELAYS_MS, UPDATE_REQUIRED } from "../api/client.ts";
import { DOWNLOAD_TRIES } from "../api/file.ts";
import { ReasonError, RestartError, failText, reasonOf } from "./failtext.ts";
import { b64urlDecode, b64urlEncode, b64urlTryDecode } from "../crypto/b64url.ts";
import { equal, randomBytes } from "../crypto/bytes.ts";
import { checkKeys, generateKeySet, isValidPub } from "../crypto/keys.ts";
import {
  type PushFields,
  ACCOUNT_LEN,
  ID_LEN,
  KEYHASH_LEN,
  accountOf,
  commitHash,
  deviceId,
  emailHash,
  keyhash,
  mailboxKey,
  normalizeEmail,
  validPeerEntry,
  pairingFingerprint,
  pairingId,
  pairingKey,
  pushHash,
} from "../crypto/labels.ts";
import { formatCountdown, PAIRING_TIMEOUT_DAYS } from "../model/countdown.ts";
import { ellipsize } from "../model/msgactions.ts";
import { autoOpenAllowed, detectType, isPhone, parseHttpUrl, type SendType } from "../model/detect.ts";
import { isLikelyUrl, urlToSend } from "../model/sendurl.ts";
import {
  type Content,
  type FileValue,
  buildJson,
  delChunks,
  encodeInner,
  encodePair,
  isPairWire,
  makeNameEntry,
  newMsgId,
  openNameEntry,
  openPair,
  pairAcceptable,
  parseInnerJson,
  sealNameEntry,
  verifyNameEntry,
} from "../model/message.ts";
import { SEND_CAP, utf8Len } from "../model/padding.ts";
import { AUTO_REPLY_WINDOW_MS, MAX_OPEN_ENTRIES, noReply, pairDecide, type PairDecision, pairHint, pairTimeout, type ResendResult } from "../model/pairdecide.ts";
import { replayCheck, replayRecord } from "../model/replay.ts";
import { DEFAULT_STORAGE, receivedName } from "../model/filerow.ts";
import { DEFAULT_PICKER } from "../model/filerules.ts";
import { receiveDecide } from "../model/receive.ts";
import { type Platform, PushNotStarted, PushRefused } from "../platform.ts";
import { type HistoryRow, type PeerRow, type Platform4, type SelfKeys, ACCOUNTS, Db, LAST_RUN_VERSION, NEWER_SEEN, SLOT_LOCAL, newPeerRow } from "../store/db.ts";
import {
  ALLOW_SET,
  Lock,
  NET_NOT_BEFORE,
  PAIR_AUTO,
  PAIR_HELD,
  PAIR_MSG_PREFIX,
  PAIR_AGAIN_PREFIX,
  PAIR_PREFIX,
  type PairEntry,
  RECHECK_AT,
  REG_MARKER,
  UPDATE_NEEDED,
  accountKey,
  allEntries,
  getAllowSet,
  getEntry,
  pairKeyOf,
} from "./state.ts";
import { checkName, displayName, uniqueDefault } from "../model/names.ts";
import { R, T, actionLine, browserDefaultName, clashLabels, nameUsedText, platformLabel, peerLabel, quoted, rowLabel, sendResultText, syncDeleteResultText } from "./texts.ts";
import { AUTH_CHANGED, AUTH_SWITCHED } from "../model/signin.ts";
import { BUSY, type Busy, DEL_CAP, STEP } from "../model/busy.ts";

type Src = "push" | "bridge" | "returned" | "fetched";

interface HeldCommit {
  from: string;
  c_N: string;
  src: Src;
}

/** The outcome of one POST /pair: the relay word, or why the call failed (err). */
interface PairPost {
  result: string;
  notBefore?: number;
  err?: unknown;
}

/** One running reply send per device: the view of a tap that waits on it; notified: its error was a notification. */
interface ReplyRun {
  p: Promise<PairPost | null>;
  tap?: { tab?: number };
  notified?: boolean;
}
export const FETCH_WINDOW_MS = 60_000;
export const SEND_AGAIN_MS = 60_000;
const AUTO_OPEN_MAX = 10;
/** Client caps: devices listed per account; message map entries per call (the relay server limit). */
const MAX_PEERS = 256;
const MAX_MAP = 24;
const AUTO_OPEN_WINDOW_MS = 60_000;

export interface Settings {
  showAll: boolean;
  autoOpen: boolean;
  historyDays: number;
  /** false = notifications show no message content. */
  allowContent: boolean;
  /** true = deleting history here also deletes those messages on the other devices. */
  syncDeletions: boolean;
  /** Files up to this many bytes download by themselves (0 = Off). */
  fileAuto: number;
  /** Bytes of received files kept on this device; the oldest go first. */
  fileStorage: number;
}
export const DEFAULT_SETTINGS: Settings = { showAll: true, autoOpen: false, historyDays: 30, allowContent: true, syncDeletions: true, fileAuto: DEFAULT_PICKER, fileStorage: DEFAULT_STORAGE };

interface EngineDeps {
  platform: Platform;
  db: Db;
  api: Api;
  vapidPub: Uint8Array;
}

export interface SendResult {
  sent: number;
  /** M in "Sent to N of M": the devices picked for this send (for All, the devices it went to). */
  total: number;
  /** Devices in the All set at the send (the Send view names the one device sent to only when it is the only one). */
  all?: number;
  failures: { id: string; result: string; text: string }[];
  error?: string;
}

/** Thrown by an operation; the UI shows text. */
export class UserError extends Error {}

/** What the engine asks of the file manager (core/files.ts). */
export interface FilesHook {
  /** A file row was added: download it now when the auto-download picker allows. */
  received(rowId: number): Promise<void>;
  /** Logout, removal, account switch: every local file byte goes. */
  clearAll(): Promise<void>;
  /** Catch-up: popup open, open from a notification, back online. */
  catchUp(): Promise<void>;
  /** Drops the bytes of rows that are gone. */
  gc(): Promise<void>;
  /** Removes the oldest files until the rest fit the storage limit. */
  evict(): Promise<void>;
  /** Browser start: picked files left by a closed popup go. */
  startup(): Promise<void>;
}

function now(p: Platform): number {
  return p.now();
}

/**
 * A received approve as a field-level update on the current peer row
 *: a concurrent approve() or reserveN is kept. A row
 * re-pinned since the decide (another pairing id) is left alone.
 */
function approveRow(n: number, name: string | null, pairingId: Uint8Array): (cur: PeerRow | undefined) => PeerRow | null {
  return (cur) => {
    if (!cur || !cur.pairing_id || !equal(cur.pairing_id, pairingId)) return null;
    let r = cur;
    if (name !== null && n > r.name_n) r = { ...r, name, name_n: n };
    if (r.ruling === "approved") return { ...r, approves_me: true, approve_verified: true, get_after_verify: false, pending_approve_n: 0 };
    // pinned, unruled: keep it; mark "approves me" when I approve
    return { ...r, pending_approve_n: n };
  };
}

/** meta key: a Log out the relay server has not confirmed yet. */
const LOGOUT_PENDING = "logout_pending";
/** meta key: the saved keys failed the local check (the keys screen shows). */
const KEYS_BROKEN = "keys_broken";
/** meta key: a removal signal not confirmed yet ("removed" or "deleted"); checked again on start and popup open. */
const WIPE_CHECK = "wipe_check";
/** Waits before the retries of a push PATCH the relay server refused. */
const PUSH_MISS_SHOWN = 3;
/**
 * Background retries: one at once, then the first wait, doubling, up to 1 hour.
 * The first wait is 5 s on Firefox and 30 s on Chrome (the Chrome alarms minimum).
 */
const RETRY_FIRST_FIREFOX_MS = 5_000;
const RETRY_FIRST_CHROME_MS = 30_000;
const PUSH_RETRY_MAX_MS = 3600_000;
/** Automatic resends stop this long after the first failure; then only an open or a tap sends again. */
const REPLY_RETRY_FOR_MS = 3_600_000;
/** meta key: the account id of the last registration (kept by a wipe, so the history can be archived). */
const ACCOUNT = "account";
/** Length of an account id: the first 9 bytes of a peer id, in base64url. */
const ACCOUNT_CHARS = 12;

/** Hex of emailHash of an address. */
async function hexHash(s: string): Promise<string> {
  return [...(await emailHash(s))].map((b) => b.toString(16).padStart(2, "0")).join("");
}

/** The archive's stand-in for an address: hex of emailHash of its mailbox key, like the relay server's account identity. */
async function acctEmailHash(normalized: string): Promise<string> {
  return hexHash(mailboxKey(normalized));
}

export class Engine {
  readonly p: Platform;
  readonly db: Db;
  readonly api: Api;
  readonly vapid: Uint8Array;
  readonly lock = new Lock();
  private readonly pairingAgain = new Set<string>();
  private fetching: Promise<boolean> | null = null;
  private loggingOut: Promise<void> | null = null;
  /** The one removal check in flight; every caller shares it. */
  private checking: Promise<boolean> | null = null;
  /** The one "Check again" in flight; a second click shares it. */
  private rechecking: Promise<void> | null = null;
  private authN = 0;
  /** Received files: download, decrypt, and the local bytes (set by the shell). */
  files: FilesHook | null = null;

  constructor(d: EngineDeps) {
    this.p = d.platform;
    this.db = d.db;
    this.api = d.api;
    this.api.onLoggedOut = () => this.setReg("logged_out");
    this.api.onUpdateRequired = async () => {
      if (!(await this.updateRequired())) {
        await this.p.storageLocal.set({ [UPDATE_NEEDED]: this.p.appVersion });
        await this.authChanged(); // open views show the update screen
      }
    };
    this.vapid = d.vapidPub;
  }

  get penalized(): boolean {
    return this.p.platformName === "firefox";
  }

  // ------------------------------------------------------------------ basics

  async settings(): Promise<Settings> {
    return { ...DEFAULT_SETTINGS, ...((await this.db.meta<Settings>("settings")) ?? {}) };
  }

  async setSettings(s: Partial<Settings>): Promise<void> {
    const old = await this.settings();
    await this.db.setMeta("settings", { ...old, ...s });
    if (s.historyDays !== undefined && s.historyDays !== old.historyDays) await this.purgeHistory();
    if (s.fileStorage !== undefined && s.fileStorage !== old.fileStorage) await this.files?.evict().catch(() => undefined);
    await this.rebuildMenus();
  }

  async self(): Promise<SelfKeys | null> {
    const s = await this.db.self();
    return s && s.id ? s : null;
  }

  /** true once the relay server refused this version (HTTP 426); a newer version starts clean. */
  async updateRequired(): Promise<boolean> {
    return (await this.p.storageLocal.get([UPDATE_NEEDED]))[UPDATE_NEEDED] === this.p.appVersion;
  }

  /** true for an hour after "Check again" on the update screen. */
  async recheckLocked(): Promise<boolean> {
    const at = (await this.p.storageLocal.get([RECHECK_AT]))[RECHECK_AT];
    const d = now(this.p) - (typeof at === "number" ? at : 0);
    return d >= 0 && d < 3600e3;
  }

  /**
   * "Check again" on the update screen: one GET /v1/health, at most once an hour.
   * The time is stored first, so a failed check locks the button too. Only a 2xx
   * clears the update screen; 426, any other status, or no reply keeps it.
   */
  recheckUpdate(): Promise<void> {
    if (this.rechecking) return this.rechecking;
    this.rechecking = this.doRecheck().finally(() => {
      this.rechecking = null;
    });
    return this.rechecking;
  }

  private async doRecheck(): Promise<void> {
    if (await this.recheckLocked()) return;
    await this.p.storageLocal.set({ [RECHECK_AT]: now(this.p) });
    try {
      await this.api.call("GET", "/health", { noRetry: true });
    } catch {
      return;
    }
    await this.p.storageLocal.remove([UPDATE_NEEDED]);
    await this.authChanged();
  }

  /** Tells open popups and tabs that the login state changed: they mount again. */
  async authChanged(switched = false): Promise<void> {
    await this.p.storageSession.set({ [AUTH_CHANGED]: this.p.now() + ":" + ++this.authN + (switched ? AUTH_SWITCHED : "") }).catch(() => undefined);
  }

  private async setReg(v: "registered" | "logged_out"): Promise<void> {
    await this.db.setMeta("reg", v);
    await this.rebuildMenus();
    await this.authChanged();
  }

  async regState(): Promise<"registered" | "logged_out" | null> {
    return (await this.db.meta<"registered" | "logged_out">("reg")) ?? null;
  }

  private signerOf(s: SelfKeys) {
    return { id: s.id, key: s.sign.privateKey };
  }

  async myName(): Promise<string> {
    const n = await this.db.meta<string>("my_name");
    if (n !== undefined && n !== null) return n;
    // the default: the browser's name (a new setup: "Chrome on Mac"), with " (2)" and up when a known device already has it
    const others = (await this.db.peers()).filter((p) => !p.removed && p.name !== null).map((p) => displayName(p.name!));
    return uniqueDefault((await this.db.meta<string>("default_name")) ?? platformLabel(this.p.platformName), others);
  }

  /** Each other device not removed (the Devices screen lists it), and whether it is under Paired devices there. */
  async labelDevices(): Promise<{ id: string; label: string; paired: boolean }[]> {
    const self = await this.self();
    const entries = await allEntries(this.p.storageLocal);
    const paired = (p: PeerRow) => !entries.has(p.id) && (!!p.missing || (p.pinned && !p.denies_me && !(p.approve_verified && p.get_after_verify && !p.approves_me) && p.ruling === "approved" && p.approves_me));
    return (await this.db.peers()).filter((p) => !p.removed && p.id !== self?.id).map((p) => ({ id: p.id, label: rowLabel(p), paired: paired(p) }));
  }

  /** Name-only places: each other device's name, with its ID on a clash (a paired device only with another paired device). */
  async nameOnlyLabels(): Promise<Map<string, string>> {
    return clashLabels(await this.labelDevices());
  }

  /** A device's name in a notification or menu (with its ID on a clash). */
  private async shortLabel(p: PeerRow | null | undefined): Promise<string> {
    return p ? ((await this.nameOnlyLabels()).get(p.id) ?? peerLabel(p)) : peerLabel(p);
  }

  async peerName(id: string): Promise<string> {
    return this.shortLabel(await this.db.peer(id));
  }

  // ---------------------------------------------------------------- receive

  /** engine.receive(M): the common receive pipeline (section 5). */
  async receive(m: string, src: Src = "push"): Promise<void> {
    if (isCheckPush(m)) return; // the relay server's test push: dropped silently
    const self = await this.self();
    if (!self) return;
    if (isPairWire(m)) {
      await this.lock.run(() => this.receivePair(m, self, src));
      return;
    }
    await this.receiveInner(m, self, src);
  }

  private async dropEvent(kind: "unreadable" | "invalid", peer: string | null, src: Src): Promise<void> {
    if (src === "returned" || src === "fetched") return;
    await this.addEvent(kind, peer);
    if (this.penalized && src === "push") this.p.notify("drop", T.appName, T.unreadable);
  }

  /** A message that could not be read; device status (logged in, logged out, rejected) is never a History row. */
  private async addEvent(kind: "unreadable" | "invalid", peer: string | null): Promise<number> {
    const t = now(this.p);
    if (kind === "unreadable" || kind === "invalid") {
      const top = (await this.db.history())[0];
      if (top && top.type === "event" && top.event === kind && top.peer === peer && top.id !== undefined) {
        top.count = (top.count ?? 1) + 1;
        top.received = t;
        await this.db.put("history", top);
        return top.id;
      }
    }
    const name = peer ? ((await this.db.peer(peer))?.name ?? null) : null;
    return this.db.addHistory({
      dir: "in",
      peer,
      peer_name: name,
      type: "event",
      event: kind,
      content: "",
      n: null,
      pairing_id: null,
      received: t,
      read: true,
      count: 1,
    } as HistoryRow);
  }

  private async receiveInner(m: string, self: SelfKeys, src: Src, onlyRemove?: string): Promise<void> {
    const r = await receiveDecide({
      enc: self.enc,
      id: self.id,
      m,
      pin: async (from) => {
        const p = await this.db.peer(from);
        if (!p || !p.pinned || !p.pairing_id) return null;
        return {
          id: p.id,
          sign_pub: p.sign_pub,
          enc_pub: p.enc_pub,
          pairing_id: p.pairing_id,
          ruling: p.ruling === "none" ? "unruled" : p.ruling,
          removed: p.removed,
        };
      },
      window: async (from) => (await this.db.replay(from)) ?? null,
      hasHistory: async (from, pid, n) => (await this.db.historyRowFor(from, pid, n)) !== undefined,
    });
    if (r.newer && src !== "returned" && src !== "fetched") await this.db.setMeta(NEWER_SEEN, true); // the popup asks for an update
    if (r.outcome === "unreadable" && r.ignored) {
      // unknown type: consume n like a handled message (known messages from "returned" and "fetched" never consume an unknown one), then do nothing
      if (r.ignored.consume && src !== "returned" && src !== "fetched") {
        const n = r.ignored.n;
        const pid = b64urlEncode((await this.db.peer(r.from!))!.pairing_id!);
        await this.db.acceptN(r.from!, pid, n, null, (s) => replayCheck(s, n), (s) => replayRecord(s, n));
      }
      return;
    }
    if (r.outcome === "unreadable") {
      if (r.badName && r.from && (await this.nameUnreadable(r.from, src))) return;
      if (r.unknownSender && src !== "returned" && src !== "fetched") await this.fetchTrigger();
      return this.dropEvent("unreadable", r.from, src);
    }
    if (src === "returned" && r.content.type !== "approve") return;
    if (r.outcome !== "accept") {
      if (r.outcome === "represent" && (r.content.type === "unknown" || r.content.type === "file")) return; // an unknown type never notifies
      if (r.outcome === "invalid") return this.dropEvent("invalid", r.from, src);
      if (r.outcome === "noop") {
        if (src === "push" && this.penalized) await this.representControl(r.content, r.from);
        return;
      }
      // represent: a seen n with a History row (bridge: silent no-op)
      const id = await this.db.historyRowFor(r.from, b64urlEncode((await this.db.peer(r.from))!.pairing_id!), r.n);
      if (src === "push" && id !== undefined) await this.represent(id);
      return;
    }
    const c = r.content;
    if (src === "fetched" && !(c.type === "remove" && c.id === onlyRemove)) return;
    const peer = (await this.db.peer(r.from))!;
    const pidB64 = b64urlEncode(r.pin.pairing_id);
    const row = c.type === "url" || c.type === "text" || c.type === "tel" ? this.inboundRow(peer, c.type, c.value, r.n, pidB64, c.id ?? null) : c.type === "unknown" ? this.unknownRow(peer, c.key, r.n, pidB64, c.id, c.json) : c.type === "file" ? this.fileRow(peer, c.value, r.n, pidB64, c.id ?? null) : null;
    // approve: the peer-row change commits with the replay record
    const peerFn = c.type === "approve" ? approveRow(r.n, r.name, r.pin.pairing_id) : undefined;
    const rec = await this.db.acceptN(r.from, pidB64, r.n, row, (s) => replayCheck(s, r.n), (s) => replayRecord(s, r.n), true, peerFn);
    if (rec.verdict !== "accept") return; // lost a race with a concurrent duplicate
    let cur = (await this.db.peer(r.from))!;
    if (cur.missing) {
      // a valid push from a peer marked missing clears the mark
      cur = (await this.db.updatePeer(r.from, (p) => (p ? { ...p, missing: false } : null))) ?? cur;
    }
    await this.act(c, r.n, cur, r.name, rec.rowId, src, self, rec.peer);
  }

  private inboundRow(peer: Pick<PeerRow, "id" | "name">, type: "url" | "text" | "tel", value: string, n: number, pidB64: string, mid: string | null, received = now(this.p)): HistoryRow {
    let t: HistoryRow["type"] = type;
    let content = value;
    if (type === "url") {
      const u = parseHttpUrl(value);
      if (u) content = u.href;
      else t = "text";
    } else if (type === "tel" && !isPhone(value)) t = "text";
    return {
      dir: "in",
      peer: peer.id,
      peer_name: peer.name,
      type: t,
      content,
      n,
      pairing_id: pidB64,
      received,
      read: false,
      mid,
    } as HistoryRow;
  }

  /** A received file: an unread row named by the name rule (receive time for a fallback name); the bytes come later. */
  private fileRow(peer: Pick<PeerRow, "id" | "name">, f: FileValue, n: number, pidB64: string, mid: string | null, t = now(this.p)): HistoryRow {
    const name = receivedName(f.name, t);
    return {
      dir: "in",
      peer: peer.id,
      peer_name: peer.name,
      type: "file",
      content: name,
      file: { ...f, name },
      fs: {},
      n,
      pairing_id: pidB64,
      received: t,
      read: false,
      mid,
    } as HistoryRow;
  }

  /** An unknown content type: an unread row with no content and no notification. */
  private unknownRow(peer: PeerRow, key: string, n: number, pidB64: string, mid: string | null, json: string): HistoryRow {
    return {
      dir: "in",
      peer: peer.id,
      peer_name: peer.name,
      type: "unknown",
      utype: key,
      json,
      content: "",
      n,
      pairing_id: pidB64,
      received: now(this.p),
      read: false,
      mid,
    } as HistoryRow;
  }

  private async act(
    c: Content,
    n: number,
    peer: PeerRow,
    name: string | null,
    rowId: number | undefined,
    src: Src,
    self: SelfKeys,
    applied?: PeerRow | null,
  ): Promise<void> {
    switch (c.type) {
      case "url":
      case "text":
      case "tel": {
        if (rowId === undefined) return;
        const row = (await this.db.get<HistoryRow>("history", rowId))!;
        if (row.type === "url" && (await this.tryAutoOpen(row))) return;
        await this.notifyRow(row);
        await this.updateBadge();
        return;
      }
      case "unknown":
        await this.updateBadge(); // the badge as for text; no notification
        return;
      case "file": {
        if (rowId === undefined) return;
        const row = (await this.db.get<HistoryRow>("history", rowId))!;
        // a file already past expires on arrival gets only its row
        if (Math.floor(now(this.p) / 1000) < c.value.expires) await this.notifyRow(row);
        await this.updateBadge();
        await this.files?.received(rowId);
        return;
      }
      case "approve": {
        // the peer row was updated with the replay record (approveRow)
        const row = applied ?? peer;
        if (row.ruling === "approved") {
          await this.p.storageLocal.remove([pairKeyOf(peer.id)]);
          if (src === "push") this.p.notify("a:" + peer.id, T.appName, T.approved(await this.shortLabel(row)));
          await this.rebuildMenus();
        }
        return;
      }
      case "rename": {
        if (name !== null) await this.db.updatePeer(peer.id, (p) => (p && n > p.name_n ? { ...p, name, name_n: n } : null));
        if (src === "push") this.p.notify("peerchg", T.appName, T.peerChanged);
        await this.rebuildMenus();
        return;
      }
      case "remove": {
        if (c.id === self.id) {
          await this.removalSignal("removed");
          return;
        }
        const target = await this.db.peer(c.id);
        if (target) await this.markRemoved(target);
        if (src === "push") this.p.notify("peerchg", T.appName, T.peerChanged);
        await this.rebuildMenus();
        return;
      }
      case "delete":
        await this.removalSignal("deleted");
        return;
      case "del": {
        // always obeyed, whatever this device's Sync deletions setting; no notification on this platform
        const gone = await this.db.deleteHistoryWhere((r) => !!r.mid && c.ids.includes(r.mid));
        for (const id of gone) this.p.clearNotification("h:" + id);
        if (gone.length) await this.updateBadge();
        return;
      }
      case "logout":
      case "login": {
        await this.db.updatePeer(peer.id, (p) => (p && n > p.logout_n ? { ...p, logged_out: c.type === "logout", logout_n: n } : null));
        if (this.penalized && src === "push") {
          const nm = await this.shortLabel(peer);
          this.p.notify("d:" + peer.id, T.appName, c.type === "logout" ? T.loggedOutRecv(nm) : T.loggedInRecv(nm));
        }
        await this.rebuildMenus();
        return;
      }
      case "deny": {
        await this.db.updatePeer(peer.id, (p) => (p ? { ...p, denies_me: true, approves_me: false } : null));
        await this.p.storageLocal.remove([pairKeyOf(peer.id)]);
        if (this.penalized && src === "push") this.p.notify("d:" + peer.id, T.appName, T.denied(await this.shortLabel(peer)));
        await this.rebuildMenus();
        return;
      }
    }
  }

  private async representControl(c: Content, from: string): Promise<void> {
    const nm = await this.peerName(from);
    if (c.type === "approve") this.p.notify("a:" + from, T.appName, T.approved(nm));
    else if (c.type === "rename" || c.type === "remove") this.p.notify("peerchg", T.appName, T.peerChanged);
    else if (c.type === "logout" || c.type === "login" || c.type === "deny") {
      const text = c.type === "logout" ? T.loggedOutRecv(nm) : c.type === "login" ? T.loggedInRecv(nm) : T.denied(nm);
      this.p.notify("d:" + from, T.appName, text);
    }
  }

  private async represent(rowId: number): Promise<void> {
    const row = await this.db.get<HistoryRow>("history", rowId);
    if (row) await this.notifyRow(row);
  }

  private async notifyRow(row: HistoryRow): Promise<void> {
    const peer = row.peer ? await this.db.peer(row.peer) : undefined;
    const show = (await this.settings()).allowContent && peer?.allow_content !== false;
    // Title: the sender's device name in quotes; body: the message. Hidden content keeps the app name over "New message from".
    const from = await this.shortLabel(peer);
    if (show) this.p.notify("h:" + row.id, quoted(from), ellipsize(row.content, 120));
    else this.p.notify("h:" + row.id, T.appName, T.newMessageFrom(from));
  }

  /** Auto-open rules (section 9). Returns true when the tab was opened. */
  private async tryAutoOpen(row: HistoryRow): Promise<boolean> {
    const s = await this.settings();
    if (!s.autoOpen) return false;
    const u = parseHttpUrl(row.content);
    if (!u || !autoOpenAllowed(u)) return false;
    const t = now(this.p);
    const recent = ((await this.db.meta<number[]>("auto_open")) ?? []).filter((x) => t - x < AUTO_OPEN_WINDOW_MS);
    if (recent.length >= AUTO_OPEN_MAX) return false;
    let opened = false;
    try {
      opened = await this.p.autoOpenTab(u.href);
    } catch {
      opened = false;
    }
    if (!opened) return false;
    recent.push(t);
    await this.db.setMeta("auto_open", recent);
    row.read = true;
    await this.db.put("history", row);
    return true;
  }

  async updateBadge(): Promise<void> {
    const n = (await this.db.history()).filter((h) => h.dir === "in" && h.type !== "event" && !h.read).length;
    this.p.setBadge(n > 0 ? String(n) : "");
  }

  // ---------------------------------------------------------- pair receive

  private async pairNotice(pk: string, text: string, title: string = T.appName): Promise<void> {
    this.p.notify("p:" + pk, title, text);
  }

  private async receivePair(m: string, self: SelfKeys, src: Src): Promise<void> {
    if (src === "returned") return;
    const msg = await openPair(self.enc, self.id, m);
    if (!msg) return this.dropEvent("unreadable", null, src);
    const from = b64urlEncode(msg.fromId);
    const acct = accountOf(b64urlDecode(self.id));
    const e = await getEntry(this.p.storageLocal, from);
    // the kind must fit the receiver state: reply on an N entry, open on an X entry, commit any
    const expected = msg.body.kind === "commit" ? "commit" : e?.role === "N" ? "reply" : e?.role === "X" ? "open" : null;
    // (the open's c_N check runs in onOpen, where a mismatch aborts the entry visibly)
    if (from === self.id || !expected || !(await pairAcceptable(msg, acct, expected))) return this.dropEvent("unreadable", null, src);
    const b = msg.body;
    if (b.kind === "commit") return this.onCommit(from, b.c_N, self, src, false);
    if (b.kind === "reply") return this.onReply(from, b.sign_pub, b.enc_pub, b.r, self, src);
    return this.onOpen(from, b.sign_pub, b.enc_pub, b.r, self, src);
  }

  private async decideInput(from: string, cN: Uint8Array, self: SelfKeys) {
    const entries = await allEntries(this.p.storageLocal);
    const e = entries.get(from) ?? null;
    const peer = await this.db.peer(from);
    const listed = (await this.db.meta<string[]>("listed")) ?? [];
    const auto = ((await this.p.storageLocal.get([PAIR_AUTO]))[PAIR_AUTO] as number[] | undefined) ?? [];
    return {
      entries,
      auto,
      input: {
        myId: b64urlDecode(self.id),
        fromId: b64urlDecode(from),
        c_N: cN,
        entry: e ? { role: e.role, state: e.state, c_N: b64urlDecode(e.c_N), authorized: !!e.authorized } : null,
        pinned: !!peer?.pinned,
        approved: peer?.ruling === "approved",
        approveVerified: !!peer?.approve_verified,
        lastGetApprovesMe: peer?.approve_verified && peer.get_after_verify ? peer.approves_me : null,
        inLastList: listed.includes(from) && !!peer && !peer.removed,
        fetched: false,
        openEntries: [...entries.values()].length,
        capTimestamps: auto,
        now: now(this.p),
      },
    };
  }

  private async onCommit(from: string, cN: Uint8Array, self: SelfKeys, src: Src, afterFetch: boolean): Promise<void> {
    const { input, auto } = await this.decideInput(from, cN, self);
    const d: PairDecision = pairDecide({ ...input, fetched: afterFetch });
    const pkX = await pairingKey(b64urlDecode(from), b64urlDecode(self.id)); // sender is N
    const name = await this.halfName(from);
    // the device is named in the notice when it has a name; else the generic text
    const fromRow = await this.db.peer(from);
    const known = fromRow?.name;
    const commitText = known ? T.wantsToPair(displayName(known)) : T.pairCommit;
    // a device with no name yet: "A new device wants to pair" over its platform and ID
    const commitNotice = (pk: string) => (!known && fromRow ? this.pairNotice(pk, T.pairNewBody(fromRow.platform, deviceId(b64urlDecode(from))), T.pairNewTitle) : this.pairNotice(pk, commitText));
    switch (d.action) {
      case "fetch":
        // no GET /peers ran (a server wait or a failure): keep the commit for the next fetch, never drop it
        if (!(await this.fetchPeersNow().catch(() => false))) return this.holdCommit(from, cN, src);
        return this.onCommit(from, cN, self, src, true);
      case "drop":
        return this.dropEvent("unreadable", null, src);
      case "abort": {
        // step 8: drop the pin this pairing made; keep the ruling
        const ruling = (await this.db.peer(from))?.ruling;
        await this.endEntry(from, T.pairFailed(name), true);
        if (ruling) await this.db.updatePeer(from, (p) => (p ? { ...p, ruling } : null));
        // the old entry is gone: decide the new commit on its own
        return this.onCommit(from, cN, self, src, afterFetch);
      }
      case "notice": {
        if (d.notice === "half") {
          const cur = await getEntry(this.p.storageLocal, from);
          if (cur && !cur.half) await this.p.storageLocal.set({ [pairKeyOf(from)]: { ...cur, half: true } satisfies PairEntry });
          else if (!cur) await this.p.storageLocal.set({ [PAIR_AGAIN_PREFIX + from]: true });
          return this.pairNotice(pkX, T.pairHalf(name));
        }
        if (d.notice === "crossing") {
          const pkN = await pairingKey(b64urlDecode(self.id), b64urlDecode(from));
          await this.pairNotice(pkN, T.pairCrossing(name));
          // the higher id may never have got our commit: send it again so it replies
          return this.resendCommit(from, self);
        }
        const e = await getEntry(this.p.storageLocal, from);
        if (e && e.state === "shown" && e.fingerprint) return this.pairNotice(e.pk, T.pairOpen(e.fingerprint));
        return commitNotice(e?.pk ?? pkX);
      }
      case "resend": {
        await commitNotice(pkX);
        await this.sendReply(from, true);
        return;
      }
      case "prompt":
      case "reply": {
        const t = now(this.p);
        const entry: PairEntry = {
          role: "X",
          state: "prompted",
          pk: pkX,
          r: b64urlEncode(randomBytes(32)),
          c_N: b64urlEncode(cN),
          started: t,
          authorized: d.action === "reply",
          unsent: d.action === "reply",
          ...(d.action === "reply" ? { wait_from: t } : {}),
        };
        // one storage.local.set with both keys; the cap counts when the entry persists
        const items: Record<string, unknown> = { [pairKeyOf(from)]: entry };
        if (d.action === "reply" && d.counted) {
          items[PAIR_AUTO] = [...auto.filter((x) => t - x < AUTO_REPLY_WINDOW_MS), t];
        }
        await this.p.storageLocal.remove([PAIR_MSG_PREFIX + from]);
        await this.p.storageLocal.set(items);
        await this.clearDenied(from);
        await commitNotice(pkX);
        if (d.action === "reply") await this.sendReply(from, true);
        return;
      }
    }
  }

  /** Crossing: the same stored commit once more; no 60 s Send again wait, a server wait is kept. */
  private async resendCommit(x: string, self: SelfKeys): Promise<void> {
    const e = await getEntry(this.p.storageLocal, x);
    if (!e || e.role !== "N" || e.state !== "committed") return;
    const t = now(this.p);
    if (e.not_before && t < e.not_before) {
      this.p.alarmAt("pair:" + x, e.not_before);
      return;
    }
    await this.sendStored(x, "commit", self);
  }

  private async holdCommit(from: string, cN: Uint8Array, src: Src): Promise<void> {
    const held = ((await this.p.storageLocal.get([PAIR_HELD]))[PAIR_HELD] as HeldCommit[] | undefined) ?? [];
    const next = [...held.filter((h) => h.from !== from), { from, c_N: b64urlEncode(cN), src }].slice(-MAX_OPEN_ENTRIES);
    await this.p.storageLocal.set({ [PAIR_HELD]: next });
    await this.db.setMeta("fetch_pending", true);
    const nb = await this.netNotBefore();
    this.p.alarmAt("fetch", nb > now(this.p) ? nb : now(this.p) + this.retryFirstMs()); // a server wait wins over the local wait
  }

  /** Held commits, decided again after a GET /peers that ran (an unlisted sender is dropped then). */
  private async replayHeld(): Promise<void> {
    const held = ((await this.p.storageLocal.get([PAIR_HELD]))[PAIR_HELD] as HeldCommit[] | undefined) ?? [];
    if (!held.length) return;
    await this.p.storageLocal.remove([PAIR_HELD]);
    const self = await this.self();
    if (!self) return;
    for (const h of held) await this.onCommit(h.from, b64urlDecode(h.c_N), self, h.src, true).catch(() => undefined);
  }

  private async halfName(id: string): Promise<string> {
    const p = await this.db.peer(id);
    return peerLabel(p);
  }

  /** X: send (or re-send) the reply of an authorized entry, same r_X. */
  /** tap: a popup or full tab (tab: its tab id) waits to show the error; a tap that joins a running send counts too. */
  sendReply(from: string, auto = false, tap = false, tab?: number): Promise<PairPost | null> {
    let run = this.replying.get(from);
    if (!run) {
      const r: ReplyRun = { p: Promise.resolve(null) };
      this.replying.set(from, r);
      r.p = this.doSendReply(from, auto, r).finally(() => this.replying.delete(from));
      run = r;
    }
    if (!tap) return run.p;
    const r = run;
    r.tap = { tab };
    return r.p.then((res) => (r.notified ? null : res)); // the notification showed the error: not again
  }

  private replying = new Map<string, ReplyRun>();

  private async doSendReply(from: string, auto: boolean, run: ReplyRun): Promise<PairPost | null> {
    const self = await this.self();
    const e = await getEntry(this.p.storageLocal, from);
    const peer = await this.db.peer(from);
    if (!self || !e || e.role !== "X" || !e.authorized || !peer) return null;
    if (e.not_before && now(this.p) < e.not_before) {
      this.p.alarmAt("pair:" + from, e.not_before);
      return { result: "429", err: this.heldError(e.not_before) }; // a tap shows why nothing was sent
    }
    let msg = e.msg;
    if (!msg) {
      msg = await encodePair(b64urlDecode(self.id), { kind: "reply", sign_pub: self.sign_pub, enc_pub: self.enc_pub, r: b64urlDecode(e.r) }, from, peer.enc_pub);
    }
    const res = await this.postPair(from, "reply", msg, self);
    const cur = await getEntry(this.p.storageLocal, from);
    if (!cur) return res;
    const upd: PairEntry = { ...cur, msg, last_send: now(this.p), last_result: res.result };
    if (res.result === "sent") {
      upd.unsent = false;
      if (upd.state === "prompted") upd.state = "replied";
      if (upd.reply_tries || upd.reply_fail_at) {
        delete upd.reply_tries;
        delete upd.reply_fail_at;
        delete upd.reply_gave_up;
        this.p.clearAlarm("pair:" + from);
      }
    } else {
      upd.reply_fail_at ??= now(this.p);
      const end = upd.reply_fail_at + REPLY_RETRY_FOR_MS; // the last resend runs at this time at the latest
      const within = now(this.p) < end;
      if (res.notBefore) {
        upd.not_before = res.notBefore;
        if (within && res.notBefore <= end) this.p.alarmAt("pair:" + from, res.notBefore); // a server wait past the end: no more resends
      } else if (upd.unsent) {
        const n = upd.reply_tries ?? 0;
        upd.reply_tries = n + 1;
        if (within && auto && n === 0) {
          // the first failure of a run: one more send at once, no timer
          await this.p.storageLocal.set({ [pairKeyOf(from)]: upd });
          return this.doSendReply(from, false, run);
        }
        // a first failure not sent by itself (a tap, an open): the first wait; the last wait is cut to the end (Chrome runs it 30 s ahead at the soonest)
        if (within) this.p.alarmAt("pair:" + from, Math.min(now(this.p) + this.retryWait(Math.max(n - 1, 0)), end));
      }
      // the automatic resends end here (the hour is over, or a server wait ends after it): the pairing error, once
      if (upd.unsent && !upd.reply_gave_up && (!within || (res.notBefore !== undefined && res.notBefore > end))) {
        upd.reply_gave_up = true;
        const err = res.err ?? new ReasonError(sendResultText("", res.result).split("\n")[1]);
        // a tap in an open view shows the error there (pairSent): no notification as well
        const view = run.tap;
        if (!view || !((await this.p.viewOpen?.(view.tab).catch(() => true)) ?? true)) {
          run.notified = true;
          this.p.notify("d:" + from, T.appName, failText("pair", err, { name: await this.halfName(from) }));
        }
      }
    }
    await this.p.storageLocal.set({ [pairKeyOf(from)]: upd });
    return res;
  }

  private async postPair(x: string, kind: "commit" | "reply" | "open", c: string, self: SelfKeys): Promise<PairPost> {
    try {
      const r = await this.api.call("POST", "/pair/" + x, { signer: this.signerOf(self), body: { k: kind, c } });
      await this.afterSignedReply(r);
      return { result: typeof r.json.r === "string" ? r.json.r : "failed" };
    } catch (e) {
      return { ...(await this.callFailure(e)), err: e };
    }
  }

  /** The error a tapped pairing send shows while the relay server asked to wait (until ms). */
  private heldError(until: number): ApiError {
    return new ApiError(429, "wait", {}, Math.ceil((until - now(this.p)) / 1000));
  }

  /** A tapped pairing send that did not reach the device throws, so the click shows why. */
  private pairSent(res: PairPost | null): void {
    if (!res || res.result === "sent") return;
    if (res.err !== undefined) throw res.err;
    throw new ReasonError(sendResultText("", res.result).split("\n")[1]);
  }

  private async callFailure(e: unknown): Promise<{ result: string; notBefore?: number }> {
    if (e instanceof ApiError) {
      if (e.status === 426) return { result: UPDATE_REQUIRED };
      if (e.status === 401 && e.error === "unknown peer") await this.removalSignal("removed");
      if ((e.status === 429 || e.status === 503) && e.retryAfter !== null) {
        return { result: String(e.status), notBefore: now(this.p) + e.retryAfter * 1000 };
      }
      return { result: e.status === 0 ? "network" : String(e.status) + (e.error ? " " + e.error : "") };
    }
    return { result: "error" };
  }

  private async onReply(from: string, sp: Uint8Array, ep: Uint8Array, rX: Uint8Array, self: SelfKeys, src: Src): Promise<void> {
    const e = await getEntry(this.p.storageLocal, from);
    const peer = await this.db.peer(from);
    if (!e || e.role !== "N" || !peer || !(await isValidPub(sp)) || !(await isValidPub(ep))) return this.dropEvent("unreadable", null, src);
    const rN = b64urlDecode(e.r);
    const pid = await pairingId(rN, rX);
    if (e.state !== "committed") {
      // idempotent: a redelivered reply after the pin and the state write
      if (e.state === "shown" && peer.pinned && peer.pairing_id && equal(peer.pairing_id, pid)) return;
      return this.dropEvent("unreadable", null, src);
    }
    await this.db.pin(from, sp, ep, pid, peer);
    const fp = await pairingFingerprint(self.sign_pub, self.enc_pub, sp, ep, rN, rX);
    const open = await encodePair(b64urlDecode(self.id), { kind: "open", sign_pub: self.sign_pub, enc_pub: self.enc_pub, r: rN }, from, ep);
    const shown: PairEntry = {
      ...e,
      state: "shown",
      fingerprint: fp,
      keys: { sign_pub: b64urlEncode(sp), enc_pub: b64urlEncode(ep) },
      msg: open,
    };
    await this.p.storageLocal.set({ [pairKeyOf(from)]: shown });
    // Chrome: no notice for a reply on N; Firefox shows one (same id p:pk)
    if (this.penalized && src === "push") await this.pairNotice(e.pk, T.pairReply);
    const res = await this.postPair(from, "open", open, self);
    const cur = await getEntry(this.p.storageLocal, from);
    if (cur) {
      const upd: PairEntry = { ...cur, last_send: now(this.p), last_result: res.result };
      if (res.notBefore) upd.not_before = res.notBefore;
      await this.p.storageLocal.set({ [pairKeyOf(from)]: upd });
    }
  }

  private async onOpen(from: string, sp: Uint8Array, ep: Uint8Array, rN: Uint8Array, self: SelfKeys, src: Src): Promise<void> {
    const e = await getEntry(this.p.storageLocal, from);
    const peer = await this.db.peer(from);
    if (!e || e.role !== "X" || !peer) return this.dropEvent("unreadable", null, src);
    if (e.state === "shown") {
      if (e.keys && e.keys.sign_pub === b64urlEncode(sp) && e.keys.enc_pub === b64urlEncode(ep) && e.fingerprint) {
        return this.pairNotice(e.pk, T.pairOpen(e.fingerprint));
      }
      return this.dropEvent("unreadable", null, src);
    }
    // an authorized entry still marked prompted got its reply through, so the open is for it too
    if (e.state !== "replied" && !(e.state === "prompted" && e.authorized)) return this.dropEvent("unreadable", null, src);
    const c = await commitHash(sp, ep, rN);
    if (!equal(c, b64urlDecode(e.c_N)) || !(await isValidPub(sp)) || !(await isValidPub(ep))) {
      await this.endEntry(from, T.pairFailed(await this.halfName(from)), false);
      return this.dropEvent("unreadable", null, src);
    }
    const rX = b64urlDecode(e.r);
    const pid = await pairingId(rN, rX);
    await this.db.pin(from, sp, ep, pid, peer);
    const fp = await pairingFingerprint(sp, ep, self.sign_pub, self.enc_pub, rN, rX);
    await this.p.storageLocal.set({
      [pairKeyOf(from)]: { ...e, state: "shown", msg: undefined, unsent: false, fingerprint: fp, keys: { sign_pub: b64urlEncode(sp), enc_pub: b64urlEncode(ep) } } satisfies PairEntry,
    });
    await this.pairNotice(e.pk, T.pairOpen(fp));
  }

  /** A new pairing with a rejected device ends the rejection: the device shows in the list again. */
  private async clearDenied(x: string): Promise<void> {
    await this.db.updatePeer(x, (p) => (p && p.ruling === "denied" ? { ...p, ruling: "none" } : null));
  }

  /** Ends a pairing entry (r wiped). dropPin: also drop any pin made by this pairing. */
  /** An approve whose name entry did not open: the pairing fails here and the old approval is withdrawn. False when no pairing is open. */
  private async nameUnreadable(x: string, src: Src): Promise<boolean> {
    const peer = await this.db.peer(x);
    if (!peer || !peer.pinned || peer.approve_verified) return false;
    const text = T.pairNameUnreadable(peer.platform);
    await this.lock.run(() => this.endEntry(x, text, true));
    await this.rebuildMenus();
    await this.reconcileAllow().catch(() => undefined);
    if (src === "push") this.p.notify("d:" + x, T.appName, text);
    return true;
  }

  private async endEntry(id: string, message: string | null, dropPin: boolean): Promise<void> {
    await this.p.storageLocal.remove([pairKeyOf(id)]);
    if (message) await this.p.storageLocal.set({ [PAIR_MSG_PREFIX + id]: message });
    if (dropPin) {
      const peer = await this.db.peer(id);
      if (peer && peer.pinned && !peer.approve_verified) await this.db.unpin(id);
    }
  }

  // ------------------------------------------------------- pairing actions

  /** [Pair] on an unpinned row (step 2). */
  async pairStart(x: string): Promise<void> {
    await this.lock.run(async () => {
      const self = await this.self();
      const peer = await this.db.peer(x);
      if (!self || !peer || peer.removed) throw new ReasonError(R.noLongerOnAccount);
      if (peer.pinned) throw new ReasonError(R.alreadyPaired);
      if (await getEntry(this.p.storageLocal, x)) throw new ReasonError(R.pairingOpen);
      const rN = randomBytes(32);
      const cN = await commitHash(self.sign_pub, self.enc_pub, rN);
      const msg = await encodePair(b64urlDecode(self.id), { kind: "commit", c_N: cN }, x, peer.enc_pub);
      const e: PairEntry = {
        role: "N",
        state: "committed",
        pk: await pairingKey(b64urlDecode(self.id), b64urlDecode(x)),
        r: b64urlEncode(rN),
        c_N: b64urlEncode(cN),
        started: now(this.p),
        msg,
      };
      await this.p.storageLocal.remove([PAIR_MSG_PREFIX + x, PAIR_AGAIN_PREFIX + x]);
      await this.p.storageLocal.set({ [pairKeyOf(x)]: e });
      await this.clearDenied(x);
      this.pairSent(await this.sendStored(x, "commit", self));
    });
  }

  private async sendStored(x: string, kind: "commit" | "open", self: SelfKeys): Promise<PairPost | null> {
    const e = await getEntry(this.p.storageLocal, x);
    if (!e || !e.msg) return null;
    const res = await this.postPair(x, kind, e.msg, self);
    const cur = await getEntry(this.p.storageLocal, x);
    if (!cur) return res;
    const upd: PairEntry = { ...cur, last_send: now(this.p), last_result: res.result };
    if (res.notBefore) upd.not_before = res.notBefore;
    await this.p.storageLocal.set({ [pairKeyOf(x)]: upd });
    return res;
  }

  /** [Send again] on N: same commit (committed) or same open (shown); 60 s after the last send. */
  async pairSendAgain(x: string): Promise<void> {
    const self = await this.self();
    const e = await getEntry(this.p.storageLocal, x);
    if (!self || !e || e.role !== "N") return;
    const t = now(this.p);
    if (e.last_send && t - e.last_send < SEND_AGAIN_MS) return;
    if (e.not_before && t < e.not_before) {
      this.p.alarmAt("pair:" + x, e.not_before);
      throw this.heldError(e.not_before);
    }
    if (e.state === "committed") this.pairSent(await this.sendStored(x, "commit", self));
    else if (e.state === "shown" && !(await this.db.peer(x))?.approve_verified) this.pairSent(await this.sendStored(x, "open", self));
  }

  /** [Try again] on a No reply row: the waiting step (N: commit, X: reply) now, no 60 s wait; a server wait is kept. */
  async pairTryAgain(x: string, tab?: number): Promise<void> {
    const self = await this.self();
    const e = await getEntry(this.p.storageLocal, x);
    const t = now(this.p);
    if (!self || !e || !noReply(e, t)) return;
    if (e.not_before && t < e.not_before) {
      this.p.alarmAt("pair:" + x, e.not_before);
      throw this.heldError(e.not_before);
    }
    await this.p.storageLocal.set({ [pairKeyOf(x)]: { ...e, wait_from: t } satisfies PairEntry });
    this.pairSent(e.role === "N" ? await this.sendStored(x, "commit", self) : await this.sendReply(x, false, true, tab));
  }

  /**
   * Popup open, Refresh: each pairing that waits on the other device sends its own last message
   * again (N committed: commit; N shown: open; X replied: reply), 60 s after the last send and
   * never inside a server wait, so a lost push is answered again (rule a).
   */
  async resendWaiting(): Promise<void> {
    const self = await this.self();
    if (!self) return;
    const t = now(this.p);
    for (const [x, e] of await allEntries(this.p.storageLocal)) {
      if ((e.last_send && t - e.last_send < SEND_AGAIN_MS) || (e.not_before && t < e.not_before)) continue;
      if (e.role === "N" && e.state === "committed") await this.sendStored(x, "commit", self);
      else if (e.role === "N" && e.state === "shown" && !(await this.db.peer(x))?.approve_verified) await this.sendStored(x, "open", self);
      else if (e.role === "X" && e.state === "replied") await this.sendReply(x);
    }
  }

  /** [Reply] tap on a prompted X entry (not counted in the cap). */
  async pairReplyTap(x: string, tab?: number): Promise<void> {
    await this.lock.run(async () => {
      const e = await getEntry(this.p.storageLocal, x);
      if (!e || e.role !== "X" || e.state !== "prompted") return;
      await this.p.storageLocal.set({ [pairKeyOf(x)]: { ...e, authorized: true, unsent: true, wait_from: now(this.p) } satisfies PairEntry });
    });
    this.pairSent(await this.sendReply(x, false, true, tab));
  }

  /** Approve on a peer in state shown (step 7). */
  async approve(x: string): Promise<string> {
    const self = await this.self();
    const e = await getEntry(this.p.storageLocal, x);
    let peer = await this.db.peer(x);
    if (!self || !peer || !peer.pinned || !peer.pairing_id) throw new ReasonError(R.notAtCodeCheck);
    if (e && e.state !== "shown") throw new ReasonError(R.notAtCodeCheck);
    // field-level update on the current row: a concurrent pushed approve or reserveN is kept
    peer =
      (await this.db.updatePeer(x, (cur) => {
        if (!cur) return null;
        const r: PeerRow = { ...cur, ruling: "approved", denies_me: false };
        if (r.pending_approve_n > 0) return { ...r, approves_me: true, approve_verified: true, get_after_verify: false, pending_approve_n: 0 };
        return r;
      })) ?? peer;
    const name = await this.myName();
    // the default name goes out now: keep it, so a later clash suffix does not change it
    if (!(await this.db.meta<string>("my_name"))) await this.db.setMeta("my_name", name);
    const body = await this.buildApprove(x, self, name);
    if (e) await this.p.storageLocal.set({ [pairKeyOf(x)]: { ...e, approved: true, approve_body: body, approve_name: name } satisfies PairEntry });
    if (peer.approve_verified) await this.p.storageLocal.remove([pairKeyOf(x)]);
    try {
      return await this.postApprove(x, body, self);
    } finally {
      await this.rebuildMenus();
    }
  }

  private async buildApprove(x: string, self: SelfKeys, name: string): Promise<string> {
    const peer = (await this.db.peer(x))!;
    const n = await this.db.reserveN(x);
    const entry = await makeNameEntry(self.sign.privateKey, self.id, x, peer.pairing_id!, n, name);
    const c = await encodeInner({
      signKey: self.sign.privateKey,
      fromId: b64urlDecode(self.id),
      pairingId: peer.pairing_id!,
      keys: { sign_pub: self.sign_pub, enc_pub: self.enc_pub },
      json: buildJson(n, { type: "approve", entry }),
      recipientId: x,
      recipientEncPub: peer.enc_pub,
    });
    const nameCt = await sealNameEntry(entry, x, peer.enc_pub);
    return JSON.stringify({ c, name: nameCt });
  }

  /** POST /approve with stored bytes; the allow set gets x BEFORE the POST. */
  private async postApprove(x: string, body: string, self: SelfKeys, quiet = false): Promise<string> {
    const allow = await getAllowSet(this.p.storageLocal);
    if (!allow.includes(x)) await this.p.storageLocal.set({ [ALLOW_SET]: [...allow, x] });
    let result: string;
    let notBefore: number | undefined;
    let failure: unknown = null;
    let built = body;
    let calls = 0;
    try {
      const r = await this.api.call("POST", "/approve/" + x, {
        signer: this.signerOf(self),
        // first try: the stored bytes; after a 401 "clock skew": a new n, re-encrypted
        build: async () => {
          if (calls++ > 0) built = await this.buildApprove(x, self, await this.myName());
          return JSON.parse(built) as unknown;
        },
      });
      await this.afterSignedReply(r);
      result = typeof r.json.r === "string" ? r.json.r : "failed";
      if (typeof r.json.c === "string") await this.receive(r.json.c, "returned");
    } catch (err) {
      if (err instanceof ApiError && err.error === "clock skew twice") result = T.clockOff;
      else {
        const f = await this.callFailure(err);
        result = f.result;
        notBefore = f.notBefore;
      }
      if (quiet) return result;
      failure = err;
    }
    const e = await getEntry(this.p.storageLocal, x);
    if (e) {
      const upd: PairEntry = { ...e, approve_result: result, approve_last: now(this.p), approve_body: built };
      if (notBefore) upd.not_before = notBefore;
      await this.p.storageLocal.set({ [pairKeyOf(x)]: upd });
    }
    if (result === "denied") {
      await this.db.updatePeer(x, (p) => (p ? { ...p, denies_me: true } : null));
      await this.p.storageLocal.remove([pairKeyOf(x)]);
    }
    if (failure !== null) throw failure; // the click shows why
    return result;
  }

  /** Re-fetch while waiting: same bytes, or a fresh approve after a rename. */
  async refetchWaiting(): Promise<void> {
    for (const [x, e] of await allEntries(this.p.storageLocal)) {
      if (e.approved && e.approve_body) await this.refetchOne(x);
    }
  }

  /** One re-send of POST /approve/$X for a "Waiting for $X" row; maps the result for pairTimeout. */
  private async refetchOne(x: string): Promise<ResendResult> {
    const self = await this.self();
    const e = await getEntry(this.p.storageLocal, x);
    const peer = await this.db.peer(x);
    if (!self || !e || !e.approve_body || !peer) return null;
    if (peer.approve_verified) return "200_c_verified";
    if ((await this.regState()) !== "registered") return "logged out";
    let body = e.approve_body;
    const name = await this.myName();
    if (e.approve_name !== name) {
      body = await this.buildApprove(x, self, name);
      await this.p.storageLocal.set({ [pairKeyOf(x)]: { ...e, approve_body: body, approve_name: name } satisfies PairEntry });
    }
    const result = await this.postApprove(x, body, self, true);
    if ((await this.db.peer(x))?.approve_verified) return "200_c_verified";
    if (result === "network") return "offline";
    if (result.startsWith("401 logged out")) return "logged out";
    if (result.startsWith("429")) return "429";
    if (/^5[0-9][0-9]/.test(result)) return "5xx";
    if (/^[0-9]{3}/.test(result)) return "200_other";
    return "200_other";
  }

  /** Deny on an unpinned row or a pairing in state shown. */
  async deny(x: string): Promise<string> {
    const self = await this.self();
    const peer = await this.db.peer(x);
    if (!self || !peer) throw new ReasonError(R.noLongerOnAccount);
    const pid = peer.pairing_id ?? new Uint8Array(8);
    const n = await this.db.reserveN(x);
    const c = await encodeInner({
      signKey: self.sign.privateKey,
      fromId: b64urlDecode(self.id),
      pairingId: pid,
      json: buildJson(n, { type: "deny" }),
      recipientId: x,
      recipientEncPub: peer.enc_pub,
    });
    await this.p.storageLocal.remove([pairKeyOf(x), PAIR_AGAIN_PREFIX + x]);
    if (peer.pinned) await this.db.unpin(x);
    await this.db.updatePeer(x, (p) => (p ? { ...p, ruling: "denied" } : null));
    let result: string;
    let failure: unknown = null;
    try {
      const r = await this.api.call("POST", "/deny/" + x, { signer: this.signerOf(self), body: { c } });
      result = typeof r.json.r === "string" ? r.json.r : "failed";
    } catch (e) {
      result = (await this.callFailure(e)).result;
      failure = e;
    }
    await this.rebuildMenus();
    // Reject on a device paired before: the old approval is withdrawn too
    if (peer.pinned) await this.reconcileAllow().catch(() => undefined);
    if (failure !== null) throw failure; // the click shows why; the row stays rejected here
    return result;
  }

  /** Cancel pairing: local drop, then the allow reconcile. */
  async cancelPairing(x: string): Promise<void> {
    await this.lock.run(async () => {
      await this.p.storageLocal.remove([pairKeyOf(x), PAIR_MSG_PREFIX + x, PAIR_AGAIN_PREFIX + x]);
      this.p.clearAlarm("pair:" + x);
      const peer = await this.db.peer(x);
      if (peer && peer.pinned) await this.db.unpin(x);
    });
    await this.rebuildMenus();
    await this.reconcileAllow();
  }

  /** [Pair]: on a device paired before (it wants to pair again, or it rejected this one) the old pairing is cancelled first. */
  async pair(x: string): Promise<void> {
    const peer = await this.db.peer(x);
    if (peer?.pinned && !(peer.ruling === "approved" && peer.approves_me)) return this.pairAgain(x);
    return this.pairStart(x);
  }

  /** Pair on a half-state row: Cancel pairing (local drop + allow reconcile), then a new pairing. */
  async pairAgain(x: string): Promise<void> {
    if (this.pairingAgain.has(x)) return; // a second click while it runs
    this.pairingAgain.add(x);
    try {
      await this.cancelPairing(x);
      await this.pairStart(x);
    } finally {
      this.pairingAgain.delete(x);
    }
  }

  /** Allow reconcile: withdraw every id in the allow set with no pin. */
  async reconcileAllow(): Promise<void> {
    const self = await this.self();
    if (!self) return;
    const set = await getAllowSet(this.p.storageLocal);
    for (const id of set) {
      const peer = await this.db.peer(id);
      if (peer?.pinned) continue;
      let remove = false;
      try {
        await this.api.call("POST", "/deny/" + id, { signer: this.signerOf(self), body: { withdraw: 1 } });
        remove = true;
      } catch (e) {
        if (e instanceof ApiError && e.status === 400) remove = true;
        else if (e instanceof ApiError && e.status === 401 && e.error === "unknown peer") {
          await this.removalSignal("removed");
          return;
        }
      }
      if (remove) {
        const cur = await getAllowSet(this.p.storageLocal);
        await this.p.storageLocal.set({ [ALLOW_SET]: cur.filter((v) => v !== id) });
      }
    }
  }

  /** Sweep: expired entries (14 days), unsent replies. Runs at start and on the fetch alarm. */
  async sweep(): Promise<void> {
    const t = now(this.p);
    let dropped = false;
    for (const [x, e] of await allEntries(this.p.storageLocal)) {
      if (e.started > t) {
        // A start set while the clock ran ahead: store now, on a fresh read, so the pairing still ends.
        await this.lock.run(async () => {
          const cur = await getEntry(this.p.storageLocal, x);
          if (cur && cur.started > t) await this.p.storageLocal.set({ [pairKeyOf(x)]: { ...cur, started: t } satisfies PairEntry });
        });
      }
      if (Math.min(e.started, t) + PAIRING_TIMEOUT_DAYS * 86400e3 > t) {
        if (e.role === "X" && e.authorized && e.unsent) {
          // Fresh read: an earlier sweep may have sent it after this list was read.
          const cur = await getEntry(this.p.storageLocal, x);
          if (cur?.role === "X" && cur.authorized && cur.unsent) await this.sendReply(x);
        }
        continue;
      }
      const peer = await this.db.peer(x);
      let resend: ResendResult = null;
      for (;;) {
        const act = pairTimeout(!!peer?.approve_verified, !!e.approved, resend);
        if (act === "resend") {
          resend = await this.refetchOne(x);
          continue;
        }
        if (act === "keep_pin" || act === "complete") await this.p.storageLocal.remove([pairKeyOf(x)]);
        else if (act === "drop_pin") {
          await this.endEntry(x, T.pairTimedOut(await this.halfName(x)), true);
          dropped = true;
        }
        break;
      }
    }
    if (dropped) await this.reconcileAllow();
  }

  /** Popup open, Refresh, login: the re-fetch of waiting rows, then the timeout sweep. */
  async timeoutCheck(): Promise<void> {
    await this.refetchWaiting();
    await this.sweep();
    await this.resendWaiting();
  }

  // ---------------------------------------------------------------- fetch

  /** Fetch trigger with 60 s coalescing (persisted alarm + pending flag). */
  async fetchTrigger(): Promise<void> {
    const t = now(this.p);
    const last = (await this.db.meta<number>("last_fetch")) ?? 0;
    if (t - last >= FETCH_WINDOW_MS && !this.fetching) {
      await this.fetchPeersNow().catch(() => undefined);
      return;
    }
    await this.db.setMeta("fetch_pending", true);
    this.p.alarmAt("fetch", Math.max(last + FETCH_WINDOW_MS, t + 1000));
  }

  async onFetchAlarm(): Promise<void> {
    // a stored removal check runs first; broken keys cannot sign it
    if (!(await this.keysBroken()) && (await this.confirmRemoval().catch(() => false))) return;
    if (await this.db.meta<boolean>("fetch_pending")) {
      await this.db.setMeta("fetch_pending", false);
      await this.fetchPeersNow().catch(() => undefined);
    }
    await this.lock.run(async () => undefined); // held commits re-decided by that fetch finish first
    await this.sweep();
  }

  /** true when GET /peers ran and its list was merged. */
  async fetchPeersNow(): Promise<boolean> {
    if (this.fetching) return this.fetching;
    this.fetching = this.doFetch().finally(() => {
      this.fetching = null;
    });
    return this.fetching;
  }

  /** The time before which no network fetch runs; a wait stored longer than the 7 day cap is cut back to it. */
  private async netNotBefore(): Promise<number> {
    let nb = ((await this.p.storageLocal.get([NET_NOT_BEFORE]))[NET_NOT_BEFORE] as number | undefined) ?? 0;
    if (nb > now(this.p) + 604800_000) {
      nb = now(this.p) + 604800_000;
      await this.p.storageLocal.set({ [NET_NOT_BEFORE]: nb });
    }
    return nb;
  }

  /** true when fetchPeersNow would call the relay server now (keys present, no wait asked for). */
  async canFetchNow(): Promise<boolean> {
    return (await this.self()) !== null && now(this.p) >= (await this.netNotBefore());
  }

  private async doFetch(): Promise<boolean> {
    const self = await this.self();
    if (!self) return false;
    const nb = await this.netNotBefore();
    if (now(this.p) < nb) {
      await this.db.setMeta("fetch_pending", true);
      this.p.alarmAt("fetch", nb);
      return false;
    }
    await this.db.setMeta("last_fetch", now(this.p));
    let r: ApiReply;
    try {
      r = await this.api.call("GET", "/peers", { signer: this.signerOf(self) });
    } catch (e) {
      const f = await this.callFailure(e);
      if (f.notBefore) await this.p.storageLocal.set({ [NET_NOT_BEFORE]: f.notBefore });
      throw e;
    }
    await this.mergePeers(r.json, self);
    await this.afterSignedReply(r);
    await this.reconcileAllow();
    // queued, not awaited: this fetch may run inside the lock (a commit's own fetch)
    const held = (await this.p.storageLocal.get([PAIR_HELD]))[PAIR_HELD] as HeldCommit[] | undefined;
    if (held?.length) void this.lock.run(() => this.replayHeld()).catch(() => undefined);
    return true;
  }

  /** GET /peers merge (section 4.2, catalog Removal rules). */
  async mergePeers(json: Record<string, unknown>, self: SelfKeys): Promise<void> {
    const acct = accountOf(b64urlDecode(self.id));
    // these bound what is kept: 256 listed devices, 255 allow entries, 8 remove messages
    const list = Array.isArray(json.peers) ? (json.peers as Record<string, unknown>[]).slice(0, MAX_PEERS) : [];
    const myAllow = Array.isArray(json.my_allow) ? (json.my_allow as unknown[]).slice(0, MAX_PEERS - 1).filter((v): v is string => typeof v === "string") : [];
    await this.p.storageLocal.set({ [ALLOW_SET]: myAllow });
    // stored remove messages (optional "removed"): opened with the pre-merge pins, quiet, like a live push
    if (json.removed && typeof json.removed === "object" && !Array.isArray(json.removed)) {
      for (const [b, m] of Object.entries(json.removed as Record<string, unknown>).slice(0, 8)) {
        if (typeof m !== "string" || b === self.id) continue;
        await this.receiveInner(m, self, "fetched", b).catch(() => undefined);
      }
    }
    const seen = new Set<string>();
    for (const it of list) {
      if (typeof it.id !== "string" || it.id === self.id) continue;
      const id = b64urlTryDecode(it.id);
      const sp = typeof it.sign_pub === "string" ? b64urlTryDecode(it.sign_pub) : null;
      const ep = typeof it.enc_pub === "string" ? b64urlTryDecode(it.enc_pub) : null;
      if (!id || id.length !== ID_LEN || !sp || !ep) continue;
      if (!(await validPeerEntry(id, sp, ep, acct))) continue;
      const platform = (["android", "ios", "chrome", "firefox", "cli"] as const).includes(it.platform as Platform4) ? (it.platform as Platform4) : "android";
      const created = typeof it.created === "number" && Number.isFinite(it.created) && it.created >= 0 && it.created <= 8.64e9 ? it.created : 0;
      const snap = await this.db.peer(it.id);
      seen.add(it.id);
      if (snap?.pinned && (!equal(snap.sign_pub, sp) || !equal(snap.enc_pub, ep))) {
        // keys changed, not trusted: plain drop of the list keys (a Worker list never pins)
        console.warn("peer keys changed in list; ignored", it.id);
      }
      // name entry checked against the snapshot; applied below only if the row still matches
      let nameCand: { name: string; n: number; pairing_id: Uint8Array; sign_pub: Uint8Array } | null = null;
      if (snap && snap.pinned && snap.ruling === "approved" && typeof it.name_for_me === "string" && snap.pairing_id) {
        const ent = await openNameEntry(self.enc, self.id, it.name_for_me);
        if (ent && ent.n > snap.name_n) {
          const nm = await verifyNameEntry(snap.sign_pub, snap.id, self.id, snap.pairing_id, ent);
          if (nm !== null) nameCand = { name: nm, n: ent.n, pairing_id: snap.pairing_id, sign_pub: snap.sign_pub };
        }
      }
      // field-level update on the current row in one transaction: a concurrent reserveN is kept
      await this.db.updatePeer(it.id, (cur) => {
        // a removed row listed again with valid keys starts over as a plain row (History is kept)
        let row = cur && !cur.removed ? cur : newPeerRow(it.id as string, sp, ep, platform, created);
        if (!row.pinned) row = { ...row, sign_pub: sp, enc_pub: ep };
        row = {
          ...row,
          platform,
          created,
          logged_out: it.logged_out === true,
          listening: it.listening !== false,
          reachable: it.reachable === true,
          denies_me: it.denies_me === true,
          missing: false,
        };
        if (row.pinned && row.approve_verified) row = { ...row, approves_me: it.approves_me === true, get_after_verify: true };
        else if (!row.pinned) row = { ...row, approves_me: it.approves_me === true };
        if (
          nameCand &&
          row.pinned &&
          row.ruling === "approved" &&
          row.pairing_id &&
          equal(row.pairing_id, nameCand.pairing_id) &&
          equal(row.sign_pub, nameCand.sign_pub) &&
          nameCand.n > row.name_n
        )
          row = { ...row, name: nameCand.name, name_n: nameCand.n };
        return row;
      });
    }
    for (const row of await this.db.peers()) {
      if (seen.has(row.id) || row.removed) continue;
      if (row.ruling === "approved") {
        if (!row.missing) await this.db.updatePeer(row.id, (p) => (p ? { ...p, missing: true } : null));
      } else {
        if (await getEntry(this.p.storageLocal, row.id)) continue;
        await this.db.del("peers", row.id);
        await this.db.del("replay", row.id);
      }
    }
    await this.db.setMeta("listed", [...seen]);
    await this.db.setMeta("my_push_sha256", typeof json.my_push_sha256 === "string" ? json.my_push_sha256 : null);
    await this.db.setMeta("my_relay_fault", json.my_relay_fault === true);
    await this.rebuildMenus();
  }

  /** push_missing in any signed reply -> re-subscribe and PATCH, unless a push retry is already set. */
  private async afterSignedReply(r: ApiReply): Promise<void> {
    if (r.json.push_missing !== true) return;
    if ((await this.db.meta<number>("push_fail")) !== undefined) return; // the "pushretry" alarm tries again
    const issue = await this.db.meta<string>("push_issue");
    if (issue === "noservice" || issue === "unsupported") return; // the next open or Check again tries once
    await this.pushReconcile(true, false, true).catch(() => undefined);
  }

  // ------------------------------------------------------------------ push

  /** Gone recovery: compare the current subscription with the last PATCHed hash. fresh: ask for a new endpoint. */
  async pushReconcile(force = false, quiet = false, fresh = false, retry = false): Promise<void> {
    if (this.checking) return; // a removal check may wipe: no new subscription now
    const self = await this.self();
    if (!self || (await this.regState()) !== "registered") return;
    let cur = await this.currentPush();
    if (!cur || force) cur = await this.subscribePush(quiet, fresh);
    if (!cur) return;
    const h = await pushHash(cur);
    const last = await this.db.meta<string>("push_hash");
    if (!force && last === h) return this.pushWorked();
    try {
      await this.api.call("PATCH", "/peers/" + self.id, { signer: this.signerOf(self), body: { push: cur } });
    } catch (e) {
      if (e instanceof ApiError && e.status === 400 && e.error === "push endpoint not allowed") {
        // the relay server does not take this push service: say so now; a later PATCH that works clears it
        await this.db.del("meta", "push_hash");
        await this.db.setMeta("push_issue", "unsupported");
        throw e;
      }
      if (e instanceof ApiError && (e.status === 0 || e.status === 429 || (e.status === 401 && e.error !== "unknown peer"))) {
        // no reply: shown only after the same failure on PUSH_MISS_SHOWN opens or retries in a row
        await this.db.del("meta", "push_hash"); // the next reconcile PATCHes again
        const n = (await this.db.updateMeta<number>("push_miss", (v) => (v ?? 0) + 1)) ?? 1;
        if (n >= PUSH_MISS_SHOWN) await this.db.setMeta("push_issue", "noreach");
      }
      if (e instanceof ApiError && e.status !== 0 && ((e.status >= 400 && e.status < 500 && ![401, 426, 429].includes(e.status)) || e.status >= 500)) {
        await this.pushRefusedByRelay(retry);
      }
      throw e;
    }
    await this.db.setMeta("push_hash", h);
    await this.pushWorked();
  }

  /** The first background retry wait: 5 s on Firefox, 30 s on Chrome. */
  private retryFirstMs(): number {
    return this.p.platformName === "firefox" ? RETRY_FIRST_FIREFOX_MS : RETRY_FIRST_CHROME_MS;
  }

  /** The background retry wait after k earlier waits: the first wait doubled k times, up to 1 hour. */
  private retryWait(k: number): number {
    return Math.min(this.retryFirstMs() * 2 ** k, PUSH_RETRY_MAX_MS);
  }

  /** Sets the "pushretry" alarm wait ms ahead, or at the end of the wait the relay server asked for on the PATCH. */
  private async pushRetryAt(wait: number): Promise<void> {
    const self = await this.self();
    const hint = self ? await this.api.hintLeftMs("/peers/" + self.id) : 0;
    this.p.alarmAt("pushretry", now(this.p) + (hint > 0 ? hint : wait));
  }

  /** The "pushretry" alarm: PATCH again; a refusal here counts toward the issue. */
  async onPushRetryAlarm(): Promise<void> {
    await this.pushReconcile(false, true, false, true).catch(() => undefined);
  }

  /**
   * A push PATCH the relay server refused: try again at once, then after the first wait, doubling up to 1 hour apart, and show the issue 1 hour after the first failure.
   * Only refusals on the retry alarm count; any other caller only starts the schedule once.
   */
  private async pushRefusedByRelay(retry: boolean): Promise<void> {
    await this.db.del("meta", "push_hash"); // the next reconcile PATCHes again
    if (!retry) {
      let start = false;
      await this.db.updateMeta<number>("push_fail", (v) => {
        if (v !== undefined) return v; // the retry alarm owns it
        start = true;
        return 0;
      });
      if (start) {
        await this.db.setMeta("push_fail_at", now(this.p));
        await this.pushRetryAt(this.retryFirstMs()); // kept if the retry below fails without a refusal
        const self = await this.self();
        // one retry at once (no timer), unless the relay server asked for a wait; a refusal of it sets the next alarm
        if (self && (await this.api.hintLeftMs("/peers/" + self.id)) <= 0) await this.pushReconcile(false, true, false, true).catch(() => undefined);
      }
      return;
    }
    const n = (await this.db.updateMeta<number>("push_fail", (v) => Math.max(v ?? 0, 0) + 1)) ?? 1;
    const first = (await this.db.meta<number>("push_fail_at")) ?? now(this.p);
    const t = now(this.p);
    const end = first + 3600_000; // the last retry runs at this time at the latest
    const self = await this.self();
    const hint = self ? await this.api.hintLeftMs("/peers/" + self.id) : 0;
    // a server wait is kept; one that ends after the hour, or a failure at the hour, shows the issue
    if (t >= end || (hint > 0 && t + hint > end)) await this.db.setMeta("push_issue", "relay");
    else await this.pushRetryAt(Math.min(this.retryWait(n - 1), end - t)); // the last wait is cut to the end
  }

  /**
   * Check again on the cannot-receive message: local causes first (subscribe and PATCH again),
   * then one test push from the relay server. "local": a local cause remains (push_issue).
   * "unable": no reply (network error) or HTTP 429.
   */
  async checkPush(): Promise<"sent" | "relay" | "gone" | "none" | "failed" | "local" | "unable"> {
    const self = await this.self();
    if (!self || (await this.regState()) !== "registered") return "failed";
    await this.pushReconcile(false, true).catch(() => undefined); // no setup tab from the popup
    if (await this.db.meta("push_issue")) return "local";
    let word: unknown;
    try {
      word = (await this.api.call("POST", "/peers/" + self.id + "/check", { signer: this.signerOf(self), body: {} })).json.result;
    } catch (e) {
      return e instanceof ApiError && (e.status === 0 || e.status === 429) ? "unable" : "failed";
    }
    if (word === "relay") await this.db.setMeta("my_relay_fault", true);
    if (word === "sent" || word === "gone") await this.db.setMeta("my_relay_fault", false);
    // gone: the relay server cleared the push address; subscribe again and PATCH, as for push_missing
    if (word === "gone") await this.pushReconcile(true, false, true).catch(() => undefined);
    return word === "sent" || word === "relay" || word === "gone" || word === "none" ? word : "failed";
  }

  private async pushWorked(): Promise<void> {
    await this.db.del("meta", "push_issue");
    await this.db.del("meta", "push_miss");
    await this.db.del("meta", "push_fail");
    await this.db.del("meta", "push_fail_at");
    this.p.clearAlarm("pushretry");
  }

  /** The push PATCHed for this platform (Firefox: autopush or the site fallback). */
  async currentPush(): Promise<PushFields | null> {
    return this.p.pushCurrent();
  }

  async subscribePush(quiet = false, fresh = false): Promise<PushFields | null> {
    try {
      const sub = await this.p.pushSubscribe(this.vapid, quiet, fresh);
      await this.db.updateMeta<string>("push_issue", (v) => (v === "refused" || v === "noservice" || v === "nostart" ? undefined : v));
      return sub;
    } catch (e) {
      if (e instanceof PushNotStarted) await this.db.setMeta("push_issue", "nostart");
      else if (e instanceof PushRefused) await this.db.setMeta("push_issue", e.noService ? "noservice" : "refused");
      return null;
    }
  }

  // ------------------------------------------------------------------ send

  /** The All set (catalog): approved by me, approves me, not hidden, not logged out, listening, not missing. */
  async allSet(): Promise<PeerRow[]> {
    return (await this.db.peers()).filter(
      (p) => p.pinned && p.ruling === "approved" && p.approves_me && !p.hidden && !p.logged_out && p.listening !== false && !p.missing && !p.removed,
    );
  }

  /**
   * engine.send (section 10). as: "auto" detects the type (context menus). The Send view: "url" (Send as URL ticked),
   * "text" (Send as text ticked), "telOrText" (a phone number goes as one, anything else as text).
   * shown: for "all", the devices the Send view offered (a greyed device was never offered).
   */
  async send(text: string, as: "auto" | "url" | "text" | "telOrText", targets: string[] | "all", shown?: string[]): Promise<SendResult> {
    const self = await this.self();
    if (!self) throw new ReasonError(R.loggedOut);
    const len = utf8Len(text);
    if (len > SEND_CAP) throw new ReasonError(R.tooLong);
    let type: SendType = as === "auto" ? detectType(text) : as === "url" && isLikelyUrl(text) ? "url" : as === "telOrText" && detectType(text) === "tel" ? "tel" : "text";
    let value = type === "url" && as === "url" ? urlToSend(text) : text;
    if (type === "url" && as === "auto") {
      const u = parseHttpUrl(text.replace(/^[\t\n\f\r \u00a0]+|[\t\n\f\r \u00a0]+$/g, ""));
      if (u) value = u.href;
      else type = "text";
    }
    const valueLen = utf8Len(value);
    if (valueLen > SEND_CAP) throw new ReasonError(R.tooLong); // href percent-encodes
    const to = await this.sendTargets(targets, shown);
    if (to.ids.length === 0) return to.none;
    return this.deliver(self, to, { type, value } as Content, { type, content: value });
  }

  /**
   * The devices a send goes to, and the picked ones that left the All set since (each with why).
   * none: the result when it goes to no device.
   */
  async sendTargets(targets: string[] | "all", shown?: string[]): Promise<{ all: PeerRow[]; ids: string[]; skipped: SendResult["failures"]; none: SendResult }> {
    const all = await this.allSet();
    // All leaves out a device shown greyed as unreachable; a device picked by name is sent to as before
    const ids = targets === "all" ? all.filter((p) => p.reachable).map((p) => p.id) : targets.filter((t) => all.some((p) => p.id === t));
    // a device the user could pick that left the All set since gets nothing: say why, as a send result would
    // (a device that was greyed already is not named; none sent is never a success)
    const skipped: SendResult["failures"] = [];
    const left = (targets === "all" ? shown ?? [] : targets).filter((t) => !ids.includes(t));
    for (const id of left) {
      const p = await this.db.peer(id);
      const res = !p || p.missing || p.removed ? "unknown" : p.logged_out ? "logged out" : p.listening === false ? "not listening" : "unapproved";
      skipped.push({ id, result: res, text: sendResultText(await this.peerName(id), res) });
    }
    const total = ids.length + skipped.length;
    const none: SendResult = skipped.length ? { sent: 0, total, all: all.length, failures: skipped } : { sent: 0, total, all: all.length, failures: [], error: actionLine("send") + "\n" + R.noneCanReceive };
    return { all, ids, skipped, none };
  }

  /** Encrypts content for each device, posts it, and writes the History row (row: its type and content fields). */
  async deliver(
    self: SelfKeys,
    to: { all: PeerRow[]; ids: string[]; skipped: SendResult["failures"] },
    content: Content,
    row: Pick<HistoryRow, "type" | "content"> & Partial<HistoryRow>,
  ): Promise<SendResult> {
    const { all, ids, skipped } = to;
    const total = ids.length + skipped.length;
    const mid = newMsgId();
    // the Send popup shows these steps (a quarter of the bar each); a retry holds the bar at sending
    const names = await Promise.all(ids.map((id) => this.peerName(id)));
    const stage = (cap: string, done: number) => this.p.storageSession.set({ [BUSY]: { cap, done, total: 4 } });
    await stage(STEP.encryptingFor(names), 1);
    const build = (slice: string[]) => async () => {
      const m: Record<string, string> = {};
      for (const id of slice) {
        const peer = (await this.db.peer(id))!;
        const n = await this.db.reserveN(id);
        m[id] = await encodeInner({
          signKey: self.sign.privateKey,
          fromId: b64urlDecode(self.id),
          pairingId: peer.pairing_id!,
          json: buildJson(n, { ...content, id: mid } as Content),
          recipientId: id,
          recipientEncPub: peer.enc_pub,
        });
      }
      await stage(STEP.sendingTo(names), 2);
      return { v: 1, m };
    };
    let results: Record<string, string> = {};
    let error: string | undefined;
    try {
      // at most MAX_MAP devices per call
      for (let i = 0; i < ids.length; i += MAX_MAP) {
        const r = await this.api.call("POST", "/send", { signer: this.signerOf(self), build: build(ids.slice(i, i + MAX_MAP)), onRetry: (a) => stage(DEL_CAP.retry(a, 1 + SERVER_RETRY_DELAYS_MS.length), 2) });
        await stage(STEP.sendingTo(names), 3);
        await this.afterSignedReply(r);
        if (r.json.r && typeof r.json.r === "object") results = { ...results, ...(r.json.r as Record<string, string>) };
      }
    } catch (e) {
      await this.callFailure(e);
      error = failText("send", e, { selfKept: !!(await this.self()) });
      if (e instanceof ApiError && (e.status === 429 || e.status === 503) && e.retryAfter !== null) {
        await this.p.storageLocal.set({ [NET_NOT_BEFORE]: now(this.p) + e.retryAfter * 1000 });
      }
    }
    await this.step(null);
    const failures: SendResult["failures"] = [...skipped];
    let sent = 0;
    let trigger = false;
    let menus = false;
    for (const id of ids) {
      const res = results[id] ?? (error ? "failed" : "failed");
      if (res === "sent") {
        sent++;
        continue;
      }
      const nm = await this.peerName(id);
      failures.push({ id, result: res, text: error ?? sendResultText(nm, res) });
      if (res === "unapproved" || res === "unknown" || res === "gone") trigger = true;
      if (res === "logged out") {
        await this.db.updatePeer(id, (p) => (p ? { ...p, logged_out: true } : null));
        menus = true;
      }
      if (res === "not listening") {
        await this.db.updatePeer(id, (p) => (p ? { ...p, listening: false } : null));
        menus = true;
      }
    }
    if (menus) await this.rebuildMenus();
    await this.db.addHistory({
      ...row,
      dir: "out",
      peer: null,
      n: null,
      pairing_id: null,
      received: now(this.p),
      read: true,
      results,
      targets: ids,
      mid,
    });
    if (trigger) await this.fetchTrigger();
    const out: SendResult = { sent, total, all: all.length, failures };
    if (error) out.error = error;
    return out;
  }

  /** Shows cap as the step the running action is on (storage.session BUSY, under the page's bar); null ends it. */
  async step(cap: string | null): Promise<void> {
    if (cap === null) await this.p.storageSession.remove([BUSY]);
    else await this.p.storageSession.set({ [BUSY]: { cap } });
  }

  // ------------------------------------------------------ history delete

  /** The devices a Sync deletions delete goes to: the other approved own devices (not command line). */
  private async delTargets(): Promise<PeerRow[]> {
    if (!(await this.self()) || (await this.regState()) !== "registered") return [];
    return (await this.db.peers()).filter(
      (p) => p.pinned && p.pairing_id && p.ruling === "approved" && p.approves_me && !p.logged_out && !p.missing && !p.removed && p.platform !== "cli",
    );
  }

  /** The devices a row still waits on: requested, not accepted, and still a target. */
  private static delLeft(r: HistoryRow, targets: Set<string>): string[] {
    return (r.del_req ?? []).filter((id) => targets.has(id) && !(r.del_ok ?? []).includes(id));
  }

  /**
   * Deletes the rows whose delete waits on no device any more (it was removed or logged out).
   * Returns the devices each other such row still waits on, by row id.
   */
  async settleDeletes(): Promise<Map<number, string[]>> {
    const out = new Map<number, string[]>();
    const rows = (await this.db.history()).filter((r) => r.del_req);
    if (!rows.length) return out;
    // signed out here (or not set up yet): nothing to compare with, so nothing is dropped
    if (!(await this.self()) || (await this.regState()) !== "registered") {
      for (const r of rows) out.set(r.id!, r.del_req!.filter((id) => !(r.del_ok ?? []).includes(id)));
      return out;
    }
    const targets = new Set((await this.delTargets()).map((p) => p.id));
    for (const r of rows) {
      const left = Engine.delLeft(r, targets);
      if (left.length) out.set(r.id!, left);
      else await this.db.del("history", r.id!);
    }
    await this.updateBadge();
    return out;
  }

  /**
   * Deletes History rows. With Sync deletions on, the message ids of the rows go to the other
   * devices first; a row is deleted here only when every device it was sent to (and that is still
   * a target) accepted it. Else the row stays with the devices it waits on; a new delete of it
   * goes to those devices only. Returns the notice naming the devices that did not get it, else
   * the relay server file notice, else null. `localDone` gets the device notice right after the
   * local delete, before the relay server file deletes, so the list can update at once.
   */
  async deleteHistory(rowIds: number[], localDone?: (notice: string | null) => void): Promise<string | null> {
    const rows: HistoryRow[] = [];
    for (const id of rowIds) {
      const row = await this.db.get<HistoryRow>("history", id);
      if (row) rows.push(row);
    }
    const syncOn = (await this.settings()).syncDeletions;
    const peers = syncOn ? await this.delTargets() : [];
    const byId = new Map(peers.map((p) => [p.id, p]));
    const targets = new Set(byId.keys());
    // rows grouped by the devices they still wait on
    const groups = new Map<string, { to: string[]; rows: HistoryRow[] }>();
    const local: number[] = [];
    for (const r of rows) {
      if (!r.mid || !peers.length) {
        local.push(r.id!);
        continue;
      }
      const left = r.del_req ? Engine.delLeft(r, targets) : [...targets];
      if (!left.length) {
        local.push(r.id!);
        continue;
      }
      left.sort();
      const g = groups.get(left.join(" ")) ?? { to: left, rows: [] };
      g.rows.push({ ...r, del_req: r.del_req ?? left });
      groups.set(left.join(" "), g);
    }
    const tasks: { ids: string[]; rows: HistoryRow[]; to: string[]; ok: Set<string>; word: Map<string, string> }[] = [];
    for (const g of groups.values()) {
      for (const ids of await delChunks(g.rows.map((r) => r.mid!))) {
        tasks.push({ ids, rows: g.rows.filter((r) => ids.includes(r.mid!)), to: g.to, ok: new Set(), word: new Map() });
      }
    }
    const multi = tasks.length > 1;
    const busy = async (b: Busy) => {
      if (multi) await this.p.storageSession.set({ [BUSY]: b });
    };
    const attempts = 1 + SERVER_RETRY_DELAYS_MS.length;
    let done = 0; // batches finished
    // a retry (by the API client after a failed call, or here after a failed push) holds the bar where it is
    const retrying = (a: number) => busy({ cap: DEL_CAP.retry(a, attempts), done, total: tasks.length });
    let err: unknown = null;
    try {
      const self = tasks.length ? await this.self() : null;
      // sends the task to the devices it still waits on, at most MAX_MAP per call
      const post = async (t: (typeof tasks)[number]) => {
        const to = t.to.filter((id) => !t.ok.has(id) && (!t.word.has(id) || t.word.get(id)!.startsWith("failed:")));
        for (let i = 0; i < to.length; i += MAX_MAP) {
          const batch = to.slice(i, i + MAX_MAP).map((id) => byId.get(id)!);
          const build = async () => {
            const m: Record<string, string> = {};
            for (const p of batch) {
              const n = await this.db.reserveN(p.id);
              m[p.id] = await encodeInner({
                signKey: self!.sign.privateKey,
                fromId: b64urlDecode(self!.id),
                pairingId: p.pairing_id!,
                json: buildJson(n, { type: "del", ids: t.ids }),
                recipientId: p.id,
                recipientEncPub: p.enc_pub,
              });
            }
            return { v: 1, m };
          };
          try {
            const r = await this.api.call("POST", "/send", { signer: this.signerOf(self!), build, onRetry: retrying });
            await this.afterSignedReply(r);
            const res = r.json.r && typeof r.json.r === "object" ? (r.json.r as Record<string, string>) : {};
            for (const p of batch) {
              const word = res[p.id] ?? "failed";
              if (word === "sent") t.ok.add(p.id);
              else t.word.set(p.id, word);
            }
          } catch (e) {
            await this.callFailure(e);
            if (e instanceof ApiError && (e.status === 429 || e.status === 503) && e.retryAfter !== null) {
              await this.p.storageLocal.set({ [NET_NOT_BEFORE]: now(this.p) + e.retryAfter * 1000 });
            }
            err ??= e; // the API client already tried it again
            for (const p of batch) t.word.set(p.id, "error");
          }
        }
      };
      // a push the relay server took but the device's push service did not ("failed:...") is sent again here
      const open = () => tasks.filter((t) => t.to.some((id) => !t.ok.has(id) && t.word.get(id)?.startsWith("failed:")));
      for (const t of tasks) {
        await busy({ cap: DEL_CAP.other(done, tasks.length), done, total: tasks.length });
        await post(t);
        done++;
      }
      for (let a = 0; a < SERVER_RETRY_DELAYS_MS.length && open().length; a++) {
        await retrying(a + 2);
        await this.api.sleep(SERVER_RETRY_DELAYS_MS[a]!);
        for (const t of open()) await post(t);
      }
      await busy({ cap: DEL_CAP.local, done: tasks.length, total: tasks.length });
      for (const id of local) await this.db.del("history", id);
      const failed = new Map<string, string>(); // device id -> why
      for (const t of tasks) {
        const left = new Set(t.to.filter((id) => !t.ok.has(id)));
        for (const id of left) if (!failed.has(id)) failed.set(id, t.word.get(id) ?? "failed");
        for (const r of t.rows) {
          if (!left.size) await this.db.del("history", r.id!);
          else await this.db.put("history", { ...r, del_ok: [...new Set([...(r.del_ok ?? []), ...t.ok])] });
        }
      }
      await this.updateBadge();
      let notice: string | null = null;
      if (failed.size) {
        const names: string[] = [];
        for (const id of failed.keys()) names.push(await this.peerName(id));
        const word = [...failed.values()][0]!;
        if (names.length === 1 && word === "error") notice = syncDeleteResultText(names, null) + "\n" + reasonOf(err);
        else notice = syncDeleteResultText(names, word === "error" ? null : word);
      }
      localDone?.(notice);
      const fileErr = syncOn ? await this.deleteServerFiles(rows) : null;
      if (notice === null && fileErr !== null) notice = "Unable to delete on the relay server.\n" + reasonOf(fileErr) + "\nIt will be deleted from the relay server when it expires";
      return notice;
    } finally {
      if (multi) await this.p.storageSession.remove([BUSY]);
    }
  }

  /**
   * Deletes the stored file of each file row on the relay server, one call per row, in order.
   * 404 (already gone) counts as done. Returns the first failure, else null.
   */
  private async deleteServerFiles(rows: HistoryRow[]): Promise<unknown> {
    let first: unknown = null;
    const self = rows.some((r) => r.type === "file") ? await this.self() : null;
    if (!self || (await this.regState()) !== "registered") return null;
    for (const r of rows) {
      const id = r.type === "file" ? (r.file?.url ?? "").split("/").pop()! : "";
      if (!/^[0-9]{12}-[0-9a-f]{32}$/.test(id)) continue;
      try {
        await this.api.call("DELETE", "/file/" + id, { signer: this.signerOf(self), fileSig: true });
      } catch (e) {
        if (e instanceof ApiError && e.status === 404) continue;
        await this.callFailure(e);
        first ??= e; // the API client already tried it again
      }
    }
    return first;
  }

  // -------------------------------------------- allow-list m (logout etc.)

  /** The caller's allow list: every id this device approved (pinned). */
  private async allowList(): Promise<PeerRow[]> {
    return (await this.db.peers()).filter((p) => p.pinned && p.ruling === "approved" && !p.removed);
  }

  /**
   * Builds m for every id in the allow list (plus named extra ids that hold a
   * pin). mk returns the message content for one peer and its reserved n.
   */
  private async buildM(self: SelfKeys, mk: (p: PeerRow, n: number) => Promise<Content>, extra: string[], only?: Set<string>): Promise<Record<string, string>> {
    const m: Record<string, string> = {};
    const peers = await this.allowList();
    for (const id of extra) {
      const p = await this.db.peer(id);
      if (p && p.pinned && p.pairing_id && !peers.some((q) => q.id === id)) peers.push(p);
    }
    for (const p of peers) {
      if (only && !only.has(p.id)) continue;
      const n = await this.db.reserveN(p.id);
      m[p.id] = await encodeInner({
        signKey: self.sign.privateKey,
        fromId: b64urlDecode(self.id),
        pairingId: p.pairing_id!,
        json: buildJson(n, await mk(p, n)),
        recipientId: p.id,
        recipientEncPub: p.enc_pub,
      });
    }
    return m;
  }

  /** Signed call whose m covers the allow list; 400 "messages missing" -> reconcile + one retry. */
  private async allowListCall(
    method: string,
    path: string,
    self: SelfKeys,
    body: (m: Record<string, string>) => unknown,
    mk: (p: PeerRow, n: number) => Promise<Content>,
    withId = true,
  ): Promise<ApiReply> {
    let extra: string[] = [];
    const signer = { id: withId ? self.id : null, key: self.sign.privateKey };
    for (let attempt = 0; ; attempt++) {
      try {
        const r = await this.api.call(method, path, { signer, build: async () => body(await this.buildM(self, mk, extra)) });
        await this.afterSignedReply(r);
        return r;
      } catch (e) {
        if (attempt === 0 && e instanceof ApiError && e.status === 400 && e.error === "messages missing") {
          const named = Array.isArray(e.body.ids) ? (e.body.ids as unknown[]).filter((v): v is string => typeof v === "string") : [];
          const set = await getAllowSet(this.p.storageLocal);
          await this.p.storageLocal.set({ [ALLOW_SET]: [...new Set([...set, ...named])] });
          await this.reconcileAllow();
          extra = named;
          continue;
        }
        if (e instanceof ApiError && e.status === 401 && e.error === "unknown peer") await this.removalSignal("removed");
        throw e;
      }
    }
  }

  /** Log out (catalog Logout rules): logged out here at once, then the relay server call. */
  async logout(): Promise<void> {
    await this.logoutLocal();
    await this.retryPendingLogout();
  }

  /**
   * Log out click: logged out here at once, with the relay server call kept as
   * pending so it is sent now and again on later opens until it goes through.
   */
  async logoutLocal(): Promise<void> {
    // no keys on this device: nothing to log out on the relay server; drop what is left
    if (!(await this.self())) return this.wipe();
    await this.db.setMeta(LOGOUT_PENDING, true);
    await this.setReg("logged_out");
    await this.files?.clearAll().catch(() => undefined); // a logout drops every local file byte
  }

  /** Sends a pending logout; one at a time. */
  retryPendingLogout(): Promise<void> {
    return (this.loggingOut ??= this.sendPendingLogout().finally(() => {
      this.loggingOut = null;
    }));
  }

  /**
   * It stays pending on no reply, 429, 5xx, or clock skew; it is dropped once the relay
   * server answered otherwise, or when this device was removed or logged in again.
   */
  private async sendPendingLogout(): Promise<void> {
    if (!(await this.db.meta(LOGOUT_PENDING))) return;
    const self = await this.self();
    if (self && (await this.regState()) === "logged_out") {
      try {
        await this.reconcileAllow();
        await this.allowListCall("POST", "/peers/" + self.id + "/logout", self, (m) => ({ m }), async () => ({ type: "logout" }));
      } catch (e) {
        if (!(e instanceof ApiError) || e.status === 0 || e.status === 429 || e.status >= 500 || e.error.startsWith("clock skew")) return;
        if (e.status === 401 && e.error === "unknown peer" && (await this.self())) return; // removal not confirmed: still pending
      }
    }
    await this.db.del("meta", LOGOUT_PENDING);
  }

  async login(ticket: string): Promise<void> {
    const self = await this.self();
    if (!self) return;
    await this.step(STEP.setUp);
    await this.reconcileAllow();
    await this.allowListCall("POST", "/peers/" + self.id + "/login", self, (m) => ({ ticket, m }), async () => ({ type: "login" }));
    await this.setReg("registered");
    await this.db.del("meta", LOGOUT_PENDING);
    await this.step(STEP.loading);
    await this.fetchPeersNow().catch(() => undefined);
    await this.pushReconcile().catch(() => undefined);
    await this.timeoutCheck();
  }

  /** Rename: one name entry and one rename message per allow-list peer, same n. */
  async rename(typed: string): Promise<void> {
    const self = await this.self();
    if (!self) return;
    // spaces trimmed and collapsed; the error text is the whole message ("Invalid characters", "Name too short")
    const { error, name } = checkName(typed);
    if (error !== null) throw new UserError(error);
    // the exact name of another device on the account: not allowed
    const taken = (await this.db.peers()).find((p) => !p.removed && p.id !== self.id && p.name === name);
    if (taken) throw new UserError(nameUsedText(displayName(taken.name!), deviceId(b64urlDecode(taken.id))));
    // the same name: nothing to tell the other devices
    if (name === (await this.myName())) return;
    let names: Record<string, string> = {};
    const mk = async (p: PeerRow, n: number): Promise<Content> => {
      const entry = await makeNameEntry(self.sign.privateKey, self.id, p.id, p.pairing_id!, n, name);
      names[p.id] = await sealNameEntry(entry, p.id, p.enc_pub);
      return { type: "rename", entry };
    };
    const ids = (await this.allowList()).map((p) => p.id);
    if (ids.length <= MAX_MAP) {
      await this.allowListCall(
        "PATCH",
        "/peers/" + self.id,
        self,
        (m) => {
          const body = { name: names, m };
          names = {};
          return body;
        },
        mk,
      );
    } else {
      // the calls are independent: at most MAX_MAP devices per call
      for (let i = 0; i < ids.length; i += MAX_MAP) {
        const part = new Set(ids.slice(i, i + MAX_MAP));
        const build = async () => {
          names = {};
          const m = await this.buildM(self, mk, [], part);
          return { name: names, m };
        };
        try {
          await this.afterSignedReply(await this.api.call("PATCH", "/peers/" + self.id, { signer: this.signerOf(self), build }));
        } catch (e) {
          if (e instanceof ApiError && e.status === 401 && e.error === "unknown peer") await this.removalSignal("removed");
          throw e;
        }
      }
    }
    await this.db.setMeta("my_name", name);
  }

  async remove(x: string): Promise<void> {
    const self = await this.self();
    if (!self) return;
    await this.allowListCall("DELETE", "/peers/" + x, self, (m) => ({ m }), async () => ({ type: "remove", id: x }));
    if (x === self.id) {
      await this.selfRemoved(T.removed);
      return;
    }
    const p = await this.db.peer(x);
    if (p) await this.markRemoved(p);
    await this.rebuildMenus();
  }

  async deleteAccount(ticket: string): Promise<void> {
    const self = await this.self();
    if (!self) return;
    await this.step(STEP.deletingAccount);
    await this.allowListCall("DELETE", "/account", self, (m) => ({ ticket, sign_pub: b64urlEncode(self.sign_pub), m }), async () => ({ type: "delete" }), false);
    await this.wipe();
    await this.db.setMeta("banner", null);
  }

  private async markRemoved(p: PeerRow): Promise<void> {
    await this.p.storageLocal.remove([pairKeyOf(p.id)]);
    await this.db.unpin(p.id);
    await this.db.updatePeer(p.id, (cur) => (cur ? { ...cur, removed: true, ruling: "none", hidden: false, missing: false, name: p.name } : null));
  }

  /** Local Delete of a missing row: drop the pin and the shortcut, keep history, no Worker call. */
  async localDelete(x: string): Promise<void> {
    await this.p.storageLocal.remove([pairKeyOf(x)]);
    await this.db.del("peers", x);
    await this.db.del("replay", x);
    await this.rebuildMenus();
  }

  async setAllowContent(x: string, allow: boolean): Promise<void> {
    await this.db.updatePeer(x, (p) => (p ? { ...p, allow_content: allow } : null));
  }

  async setHidden(x: string, hidden: boolean): Promise<void> {
    await this.db.updatePeer(x, (p) => (p ? { ...p, hidden } : null));
    await this.rebuildMenus();
  }

  // ------------------------------------------------------- removal / wipe

  /**
   * A removal signal (401 "unknown peer", or a remove about this device or a delete message):
   * stored, then confirmed by the one check. Returns true when the device was wiped.
   */
  private removalSignal(kind: "removed" | "deleted"): Promise<boolean> {
    const mark = this.db.updateMeta<string>(WIPE_CHECK, (v) => (kind === "deleted" ? kind : (v ?? kind)));
    if (this.checking) {
      void mark.catch(() => undefined);
      return this.checking;
    }
    return this.runCheck(mark.then(() => this.doCheck()));
  }

  /** Runs a stored removal check (start, popup open, fetch alarm). Returns true when the device was wiped. */
  confirmRemoval(): Promise<boolean> {
    return this.checking ?? this.runCheck(this.doCheck());
  }

  private runCheck(p: Promise<boolean>): Promise<boolean> {
    const c: Promise<boolean> = p.finally(() => {
      if (this.checking === c) this.checking = null;
    });
    this.checking = c;
    return c;
  }

  /**
   * One signed GET /peers, no retries and no failure handling of its own (so no new check).
   * 401 "unknown peer" wipes; a list clears the check; anything else keeps the keys and the
   * check for the next start, popup open, or fetch alarm.
   */
  private async doCheck(): Promise<boolean> {
    if (!(await this.db.meta(WIPE_CHECK))) return false;
    const self = await this.self();
    if (!self) {
      await this.db.del("meta", WIPE_CHECK);
      return false;
    }
    try {
      await this.api.call("GET", "/peers", { signer: this.signerOf(self), noRetry: true });
    } catch (e) {
      if (!(e instanceof ApiError && e.status === 401 && e.error === "unknown peer")) return false;
      const kind = await this.db.meta<string>(WIPE_CHECK);
      await this.selfRemoved(kind === "deleted" ? T.accountDeleted : T.removed);
      return true;
    }
    await this.db.del("meta", WIPE_CHECK);
    return false;
  }

  async selfRemoved(banner: string): Promise<void> {
    await this.wipe();
    await this.db.setMeta("banner", banner);
    await this.authChanged();
  }

  /** The one wipe routine (section 4.1). History is kept. */
  async wipe(): Promise<void> {
    await this.p.storageLocal.remove([REG_MARKER]);
    await this.files?.clearAll().catch(() => undefined); // every local file byte goes
    await this.db.clear(["keys", "peers", "replay"]);
    for (const k of ["reg", LOGOUT_PENDING, "push_hash", "listed", "my_push_sha256", "my_relay_fault", "fetch_pending", "last_fetch", "push_issue", "push_miss", "push_fail", "push_fail_at", KEYS_BROKEN, WIPE_CHECK]) await this.db.del("meta", k);
    const all = await this.p.storageLocal.get(null);
    const drop = Object.keys(all).filter((k) => k.startsWith(PAIR_PREFIX) || k.startsWith(PAIR_MSG_PREFIX) || k.startsWith(PAIR_AGAIN_PREFIX) || k === PAIR_AUTO || k === PAIR_HELD || k === ALLOW_SET || k === NET_NOT_BEFORE);
    await this.p.storageLocal.remove(drop);
    await this.p.pushUnsubscribe().catch(() => undefined);
    await this.p.clearAllNotifications().catch(() => undefined);
    await this.rebuildMenus();
    await this.authChanged();
  }

  // ------------------------------------------------------------ menus

  async rebuildMenus(): Promise<void> {
    const s = await this.settings();
    const short = await this.nameOnlyLabels();
    const peers = (await this.allSet()).map((p) => ({ id: p.id, name: short.get(p.id) ?? peerLabel(p) }));
    const paired = (await this.db.peers()).some((p) => p.pinned && p.ruling === "approved" && p.approves_me && !p.removed);
    const mode = !(await this.self()) || (await this.regState()) !== "registered" ? "login" : paired ? "send" : "pair";
    this.p.menusRebuild(peers, s.showAll, mode);
  }

  // ------------------------------------------------------------- views

  /** Row text helpers for the Peers screen. */
  async pairRowView(x: string): Promise<{ lines: string[]; actions: string[]; countdown: string | null; fingerprint: string | null; awaiting: boolean } | null> {
    const e = await getEntry(this.p.storageLocal, x);
    const peer = await this.db.peer(x);
    if (!e || !peer) return null;
    const nm = rowLabel(peer); // the same name as the row title
    const t = now(this.p);
    const lines: string[] = [];
    // the device wants to pair again: Reject or Pair, nothing of the old pairing
    if (e.half && peer.pinned) return { lines: [], actions: ["deny", "pair"], countdown: null, fingerprint: null, awaiting: false };
    const actions: string[] = ["cancel"];
    const countdown = formatCountdown(Math.min(e.started, t) + PAIRING_TIMEOUT_DAYS * 86400e3 - t);
    if (e.approved && !peer.approve_verified) {
      lines.push(T.waiting(nm));
      if (e.approve_result && e.approve_result !== "sent" && e.approve_result !== "stored" && e.approve_result !== "denied") actions.push("approve_again");
    } else if (e.state === "committed") {
      const hint = pairHint((await this.db.meta<string[]>("listed"))?.includes(x) ? peer.approves_me : null, t - e.started);
      if (hint !== "still_holds" && noReply(e, t)) {
        lines.push(...T.noReplyFrom(nm).split("\n"));
        actions.push("try_again");
      } else {
        lines.push(T.pairingWith(nm)); // the codes and how to compare them come in state shown
        if (hint === "still_holds") lines.push(T.stillHolds(nm));
        actions.push("send_again");
      }
    } else if (e.state === "prompted") {
      lines.push(T.wantsToPair(nm), T.pairing);
      // a failed reply with no wait set can be tapped again while no send runs
      const retry = e.unsent && !this.replying.has(x) && !(e.not_before && t < e.not_before);
      if (!e.authorized || retry) actions.push("reply");
    } else if (e.state === "replied") {
      if (noReply(e, t)) {
        lines.push(...T.noReplyFrom(nm).split("\n"));
        actions.push("try_again");
      } else lines.push(T.pairing);
    } else if (e.state === "shown") {
      lines.push(T.fingerprint(e.fingerprint ?? "????"));
      actions.push("approve", "deny");
      if (e.role === "N") actions.push("send_again");
    }
    return { lines, actions, countdown, fingerprint: e.fingerprint ?? null, awaiting: !!e.approved && !peer.approve_verified };
  }

  // -------------------------------------------------------- registration

  /** Keys for sign-in: existing keys (logout) or fresh ones (first sign-in, after a removal). */
  async signInKeys(): Promise<SelfKeys> {
    const cur = await this.db.self();
    if (cur) return cur;
    const k = await generateKeySet();
    const s: SelfKeys = { sign: k.sign, enc: k.enc, sign_pub: k.sign_pub, enc_pub: k.enc_pub, id: "" };
    await this.db.put("keys", s, "self");
    return s;
  }

  // -------------------------------------------------------------- accounts

  /** The archived accounts on this device: account id -> hash of the normalized email (null when unknown). */
  async accounts(): Promise<Record<string, string | null>> {
    const m = (await this.db.meta<Record<string, string | null>>(ACCOUNTS)) ?? {};
    let plain = false;
    for (const [id, e] of Object.entries(m)) {
      if (e !== null && e.includes("@")) {
        m[id] = await acctEmailHash(e); // a plain address from an earlier version becomes its hash
        plain = true;
      }
    }
    if (plain) await this.db.setMeta(ACCOUNTS, m);
    return m;
  }

  /** The active account's id: from its keys, else from its last registration; null for none. */
  async accountId(): Promise<string | null> {
    const s = await this.self();
    return s ? s.id.slice(0, ACCOUNT_CHARS) : ((await this.db.meta<string>(ACCOUNT)) ?? null);
  }

  /** The active account's email as the relay server sent it, or null. */
  async email(): Promise<string | null> {
    return (await this.db.meta<string>("email")) ?? null;
  }

  /** The archived account with this normalized email, or null. */
  async archivedAccount(normalized: string): Promise<string | null> {
    const active = await this.accountId();
    const h = await acctEmailHash(normalized);
    const legacy = await hexHash(normalized); // an archive made before the mailbox key
    const hit = Object.entries(await this.accounts()).find(([id, e]) => (e === h || e === legacy) && id !== active);
    return hit ? hit[0] : null;
  }

  /** An account switch is allowed only while this device is not logged in. */
  async canSwitch(): Promise<boolean> {
    return (await this.regState()) !== "registered";
  }

  /**
   * Switches the account on this device (only while not logged in). The active account is
   * archived under its account id (keys with no id are archived under a key-derived name),
   * then the archive of account `to` becomes active, or an empty account (to null) whose next
   * sign-in makes new keys. An archive is dropped only after the load committed, so a failed
   * write keeps both copies.
   */
  async switchAccount(to: string | null): Promise<void> {
    if (!(await this.canSwitch())) throw new ReasonError(R.tryAgain);
    await this.retryPendingLogout().catch(() => undefined); // the old account's logout goes out first
    await this.applySlotLocal();
    let from = await this.accountId();
    if (to !== null && to === from) return;
    const accounts = await this.accounts();
    if (from === null) {
      // keys with no id: the register reply may have been lost, so the relay server may know them; they are kept
      const k = await this.db.self();
      if (k) from = "unreg-" + b64urlEncode((await keyhash(k.sign_pub, k.enc_pub)).subarray(0, 8));
    }
    if (from !== null) {
      const all = await this.p.storageLocal.get(null);
      const local = Object.fromEntries(Object.entries(all).filter(([k]) => accountKey(k)));
      const rows = await this.db.activeRows();
      rows.meta = rows.meta.filter(([k]) => k !== "email"); // the archive holds no plain address
      await this.db.saveArchive(from, rows, local);
      const e = await this.email();
      const n = e === null ? null : normalizeEmail(e);
      accounts[from] = n === null ? null : await acctEmailHash(n);
    }
    const rows = to !== null && to in accounts ? await this.db.readArchive(to) : null;
    if (to !== null) delete accounts[to];
    await this.db.loadRows(rows, accounts);
    await this.files?.clearAll().catch(() => undefined); // files stay with no account: their rows say removed
    if (to !== null) await this.db.dropArchive(to).catch(() => undefined); // a stale one is never read: it is not listed
    this.pairingAgain.clear();
    this.replying.clear();
    await this.applySlotLocal();
    await this.p.clearAllNotifications().catch(() => undefined);
    await this.rebuildMenus();
    await this.updateBadge();
    await this.authChanged(true);
  }

  /** The storage.local keys of a loaded account go there (again after a stop in between). */
  private async applySlotLocal(): Promise<void> {
    const local = await this.db.meta<Record<string, unknown>>(SLOT_LOCAL);
    if (!local) return;
    const all = await this.p.storageLocal.get(null);
    await this.p.storageLocal.remove(Object.keys(all).filter((k) => accountKey(k)));
    await this.p.storageLocal.set(local);
    await this.db.del("meta", SLOT_LOCAL);
  }

  /** Key-loss check at start: marker present and the IDB keys store empty. */
  async keysLost(): Promise<boolean> {
    const m = (await this.p.storageLocal.get([REG_MARKER]))[REG_MARKER] as { id: string; registered: boolean } | undefined;
    if (!m || !m.registered) return false;
    return !(await this.db.self());
  }

  /**
   * Checks the saved keys on this device only (no relay server call). A failure marks them
   * broken and a later success clears the mark; keys are never deleted here. Keys with no id
   * yet (a sign-in in progress) are not checked. Returns false while they are broken.
   */
  async probeKeys(): Promise<boolean> {
    const self = await this.self();
    if (!self) return true;
    let ok = true;
    try {
      await checkKeys(self.sign.privateKey, self.enc.privateKey, self.enc_pub);
    } catch {
      ok = false;
    }
    if (ok !== (await this.keysBroken())) return ok;
    if (ok) await this.db.del("meta", KEYS_BROKEN);
    else await this.db.setMeta(KEYS_BROKEN, true);
    await this.authChanged(); // open views show or leave the keys screen
    return ok;
  }

  async keysBroken(): Promise<boolean> {
    return (await this.db.meta<boolean>(KEYS_BROKEN)) === true;
  }

  /** true after a message of a newer format version arrived, until the popup showed the update toast. */
  async newerSeen(): Promise<boolean> {
    return (await this.db.meta<boolean>(NEWER_SEEN)) === true;
  }

  /** The popup showed the update toast: clear the flag. */
  async newerShown(): Promise<void> {
    await this.db.del("meta", NEWER_SEEN);
  }

  /**
   * Delete broken keys, after the user confirmed: only the keys go, in one transaction with the
   * login state, so a failed write keeps them. The register marker stays, so the next sign-in
   * deletes the old device on the relay server. No relay server call (the keys cannot sign).
   * The keys are checked again first: keys that pass now are kept and the mark is cleared.
   */
  async deleteBrokenKeys(): Promise<void> {
    if (!(await this.self()) || (await this.probeKeys())) return;
    try {
      await this.db.tx(["keys", "meta"], async (tx) => {
        tx.objectStore("keys").delete("self");
        const m = tx.objectStore("meta");
        m.delete("reg");
        m.delete(KEYS_BROKEN);
        m.put(T.keysLost, "banner");
      });
    } catch (e) {
      const full = (e as { name?: unknown } | null)?.name === "QuotaExceededError";
      throw new UserError(actionLine("deleteKeys") + "\n" + (full ? T.storageFull : T.saveFailed));
    }
    await this.authChanged();
  }

  /** POST /peers with a "register" ticket. Returns the 409 "peer limit" body when the picker is needed. */
  async register(ticket: string, email: string | null, evict?: string[]): Promise<Record<string, unknown> | null> {
    const lost = (await this.p.storageLocal.get([REG_MARKER]))[REG_MARKER] as { id: string; registered: boolean } | undefined;
    const keys = await this.signInKeys();
    const body: Record<string, unknown> = {
      ticket,
      sign_pub: b64urlEncode(keys.sign_pub),
      enc_pub: b64urlEncode(keys.enc_pub),
      platform: this.p.platformName,
      push: null,
    };
    if (evict && evict.length) body.evict = evict;
    else await this.step(STEP.setUp); // a removal shows the removal (set by the page)
    let r: ApiReply;
    try {
      r = await this.api.call("POST", "/peers", { signer: { id: null, key: keys.sign.privateKey }, body });
    } catch (e) {
      if (e instanceof ApiError && e.status === 409 && e.error === "peer limit") return e.body;
      if (e instanceof ApiError && e.status === 409 && e.error === "id collision") {
        // the ticket is bound to these keys, so it cannot be sent again: only keys that
        // never registered are replaced, and the next sign-in gets a ticket for the new ones
        if (keys.id !== "") throw new ReasonError(R.tryAgain);
        await this.db.del("keys", "self");
        await this.signInKeys();
        throw new RestartError(R.tryAgain);
      }
      throw e;
    }
    await this.step(evict && evict.length ? STEP.loggingIn : STEP.loading);
    const id = typeof r.json.id === "string" ? r.json.id : "";
    const idb = b64urlTryDecode(id);
    // the id must carry our own keyhash, or peers drop every message from us
    if (!idb || idb.length !== ID_LEN || !equal(idb.subarray(ACCOUNT_LEN, ACCOUNT_LEN + KEYHASH_LEN), await keyhash(keys.sign_pub, keys.enc_pub)))
      throw new ReasonError(R.badReply);
    await this.db.put("keys", { ...keys, id }, "self");
    // a new setup (keys that never registered, no name yet): the default name says the browser and the system;
    // a device set up before keeps its name
    if (keys.id === "" && !(await this.db.meta<string>("my_name")) && !(await this.db.meta<string>("default_name"))) {
      const os = await this.p.platformOs?.().catch(() => null);
      await this.db.setMeta("default_name", browserDefaultName(this.p.platformName, os));
    }
    await this.db.setMeta(ACCOUNT, id.slice(0, ACCOUNT_CHARS));
    await this.p.storageLocal.set({ [REG_MARKER]: { id, registered: true } });
    await this.db.setMeta("reg", "registered");
    await this.db.setMeta("banner", null);
    if (email) await this.db.setMeta("email", email);
    await this.authChanged();
    const self = (await this.self())!;
    await this.mergePeers(r.json, self);
    if (lost && lost.id && lost.id !== id) {
      try {
        await this.api.call("DELETE", "/peers/" + lost.id, { signer: this.signerOf(self), body: { m: {} } });
      } catch {
        // 400 "bad request" counts as done; other errors: the peers mark it missing
      }
    }
    await this.pushReconcile().catch(() => undefined);
    return null;
  }

  /**
   * Once per version change: an unknown row that kept its JSON and is now understood becomes the row a normal
   * receive stores (same place, time, peer, n, and read state), with no notification, open, download, sync, or badge change.
   */
  private async reparseUnknown(): Promise<void> {
    if ((await this.db.meta<string>(LAST_RUN_VERSION)) === this.p.appVersion) return;
    for (const r of await this.db.history()) {
      if (r.type !== "unknown" || r.json === undefined || r.n === null || r.pairing_id === null) continue;
      const j = parseInnerJson(new TextEncoder().encode(r.json));
      const c = j?.content;
      const who = { id: r.peer ?? "", name: r.peer_name ?? null };
      const row =
        c && (c.type === "url" || c.type === "text" || c.type === "tel")
          ? this.inboundRow(who, c.type, c.value, r.n, r.pairing_id, r.mid ?? null, r.received)
          : c?.type === "file"
            ? this.fileRow(who, c.value, r.n, r.pairing_id, r.mid ?? null, r.received)
            : null;
      if (!row) continue;
      // a file row starts no download now or later by itself (no automatic tries left); its Download button still works
      if (row.type === "file") row.fs = { tries: DOWNLOAD_TRIES };
      // replaced only if still the same unknown row: a delete or mark-read since the read above is kept
      await this.db.updateHistory(r.id!, (cur) => (cur?.type === "unknown" && cur.json === r.json ? { ...row, id: cur.id, peer: cur.peer, read: cur.read } : null));
    }
    await this.db.setMeta(LAST_RUN_VERSION, this.p.appVersion);
  }

  async start(): Promise<void> {
    await this.files?.startup().catch(() => undefined);
    await this.reparseUnknown().catch(() => undefined);
    await this.applySlotLocal();
    if (await this.keysLost()) {
      await this.db.setMeta("banner", T.keysLost);
      return;
    }
    if (!(await this.self())) return void (await this.rebuildMenus());
    if (!(await this.probeKeys())) return;
    if ((await this.confirmRemoval()) || this.checking) return;
    await this.sweep();
    await this.pushReconcile().catch(() => undefined);
    await this.purgeHistory();
    await this.rebuildMenus();
  }

  async purgeHistory(): Promise<void> {
    const s = await this.settings();
    const t = now(this.p);
    await this.db.purgeHistory(t - s.historyDays * 86400_000, t);
  }

  /** Popup open: re-fetch waiting approves, timeouts, reconcile, gone recovery. */
  async onPopupOpen(): Promise<void> {
    void this.retryPendingLogout().catch(() => undefined);
    await this.purgeHistory().catch(() => undefined);
    if (await this.keysBroken()) return;
    // a removal check that may wipe decides first; nothing below starts while one runs
    if ((await this.confirmRemoval()) || this.checking) return;
    if ((await this.regState()) !== "registered") return;
    await this.timeoutCheck();
    await this.reconcileAllow();
    await this.pushReconcile(false, true).catch(() => undefined); // no setup tab from the popup
  }
}

/** The relay server's test push (POST /peers/:id/check): the body {"check":1}, never a message. */
export function isCheckPush(m: string): boolean {
  if (!m.startsWith("{")) return false;
  try {
    const v = JSON.parse(m) as unknown;
    return typeof v === "object" && v !== null && (v as Record<string, unknown>).check === 1;
  } catch {
    return false;
  }
}
