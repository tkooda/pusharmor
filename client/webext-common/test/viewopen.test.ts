import assert from "node:assert/strict";
import { test } from "node:test";
import { basePlatform } from "../src/shellkit.ts";
import type { Browser } from "../src/shim-types.ts";

type Ctx = { contextType: string; tabId: number; windowId: number; documentUrl?: string };

/** A browser with only the open views given; getContexts filters by context type like the real one. */
function platformWith(open: Ctx[], withContexts = true) {
  const b = {
    storage: { local: {}, session: {} },
    runtime: {
      getManifest: () => ({ version: "0" }),
      ...(withContexts ? { getContexts: async (f: { contextTypes: string[] }) => open.filter((c) => f.contextTypes.includes(c.contextType)) } : {}),
    },
  } as unknown as Browser;
  return basePlatform(b, "chrome", false, {} as never);
}

test("viewOpen: a popup tap is not open when only a full tab of the extension is open", async () => {
  const p = platformWith([{ contextType: "TAB", tabId: 5, windowId: 1, documentUrl: "moz-extension://x/page.html#/options" }]);
  assert.equal(await p.viewOpen!(undefined), false);
});

test("viewOpen: a popup tap is open when the popup is open", async () => {
  const p = platformWith([{ contextType: "POPUP", tabId: -1, windowId: 1 }]);
  assert.equal(await p.viewOpen!(undefined), true);
});

test("viewOpen: a tab tap checks its own tab id; with no getContexts a view counts as open", async () => {
  const p = platformWith([{ contextType: "TAB", tabId: 5, windowId: 1 }]);
  assert.equal(await p.viewOpen!(5), true);
  assert.equal(await p.viewOpen!(6), false);
  assert.equal(await platformWith([], false).viewOpen!(undefined), true);
});

test("viewOpen: a popup tap is open for the full-screen Android popup, a TAB showing popup.html", async () => {
  const p = platformWith([{ contextType: "TAB", tabId: 9, windowId: 1, documentUrl: "moz-extension://x/popup.html" }]);
  assert.equal(await p.viewOpen!(undefined), true);
});
