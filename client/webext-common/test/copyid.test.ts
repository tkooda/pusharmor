// Settings: a click on this device's name copies its ID; History: a click on a device copies its ID.
import assert from "node:assert/strict";
import { test } from "node:test";
import { N, toastEl } from "./fakedom.ts";
import { ownCard } from "../src/ui/peersview.ts";
import { copyIdOnClick } from "../src/ui/popup.ts";
import { dismissToast } from "../src/ui/dialog.ts";
import type { UiEnv } from "../src/ui/dom.ts";

const realId = "CuVpna7--EmbFH3LCvfiANtnCurGpyStSXIO6AUz"; // 30 bytes
const all = (n: N): N[] => [n, ...n.kids.flatMap(all)];
const wait = () => new Promise((r) => setTimeout(r, 60));

test("Settings: a click on this device's name copies the device ID; Rename stays its own button", () => {
  const got: string[] = [];
  const card = ownCard({} as UiEnv, "Work laptop", "chrome", realId, (t) => void got.push(t)) as unknown as N;
  const txt = all(card).find((n) => (n.attrs.class ?? "").split(" ").includes("txt"))!;
  assert.equal(txt.attrs.title, "Copy device ID");
  assert.equal(txt.attrs["aria-label"], undefined);
  assert.deepEqual(txt.kids.map((n) => n.textContent), ["Work laptop", "Device ID: 009-804-535"]);
  for (const f of txt.on.click ?? []) f({});
  assert.equal(got.length, 1);
  assert.match(got[0]!, /^\d{3}-\d{3}-\d{3}$/);
  const edit = all(card).find((n) => n.tag === "button")!;
  assert.equal(edit.attrs["aria-label"], "Rename");
  for (const f of edit.on.click ?? []) f({});
  assert.equal(got.length, 1);
});

test("History: a click on a device copies its ID and shows Device ID copied", async () => {
  const copied: string[] = [];
  const env = { copy: async (t: string) => void copied.push(t) } as unknown as UiEnv;
  const who = copyIdOnClick(env, new N("span") as unknown as HTMLElement, realId) as unknown as N;
  assert.equal(who.attrs.title, "Copy device ID");
  assert.equal(who.attrs["aria-label"], undefined);
  for (const f of who.on.click ?? []) f({});
  await wait();
  assert.equal(copied.length, 1);
  assert.match(copied[0]!, /^\d{3}-\d{3}-\d{3}$/);
  assert.equal(toastEl()?.textContent, "Device ID copied");
  dismissToast();
});
