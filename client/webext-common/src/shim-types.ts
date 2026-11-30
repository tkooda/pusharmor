// Types for the small part of the WebExtension "browser" namespace the shells
// use (Chrome MV3 and Firefox both return promises). Types only: shared code
// never touches the globals; each shell resolves them in its shim.ts.

import type { PortLike } from "./model/imgfetch.ts";

interface StorageArea {
  get(keys: string[] | null): Promise<Record<string, unknown>>;
  set(items: Record<string, unknown>): Promise<void>;
  remove(keys: string[]): Promise<void>;
}

export interface Tab {
  id?: number;
  url?: string;
  windowId?: number;
  /** Firefox: the tab is in private browsing. */
  incognito?: boolean;
}

export interface MessageSender {
  tab?: Tab;
  id?: string;
  url?: string;
}

export interface Event<F> {
  addListener(f: F): void;
  removeListener(f: F): void;
}

export interface MenuInfo {
  menuItemId: string | number;
  parentMenuItemId?: string | number;
  linkUrl?: string;
  pageUrl?: string;
  selectionText?: string;
  /** An image (or other media) element's source. */
  srcUrl?: string;
  frameId?: number;
  contexts?: string[];
}

export interface Browser {
  runtime: {
    id: string;
    getURL(path: string): string;
    getManifest(): { name: string; version: string };
    sendMessage(msg: unknown): Promise<unknown>;
    onMessage: Event<(msg: unknown, sender: MessageSender, sendResponse: (r: unknown) => void) => boolean | void | Promise<unknown>>;
    onStartup: Event<() => void>;
    onInstalled: Event<(d: { reason: string }) => void>;
    getPlatformInfo(): Promise<{ os: string }>;
    onConnect?: Event<(p: PortLike) => void>;
    /** Chrome 116+, Firefox 129+ */
    getContexts?(f: { contextTypes: string[] }): Promise<{ contextType?: string; tabId: number; windowId: number; documentUrl?: string }[]>;
  };
  storage: {
    local: StorageArea;
    session: StorageArea;
    onChanged: Event<(changes: Record<string, { newValue?: unknown }>, area: string) => void>;
  };
  notifications: {
    create(id: string, opts: { type: "basic"; iconUrl?: string; title: string; message: string }): Promise<string>;
    clear(id: string): Promise<boolean>;
    getAll(): Promise<Record<string, unknown>>;
    /** Chrome only. */
    getPermissionLevel?(): Promise<string>;
    onClicked: Event<(id: string) => void>;
  };
  tabs: {
    create(p: { url: string; active?: boolean; windowId?: number }): Promise<Tab>;
    query(q: { active: boolean; currentWindow: boolean }): Promise<Tab[]>;
    getCurrent(): Promise<Tab | undefined>;
    remove(id: number): Promise<void>;
    reload(id: number): Promise<void>;
    update(id: number, p: { active?: boolean; url?: string }): Promise<Tab>;
    /** Firefox (MV2): code in a frame of a tab (activeTab). */
    executeScript?(tabId: number, d: { frameId?: number; code: string }): Promise<unknown[]>;
  };
  extension?: { getViews?(f: { type: string }): unknown[]; inIncognitoContext?: boolean };
  windows?: {
    getLastFocused(q: { windowTypes: string[] }): Promise<{ id?: number }>;
    update(id: number, p: { focused?: boolean }): Promise<unknown>;
    getAll?(q: { windowTypes: string[] }): Promise<{ id?: number; incognito?: boolean; focused?: boolean }[]>;
    create?(p: { url: string; incognito?: boolean; focused?: boolean }): Promise<unknown>;
  };
  alarms: {
    create(name: string, info: { when?: number; delayInMinutes?: number }): void;
    clear(name: string): Promise<boolean>;
    onAlarm: Event<(a: { name: string }) => void>;
  };
  /** getSelf needs no "management" permission (Chrome and Firefox). */
  management?: { getSelf(): Promise<{ installType?: string }> };
  permissions?: { request(p: { permissions: string[] }): Promise<boolean> };
  downloads?: {
    download(o: { url: string; filename?: string; saveAs?: boolean }): Promise<number>;
    search(q: { id: number }): Promise<{ filename?: string }[]>;
    onChanged?: Event<(d: { id: number; state?: { current?: string } }) => void>;
  };
  action?: { setBadgeText(d: { text: string }): Promise<void>; openPopup?(): Promise<void> };
  browserAction?: { setBadgeText(d: { text: string }): Promise<void>; openPopup?(): Promise<void> };
  contextMenus?: MenusApi;
  menus?: MenusApi & {
    onShown: Event<(info: MenuInfo, tab: Tab) => void>;
    refresh(): Promise<void>;
  };
  /** Chrome: the offscreen document that runs file transfers (reason BLOBS). */
  offscreen?: {
    createDocument(p: { url: string; reasons: string[]; justification: string }): Promise<void>;
    closeDocument(): Promise<void>;
  };
  identity?: { launchWebAuthFlow(d: { url: string; interactive: boolean }): Promise<string>; getRedirectURL(): string };
  scripting?: {
    executeScript<A extends unknown[]>(d: { target: { tabId: number; frameIds?: number[] }; func: (...args: A) => unknown; args?: A }): Promise<{ result: unknown }[]>;
  };
  webRequest?: {
    onBeforeRequest: {
      addListener(
        f: (d: WebRequestDetails) => { cancel?: boolean } | Record<string, never> | Promise<{ cancel?: boolean }>,
        filter: { urls: string[] },
        extra: string[],
      ): void;
    };
  };
}

interface MenusApi {
  create(p: { id: string; parentId?: string; title: string; contexts?: string[] }): void;
  update(id: string, p: { title: string }): Promise<void>;
  removeAll(): Promise<void>;
  onClicked: Event<(info: MenuInfo, tab?: Tab) => void>;
}

export interface WebRequestDetails {
  url: string;
  method: string;
  tabId: number;
  type: string;
  originUrl?: string;
  /** Firefox: the request comes from private browsing. */
  incognito?: boolean;
  requestBody?: { raw?: { bytes?: ArrayBuffer }[] };
}
