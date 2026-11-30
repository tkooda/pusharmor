// Interface the two shells implement (component-webext section 2). Shared
// code never touches chrome.* or browser.* directly.
import type { MenuMode } from "./core/actions.ts";
import type { PushFields } from "./crypto/labels.ts";

export type { PushFields };

export interface KV {
  get(keys: string[] | null): Promise<Record<string, unknown>>;
  set(items: Record<string, unknown>): Promise<void>;
  remove(keys: string[]): Promise<void>;
}

export interface MenuPeer {
  id: string;
  name: string;
}

export interface Platform {
  platformName: "chrome" | "firefox";
  /** Manifest version (x.y.z). */
  appVersion: string;
  isAndroid: boolean;
  /** runtime.getPlatformInfo().os: "win", "mac", "linux", "cros", "android", ... */
  platformOs?(): Promise<string>;
  /** quiet: never open a tab (Firefox setup) for this call. fresh: drop the current subscription first (Chrome). */
  pushSubscribe(vapidPub: Uint8Array, quiet?: boolean, fresh?: boolean): Promise<PushFields>;
  pushCurrent(): Promise<PushFields | null>;
  pushUnsubscribe(): Promise<void>;
  /** Basic notification; re-creating the same id replaces it. */
  notify(id: string, title: string, body: string): void;
  clearNotification(id: string): void;
  clearAllNotifications(): Promise<void>;
  /** Whether the view that sent a request is still open: the full tab tabId, or with no tab a popup. */
  viewOpen?(tabId?: number): Promise<boolean>;
  /** Opens a tab; resolves to its id when known. */
  openTab(url: string, active: boolean): Promise<number | null>;
  /** Loads the extension page page.html + hash in tab tabId (Firefox sign-in returns to its tab). */
  showPage(tabId: number, hash: string): void;
  /** Chrome: false in a copy whose extension id is not a store id (its Google login redirect is not allowed). */
  chromeIdKnown?: boolean;
  /** Chrome: the login redirect URL of this browser (identity.getRedirectURL); null elsewhere. */
  authRedirect?(): string | null;
  /** Chrome: identity.launchWebAuthFlow; resolves to the final redirect URL. Firefox: null (tab flow). */
  authFlow(url: string): Promise<string | null>;
  /** Auto-open in the last focused normal window; false when no window exists. */
  autoOpenTab(url: string): Promise<boolean>;
  menusRebuild(peers: MenuPeer[], showAll: boolean, mode?: MenuMode): void;
  setBadge(text: string): void;
  storageLocal: KV;
  storageSession: KV;
  /** Persisted alarm (chrome.alarms / browser.alarms). */
  alarmAt(name: string, whenMs: number): void;
  clearAlarm(name: string): void;
  fetch(input: string, init: RequestInit): Promise<Response>;
  now(): number;
}

/** The browser refused a push subscription (push service off or not available). noService: it has no working push service. */
/** The browser's own push service did not start (Firefox autopush). */
export class PushNotStarted extends Error {}

export class PushRefused extends Error {
  readonly noService: boolean;
  constructor(message: string, noService = false) {
    super(message);
    this.noService = noService;
  }
}
