import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { N } from "./fakedom.ts";
import { idText, renderPeers } from "../src/ui/peersview.ts";
import type { UiEnv } from "../src/ui/dom.ts";

const all = (n: N): N[] => [n, ...n.kids.flatMap(all)];
const find = (n: N, f: (x: N) => boolean): N | undefined => all(n).find(f);
const hasClass = (n: N, c: string) => n.cls.has(c) || (n.attrs.class ?? "").split(" ").includes(c);
const closest = (n: N) => (sel: string) => {
  for (let x: N | null = n; x; x = x.parent) {
    for (const s of sel.split(",").map((t) => t.trim())) if (s.startsWith(".") ? hasClass(x, s.slice(1)) : x.tag === s) return x;
  }
  return null;
};
const click = (on: N, target: N) => {
  for (const f of on.on.click ?? []) f({ target: Object.assign(target, { closest: closest(target) }), preventDefault() {}, stopPropagation() {} });
};
const peer = (over: object) => ({ id: "p1", label: "Phone", platform: "android", lines: [], actions: [], countdown: null, fingerprint: null, pk: null, greyed: null, hidden: false, sendable: true, approvesMe: true, paired: true, section: "paired", ...over });

async function draw(peers: object[], copyId?: (text: string) => void): Promise<N> {
  const env = { call: async () => ({ ok: true, data: { self: { id: "me", name: "Me" }, peers } }) } as unknown as UiEnv;
  const root = new N("div");
  await renderPeers(env, root as unknown as HTMLElement, false, undefined, undefined, false, copyId);
  return root;
}

test("Devices: a paired device's status icons sit at the right end of its status line, wrapping only when they do not fit", async () => {
  const r = await draw([peer({})]);
  const stat = find(r, (x) => hasClass(x, "stat"))!;
  const line = stat.parent!;
  assert.ok(hasClass(line, "sline"), "on the status line");
  assert.ok(line.textContent.startsWith("Paired"));
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(css, /\.sline \{ display: flex; flex-wrap: wrap;[^}]*\}/);
  assert.match(css, /\.sline \.stat \{ margin-left: auto; \}/);
});

test("Devices: a tap on a paired device card copies its device ID; buttons do not", async () => {
  const copied: string[] = [];
  const id = "A".repeat(40);
  const r = await draw([peer({ id }), peer({ id: "B".repeat(40), label: "Tablet", paired: false, section: "waiting", approvesMe: false, actions: ["pair", "deny"] })], (t) => void copied.push(t));
  const card = find(r, (x) => x.attrs.id === "peer-" + id)!;
  click(card, find(card, (x) => hasClass(x, "name"))!);
  assert.deepEqual(copied, [idText(id)!]);
  assert.match(copied[0], /^\d{3}-\d{3}-\d{3}$/);
  click(card, find(card, (x) => x.tag === "button")!); // the More menu button
  assert.equal(copied.length, 1);
});

test("Devices: a tap on a device in any state copies its device ID; a greyed name keeps its own tap", async () => {
  const ids = ["B", "C", "D", "E", "F"].map((c) => c.repeat(40));
  const copied: string[] = [];
  const r = await draw(
    [
      peer({ id: ids[0], label: "Tablet", paired: false, section: "waiting", approvesMe: false, actions: ["pair", "deny"] }),
      peer({ id: ids[1], label: "Watch", paired: false, section: "pairing", fingerprint: "ABCD", pk: "k", actions: ["approve", "deny"] }),
      peer({ id: ids[2], label: "Old", greyed: "logged out" }),
      peer({ id: ids[3], label: "Gone", rejected: true, paired: false, section: "waiting", actions: ["pair"] }),
    ],
    (t) => void copied.push(t),
  );
  for (const id of ids.slice(0, 4)) {
    const row = find(r, (x) => x.attrs.id === "peer-" + id)!;
    click(row, find(row, (x) => hasClass(x, "t2") || hasClass(x, "pair-head"))!);
    assert.equal(copied.pop(), idText(id), id);
    click(row, find(row, (x) => x.tag === "button")!);
    assert.equal(copied.length, 0, "a button does not copy");
  }
  const old = find(r, (x) => x.attrs.id === "peer-" + ids[2])!;
  click(old, find(old, (x) => hasClass(x, "name"))!);
  assert.equal(copied.length, 0, "the greyed name tap is not a copy");
});

test("Devices: the popup copies the tapped device ID with the Device ID copied toast, and the tap does not open Send", () => {
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /renderPeers\(env, pane, !!page, arg, undefined, openPair, \(t\) => void copyText\(env, t, T\.idCopied\)\)/);
  assert.doesNotMatch(pop, /show\("send", false, undefined, id, true\)/);
});
