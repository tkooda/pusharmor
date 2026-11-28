// Settings: a click on this device's name copies its ID; History device names do not.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { N } from "./fakedom.ts";
import { ownCard } from "../src/ui/peersview.ts";
import type { UiEnv } from "../src/ui/dom.ts";

const realId = "CuVpna7--EmbFH3LCvfiANtnCurGpyStSXIO6AUz"; // 30 bytes
const all = (n: N): N[] => [n, ...n.kids.flatMap(all)];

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

test("History: a device name in a History item does not copy its ID", () => {
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  const rpc = readFileSync(new URL("../src/core/rpc.ts", import.meta.url), "utf8");
  assert.doesNotMatch(pop, /copyIdOnClick/);
  assert.match(pop, /closest\("\.acts, \.rcpt, \.hselcell"\)\) return;/);
  assert.match(rpc, /recipients: r\.targets!\.map\(\(id\) => \(\{ name: short/);
});
