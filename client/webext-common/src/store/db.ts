// IndexedDB "pusharmor" (component-webext section 4.2). Migrations are
// additive and forward-only; a rollback build keeps the current version.
import { b64urlEncode } from "../crypto/b64url.ts";
import type { ReplayState } from "../model/replay.ts";
import type { FileValue } from "../model/message.ts";
import type { FileState } from "../model/filerow.ts";

const DB_NAME = "pusharmor";
const DB_VERSION = 1;
const STORES = ["keys", "meta", "peers", "replay", "history"] as const;
type StoreName = (typeof STORES)[number];

export interface SelfKeys {
  sign: CryptoKeyPair;
  enc: CryptoKeyPair;
  sign_pub: Uint8Array;
  enc_pub: Uint8Array;
  id: string;
}

export type Ruling = "approved" | "denied" | "none";
export type Platform4 = "android" | "ios" | "chrome" | "firefox" | "cli";

export interface PeerRow {
  id: string;
  sign_pub: Uint8Array;
  enc_pub: Uint8Array;
  platform: Platform4;
  created: number;
  ruling: Ruling;
  approves_me: boolean; // verified approve, or a GET /peers fetched after the verify
  denies_me: boolean;
  reachable: boolean;
  name: string | null;
  name_n: number;
  last_n: number; // send counter to this peer
  pairing_id: Uint8Array | null;
  hidden: boolean;
  allow_content?: boolean; // false = notifications for this device show no content; absent = allowed
  removed: boolean;
  missing: boolean;
  logged_out: boolean;
  listening?: boolean; // cli only: false = send only; absent = listening
  logout_n: number; // n of the last applied logout / login
  pinned: boolean; // true only when a pairing pinned the keys
  approve_verified: boolean; // the peer's approve verified on this device
  get_after_verify: boolean; // a GET /peers was fetched after the verify
  pending_approve_n: number; // verified approve kept while unruled (0 = none)
}

export interface HistoryRow {
  id?: number;
  dir: "in" | "out";
  peer: string | null;
  peer_name?: string | null; // last known name, kept for "(removed)"
  type: "url" | "text" | "tel" | "event" | "unknown" | "file";
  event?: "denied" | "logged_out" | "logged_in" | "unreadable" | "invalid";
  content: string;
  n: number | null;
  pairing_id: string | null;
  received: number;
  read: boolean;
  results?: Record<string, string>;
  count?: number; // merged consecutive events
  targets?: string[];
  mid?: string | null; // message id (inner "id"); absent on older rows
  json?: string; // type "unknown": the decrypted message JSON, kept to re-parse after an update (absent on older rows)
  utype?: string; // type "unknown": the raw type key of a content message from a newer version
  del_req?: string[]; // a Sync deletions delete that is not done yet: the devices it was sent to
  del_ok?: string[]; // of del_req, the devices whose push the relay server accepted
  file?: FileValue; // type "file": the file message (name already cleaned by the name rule); content is the name
  fs?: FileState; // type "file", received: download and decrypt state
}

function req<T>(r: IDBRequest<T>): Promise<T> {
  return new Promise((res, rej) => {
    r.onsuccess = () => res(r.result);
    r.onerror = () => rej(r.error);
  });
}

/** History keeps at most this many rows (the same value on every client). */
const HISTORY_MAX = 500;

/**
 * Inside a history transaction: only the newest HISTORY_MAX rows stay (by
 * received, then id). Rows dated after t (a clock that ran ahead, or a clock
 * set back) keep their time, unless a row at t would be dropped: only then
 * are they moved to t, so a row added at t is never the one dropped.
 */
function trimHistory(h: IDBObjectStore, t: number): void {
  const idx = h.index("received");
  const n = h.count();
  n.onsuccess = () => {
    const extra = n.result - HISTORY_MAX;
    if (extra <= 0) return;
    const g = idx.getAll(null, extra);
    g.onsuccess = () => {
      const old = g.result as HistoryRow[];
      if (old[old.length - 1]!.received < t) {
        for (const r of old) h.delete(r.id!);
        return;
      }
      const f = idx.openCursor(IDBKeyRange.lowerBound(t, true));
      f.onsuccess = () => {
        const c = f.result;
        if (c) {
          c.update({ ...(c.value as HistoryRow), received: t });
          c.continue();
          return;
        }
        let left = extra;
        const d = idx.openCursor();
        d.onsuccess = () => {
          const c2 = d.result;
          if (c2 && left-- > 0) {
            c2.delete();
            c2.continue();
          }
        };
      };
    };
  };
}

function txDone(tx: IDBTransaction): Promise<void> {
  return new Promise((res, rej) => {
    tx.oncomplete = () => res();
    tx.onerror = () => rej(tx.error);
    tx.onabort = () => rej(tx.error ?? new Error("aborted"));
  });
}

export function openDb(factory: IDBFactory = indexedDB, name = DB_NAME): Promise<IDBDatabase> {
  return new Promise((res, rej) => {
    const r = factory.open(name, DB_VERSION);
    r.onupgradeneeded = (ev) => {
      const db = r.result;
      // version 1
      if (ev.oldVersion < 1) {
        db.createObjectStore("keys");
        db.createObjectStore("meta");
        db.createObjectStore("peers", { keyPath: "id" });
        db.createObjectStore("replay");
        const h = db.createObjectStore("history", { keyPath: "id", autoIncrement: true });
        h.createIndex("received", "received");
        h.createIndex("msg", ["peer", "pairing_id", "n"]);
      }
    };
    r.onsuccess = () => res(r.result);
    r.onerror = () => rej(r.error);
  });
}

// Accounts: one account is active at a time and its rows are the stores above, as before.
// The others are archived, each in its own database ("pusharmor-acct-" + account id) with
// the same stores. Rows of the device itself stay in the active database on a switch.

/** meta key: the archived accounts, account id -> normalized email (null when unknown). */
export const ACCOUNTS = "accounts";
/** meta key: the storage.local keys of a loaded account, until they are written there. */
export const SLOT_LOCAL = "slot_local";
/** meta key of the device: a message of a newer format version arrived; the popup shows a toast once and clears it. */
export const NEWER_SEEN = "newer_seen";
export const LAST_RUN_VERSION = "last_run_version";
const ARCHIVE_PREFIX = "pusharmor-acct-";
/** meta keys of the device (clock offset, Firefox push setup), not of an account. */
const DEVICE_META = new Set([ACCOUNTS, SLOT_LOCAL, "offset_s", "fallback_push", "receive_mode", "setup_opened", "autopush", NEWER_SEEN]);

/** One account's rows of each store as [key, value] pairs. */
export type SlotRows = Record<StoreName, [IDBValidKey, unknown][]>;

/** true for a row that belongs to the active account (keys: only "self"; Firefox's web push keys stay). */
function accountRow(store: StoreName, key: IDBValidKey): boolean {
  if (store === "keys") return key === "self";
  if (store === "meta") return !DEVICE_META.has(String(key));
  return true;
}

/** All rows (an archive), or only the account's rows (the active database), in one transaction. */
async function readRows(db: IDBDatabase, all: boolean): Promise<SlotRows> {
  const tx = db.transaction([...STORES], "readonly");
  const out = {} as SlotRows;
  await Promise.all(
    STORES.map(async (s) => {
      const st = tx.objectStore(s);
      const [ks, vs] = await Promise.all([req(st.getAllKeys()), req(st.getAll())]);
      out[s] = ks.map((k, i): [IDBValidKey, unknown] => [k, vs[i]]).filter(([k]) => all || accountRow(s, k));
    }),
  );
  return out;
}

function writeRows(tx: IDBTransaction, rows: SlotRows): void {
  for (const s of STORES) {
    const st = tx.objectStore(s);
    for (const [k, v] of rows[s]) {
      if (s === "peers" || s === "history") st.put(v); // in-line keys
      else st.put(v, k);
    }
  }
}

export class Db {
  readonly db: IDBDatabase;
  readonly factory: IDBFactory;
  constructor(db: IDBDatabase, factory: IDBFactory = globalThis.indexedDB) {
    this.db = db;
    this.factory = factory;
  }

  // ---- accounts ----
  /** The active account's rows. */
  async activeRows(): Promise<SlotRows> {
    return readRows(this.db, false);
  }

  /** Writes the archive of an account, replacing an older one; local: its storage.local keys. */
  async saveArchive(account: string, rows: SlotRows, local: Record<string, unknown>): Promise<void> {
    const a = await openDb(this.factory, ARCHIVE_PREFIX + account);
    try {
      const tx = a.transaction([...STORES], "readwrite");
      const done = txDone(tx);
      for (const s of STORES) tx.objectStore(s).clear();
      writeRows(tx, rows);
      tx.objectStore("meta").put(local, SLOT_LOCAL);
      await done;
    } finally {
      a.close();
    }
  }

  async readArchive(account: string): Promise<SlotRows> {
    const a = await openDb(this.factory, ARCHIVE_PREFIX + account);
    try {
      return await readRows(a, true);
    } finally {
      a.close();
    }
  }

  async dropArchive(account: string): Promise<void> {
    await req(this.factory.deleteDatabase(ARCHIVE_PREFIX + account));
  }

  /**
   * One transaction: the active account's rows are replaced by rows (an archive, with its
   * storage.local keys as SLOT_LOCAL), or emptied for a new account (null), and the list of
   * archived accounts is set. Device rows stay.
   */
  async loadRows(rows: SlotRows | null, accounts: Record<string, string | null>): Promise<void> {
    await this.tx([...STORES], (tx) =>
      new Promise<void>((res, rej) => {
        const meta = tx.objectStore("meta");
        const g = meta.getAllKeys();
        g.onerror = () => rej(g.error);
        g.onsuccess = () => {
          for (const k of g.result) if (accountRow("meta", k)) meta.delete(k);
          tx.objectStore("keys").delete("self");
          for (const s of ["peers", "replay", "history"] as const) tx.objectStore(s).clear();
          meta.put({}, SLOT_LOCAL);
          if (rows) writeRows(tx, rows);
          meta.put(accounts, ACCOUNTS);
          res();
        };
      }),
    );
  }

  async get<T>(store: StoreName, key: IDBValidKey): Promise<T | undefined> {
    const tx = this.db.transaction(store, "readonly");
    return (await req(tx.objectStore(store).get(key))) as T | undefined;
  }

  async put(store: StoreName, value: unknown, key?: IDBValidKey): Promise<void> {
    const tx = this.db.transaction(store, "readwrite");
    tx.objectStore(store).put(value, key);
    await txDone(tx);
  }

  async del(store: StoreName, key: IDBValidKey): Promise<void> {
    const tx = this.db.transaction(store, "readwrite");
    tx.objectStore(store).delete(key);
    await txDone(tx);
  }

  async all<T>(store: StoreName): Promise<T[]> {
    const tx = this.db.transaction(store, "readonly");
    return (await req(tx.objectStore(store).getAll())) as T[];
  }

  async clear(stores: StoreName[]): Promise<void> {
    const tx = this.db.transaction(stores, "readwrite");
    for (const s of stores) tx.objectStore(s).clear();
    await txDone(tx);
  }

  /**
   * One readwrite transaction over the given stores. fn must only issue
   * requests synchronously or chained on request callbacks (no awaits on
   * foreign promises), so the transaction stays active.
   */
  async tx<T>(stores: StoreName[], fn: (t: IDBTransaction) => Promise<T>): Promise<T> {
    const tx = this.db.transaction(stores, "readwrite");
    const done = txDone(tx);
    let out: T;
    try {
      out = await fn(tx);
    } catch (e) {
      try {
        tx.abort();
      } catch {
        // already finished
      }
      await done.catch(() => undefined);
      throw e;
    }
    await done;
    return out;
  }

  // ---- meta ----
  /** Reads and writes one meta key in one transaction; fn returning undefined deletes the key. */
  async updateMeta<T>(key: string, fn: (v: T | undefined) => T | undefined): Promise<T | undefined> {
    return this.tx(["meta"], (tx) =>
      new Promise<T | undefined>((res, rej) => {
        const s = tx.objectStore("meta");
        const g = s.get(key);
        g.onsuccess = () => {
          const v = fn(g.result as T | undefined);
          if (v === undefined) s.delete(key);
          else s.put(v, key);
          res(v);
        };
        g.onerror = () => rej(g.error);
      }),
    );
  }

  async meta<T>(key: string): Promise<T | undefined> {
    return this.get<T>("meta", key);
  }
  async setMeta(key: string, value: unknown): Promise<void> {
    return this.put("meta", value, key);
  }

  // ---- keys ----
  async self(): Promise<SelfKeys | undefined> {
    return this.get<SelfKeys>("keys", "self");
  }

  // ---- peers ----
  async peer(id: string): Promise<PeerRow | undefined> {
    return this.get<PeerRow>("peers", id);
  }
  async peers(): Promise<PeerRow[]> {
    return this.all<PeerRow>("peers");
  }

  /**
   * Read-modify-write of one peer row in ONE readwrite transaction, so a
   * concurrent reserveN or update is never lost. fn gets the current row
   * (undefined if none) and returns the new row, or null to write nothing.
   * fn must be synchronous. Returns the row written, or null.
   */
  async updatePeer(id: string, fn: (cur: PeerRow | undefined) => PeerRow | null): Promise<PeerRow | null> {
    return this.tx(["peers"], (tx) =>
      new Promise<PeerRow | null>((res, rej) => {
        const s = tx.objectStore("peers");
        const g = s.get(id);
        g.onsuccess = () => {
          let row: PeerRow | null;
          try {
            row = fn(g.result as PeerRow | undefined);
          } catch (e) {
            return rej(e);
          }
          if (row) s.put(row);
          res(row);
        };
        g.onerror = () => rej(g.error);
      }),
    );
  }

  /** Counter rule: reserve n = last_n + 1 in one readwrite transaction, committed before use. */
  async reserveN(id: string): Promise<number> {
    return this.tx(["peers"], (tx) =>
      new Promise<number>((res, rej) => {
        const s = tx.objectStore("peers");
        const g = s.get(id);
        g.onsuccess = () => {
          const p = g.result as PeerRow | undefined;
          if (!p) return rej(new Error("no peer"));
          p.last_n += 1;
          s.put(p);
          res(p.last_n);
        };
        g.onerror = () => rej(g.error);
      }),
    );
  }

  /** Pin: ONE transaction over peers + replay (keys, pairing id, last_n = 0, fresh replay row). */
  async pin(id: string, signPub: Uint8Array, encPub: Uint8Array, pairingId: Uint8Array, base: PeerRow): Promise<boolean> {
    return this.tx(["peers", "replay"], (tx) =>
      new Promise<boolean>((res, rej) => {
        const ps = tx.objectStore("peers");
        const g = ps.get(id);
        g.onsuccess = () => {
          const cur = (g.result as PeerRow | undefined) ?? base;
          if (cur.pinned && cur.pairing_id && eq(cur.pairing_id, pairingId)) return res(false);
          const row: PeerRow = {
            ...cur,
            sign_pub: signPub,
            enc_pub: encPub,
            pairing_id: pairingId,
            last_n: 0,
            pinned: true,
            approve_verified: false,
            get_after_verify: false,
            approves_me: false,
            pending_approve_n: 0,
            logout_n: 0,
          };
          ps.put(row);
          const rs: ReplayState = { pairing_id: pairingId, h: 0, bitmap: new Uint8Array(13) };
          tx.objectStore("replay").put(rs, id);
          res(true);
        };
        g.onerror = () => rej(g.error);
      }),
    );
  }

  /** Drop the pin, pairing id, counter and replay window of one peer (Cancel pairing, timeout). */
  async unpin(id: string): Promise<void> {
    await this.tx(["peers", "replay"], (tx) =>
      new Promise<void>((res, rej) => {
        const ps = tx.objectStore("peers");
        const g = ps.get(id);
        g.onsuccess = () => {
          const p = g.result as PeerRow | undefined;
          if (p) {
            ps.put({
              ...p,
              pinned: false,
              pairing_id: null,
              last_n: 0,
              ruling: "none",
              approves_me: false,
              approve_verified: false,
              get_after_verify: false,
              pending_approve_n: 0,
              name: null,
              name_n: 0,
            } satisfies PeerRow);
          }
          tx.objectStore("replay").delete(id);
          res();
        };
        g.onerror = () => rej(g.error);
      }),
    );
  }

  /**
   * Replay check and record in ONE transaction with the History row
   * (catalog Replay window). Returns "accept" (state recorded, row added),
   * "dup" (seen n with a History row for (sender, pairing id, n); that row's
   * id returned), "seen" (seen n, no row) or "old" (n <= h - 100), or
   * "nostate" when no replay row exists or its pairing id differs.
   * peerFn, when given, is applied to the sender's peer row in the same
   * transaction on "accept" (as updatePeer), so a crash cannot keep the
   * replay record and lose that change.
   */
  async acceptN(
    sender: string,
    pairingIdB64: string,
    n: number,
    row: HistoryRow | null,
    check: (s: ReplayState) => "accept" | "seen" | "old",
    record: (s: ReplayState) => ReplayState,
    doRecord = true,
    peerFn?: (cur: PeerRow | undefined) => PeerRow | null,
  ): Promise<{ verdict: "accept" | "dup" | "seen" | "old" | "nostate"; rowId?: number; peer?: PeerRow | null }> {
    return this.tx(peerFn ? ["replay", "history", "peers"] : ["replay", "history"], (tx) =>
      new Promise((res, rej) => {
        const rs = tx.objectStore("replay");
        const g = rs.get(sender);
        g.onerror = () => rej(g.error);
        g.onsuccess = () => {
          const st = g.result as ReplayState | undefined;
          if (!st || b64urlEncode(st.pairing_id) !== pairingIdB64) return res({ verdict: "nostate" });
          const v = check(st);
          if (v === "accept") {
            if (!doRecord) return res({ verdict: "accept" });
            rs.put(record(st), sender);
            const done = (rowId?: number) => {
              if (!peerFn) return res({ verdict: "accept", rowId });
              const ps = tx.objectStore("peers");
              const pg = ps.get(sender);
              pg.onerror = () => rej(pg.error);
              pg.onsuccess = () => {
                let p: PeerRow | null;
                try {
                  p = peerFn(pg.result as PeerRow | undefined);
                } catch (e) {
                  return rej(e);
                }
                if (p) ps.put(p);
                res({ verdict: "accept", rowId, peer: p });
              };
            };
            if (row) {
              const a = tx.objectStore("history").add(row);
              a.onsuccess = () => {
                trimHistory(tx.objectStore("history"), row.received);
                done(a.result as number);
              };
              a.onerror = () => rej(a.error);
            } else done();
            return;
          }
          if (v === "old") return res({ verdict: "old" });
          const q = tx.objectStore("history").index("msg").getKey([sender, pairingIdB64, n]);
          q.onerror = () => rej(q.error);
          q.onsuccess = () => {
            if (q.result !== undefined) res({ verdict: "dup", rowId: q.result as number });
            else res({ verdict: "seen" });
          };
        };
      }),
    );
  }

  async historyRowFor(peer: string, pairingIdB64: string, n: number): Promise<number | undefined> {
    const tx = this.db.transaction("history", "readonly");
    return (await req(tx.objectStore("history").index("msg").getKey([peer, pairingIdB64, n]))) as number | undefined;
  }

  async replay(id: string): Promise<ReplayState | undefined> {
    return this.get<ReplayState>("replay", id);
  }

  // ---- history ----
  async addHistory(row: HistoryRow): Promise<number> {
    const tx = this.db.transaction("history", "readwrite");
    const done = txDone(tx);
    const h = tx.objectStore("history");
    const a = h.add(row);
    a.onsuccess = () => trimHistory(h, row.received);
    await done;
    return a.result as number;
  }

  /** Read-modify-write of one History row in ONE readwrite transaction (as updatePeer); fn must be synchronous. */
  async updateHistory(id: number, fn: (cur: HistoryRow | undefined) => HistoryRow | null): Promise<HistoryRow | null> {
    return this.tx(["history"], (tx) =>
      new Promise<HistoryRow | null>((res, rej) => {
        const s = tx.objectStore("history");
        const g = s.get(id);
        g.onsuccess = () => {
          let row: HistoryRow | null;
          try {
            row = fn(g.result as HistoryRow | undefined);
          } catch (e) {
            return rej(e);
          }
          if (row) s.put(row);
          res(row);
        };
        g.onerror = () => rej(g.error);
      }),
    );
  }

  async history(): Promise<HistoryRow[]> {
    const rows = await this.all<HistoryRow>("history");
    return rows.sort((a, b) => b.received - a.received || (b.id ?? 0) - (a.id ?? 0));
  }

  /** Deletes the rows that match (url, text, and tel rows only); returns their row ids. */
  async deleteHistoryWhere(match: (r: HistoryRow) => boolean): Promise<number[]> {
    const tx = this.db.transaction("history", "readwrite");
    const done = txDone(tx);
    const out: number[] = [];
    const c = tx.objectStore("history").openCursor();
    c.onsuccess = () => {
      const cur = c.result;
      if (!cur) return;
      const row = cur.value as HistoryRow;
      if (row.type !== "event" && match(row)) {
        out.push(row.id!);
        cur.delete();
      }
      cur.continue();
    };
    await done;
    return out;
  }

  async purgeHistory(before: number, t: number): Promise<void> {
    const tx = this.db.transaction("history", "readwrite");
    const idx = tx.objectStore("history").index("received");
    const r = idx.openCursor(IDBKeyRange.upperBound(before, true));
    r.onsuccess = () => {
      const c = r.result;
      if (c) {
        c.delete();
        c.continue();
      } else trimHistory(tx.objectStore("history"), t);
    };
    await txDone(tx);
  }
}

function eq(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

export function newPeerRow(id: string, signPub: Uint8Array, encPub: Uint8Array, platform: Platform4, created: number): PeerRow {
  return {
    id,
    sign_pub: signPub,
    enc_pub: encPub,
    platform,
    created,
    ruling: "none",
    approves_me: false,
    denies_me: false,
    reachable: false,
    name: null,
    name_n: 0,
    last_n: 0,
    pairing_id: null,
    hidden: false,
    removed: false,
    missing: false,
    logged_out: false,
    logout_n: 0,
    pinned: false,
    approve_verified: false,
    get_after_verify: false,
    pending_approve_n: 0,
  };
}
