import assert from "node:assert/strict";
import { test } from "node:test";
import type { PeerView } from "../src/core/rpc.ts";
import { accountLine, fitMiddle, menuFit, nextTabIndex, peerStatus, platformLabel, shortTime } from "../src/ui/dom.ts";

const peer = (o: Partial<PeerView>): PeerView => ({
  id: "x", label: "Phone", platform: "android", lines: [], actions: [], countdown: null, fingerprint: null, pk: null,
  greyed: null, hidden: false, sendable: true, approvesMe: true, paired: true, ...o,
});

test("peer status line by priority, replaced by pairing and note lines", () => {
  assert.deepEqual(peerStatus(peer({ greyed: "(missing)" })), { kind: "off", word: "(missing)" });
  assert.deepEqual(peerStatus(peer({ greyed: "logged out" })), { kind: "off", word: "Logged out" });
  assert.deepEqual(peerStatus(peer({ greyed: "unreachable" })), { kind: "off", word: "Unreachable" });
  assert.deepEqual(peerStatus(peer({ greyed: "send only" })), { kind: "off", word: "Not listening" });
  assert.deepEqual(peerStatus(peer({})), { kind: "ok", word: "Paired" });
  assert.deepEqual(peerStatus(peer({ approvesMe: false, sendable: false })), { kind: "wait", word: "Unconfirmed" });
  assert.deepEqual(peerStatus(peer({ approvesMe: false, sendable: false, actions: ["pair", "deny"] })), { kind: "none", word: "Not paired" });
  assert.equal(peerStatus(peer({ greyed: "Rejected by Phone" })), null); // note line takes its place
  assert.equal(peerStatus(peer({ lines: ["Pairing with Phone"] })), null);
  assert.equal(peerStatus(peer({ fingerprint: "K7QD" })), null);
  assert.equal(platformLabel("ios"), "iOS");
  assert.equal(platformLabel("firefox"), "Firefox");
  assert.equal(platformLabel("cli"), "CLI");
});

test("middle ellipsis keeps head and tail with exactly one ...", () => {
  const url = "https://www.example.com/recipes/2026/10/weeknight-lemon-pasta";
  assert.equal(fitMiddle(url, (s) => s.length <= 80), url);
  const s = fitMiddle(url, (x) => x.length <= 30);
  assert.equal(s.length, 30);
  assert.equal(s.split("...").length, 2);
  assert.ok(s.startsWith("https://www.exampl")); // head two thirds
  assert.ok(s.endsWith("mon-pasta")); // tail one third
  assert.equal(fitMiddle(url, () => false), "...");
});

test("short History time: clock today, Yesterday, else month and day", () => {
  const now = new Date(2026, 9, 29, 15, 0).getTime();
  assert.equal(shortTime(new Date(2026, 9, 29, 9, 24).getTime(), now), new Date(2026, 9, 29, 9, 24).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" }));
  assert.equal(shortTime(new Date(2026, 9, 28, 23, 59).getTime(), now), "Yesterday");
  assert.equal(shortTime(new Date(2026, 9, 1, 8, 0).getTime(), now), new Date(2026, 9, 1).toLocaleDateString([], { month: "short", day: "numeric" }));
});

test("status and error text is announced: live regions and field errors wired to inputs", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  // transient messages are one bottom toast (role status, or alert for errors)
  for (const f of ["popup.ts", "peersview.ts", "page.ts"]) assert.doesNotMatch(rd(f), /class: "(status|result)"/, f);
  assert.match(rd("dialog.ts"), /role: kind === "err" \? "alert" : "status"/);
  const page = rd("page.ts");
  assert.match(page, /setAttribute\("role", "alert"\)/); // bad help is an alert
  assert.match(page, /setAttribute\("aria-invalid", "true"\)/);
  assert.match(page, /describe\(email, emailHelp/);
  assert.match(page, /describe\(code, codeHelp/);
  assert.match(page, /setHelp\(emailHelp, bad, true, email\)/);
  assert.match(page, /setHelp\(codeHelp, msg[^\n]*, true, code\)/);
  assert.match(rd("peersview.ts"), /await redraw\(p\.id\);\s+if \(msg\) toast\(msg, "err"\);/); // the message shows after the redraw
});

test("tab keys: arrows wrap, Home and End jump, others pass", () => {
  assert.equal(nextTabIndex("ArrowRight", 3, 4), 0);
  assert.equal(nextTabIndex("ArrowRight", 0, 4), 1);
  assert.equal(nextTabIndex("ArrowLeft", 0, 4), 3);
  assert.equal(nextTabIndex("Home", 2, 4), 0);
  assert.equal(nextTabIndex("End", 0, 4), 3);
  assert.equal(nextTabIndex("a", 0, 4), null);
});

test("popup tabs are a full tab widget; headings, main landmark, reduced motion", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const pop = rd("popup.ts");
  assert.match(pop, /role: "tabpanel"/);
  assert.match(pop, /"aria-controls": "panel"/);
  assert.match(pop, /"aria-labelledby", "tab-"/);
  assert.match(pop, /setAttribute\("tabindex", on \? "0" : "-1"\)/);
  assert.match(pop, /tabs\.addEventListener\("keydown"/);
  assert.match(rd("dom.ts"), /h\("h2", \{ class: "sh"/);
  for (const f of ["popup.html", "page.html"]) assert.match(rd(f), /<main id="app">/);
  assert.match(rd("style.css"), /prefers-reduced-motion: reduce/);
});

test("focus moves sensibly on view change, dialogs and errors", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const page = rd("page.ts");
  assert.match(page, /heading\.focus\(\)/); // done step and limit view
  assert.match(page, /h\("h1", \{ tabindex: "-1" \}/);
  const peers = rd("peersview.ts");
  assert.match(peers, /await redraw\(p\.id\)/); // focus returns to the row after an action
  assert.match(peers, /\.sh"\)\)\?\.focus\(\)/); // or the first heading when the row is gone
  assert.match(peers, /edit\.focus\(\)/); // after Rename
  const pop = rd("popup.ts");
  // every confirm is the shared dialog (focus on Cancel, Esc cancels, focus restored; see dialog.test.ts)
  assert.match(peers, /confirmDialog\("Remove device\?"/);
  assert.doesNotMatch(pop, /Delete all history/);
  assert.match(pop, /confirmDialog\("Delete account\?"/);
  for (const f of ["popup.ts", "peersview.ts", "page.ts"]) assert.doesNotMatch(rd(f), /confirm-inline|class: "confirm"|class: "keep"/, f);
  assert.match(pop, /"aria-label": "Unread"/);
  assert.match(pop, /content\.addEventListener\("keydown"/); // keyboard marks read
});

test("a failed start shows the error with a Retry button in the popup and the tab", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  assert.match(rd("dom.ts"), /export function failView/);
  assert.match(rd("dom.ts"), /"Retry"/);
  assert.match(rd("popup.ts"), /failView\(root, \(e as Error\)\.message, \(\) => void again\(\)\)/);
  assert.match(rd("page.ts"), /failView\(root, \(e as Error\)\.message, \(\) => void mountPage\(/);
});

test("popup views render into a per-show pane, so a stale tab cannot mix rows into the current one", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /const pane = h\("div"/);
  assert.match(pop, /body\.append\(pane\)/);
  assert.doesNotMatch(pop, /(sendView|historyView|renderPeers|settingsView)\(env, body/);
});

test("firefox background retries a failed start on every use of ready (alarms, push, messages)", async () => {
  const { readFileSync } = await import("node:fs");
  const bg = readFileSync(new URL("../../firefox/src/background.ts", import.meta.url), "utf8");
  assert.match(bg, /const whenReady = \(\) => \{\s*autopush\?\.wake\(\);\s*return \(ready = ready\.catch\(\(\) => init\(\)\)\);\s*\};/);
  assert.doesNotMatch(bg, /ready\.then\(/);
});

test("firefox background drops autopush when start() throws, so the retry starts it again", async () => {
  const { readFileSync } = await import("node:fs");
  const bg = readFileSync(new URL("../../firefox/src/background.ts", import.meta.url), "utf8");
  assert.match(bg, /try \{\s*await autopush\.start\(\);\s*\} catch \(e\) \{[^}]*autopush\.stop\(\);\s*autopush = null;\s*throw e;/);
  assert.match(bg, /if \(!isAndroid && !autopush\)/);
});

test("Log out acts at once: no confirm, one signout call, Delete account still opens its page", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/" + f, import.meta.url), "utf8");
  assert.doesNotMatch(rd("core/texts.ts"), /logoutConfirm/);
  const popup = rd("ui/popup.ts");
  assert.doesNotMatch(popup, /logoutConfirm|confirmOut|closeConfirm/);
  assert.doesNotMatch(rd("ui/style.css"), /confirm-out/);
  assert.ok(popup.includes('const logOut = h("button", {\n    onclick: async () => {\n      logOut.disabled = true;\n      outBar.start(STEP.loggingOut);\n      try {\n        await rpc(env, "signout");'));
  assert.ok(popup.includes('group(acctRow, h("div", { class: "srow acct-acts" }, btns)), outBar.el'));
  assert.ok(popup.includes('env.openPage("#login=delete-account")'));
  assert.equal(popup.split('rpc(env, "signout")').length, 2, "only one signout call");
});

test("settings account line is hidden while logged out", () => {
  assert.equal(accountLine({ email: "a@b.co", reg: "registered" }), "Logged in as a@b.co");
  assert.equal(accountLine({ email: "a@b.co", reg: "logged_out" }), null);
  assert.equal(accountLine({ email: null, reg: "registered" }), null);
});

test("popup size is fixed in static CSS: no viewport-relative width, one height on every tab", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  const body = /\nbody \{([^}]*)\}/.exec(css)![1]!;
  assert.match(body, /width: 400px;/);
  assert.match(body, /height: 560px;/);
  assert.doesNotMatch(body, /vw|max-height/);
  assert.match(readFileSync(new URL("../src/ui/popup.html", import.meta.url), "utf8"), /<link rel="stylesheet" href="style.css">/);
});

test("popup header stays mounted: only the content area scrolls, reset on each tab, with a loading line", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(/\nbody \{([^}]*)\}/.exec(css)![1]!, /overflow: hidden;/);
  assert.match(css, /#panel \{[^}]*overflow-y: auto;/);
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /body\.scrollTop = 0;/);
  assert.match(pop, /class: "loading", role: "status" \}, "Loading\.\.\."/);
  assert.match(pop, /clear\(body\);/); // a tab switch replaces the content area only
});

test("Settings: Open URLs automatically sits under Receiving, not Sending", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  const recv = pop.indexOf('sh("Receiving")');
  assert.ok(recv > pop.indexOf('sh("Sending")'));
  assert.ok(pop.indexOf('"Open URLs automatically"') > recv);
});

test("Settings order: name, appearance, All button, receiving, history, account", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  const at = (x: string) => pop.indexOf(x, pop.indexOf("async function settingsView"));
  const order = ['sh("Device name")', 'sh("Appearance")', 'Show an "All" button when choosing devices', 'sh("Receiving")', 'sh("History")', 'sh("Account")'].map(at);
  assert.ok(order.every((i) => i > 0));
  assert.deepEqual([...order].sort((a, b) => a - b), order);
  assert.ok(at('"Delete account")') < at("logOut);"));
});

test("Log out confirmed: the popup reads the state again and shows the logged-out view", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  const call = pop.indexOf('await rpc(env, "signout");');
  assert.ok(call > 0);
  assert.match(pop.slice(call, call + 200), /await reload\(\);/);
  assert.match(pop, /settingsView\(env, pane, st, again\)/);
});

test("Settings polish: dim label and email line, brighter dark headers and error text, native select", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  assert.match(rd("popup.ts"), /h\("div", \{ class: "t2" \}, "Logged in as"\), h\("div", \{ class: "t1 email"/);
  const css = rd("style.css");
  assert.match(css, /\.acct \.email \{[^}]*text-overflow: ellipsis;/);
  assert.doesNotMatch(css, /appearance: none/, "select keeps native styling");
  assert.doesNotMatch(css, /linear-gradient\(45deg/, "no drawn chevron");
  for (const b of ["chrome", "firefox"]) {
    const t = rd("tokens-" + b + ".css");
    assert.equal(t.split("--err: #FFB4AB;").length, 3, b + ": both dark blocks");
    assert.equal(t.split("--sh: #CBD3DC;").length, 3, b + ": both dark blocks");
  }
});

test("Devices footer: Refresh and Open full view share one outlined style in the brand accent; balanced empty text", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const css = rd("style.css");
  assert.match(css, /\.foot\.bar button \{[^}]*color: var\(--accent, var\(--primary\)\);/);
  assert.match(css, /\.empty p \{[^}]*text-wrap: balance;/);
  assert.doesNotMatch(rd("peersview.ts"), /class: "quiet", onclick: \(\) => env\.openPage\("#peers"\)/);
  for (const b of ["chrome", "firefox"]) assert.equal(rd("tokens-" + b + ".css").split("--accent: #34C77B;").length, 3);
});

test("no paired device: the tabs stay, and Devices shows the first-pair content, live", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const pop = rd("popup.ts");
  const pv = rd("peersview.ts");
  assert.doesNotMatch(pop, /firstPairView|const first = /);
  assert.doesNotMatch(rd("page.ts"), /firstPairView/);
  assert.match(pv, /if \(!data\.peers\.some\(\(p\) => p\.paired\)\) \{/);
  assert.match(pv, /"Pair your first device"/);
  assert.match(pv, /"Install PushArmor on another device\."/);
  assert.match(pv, /const fpClick = clickWord\(navigator\.userAgent\)\.toLowerCase\(\);/); // tap on Firefox for Android, click on desktop
  assert.match(pv, /"When it shows below, " \+ fpClick \+ " Pair, then " \+ fpClick \+ " Codes match when the codes match\."/);
  assert.match(pv, /class: "fp-num"/);
  assert.match(pv, /class: "fp-spin"[^)]*\), "Waiting for another device to log in\."/);
  assert.match(pv, /JSON\.stringify\(now\.peers\) === key/); // the live read redraws only on a change
  const css = rd("style.css");
  assert.match(css, /\.fp-spin \{[^}]*animation: fpspin/);
  assert.match(css, /prefers-reduced-motion: reduce\) \{\s*\*, \*::before, \*::after \{ animation: none !important/); // the spinner stops
});

test("logged out: no tabs, a gear opens Settings without the account actions", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /"aria-label": "Settings", title: "Settings", "aria-pressed": "false" \}, icon\("settings", 20\)\) as HTMLButtonElement;\s*gear\.addEventListener/);
  assert.match(pop, /const loggedIn = st\.reg === "registered";/);
  assert.match(pop, /\.\.\.\(loggedIn \? \[sh\("Account"\)/);
});

test("login page: one note at a time, setup note only while needed with Open setup, resume has no step counter", async () => {
  const { readFileSync } = await import("node:fs");
  const page = readFileSync(new URL("../src/ui/page.ts", import.meta.url), "utf8");
  assert.doesNotMatch(page, /Finish logging in in the new tab/);
  assert.match(page, /clear\(s1notes\),\s*\(banner \? note/); // the first available note only
  assert.match(page, /ff && st\.setupNeeded \? setupNote\(\)/);
  assert.match(page, /"Open setup"/);
  assert.match(page, /resuming \? null : h\("p", \{ class: "step-n" \}, "Step 1 of 2"\)/);
  assert.match(page, /"This device is logged out\. Log in to resume\."/);
  const texts = readFileSync(new URL("../src/core/texts.ts", import.meta.url), "utf8");
  assert.match(texts, /ffFinishSetup: "Finish setup in the Firefox setup tab\.",/);
  assert.match(texts, /signedOut: "This device is logged out\. Log in to resume\.",/);
});

test("Turnstile loads only when the email field is used; a send waits for the check", async () => {
  const { readFileSync } = await import("node:fs");
  const page = readFileSync(new URL("../src/ui/page.ts", import.meta.url), "utf8");
  assert.doesNotMatch(page, /let frame = newFrame\(\);/); // no frame at mount
  assert.match(page, /let frame: HTMLElement = h\("div", \{ class: "ts-slot", hidden: true \}\);/);
  assert.match(page, /email\.addEventListener\("focus", loadFrame\);/);
  assert.match(page, /email\.addEventListener\("input", loadFrame\);/); // paste and autofill fire input
  assert.match(page, /"Waiting for the security check\.\.\."/);
  const oauth = page.slice(page.indexOf("const oauth ="), page.indexOf("const oauth =") + 400);
  assert.doesNotMatch(oauth, /loadFrame|freshFrame/);
  for (const b of ["chrome", "firefox"]) {
    const m = readFileSync(new URL("../../" + b + "/manifest.json", import.meta.url), "utf8");
    assert.match(m, /frame-src https:\/\/pusharmor\.com/);
  }
});

test("full tab account views are gated on login; no hash shows Devices", async () => {
  const { readFileSync } = await import("node:fs");
  const page = readFileSync(new URL("../src/ui/page.ts", import.meta.url), "utf8");
  const route = page.slice(page.indexOf("async function mountRoute"), page.indexOf("const E2E"));
  const gate = route.indexOf('if (st.reg !== "registered")');
  assert.ok(gate > 0);
  assert.ok(route.indexOf("readView(") > gate);
  // the tabbed views: the popup's own logged-out view
  assert.match(route, /if \(route !== "read"\) return mountPopup\(env, root, pageStart\(route \?\? "", arg\)\);/);
  assert.match(route, /signinCard\(env, st, going, true\)/);
  assert.doesNotMatch(route, /h\("div", \{\}, "PushArmor"\)/); // the old blank page
});

test("one request per click; a failed tab view shows Retry", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const peers = rd("peersview.ts");
  assert.match(peers, /else b\.disabled = true;/); // every other row action; Remove: the modal confirm closes on the first click
  const page = rd("page.ts");
  assert.match(page, /if \(btn\.disabled\) return;\s+btn\.disabled = true;/); // Remove and continue
  assert.match(rd("popup.ts"), /ready\.catch\(\(e\) => pane\.isConnected && failView\(pane, \(e as Error\)\.message, \(\) => show\(t\)\)\)/);
});

test("copy: device limit rows read as sentences; desktop says Click; status lines end with a period", async () => {
  const { limitLines } = await import("../src/ui/page.ts");
  const { deviceId } = await import("../src/crypto/labels.ts");
  const { b64urlEncode } = await import("../src/crypto/b64url.ts");
  const created = new Date(2026, 9, 2, 12).getTime() / 1000;
  const raw = new Uint8Array(30).fill(7);
  const id = b64urlEncode(raw);
  const head = ["ID: " + deviceId(raw), "Added: 2026-10-02"];
  assert.deepEqual(limitLines({ id, platform: "android", created, approves: 3, approved_by: 1, reachable: true, logged_out: false }), [...head, "Trusts 3 devices. Trusted by 1."]);
  assert.deepEqual(limitLines({ id, platform: "ios", created, approves: 0, approved_by: 0, reachable: false, logged_out: true }), [...head, "Trusts 0 devices. Trusted by 0.", "Unreachable. Logged out."]);
  assert.deepEqual(limitLines({ id, platform: "android", created, approves: 1, approved_by: 2, reachable: false, logged_out: false }), [...head, "Trusts 1 device. Trusted by 2.", "Unreachable."]);
  assert.deepEqual(limitLines({ id, platform: "android", created, approves: 3, approved_by: 1, pairs: 2, reachable: true, logged_out: false }), [...head, "Paired with 2 devices"]);
  assert.deepEqual(limitLines({ id, platform: "android", created, approves: 3, approved_by: 1, pairs: 0, reachable: true, logged_out: false }), [...head, "Not paired"]);
  assert.deepEqual(limitLines({ id: "x", platform: "android", created, approves: 2, approved_by: 0, reachable: true, logged_out: true }), ["Added: 2026-10-02", "Trusts 2 devices. Trusted by 0.", "Logged out."]);
  const { T } = await import("../src/core/texts.ts");
  for (const [k, v] of Object.entries(T)) {
    const s = typeof v === "function" ? (v as (x: string) => string)("X") : v;
    assert.doesNotMatch(s, /\bTap\b|\btap\b/, k);
    if (/[.!?] /.test(s) && k !== "notificationsOff" && k !== "newerVersion" && k !== "pairNameUnreadable") assert.match(s, /[.!?]$/, k); // a multi-sentence text ends with a period
  }
  assert.equal(T.notificationsOff, "Notifications are off. New messages appear only in History");
  assert.equal(T.newerVersion, "A device uses a newer version. Update PushArmor");
});

test("Device limit: pairing count wording", async () => {
  const { pairsText } = await import("../src/ui/page.ts");
  assert.equal(pairsText(0), "Not paired");
  assert.equal(pairsText(1), "Paired with 1 device");
  assert.equal(pairsText(2), "Paired with 2 devices");
});

test("Device limit: rows sort by fewest pairings, then oldest added", async () => {
  const { sortLimitPeers } = await import("../src/ui/page.ts");
  const p = (id: string, approves: number, approved_by: number, created: number) => ({ id, platform: "android", created, approves, approved_by, reachable: true, logged_out: false });
  const sorted = sortLimitPeers([p("a", 2, 1, 100), p("b", 0, 1, 300), p("c", 1, 0, 200), p("d", 0, 0, 400), p("e", 3, 0, 50)]);
  assert.deepEqual(sorted.map((x) => x.id), ["d", "c", "b", "e", "a"]);
  const q = (id: string, pairs: number, created: number) => ({ ...p(id, 9, 9, created), pairs });
  const byPairs = sortLimitPeers([q("a", 2, 100), q("b", 0, 300), q("c", 1, 200), q("d", 0, 250), q("e", 1, 50)]);
  assert.deepEqual(byPairs.map((x) => x.id), ["d", "b", "e", "c", "a"]);
});

test("Send: no cut offer; a text over 2000 bytes only greys out Send", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.doesNotMatch(pop, /Send the first|offerCut|class: "cut"/);
  assert.match(pop, /sendBtn\.disabled = sendDisabled\(bytes, CAP, count\(\)\);/);
  assert.doesNotMatch(readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8"), /\.cut \{/);
});

test("History filter is a native select that shows only with more than All", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /h\("select", \{ "aria-label": "Show messages" \}\)/);
  assert.match(pop, /filter\.hidden = opts\.length < 2;/);
  assert.doesNotMatch(pop, /chipsBox/);
});

test("Rename this device: Enter saves, Esc keeps the old name and focus", async () => {
  const { readFileSync } = await import("node:fs");
  const pv = readFileSync(new URL("../src/ui/peersview.ts", import.meta.url), "utf8");
  assert.match(pv, /if \(ev\.key === "Enter"\) save\.click\(\);\s*else if \(ev\.key === "Escape"\) show\(nm, true\);/);
  // inline field, Save replaces the pencil, and a temporary Cancel
  assert.match(pv, /\}, "Save"\);\s*const cancel = h\("button", \{ class: "quiet", onclick: \(\) => show\(nm, true\) \}, "Cancel"\);\s*clear\(card\)\.append\(input, cancel, save\);/);
});

test("Settings account row: Delete account left, Log out right, one centered row", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /h\("div", \{ class: "btns" \}, h\("button", \{ class: "danger", onclick: \(\) => void delAcct\(\) \}, "Delete account"\), logOut\)/);
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(css, /\.acct-acts \.btns \{[^}]*flex-wrap: nowrap; justify-content: center;/);
});

test("Settings and Devices errors show in the error toast, with no scroll workaround", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  for (const f of ["popup.ts", "peersview.ts"]) {
    assert.doesNotMatch(rd(f), /status\.scrollIntoView/, f);
    assert.match(rd(f), /toast\(\(e as Error\)\.message, "err"\)/, f);
  }
});

test("Devices Refresh stays grey for its 10 s across a redraw", async () => {
  const { readFileSync } = await import("node:fs");
  const pv = readFileSync(new URL("../src/ui/peersview.ts", import.meta.url), "utf8");
  assert.match(pv, /if \(refreshUntil > Date\.now\(\)\) disableFor\(refresh, refreshUntil - Date\.now\(\)\);/);
});

test("Send result names the one device; counts read singular for one", async () => {
  const { T } = await import("../src/core/texts.ts");
  assert.equal(T.sentToNofM(0, 1), "Sent to 0 of 1 device");
  assert.equal(T.sentToNofM(1, 2), "Sent to 1 of 2 devices");
  const { readFileSync } = await import("node:fs");
  assert.equal(T.messageSentToOne("Phone"), 'Message sent to "Phone"');
  assert.equal(T.messageSentToN(3), "Message sent to 3 devices");
  assert.match(readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8"), /toast\(one \? T\.messageSentToOne\(one\.label\) : T\.messageSentToN\(r\.sent\), "ok"\)/);
});

test("Send with every device greyed says, on two lines, that no device can receive now, as a status", async () => {
  const { readFileSync } = await import("node:fs");
  assert.match(readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8"), /!sendable\.length && chips\.childElementCount \? h\("p", \{ class: "dim nosend", role: "status" \}, "Unable to send\.\\nNo device can receive messages right now\."\)/);
  assert.match(readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8"), /\.nosend \{ margin: 8px 16px 0; white-space: pre-line; \}/);
});

test("popup update and log in screens start with focus on their button", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /append\(updateCard\(env, [^\n]*\)\);\s*root\.querySelector<HTMLElement>\("button\.primary"\)\?\.focus\(\);/);
  assert.match(pop, /clear\(root\)\.append\(h\("div", \{ class: "top" \}[^\n]*, panel\);\s*root\.querySelector<HTMLElement>\("button\.primary"\)\?\.focus\(\);/);
});

test("login page with a banner gives one reason, not also This device is logged out", async () => {
  const { readFileSync } = await import("node:fs");
  assert.match(readFileSync(new URL("../src/ui/page.ts", import.meta.url), "utf8"), /resuming && !banner \? "This device is logged out\. Log in to resume\."/);
});

test("login step 2 links stay inside the card and stack centered when narrow", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(css, /\.links \{ display: flex; flex-wrap: wrap; justify-content: space-between; gap: 4px; margin: 8px 0 0; \}/);
  assert.match(css, /@media \(max-width: 480px\) \{(\n  [^\n]*)*\n  \.links \{ flex-direction: column; align-items: center; \}/);
});

test("login page at 320px: the 300px security check fits in the card", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(css, /@media \(max-width: 360px\) \{\s*body\.page\.signin-bg #app \{ padding-inline: 8px; \}\s*\.ts-frame \{ width: calc\(100% \+ 32px\); margin-inline: -16px; \}/);
});

test("full tab Devices, History, and Send show the brand and the tabs on top", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /const top = h\("div", \{ class: "top" \}, h\("div", \{ class: "head" \}, h\("img", \{ src: "icons\/icon-32\.png"[^)]*\), wordmark\(env, 16\)\), setupBar\(env, st\), off, tabs\);/);
});

test("Device limit Remove and continue ends on the same done card", async () => {
  const { readFileSync } = await import("node:fs");
  const page = readFileSync(new URL("../src/ui/page.ts", import.meta.url), "utf8");
  assert.doesNotMatch(page, /"Logged in\. You can close this tab\."/);
  assert.equal(page.match(/doneCard\(env, /g)?.length, 2);
});

test("login page: the step counter has even space above and below", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  // 20px brand gap - 8px = 12px above; 4px + the heading's 8px = 12px below
  assert.match(css, /\.l-brand \{[^}]*margin-bottom: 20px;/);
  assert.match(css, /\.step-n \{ margin: -8px 0 4px;/);
  assert.match(css, /\.login h1 \{ margin: 8px 0 0;/);
  // short windows: 12px brand gap, no pull-up
  assert.match(css, /\.l-brand \{ margin-bottom: 12px; \}\n\s*\.step-n \{ margin-top: 0; \}/);
});

test("popup shows a Finish Firefox setup prompt with a button while setup is needed, on both views", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /if \(st\.platform !== "firefox" \|\| !st\.setupNeeded\) return null;/);
  assert.match(pop, /"Finish Firefox setup so this device can receive messages\."/);
  // the add-on opens the setup page in a normal (not private) window
  assert.match(pop, /onclick: \(\) => void env\.call\(\{ op: "fx-open-setup" \}\) \}, "Finish Firefox setup"\)/);
  assert.equal(pop.match(/setupBar\(env, st\)\)?, (off, )?(tabs|panel)\)/g)?.length, 1); // the tabs view
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(css, /\.setup-bar \{/);
});

test("This device is a plain settings group row, not a navy hero", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  assert.doesNotMatch(rd("style.css"), /hero|onhero|wmk/);
  assert.doesNotMatch(rd("peersview.ts"), /hero|wmk/);
  for (const f of ["tokens-chrome.css", "tokens-firefox.css"]) assert.doesNotMatch(rd(f), /hero/);
  assert.match(rd("peersview.ts"), /class: "srow own"/);
  assert.match(rd("peersview.ts"), /Show device on Send screen[\s\S]*Show message content in notifications/);
  assert.doesNotMatch(rd("peersview.ts"), /class: "srow" \}, h\("span", \{\}, "(Show on|Allow message)/);
  assert.match(rd("dom.ts"), /menuitemcheckbox/);
  assert.match(rd("popup.ts"), /sh\("Device name"\)/);
  assert.doesNotMatch(rd("popup.ts"), /sh\("This device"\)/);
});

test("Login security note has a card fill that differs from the light page background", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const rule = rd("style.css").match(/^\.signin \.e2e \{[^}]*\}/m)?.[0] ?? "";
  assert.match(rule, /background: var\(--card\)/); // --s1 equals --bg in light, so the note had no visible card
  for (const f of ["tokens-chrome.css", "tokens-firefox.css"]) {
    const light = rd(f).match(/--bg: (#[0-9A-Fa-f]+); --card: (#[0-9A-Fa-f]+)/);
    assert.notEqual(light?.[1], light?.[2]);
  }
});

test("Primary action sits on the right of its button row", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const pg = rd("page.ts");
  assert.ok(pg.indexOf('"Cancel"),\n      h("button", {\n        class: "primary"') > 0); // Device limit: Cancel left, Remove and continue right
  const dlg = rd("dialog.ts");
  assert.match(dlg, /h\("div", \{ class: "dlg-acts" \}, cancel, yes\)/); // every confirm: Cancel left, the action right
});

test("empty screens have a call to action button", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const pop = rd("popup.ts");
  assert.match(pop, /cta\("Pair your first device to start sending\.", "Pair a device", nav\.toDevices\)/);
  assert.match(pop, /cta\("", "Send a message", nav\.toSend\)/);
  assert.match(pop, /"Messages you send or receive show here\."/);
  // the popup and the full tab switch tab and open the pairing steps; #pair starts there
  assert.match(pop, /toDevices: \(\) => show\("peers", true\), toSend: \(\) => show\("send"\)/);
  assert.match(pop, /renderPeers\(env, pane, !!page, arg, undefined, openPair, \(t\) => void copyText\(env, t, T\.idCopied\)\)/);
  assert.match(rd("page.ts"), /if \(route === "pair"\) return \{ tab: "peers", openPair: true \};/);
  assert.match(rd("peersview.ts"), /hidden: !open/);
  // the first-device screen still replaces the tabs until the first pairing
  assert.doesNotMatch(pop, /firstPairView/); // the tabs always show when logged in
});

test("history row: a tap on the selected row collapses it, with aria-expanded and Enter/Space", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /const markRead = \(\) => \{\s*if \(row\.classList\.contains\("sel"\)\) return collapse\(\);/);
  assert.match(pop, /closest\("\.acts, \.rcpt, \.hselcell"\)\) return;/);
  assert.match(pop, /setAttribute\("aria-expanded", String\(row\.classList\.contains\("sel"\)\)\)/);
  assert.match(pop, /ev\.key !== "Enter" && ev\.key !== " "/);
  assert.match(readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8"), /\.hrow\.closed:not\(\.sel\) \.acts \{ display: none; \}/);
});

test("pairing screen: Codes match is a light green tonal button with no check icon; Codes differ stays outlined", async () => {
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  const pv = rd("peersview.ts");
  assert.match(pv, /approve: "approve"/);
  assert.doesNotMatch(pv, /a === "approve" \? \[icon\("check"/);
  assert.doesNotMatch(pv, /a === "deny" \? "danger"/);
  assert.match(rd("style.css"), /button\.approve \{ background: var\(--okc\); color: var\(--onokc\);/);
  for (const t of ["tokens-chrome.css", "tokens-firefox.css"]) assert.equal((rd(t).match(/--okc:/g) ?? []).length, t === "tokens-chrome.css" ? 3 : 3);
});

test("button rows put the negative action left and the affirmative right", async () => {
  const { readFileSync } = await import("node:fs");
  const pv = readFileSync(new URL("../src/ui/peersview.ts", import.meta.url), "utf8");
  assert.match(pv, /sort\(\(x, y\) => neg\(x\) - neg\(y\) \|\| rank\(x\) - rank\(y\)\)/);
  assert.match(pv, /const order = main\.includes\("deny"\)/);
});

test("history multi-select: long-press, right-click, Shift+Enter, checkboxes, Delete N selected with confirm", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /LONG_PRESS_MS = 500/);
  assert.match(pop, /addEventListener\("contextmenu"/);
  assert.match(pop, /ev\.shiftKey && ev\.key === "Enter"/);
  assert.match(pop, /type: "checkbox", class: "hsel"/);
  assert.match(pop, /if \(!picked\.size && !always\) picked = null;/); // unchecking every row leaves the mode (Firefox for Android)
  assert.match(pop, /"Delete " \+ n \+ " selected"/);
  assert.match(pop, /confirmDialog\(title,/);
  assert.match(pop, /ids\.length === 1 \? "Delete 1 message\?" : "Delete " \+ ids\.length \+ " messages\?"/);
  assert.match(pop, /ev\.key === "Escape" && picked/);
  assert.match(readFileSync(new URL("../src/core/rpc.ts", import.meta.url), "utf8"), /case "historyDelete":/);
  assert.match(readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8"), /button\.dellight/);
});

test("history message actions: View, Copy, Share, and Save share one equal-width row with no Send to...; wrap only under 340px", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(pop, /const main = h\("div", \{ class: "acts-row" \}\);\s*if \(isFile\) main\.append\(\.\.\.fileButtons\(env, r\)\);\s*else for \(const a of msgActions\(r\.type\)\) if \(a !== "share" \|\| canShare\) main\.append\(btn\[a\]\(\)\);/);
  assert.match(pop, /acts\.append\(main\);/);
  assert.doesNotMatch(pop, /Send to\.\.\.|resend/);
  assert.match(css, /\.acts-row \{ display: flex; gap: 6px; flex: 1 0 100%; \}/);
  assert.match(css, /\.acts-row button\.ac \{ flex: 1 1 0; padding: 0 6px; \}/);
  assert.match(css, /@media \(max-width: 339px\) \{ \.acts-row \{ flex-wrap: wrap; \}/);
});

test("device row status icon label", async () => {
  const { statusLabel } = await import("../src/ui/peersview.ts");
  assert.equal(statusLabel(true, false), "Send screen on; content in notifications off");
  assert.equal(statusLabel(false, true), "Send screen off; content in notifications on");
});

test("overflow menu opens upward only when it does not fit below and above has more room", () => {
  assert.deepEqual(menuFit(100, 300, 50), { up: false, maxH: 300 });
  assert.deepEqual(menuFit(100, 60, 400), { up: true, maxH: 400 });
  assert.deepEqual(menuFit(100, 60, 40), { up: false, maxH: 60 });
  assert.deepEqual(menuFit(500, 120.7, 200.4), { up: true, maxH: 200 });
  assert.deepEqual(menuFit(100, -5, -10), { up: false, maxH: 0 });
});

test("Send: the free space sits under the field, so the device chips sit just above Send (like iOS)", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /root\.append\(h\("div", \{ class: "grow" \}\), head, chips, [^\n]*h\("div", \{ class: "foot send-foot" \}, sendBtn\)\);/);
});

test("Open on a phone number row uses one tel: prefix", async () => {
  const { openHref } = await import("../src/ui/dom.ts");
  assert.equal(openHref("tel", "+1555"), "tel:+1555");
  assert.equal(openHref("tel", "tel:+1555"), "tel:+1555");
  assert.equal(openHref("url", "https://example.com/"), "https://example.com/");
});

test("motion: a tab switch has no animation, and no transition runs longer than 100 ms", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.doesNotMatch(css, /\.(tabs|pane|body)[^{]*\{[^}]*(transition|animation)/);
  for (const m of css.matchAll(/transition:([^;]+);/g)) {
    for (const d of m[1].matchAll(/(\d*\.?\d+)(ms|s)\b/g)) assert.ok(Number(d[1]) * (d[2] === "s" ? 1000 : 1) <= 100, m[0]);
  }
});

test("large text: wrapped lines keep their spacing, rows wrap, and the popup scrolls when zoomed", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  const rule = (sel: string) => {
    const esc = sel.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const m = css.match(new RegExp("(^|\\n)" + esc + " \\{([^}]*)\\}"));
    assert.ok(m, sel);
    return m[2];
  };
  assert.match(css, /html \{ overflow: auto; \}/);
  for (const sel of [".dim, .t2", ".t1", ".sh", ".plate-label", ".plate p", ".cta p", ".fp-steps", ".fp-wait", ".empty p", ".caption", ".astext", ".hmeta", ".content", ".content.ev", ".e2e", ".login .sub", ".help", ".dlg p", ".toast"]) {
    assert.match(rule(sel), /line-height: \d*\.?\d+;/, sel);
  }
  for (const sel of [".tabs", ".pair-foot", ".foot.bar"]) assert.match(rule(sel), /flex-wrap: wrap;/, sel);
  assert.match(rule(".tabs"), /min-height: 40px/);
  // Codes match sits right of Codes differ; when they stack, it is on top
  assert.match(rule(".pair-acts"), /flex-wrap: wrap-reverse;/);
  assert.match(rule(".links button.text"), /height: auto; min-height: 36px; white-space: normal;/);
});

test("the fingerprint cells stay on one row and shrink to fit; Pair a new device is in the list, not over it", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(css, /\.plate \{[^}]*container-type: inline-size;/);
  assert.match(css, /\.cells \{[^}]*flex-wrap: nowrap;/);
  assert.match(css, /\.cell \{ flex: 0 1 52px; min-width: 0; aspect-ratio: 52 \/ 62;[^}]*font: 600 min\(32px, calc\(15cqi - 4px\)\)/);
  assert.doesNotMatch(css, /\.pairnew[^{]*\{[^}]*position:/);
  assert.match(readFileSync(new URL("../popup-check.mjs", import.meta.url), "utf8"), /fingerprint rows at 200%/);
});

test("the pairing timer row button says Cancel pairing request; the time left wraps below it", async () => {
  const { readFileSync } = await import("node:fs");
  const pv = readFileSync(new URL("../src/ui/peersview.ts", import.meta.url), "utf8");
  assert.match(pv, /cancel: "Cancel pairing request",/);
  assert.match(readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8"), /\.pair-foot \{[^}]*flex-wrap: wrap;/);
});

test("Settings: retention says Delete messages older than, and every value or control stays on the right when it wraps", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.doesNotMatch(pop, /Keep messages for|500 messages/);
  assert.match(pop, /h\("select", \{ "aria-label": "Delete messages older than" \}\)/);
  assert.match(pop, /h\("span", \{\}, "Delete messages older than"\), days\)/);
  assert.match(css, /\.srow > select, \.srow > input \{ margin-left: auto; \}/);
});

test("Settings: Delete messages older than offers 1, 7, 14, 30, 90, 180, and 365 days", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /for \(const d of \[1, 7, 14, 30, 90, 180, 365\]\) days\.append\(/);
});

test('Settings: the Show an "All" button row keeps its checkbox on the label\'s first line when the label wraps', async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(pop, /h\("label", \{ class: "srow nowrap" \}, h\("span", \{\}, 'Show an "All" button when choosing devices'\), showAll\)/);
  assert.match(css, /\.srow\.nowrap \{ flex-wrap: nowrap; align-items: flex-start; --srow-in: 28px; \}/);
  assert.match(css, /\.srow\.nowrap > input \{ margin-top: calc\(\(var\(--srow-in\) - 16px\) \/ 2\); \}/);
});

test("user text says URL for a web address; the sign-in email's login link stays", async () => {
  const { readFileSync } = await import("node:fs");
  const { R } = await import("../src/core/texts.ts");
  assert.match(R.badLink, /login link/);
  for (const f of ["../../chrome/manifest.json", "../../firefox/manifest.json"]) {
    assert.match(JSON.parse(readFileSync(new URL(f, import.meta.url), "utf8")).description, /^Send URLs, text, and small files /);
  }
  assert.match(readFileSync(new URL("../src/shots/shots.ts", import.meta.url), "utf8"), /"Send URLs or text to your devices/);
});

test("a plain open of the popup or the full tab shows Send with a completed pairing, else Devices", async () => {
  const { readFileSync } = await import("node:fs");
  const { launchTab } = await import("../src/ui/popup.ts");
  const peer = (paired: boolean) => ({ paired }) as PeerView;
  assert.equal(launchTab([peer(false), peer(true)]), "send");
  assert.equal(launchTab([peer(false)]), "peers");
  assert.equal(launchTab([]), "peers");
  const rd = (f: string) => readFileSync(new URL("../src/ui/" + f, import.meta.url), "utf8");
  assert.match(rd("popup.ts"), /page\?\.tab \?\? \(peers \? launchTab\(peers\) : "send"\)/);
  // a hash (notification, share, menu, or a link inside the add-on) keeps its view
  assert.match(rd("page.ts"), /if \(route === ""\) return \{\};/);
});

test("login code help is one short sentence", async () => {
  const { readFileSync } = await import("node:fs");
  assert.match(readFileSync(new URL("../src/ui/page.ts", import.meta.url), "utf8"), /const CODE_HELP = "Paste or type the code\.";/);
});

test("Device limit: Remove and continue is disabled until a device is ticked", async () => {
  const { readFileSync } = await import("node:fs");
  const page = readFileSync(new URL("../src/ui/page.ts", import.meta.url), "utf8");
  assert.match(page, /class: "primary",\s+disabled: true, \/\/ until a device is ticked/);
  assert.match(page, /box\.addEventListener\("change", \(\) => \(go\.disabled = busy \|\| !ticked\(\)\)\)/);
  assert.match(page, /btn\.disabled = !ticked\(\);/);
});

test("pairing text says code, not fingerprint", async () => {
  const { readFileSync } = await import("node:fs");
  const { T } = await import("../src/core/texts.ts");
  assert.equal(T.fingerprint("K7QD"), "Pairing code K7QD");
  assert.equal(T.fingerprint("").trim(), "Pairing code"); // the plate label, shown in capitals
  assert.equal(T.pairReply, "Pairing code ready. Open PushArmor.");
  for (const f of ["../src/ui/peersview.ts", "../src/ui/popup.ts", "../src/ui/page.ts", "../src/core/texts.ts"]) {
    const src = readFileSync(new URL(f, import.meta.url), "utf8");
    assert.doesNotMatch(src, /"[^"\n]*(?: [Ff]ingerprints?\b|\b[Ff]ingerprints? )[^"\n]*"/, f); // in a text, not an op name
  }
});

test("an expanded History row wraps the full URL and the full device name", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  assert.match(css, /\.hrow\.sel \.content\.one \{ white-space: normal; \}/);
  assert.match(css, /\.hrow\.sel \.hmeta \.who \{ white-space: normal; overflow-wrap: anywhere; \}/);
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /content\.classList\.remove\("mid"\);\s+content\.textContent = r\.content;/);
});

test("over-limit menu text: the popup opens on Send with the text first and never switches the view after", async () => {
  const { readFileSync } = await import("node:fs");
  const pop = readFileSync(new URL("../src/ui/popup.ts", import.meta.url), "utf8");
  assert.match(pop, /const first: Tab = over \? "send" : /);
  assert.match(pop, /const shown = over \? show\("send", false, over\.text, over\.child === "all" \? undefined : over\.child\) : show\(first, page\?\.openPair, page\?\.arg\);/);
  assert.doesNotMatch(pop, /menuOver\]\)\.then/);
});

test("section headings are sentence case and keep normal letter spacing", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  const m = css.match(/\n\.sh \{([^}]*)\}/);
  assert.ok(m);
  assert.doesNotMatch(m[1], /letter-spacing/);
});

test("the Pairing code label keeps normal letter spacing", async () => {
  const { readFileSync } = await import("node:fs");
  const css = readFileSync(new URL("../src/ui/style.css", import.meta.url), "utf8");
  const m = css.match(/\n\.plate-label \{([^}]*)\}/);
  assert.ok(m);
  assert.doesNotMatch(m[1], /letter-spacing/);
});

test("names: every row label and the own name pass the display filter; rename checks the rule before it asks", async () => {
  const { rowLabel, peerLabel } = await import("../src/core/texts.ts");
  const row = { name: '  Dad"s  <PC>  ', platform: "android" } as unknown as Parameters<typeof rowLabel>[0];
  assert.equal(rowLabel(row), "Dad?s ?PC?");
  assert.equal(peerLabel(row), "Dad?s ?PC?");
  assert.equal(rowLabel({ ...row, name: "" }), "?");
  assert.equal(rowLabel({ ...row, name: null }), "New Android device");
  const { readFileSync } = await import("node:fs");
  const rd = (f: string) => readFileSync(new URL("../src/" + f, import.meta.url), "utf8");
  const rpcSrc = rd("core/rpc.ts");
  assert.match(rpcSrc, /name: displayName\(await e\.myName\(\)\),/);
  assert.match(rpcSrc, /\{ id: self\.id, name: displayName\(await e\.myName\(\)\) \}/);
  assert.match(rd("ui/peersview.ts"), /const typed = checkName\(input\.value\);\s+if \(typed\.error !== null\) \{\s+toast\(typed\.error, "err"\);/);
});
