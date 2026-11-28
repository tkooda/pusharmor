// Static site checks (component-website-r1 section 9, component-ci-r1 section 4.2).
// Run: node --test site/tools/test/
import { test } from "node:test";
import assert from "node:assert/strict";
import { cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import {
  computeHashUpdates, cspDirectives, externalLoads, headersFor,
  inlineScripts, listFiles, pageText, parseHeaders, placeholderFiles, resolvePath, sha256b64, tags,
  unescapeAttr, urlPath
} from "../site-lib.mjs";
import { PUBLIC_PATH, loadPublic } from "../../../release/public.mjs";
import { spawnSync } from "node:child_process";
import vm from "node:vm";

const SITE = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
const PUB = join(SITE, "public");
const REPO = join(SITE, "..");
const TURNSTILE_HOST = "https://challenges.cloudflare.com";
// Cloudflare documented Turnstile test sitekey: always passes, visible widget.
const TURNSTILE_TEST_SITEKEY = "1x00000000000000000000AA";

// PA_RELEASE=1 turns every placeholder skip into a failure and enables the release checks.
const RELEASE = process.env.PA_RELEASE === "1";

const files = listFiles(PUB);
const htmlFiles = files.filter((f) => f.endsWith(".html"));
const read = (rel) => readFileSync(join(PUB, rel), "utf8");
const text = (rel) => pageText(read(rel));
// site/public holds the Android version as a placeholder; the build fills it from the newest android/v tag.
const APK_VERSION = "ANDROID_VERSION_PLACEHOLDER";
const rules = parseHeaders(read("_headers"));

function siteFiles() {
  const out = [];
  for (const rel of listFiles(SITE)) {
    if (rel.startsWith("node_modules/") || rel.startsWith(".wrangler/") || rel.startsWith("dist/")) continue;
    out.push(rel);
  }
  return out;
}

test("every site file is ASCII", () => {
  for (const rel of siteFiles()) {
    if (/\.(png|ico|webp|mp4)$/.test(rel)) continue; // binary images and video
    const buf = readFileSync(join(SITE, rel));
    const bad = buf.findIndex((b) => b > 127);
    assert.equal(bad, -1, rel + " has a non-ASCII byte at " + bad);
  }
});

test("every page has lang=en, no inline event handlers, no inline style", () => {
  for (const rel of htmlFiles) {
    const html = read(rel);
    assert.match(html, /<html lang="en">/, rel);
    assert.doesNotMatch(html, /<[^>]*\son[a-z]+\s*=/i, rel + ": inline event handler");
    assert.doesNotMatch(html, /<style\b|\sstyle\s*=/i, rel + ": inline style");
  }
});

test("inline scripts only on /auth/android and /auth/done", () => {
  for (const rel of htmlFiles) {
    const n = inlineScripts(read(rel)).length;
    if (rel === "auth/android.html" || rel === "auth/done.html") assert.equal(n, 1, rel);
    else assert.equal(n, 0, rel);
  }
});

test("internal links and resources resolve", () => {
  for (const rel of htmlFiles) {
    const html = read(rel);
    const refs = [];
    for (const [name, key] of [["a", "href"], ["link", "href"], ["script", "src"], ["img", "src"], ["iframe", "src"]]) {
      for (const t of tags(html, name)) if (t.attrs[key] !== undefined) refs.push(unescapeAttr(t.attrs[key]));
    }
    for (const r of refs) {
      if (/^[a-z][a-z0-9+.-]*:/i.test(r) || r.startsWith("//")) continue;
      if (r.startsWith("#")) {
        assert.ok(html.includes(' id="' + r.slice(1) + '"'), rel + ": no target for " + r);
        continue;
      }
      assert.ok(r.startsWith("/"), rel + ": use site-absolute links: " + r);
      assert.ok(resolvePath(files, r), rel + ": broken link " + r);
    }
  }
  for (const rel of files.filter((f) => f.endsWith(".js"))) {
    for (const m of read(rel).matchAll(/importScripts\(\s*"([^"]+)"\s*\)/g)) assert.ok(resolvePath(files, m[1]), rel + ": " + m[1]);
  }
});

test("SRI and CSP hashes are current (run node site/tools/hashes.mjs)", () => {
  assert.deepEqual(Object.keys(computeHashUpdates(PUB)), []);
});

test("every script and link tag carries a correct SRI integrity", () => {
  for (const rel of htmlFiles) {
    for (const name of ["script", "link"]) {
      for (const t of tags(read(rel), name)) {
        const ref = name === "script" ? t.attrs.src : t.attrs.href;
        if (ref === undefined) continue;
        if (rel === "turnstile.html" && ref.startsWith(TURNSTILE_HOST + "/")) continue;
        assert.ok(ref.startsWith("/"), rel + ": external " + ref);
        const want = "sha256-" + sha256b64(readFileSync(join(PUB, resolvePath(files, ref))));
        assert.equal(t.attrs.integrity, want, rel + ": " + ref);
      }
    }
  }
});

test("every page script hash is in its page CSP; no-JS pages get no script-src", () => {
  for (const rel of htmlFiles) {
    const html = read(rel);
    const h = headersFor(rules, urlPath(rel));
    const d = cspDirectives(h["content-security-policy"][0]);
    const need = [];
    for (const t of tags(html, "script")) {
      if (t.attrs.src && t.attrs.src.startsWith("/")) need.push("'sha256-" + sha256b64(readFileSync(join(PUB, resolvePath(files, t.attrs.src)))) + "'");
    }
    for (const s of inlineScripts(html)) need.push("'sha256-" + sha256b64(s) + "'");
    const hasScript = tags(html, "script").length > 0;
    if (!hasScript) assert.equal(d["script-src"], undefined, rel + ": no-JS page has script-src");
    for (const n of need) assert.ok(d["script-src"].includes(n), rel + ": CSP lacks " + n);
  }
});

test("auth pages: hash-only script-src, no 'self'", () => {
  for (const p of ["/auth/done", "/auth/android"]) {
    const d = cspDirectives(headersFor(rules, p)["content-security-policy"][0]);
    assert.equal(d["script-src"].length, 1, p);
    assert.match(d["script-src"][0], /^'sha256-/, p);
  }
});

test("no third-party loaded resource except Turnstile on /turnstile", () => {
  for (const rel of htmlFiles) {
    for (const u of externalLoads(read(rel))) {
      assert.ok(rel === "turnstile.html" && u.startsWith(TURNSTILE_HOST + "/"), rel + ": external load " + u);
    }
  }
  // CSP hosts: only Turnstile on /turnstile and the API on /delete-account (connect-src).
  for (const r of rules) {
    for (const l of r.lines) {
      if (l.name !== "content-security-policy") continue;
      for (const [dir, toks] of Object.entries(cspDirectives(l.value))) {
        for (const tok of toks) {
          if (!/^https?:/.test(tok)) continue;
          const ok = (r.path === "/turnstile" && tok === TURNSTILE_HOST && (dir === "script-src" || dir === "frame-src")) ||
            ((r.path === "/delete-account" || r.path === "/auth/cli") && tok === "https://api.pusharmor.com" && dir === "connect-src");
          assert.ok(ok, r.path + ": " + dir + " " + tok);
        }
      }
    }
  }
  // JS files fetch only same-origin or the API (delete-account path via pa-web.js).
  // Comment lines and the SVG namespace name (not a load) are skipped.
  for (const rel of files.filter((f) => f.endsWith(".js"))) {
    const js = read(rel).replace(/^\s*\/\/.*$/gm, "").split("http://www.w3.org/2000/svg").join("");
    for (const m of js.matchAll(/https?:\/\/[a-z0-9.-]+/gi)) {
      assert.ok(["https://pusharmor.com", "https://api.pusharmor.com"].concat(rel === "js/fx-open.js" ? ["https://addons.mozilla.org"] : []).includes(m[0]), rel + ": " + m[0]);
    }
  }
});

test("_headers: <= 100 rules, lines <= 2000 chars, exactly one CSP per path", () => {
  assert.ok(rules.length <= 100, "rule count " + rules.length);
  for (const line of read("_headers").split("\n")) assert.ok(line.length <= 2000);
  const paths = files.filter((f) => !f.startsWith("_")).map(urlPath).concat(["/fx/fwd", "/nope"]);
  for (const p of paths) {
    const h = headersFor(rules, p);
    assert.equal((h["content-security-policy"] || []).length, 1, p + " CSP count");
    assert.equal((h["cache-control"] || []).length, 1, p + " Cache-Control count");
    assert.equal(h["strict-transport-security"], undefined, p + ": HSTS comes from the zone settings");
    assert.equal(h["x-content-type-options"], undefined, p + ": nosniff comes from the zone settings");
    assert.deepEqual(h["referrer-policy"], ["no-referrer"], p);
    const d = cspDirectives(h["content-security-policy"][0]);
    assert.deepEqual(d["default-src"], ["'none'"], p);
    assert.deepEqual(d["base-uri"], ["'none'"], p);
    assert.deepEqual(d["form-action"], ["'none'"], p);
  }
});

test("per-path headers", () => {
  const ts = headersFor(rules, "/turnstile");
  assert.deepEqual(ts["cache-control"], ["no-store"]);
  assert.deepEqual(ts["x-robots-tag"], ["noindex"]);
  const tsd = cspDirectives(ts["content-security-policy"][0]);
  assert.deepEqual(tsd["frame-src"], [TURNSTILE_HOST]);
  assert.equal(tsd["frame-ancestors"][0], "'self'");
  assert.ok(tsd["frame-ancestors"].includes("moz-extension:"));
  for (const p of ["/fx/setup", "/fx/open", "/fx/sw.js"]) {
    const h = headersFor(rules, p);
    assert.deepEqual(h["x-robots-tag"], ["noindex"], p);
    assert.deepEqual(h["cache-control"], ["no-cache"], p);
    const d = cspDirectives(h["content-security-policy"][0]);
    assert.deepEqual(d["worker-src"], ["'self'"]);
    assert.deepEqual(d["connect-src"], ["'self'"]);
    assert.deepEqual(d["frame-ancestors"], ["'none'"]);
  }
  assert.deepEqual(headersFor(rules, "/fx/sw.js")["content-type"], ["text/javascript"]);
  for (const p of ["/auth/done", "/auth/android"]) {
    const h = headersFor(rules, p);
    assert.deepEqual(h["cache-control"], ["no-store"], p);
    assert.deepEqual(h["x-robots-tag"], ["noindex"], p);
  }
  const del = cspDirectives(headersFor(rules, "/delete-account")["content-security-policy"][0]);
  assert.deepEqual(del["connect-src"], ["https://api.pusharmor.com"]);
  assert.deepEqual(del["frame-src"], ["'self'"]);
  assert.deepEqual(headersFor(rules, "/.well-known/security.txt")["content-type"], ["text/plain; charset=utf-8"]);
  for (const p of ["/", "/privacy", "/how-to"]) assert.equal(headersFor(rules, p)["x-robots-tag"], undefined, p);
});

test("robots.txt disallows /turnstile, /auth/, /fx/", () => {
  const lines = read("robots.txt").split("\n");
  for (const p of ["/turnstile", "/auth/", "/fx/"]) assert.ok(lines.includes("Disallow: " + p), p);
});

test("site/wrangler.jsonc: no workers.dev or preview URLs, only the pusharmor.com custom domain", () => {
  const cfg = JSON.parse(readFileSync(join(SITE, "wrangler.jsonc"), "utf8"));
  assert.equal(cfg.workers_dev, false);
  assert.equal(cfg.preview_urls, false);
  assert.deepEqual(cfg.routes, [{ pattern: "pusharmor.com", custom_domain: true }]);
});

test("site/package.json: private, no scripts, wrangler only at an exact version; node pin", () => {
  const pkg = JSON.parse(readFileSync(join(SITE, "package.json"), "utf8"));
  assert.equal(pkg.private, true);
  assert.equal(pkg.scripts, undefined);
  assert.equal(pkg.dependencies, undefined);
  assert.deepEqual(Object.keys(pkg.devDependencies), ["wrangler"]);
  assert.match(pkg.devDependencies.wrangler, /^\d+\.\d+\.\d+$/);
  const lock = JSON.parse(readFileSync(join(SITE, "package-lock.json"), "utf8"));
  assert.equal(lock.packages["node_modules/wrangler"].version, pkg.devDependencies.wrangler);
  assert.match(readFileSync(join(SITE, ".node-version"), "utf8"), /^\d+\.\d+\.\d+\n$/);
});

test("site wrangler version equals the Worker's", (t) => {
  const p = join(REPO, "server", "worker", "package.json");
  if (!existsSync(p)) { t.skip("server/worker/package.json not present yet"); return; }
  const w = JSON.parse(readFileSync(p, "utf8"));
  const site = JSON.parse(readFileSync(join(SITE, "package.json"), "utf8")).devDependencies.wrangler;
  assert.equal((w.devDependencies || {}).wrangler, site);
});

test("assetlinks.json is valid and names com.pusharmor", () => {
  const a = JSON.parse(read(".well-known/assetlinks.json"));
  assert.equal(a.length, 1);
  assert.deepEqual(a[0].relation, ["delegate_permission/common.handle_all_urls"]);
  assert.equal(a[0].target.namespace, "android_app");
  assert.equal(a[0].target.package_name, "com.pusharmor");
  for (const f of a[0].target.sha256_cert_fingerprints) assert.match(f, /^([0-9A-F]{2}:){31}[0-9A-F]{2}$/);
});

// Released versions for the build tests (--versions), and local copies of the
// release files the build reads (--release-dir).
const VERSIONS = "android=1.2.3,cli=1.2.4";
function releaseDir(tmp, { foss = "a".repeat(64), play = "b".repeat(64), cli = "d".repeat(64), apkVersion = "1.2.3" } = {}) {
  const d = join(tmp, "release");
  mkdirSync(d, { recursive: true });
  writeFileSync(join(d, "pusharmor-1.2.3.hashes.txt"), foss + "  pusharmor-" + apkVersion + "-foss.apk\n" + play + "  pusharmor-" + apkVersion + "-play.apk\n" + "c".repeat(64) + "  release certificate SHA-256\n");
  writeFileSync(join(d, "pusharmor.py.sha256"), cli + "  pusharmor.py\n");
  return d;
}

// Builds site/public into a temp dir with the given public file; returns {dir, r}.
function buildCopy(publicPath, env = {}, args = []) {
  const dir = mkdtempSync(join(tmpdir(), "pa-site-build-"));
  const r = spawnSync("node", [join(SITE, "tools", "build.mjs"), "--out", dir, "--public", publicPath, ...args],
    { encoding: "utf8", env: { ...process.env, PA_CI_DUMMY: "", ...env } });
  return { dir, r };
}

// Writes a copy of release/public.json with every value a PLACEHOLDER (same keys and
// shapes) into dir and returns its path, so the guards stay tested once real values land.
function placeholderPublic(dir) {
  const lp = join(dir, "public.json");
  const ph = (k) => "PLACEHOLDER_" + k.toUpperCase();
  writeFileSync(lp, JSON.stringify(Object.fromEntries(Object.entries(loadPublic()).map(([k, v]) =>
    [k, k.startsWith("_") ? v : Array.isArray(v) ? [ph(k)] : ph(k)]))));
  return lp;
}

test("wrangler.jsonc runs tools/build.mjs on deploy, and the build skips for wrangler dev", () => {
  const cfg = readFileSync(join(SITE, "wrangler.jsonc"), "utf8");
  assert.match(cfg, /"build"\s*:\s*\{\s*"command"\s*:\s*"node tools\/build\.mjs"\s*\}/);
  const { dir, r } = buildCopy(PUBLIC_PATH, { WRANGLER_COMMAND: "dev" });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /ids not filled for wrangler dev/);
  assert.deepEqual(placeholderFiles(dir).length, 6);
  const tmp = mkdtempSync(join(tmpdir(), "pa-public-"));
  const d = buildCopy(placeholderPublic(tmp), { WRANGLER_COMMAND: "deploy" });
  assert.notEqual(d.r.status, 0);
  assert.match(d.r.stderr, /is a PLACEHOLDER/);
  rmSync(dir, { recursive: true, force: true });
  rmSync(d.dir, { recursive: true, force: true });
  rmSync(tmp, { recursive: true, force: true });
});

test("committed site files hold the placeholders, not ids (release/public.json fills them at build)", () => {
  assert.deepEqual(placeholderFiles(PUB).sort(), [
    "site/public/_headers: CHROME_BETA_EXTENSION_ID",
    "site/public/_headers: CHROME_EXTENSION_ID",
    "site/public/download.html: PLACEHOLDER",
    "site/public/fdroid/android.txt: PLACEHOLDER",
    "site/public/js/fx-setup.js: PLACEHOLDER",
    "site/public/turnstile.html: PLACEHOLDER"
  ]);
  assert.deepEqual(JSON.parse(read(".well-known/assetlinks.json"))[0].target.sha256_cert_fingerprints, []);
});

test("site build fills every id from a public file and leaves current hashes", () => {
  const tmp = mkdtempSync(join(tmpdir(), "pa-public-"));
  const fp = Array.from({ length: 32 }, (_, i) => (i + 16).toString(16).toUpperCase()).join(":");
  const lp = join(tmp, "public.json");
  writeFileSync(lp, JSON.stringify({
    cloudflare_turnstile_sitekey: TURNSTILE_TEST_SITEKEY, webpush_vapid_public_key: "BTestVapidKey", google_chrome_extension_id: "abcdefghijklmnopabcdefghijklmnop",
    google_chrome_beta_extension_id: "ponmlkjihgfedcbaponmlkjihgfedcba",
    android_release_cert_sha256: [fp.toLowerCase()]
  }));
  const foss = "a".repeat(64);
  const play = "b".repeat(64);
  const cli = "d".repeat(64);
  const rel = releaseDir(tmp, { foss, play, cli });
  const { dir, r } = buildCopy(lp, {}, ["--versions", VERSIONS, "--release-dir", rel]);
  try {
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(placeholderFiles(dir), []);
    assert.deepEqual(computeHashUpdates(dir), {});
    assert.ok(readFileSync(join(dir, "turnstile.html"), "utf8").includes('data-sitekey="' + TURNSTILE_TEST_SITEKEY + '"'));
    assert.ok(readFileSync(join(dir, "js", "fx-setup.js"), "utf8").includes('VAPID_PUBLIC_KEY = "BTestVapidKey"'));
    assert.ok(readFileSync(join(dir, "_headers"), "utf8").includes("chrome-extension://abcdefghijklmnopabcdefghijklmnop chrome-extension://ponmlkjihgfedcbaponmlkjihgfedcba"));
    assert.deepEqual(JSON.parse(readFileSync(join(dir, ".well-known", "assetlinks.json"), "utf8"))[0].target.sha256_cert_fingerprints, [fp]);
    const page = readFileSync(join(dir, "download.html"), "utf8");
    assert.ok(page.includes('<code id="apk-foss-sha256">' + foss + "</code>") && page.includes('<code id="apk-play-sha256">' + play + "</code>"));
    assert.ok(page.includes('<code id="cli-sha256">' + cli + "</code>"));
    for (const k of ["foss", "play"]) assert.ok(page.includes('href="https://github.com/tkooda/pusharmor/releases/download/android/v1.2.3/pusharmor-1.2.3-' + k + '.apk">pusharmor-1.2.3-' + k + ".apk</a>"), k);
    assert.ok(page.includes("apksigner verify --print-certs pusharmor-1.2.3-foss.apk"));
    assert.ok(page.includes('href="https://github.com/tkooda/pusharmor/releases/download/cli/v1.2.4/pusharmor.py"'));
    assert.equal(readFileSync(join(dir, "fdroid", "android.txt"), "utf8"), "1.2.3\n1002003\n");
  } finally { rmSync(dir, { recursive: true, force: true }); rmSync(tmp, { recursive: true, force: true }); }
});

test("site build writes a gitignored output dir and leaves the git tree clean", (t) => {
  if (!existsSync(join(REPO, ".git"))) { t.skip("not a git checkout"); return; }
  const git = (...a) => spawnSync("git", ["-C", REPO, ...a], { encoding: "utf8" });
  assert.equal(git("check-ignore", "-q", "site/dist/index.html").status, 0, "site/dist must be gitignored");
  assert.equal(JSON.parse(readFileSync(join(SITE, "wrangler.jsonc"), "utf8")).assets.directory, "./dist");
  const before = git("status", "--porcelain").stdout;
  const tmp = mkdtempSync(join(tmpdir(), "pa-public-"));
  const out = join(tmp, "out");
  const lp = placeholderPublic(tmp);
  assert.equal(spawnSync("node", [join(REPO, "release", "ci-dummy.mjs"), lp]).status, 0);
  try {
    const r = spawnSync("node", [join(SITE, "tools", "build.mjs"), "--out", out, "--public", lp],
      { encoding: "utf8", env: { ...process.env, PA_CI_DUMMY: "1" } });
    assert.equal(git("status", "--porcelain").stdout, before, "the build changed tracked files");
    assert.equal(r.status, 0, r.stderr);
    assert.deepEqual(placeholderFiles(out), []);
    assert.equal(placeholderFiles(PUB).length, 6);
  } finally { rmSync(tmp, { recursive: true, force: true }); }
});

test("site build fails on a missing public file or on placeholders", () => {
  const tmp = mkdtempSync(join(tmpdir(), "pa-public-"));
  const ph = placeholderPublic(tmp);
  try {
    for (const lp of [join(tmpdir(), "pa-no-such-public.json"), ph]) {
      const { dir, r } = buildCopy(lp);
      try {
        assert.equal(r.status, 1, lp);
        assert.match(r.stderr, lp === ph ? /cloudflare_turnstile_sitekey is a PLACEHOLDER/ : /ENOENT/);
      } finally { rmSync(dir, { recursive: true, force: true }); }
    }
  } finally { rmSync(tmp, { recursive: true, force: true }); }
});

test("site build takes the CI dummies only with PA_CI_DUMMY=1", () => {
  const tmp = mkdtempSync(join(tmpdir(), "pa-public-"));
  const lp = placeholderPublic(tmp);
  assert.equal(spawnSync("node", [join(REPO, "release", "ci-dummy.mjs"), lp]).status, 0);
  try {
    const no = buildCopy(lp);
    rmSync(no.dir, { recursive: true, force: true });
    assert.equal(no.r.status, 1);
    assert.match(no.r.stderr, /cloudflare_turnstile_sitekey is a CI dummy/);
    const { dir, r } = buildCopy(lp, { PA_CI_DUMMY: "1" });
    try {
      assert.equal(r.status, 0, r.stderr);
      assert.deepEqual(placeholderFiles(dir), []);
    } finally { rmSync(dir, { recursive: true, force: true }); }
  } finally { rmSync(tmp, { recursive: true, force: true }); }
});

test("placeholder scan names a file that holds only a PLACEHOLDER token", () => {
  const tmp = mkdtempSync(join(tmpdir(), "pa-ph-"));
  try {
    writeFileSync(join(tmp, "ok.html"), '<input placeholder="you@example.com">');
    writeFileSync(join(tmp, "turnstile.html"), '<div data-sitekey="TURNSTILE_SITEKEY_PLACEHOLDER"></div>');
    assert.deepEqual(placeholderFiles(tmp), ["site/public/turnstile.html: PLACEHOLDER"]);
  } finally { rmSync(tmp, { recursive: true, force: true }); }
});

test("PA_RELEASE=1: release/public.json builds the site with no placeholder; fdroid version set", (t) => {
  if (!RELEASE) { t.skip("PA_RELEASE=1 not set"); return; }
  const bad = [];
  const { dir, r } = buildCopy(PUBLIC_PATH);
  try {
    if (r.status !== 0) bad.push("site build: " + r.stderr.trim());
    else {
      bad.push(...placeholderFiles(dir));
      const a = JSON.parse(readFileSync(join(dir, ".well-known", "assetlinks.json"), "utf8"));
      if (!a[0].target.sha256_cert_fingerprints.length) bad.push("assetlinks.json: empty sha256_cert_fingerprints");
    }
  } finally { rmSync(dir, { recursive: true, force: true }); }
  assert.deepEqual(bad, []);
});

test("security.txt: Contact, Expires (> 60 days, <= 1 year), Canonical", () => {
  const s = read(".well-known/security.txt");
  assert.match(s, /^Contact: https:\/\/github\.com\/tkooda\/pusharmor\/security\/advisories\/new$/m);
  assert.ok(!/@|mailto:/i.test(s), "no email address in security.txt");
  assert.match(s, /^Canonical: https:\/\/pusharmor\.com\/\.well-known\/security\.txt$/m);
  const m = /^Expires: (\S+)$/m.exec(s);
  assert.ok(m, "Expires");
  const exp = Date.parse(m[1]);
  const day = 86400000;
  assert.ok(exp - Date.now() > 60 * day, "Expires is within 60 days: renew security.txt (up to one year ahead), then deploy the site");
  assert.ok(exp - Date.now() <= 366 * day, "Expires is more than 1 year ahead");
});

test("fdroid/android.txt: 2 lines, versionName then versionCode (filled by the site build)", () => {
  assert.equal(read("fdroid/android.txt"), "ANDROID_VERSION_PLACEHOLDER\nANDROID_VERSION_CODE_PLACEHOLDER\n");
});

test("retention: 4 weeks on /privacy; stored list", () => {
  assert.ok(text("privacy.html").includes("4 weeks"));
  const p = text("privacy.html");
  for (const s of ["platform", "logged-out flag", "pairing confirmation messages", "last-active month",
    "We will never sell or share your data. The services below run parts of PushArmor for us and only ever see the minimum needed to do their part.",
    "We do not store your email address. We keep only a one-way hash of it, which cannot be turned back into the address.",
    "If an address is banned for abuse, we store its account ID so it stays banned, even after the account is deleted.",
    "PushArmor is operated by Ion Echo, LLC at PushArmor.com."]) {
    assert.ok(p.includes(s), "privacy lacks: " + s);
  }
  for (const s of ["rate limiter", "server database", "peer row", "1 minute", "service worker"]) assert.ok(!p.includes(s), "privacy has server detail: " + s);
});

test("minimum age 13 on /terms and /privacy", () => {
  assert.ok(text("terms.html").includes("You must be at least 13 years old to use PushArmor."));
  assert.ok(text("privacy.html").includes("PushArmor is for people aged 13 and over."));
});

test("download: copy and QR icons stay on the last line of their text (structural)", () => {
  const raw = read("download.html");
  const css = read("css/site.css");
  assert.match(css, /\.copy-row \{[^}]*flex-wrap: nowrap/, "copy-row may wrap its icon onto its own line");
  assert.match(css, /\.cell-row > \.icon-btn \{ flex: none; \}/, "cell-row icons can shrink or wrap");
  assert.match(css, /\.cell-row > :first-child \{[^}]*overflow-wrap: anywhere/, "cell-row text cannot break inside a long URL or fingerprint");
  assert.equal(raw.match(/<td>[^<]*(<a |<code )(?:(?!<\/td>|<div)[^\n])*?<button type="button" class="icon-btn"/g)?.length ?? 0, 0, "a table cell has an icon outside a cell-row");
  assert.ok((raw.match(/<div class="cell-row[ "]/g) || []).length >= 4, "table cells lack cell-row");
});

test("download: every Android channel, release asset names, certificate fingerprint", () => {
  const t = text("download.html");
  assert.ok(t.includes("Google Play") && !t.includes("Google Play Coming soon"), "download lacks: Google Play");
  assert.ok(read("download.html").includes('href="https://play.google.com/store/apps/details?id=com.pusharmor"'), "download lacks the Play URL");
  assert.ok(t.includes("pusharmor-" + APK_VERSION + "-foss.apk"), "download lacks the APK entry");
  assert.ok(!t.includes("APK from GitHub Releases (below) Coming soon"), "APK still coming soon");
  const raw = read("download.html");
  const ids = ["android", "cli"];
  for (const id of ids) assert.ok(raw.includes('<li><a href="#' + id + '">') && raw.includes('id="' + id + '"'), "download lacks anchor " + id);
  assert.deepEqual(ids.map((id) => raw.indexOf('id="' + id + '"')), ids.map((id) => raw.indexOf('id="' + id + '"')).sort((x, y) => x - y), "sections out of order");
  for (const id of ["iphone", "chrome", "firefox"]) assert.ok(!new RegExp("<h[1-6][^>]* id=\"" + id + "\"").test(raw) && !raw.includes('href="#' + id + '"'), "download still has a section for " + id);
  const top = raw.slice(raw.indexOf("<ul>"), raw.indexOf("</ul>"));
  assert.ok(top.indexOf("Android") < top.indexOf("iPhone") && top.indexOf("iPhone") < top.indexOf("Chrome") && top.indexOf("Chrome") < top.indexOf("Firefox") && top.indexOf("Firefox") < top.indexOf("Command line"), "top list out of order");
  assert.ok(top.includes('<li id="iphone"><a href="https://apps.apple.com/app/pusharmor/id6827796403">iPhone / iPad</a></li>'), "iPhone does not link to the App Store");
  assert.ok(top.includes('<li id="chrome"><a href="https://chromewebstore.google.com/detail/pusharmor/eglfppbcdpmgpnckkgcjcmmbknjgeihd">Chrome</a></li>'), "Chrome does not link to the Chrome Web Store");
  assert.ok(top.includes('<li id="firefox"><a href="https://addons.mozilla.org/en-US/firefox/addon/pusharmor/">Firefox</a></li>'), "Firefox does not link to the add-on");
  assert.ok(t.includes("Obtainium: Add to Obtainium (below)"), "download lacks the Obtainium entry");
  assert.ok(read("download.html").includes('href="https://apps.obtainium.imranr.dev/redirect?r=obtainium%3A%2F%2Fapp%2F'), "download lacks the Obtainium link");
  const obt = decodeURIComponent(decodeURIComponent(raw.match(/id="obtainium-add" href="([^"]+)"/)[1]));
  assert.ok(obt.includes('includePrereleases\\":false') && obt.includes('filterReleaseTitlesByRegEx\\":\\"^android/v') && obt.includes('apkFilterRegEx\\":\\"play'), "Obtainium play preset filters wrong");
  assert.ok(obt.includes('PushArmor (Google/UnifiedPush)'), "Obtainium play preset lacks its name");
  const obtF = decodeURIComponent(decodeURIComponent(raw.match(/id="obtainium-add-foss" href="([^"]+)"/)[1]));
  assert.ok(obtF.includes('includePrereleases\\":false') && obtF.includes('filterReleaseTitlesByRegEx\\":\\"^android/v') && obtF.includes('apkFilterRegEx\\":\\"foss') && obtF.includes('PushArmor (UnifiedPush only)'), "Obtainium foss preset wrong");
  assert.ok(!/Include prereleases|Filter links by regex|obtainium-repo/.test(raw), "download still has the manual Obtainium steps");
  const fp = "262c4f2e9a0220ed48181a5c8650dd742372b220e628fe10e7eea2e9fe6ce4e3";
  assert.ok(t.includes("F-Droid: our F-Droid repository (below)"), "download lacks the F-Droid entry");
  assert.ok(!t.includes("F-Droid Coming soon"), "F-Droid still coming soon");
  assert.ok(read("download.html").includes('href="fdroidrepos://fdroid.pusharmor.com/repo?fingerprint=' + fp + '"'), "F-Droid add URL");
  assert.ok(t.includes("https://fdroid.pusharmor.com/repo") && t.includes(fp), "F-Droid repo address and fingerprint");
  for (const s of ["pusharmor-" + APK_VERSION + "-play.apk", "pusharmor-" + APK_VERSION + "-foss.apk", "Signing certificate (SHA-256 fingerprint)"]) {
    assert.ok(t.includes(s), "download lacks: " + s);
  }
});

test("FAQ texts and fixed lines", () => {
  const how = text("how-to.html");
  const sup = text("support.html");
  assert.ok(how.includes("Devices stay paired until you remove one or delete your account."));
  assert.ok(read("how-to.html").includes("If they differ, tap <strong>Codes differ</strong>."));
  assert.ok(!how.includes("10 min"));
  const both = how + " " + sup;
  // The file expiry range "2 to 24 hours" is user-facing; other uses stay banned.
  const bothNoFileExpiry = both.split("2 to 24 hours").join("");
  for (const m of ["14 days", "10 tries", "24 hours", "15 minutes"]) assert.ok(!bothNoFileExpiry.includes(m), "mechanics: " + m);
  assert.ok(both.includes("wants to pair"));
  assert.ok(both.includes("an earlier pairing did not finish. Tap Pair again on its row."));
  assert.ok(!both.includes("Remove it on this device first"));
  assert.ok(both.includes("that device is removed from the account"));
  assert.ok(/" ?Name wants to pair again"/.test(both), "Pair again quote closes");
  assert.ok(text("security.html").includes("A notification is only a prompt: if one looks wrong, open PushArmor and read the message there."));
  assert.ok(sup.includes("On Android, each paired device has its own notification channel, so you can set sound and importance per device in the system settings."));
  assert.ok(!sup.includes("Only email addresses with plain ASCII characters are supported."));
  assert.ok(sup.includes("No email login code arrived?"));
  const sec = text("security.html");
  assert.ok(read("security.html").includes('<th scope="col">Cannot see</th>'));
  assert.ok(!sec.includes("Does not see"));
  assert.ok(sec.includes("commits to its values by sending only their SHA-256 hash"));
  assert.ok(sec.includes("The push service and our relay server can show a notification with text of their choosing on every platform; verified content appears only after your device decrypts it."));
  assert.ok(sec.includes("The push service sees the size of a message (padded to a few standard sizes), not its content."));
  const del = text("delete-account.html");
  for (const s of ["You can also delete your account from the apps.",
    "Deleted right away: all your devices, with their keys, names, notification addresses, and all associated files you've sent.",
    "Not deleted: messages and files already on your other devices, and messages still waiting to be delivered, which expire within 7 days.",
    "If the address was banned for abuse, we store its account ID so it stays banned."]) {
    assert.ok(del.includes(s), "delete-account lacks: " + s);
  }
  for (const s of ["one-way code", "keyed hash", "ban flag", "vendors", "4 weeks", "No login"]) assert.ok(!del.includes(s), "delete-account jargon: " + s);
  assert.ok(text("auth/done.html").includes("Returning to PushArmor... If this tab stays open, the add-on did not receive the login: check it is enabled, then retry"));
});

test("every page footer links the public source repository", () => {
  for (const rel of htmlFiles) {
    const hrefs = tags(read(rel), "a").map((t) => t.attrs.href);
    assert.ok(hrefs.includes("https://github.com/tkooda/pusharmor"), rel);
  }
});

test("/auth/android intent link: package, absolute https fallback", () => {
  const html = read("auth/android.html");
  const a = tags(html, "a").find((t) => t.attrs.id === "return");
  assert.match(a.attrs.href, /^intent:\/\/pusharmor\.com\/auth\/android#Intent;scheme=https;package=com\.pusharmor;S\.browser_fallback_url=https%3A%2F%2Fpusharmor\.com%2Fdownload;end$/);
  const script = inlineScripts(html)[0];
  assert.ok(script.includes("S.browser_fallback_url=https%3A%2F%2Fpusharmor.com%2Fdownload;end"));
  assert.ok(script.includes('history.replaceState(null,"",location.pathname)'));
  assert.ok(text("auth/android.html").includes("Tap to return to PushArmor"));
  assert.ok(text("auth/android.html").includes("Do not have the app? Get PushArmor"));
  assert.equal(inlineScripts(read("auth/done.html"))[0], 'history.replaceState(null, "", location.pathname);');
});

test("API URLs use /v1/ paths; OAuth on the site uses r=web, purpose delete-account", () => {
  const js = read("js/delete-account.js") + read("js/pa-web.js");
  for (const m of js.matchAll(/"(\/[a-z][^"]*)"/g)) {
    if (m[1].startsWith("/v1/") || m[1].startsWith("/turnstile")) continue;
    assert.fail("non-/v1/ API path: " + m[1]);
  }
  assert.ok(js.includes('"/v1/auth/" + provider + "?k="'));
  assert.ok(js.includes('"&r=web&p=" + PURPOSE'));
});

test("delete-account page: labelled inputs, aria-live status, same-origin Turnstile iframe", () => {
  const html = read("delete-account.html");
  for (const t of tags(html, "input")) {
    assert.ok(tags(html, "label").some((l) => l.attrs.for === t.attrs.id), "label for " + t.attrs.id);
  }
  assert.match(html, /id="status"[^>]*aria-live="polite"/);
  const f = tags(html, "iframe")[0];
  assert.equal(f.attrs["data-src"], "/turnstile#o=https://pusharmor.com");
});

test("Turnstile sitekey is in one place; a temp copy swaps in the test key", () => {
  const hits = [];
  for (const rel of files) if (read(rel).includes("data-sitekey=")) hits.push(rel);
  assert.deepEqual(hits, ["turnstile.html"]);
  const tags1 = tags(read("turnstile.html"), "div").filter((t) => "data-sitekey" in t.attrs);
  assert.equal(tags1.length, 1);
  const tmp = mkdtempSync(join(tmpdir(), "pa-site-"));
  try {
    cpSync(PUB, tmp, { recursive: true });
    const p = join(tmp, "turnstile.html");
    const swapped = readFileSync(p, "utf8").replace(/data-sitekey="[^"]*"/, 'data-sitekey="' + TURNSTILE_TEST_SITEKEY + '"');
    writeFileSync(p, swapped);
    assert.equal(tags(swapped, "div").find((t) => "data-sitekey" in t.attrs).attrs["data-sitekey"], TURNSTILE_TEST_SITEKEY);
    assert.deepEqual(Object.keys(computeHashUpdates(tmp)), [], "swap must not change any hash");
  } finally {
    rmSync(tmp, { recursive: true, force: true });
  }
});

test("Turnstile page returns tokens only to allowed origins", () => {
  const js = read("js/turnstile.js");
  assert.ok(js.includes("/^chrome-extension:\\/\\/[a-p]{32}$/"));
  assert.ok(js.includes("/^moz-extension:\\/\\/[0-9a-f-]{36}$/"));
  assert.ok(js.includes("/^https:\\/\\/pusharmor\\.com$/"));
  assert.ok(js.includes('action: "email"'));
});

test("Firefox: the SW drops the relay server's test push silently and shows a notification for a message", async () => {
  const { runInNewContext } = await import("node:vm");
  let push = null;
  const shown = [];
  const posted = [];
  const self = {
    addEventListener: (t, f) => { if (t === "push") push = f; },
    registration: { showNotification: async (t, o) => shown.push(o.body), getNotifications: async () => [] },
    crypto: { randomUUID: () => "u" },
    PAQ: { add: async () => {} },
  };
  runInNewContext(read("fx/sw.js"), { self, importScripts: () => {}, setTimeout, fetch: async (u, o) => { posted.push(o.body); throw new TypeError("caught"); } });
  const fire = async (text) => {
    let wait = Promise.resolve();
    push({ data: { text: () => text }, waitUntil: (p) => { wait = p; } });
    await wait;
  };
  await fire('{"check":1}');
  assert.deepEqual([shown, posted], [[], []]);
  await fire("AAAA");
  assert.deepEqual([shown, posted], [["New message"], ["AAAA"]]);
});

test("Firefox: SW forward URL; manifest lists equal FIREFOX-MATCH-LIST and release constants", (t) => {
  const sw = read("fx/sw.js");
  const fwd = /FORWARD_URL = "([^"]+)"/.exec(sw)[1];
  assert.equal(fwd, "https://pusharmor.com/fx/fwd");
  const manifestPath = join(REPO, "client", "firefox", "manifest.json");
  const constPath = join(REPO, "release", "constants.json");
  if (!existsSync(manifestPath) || !existsSync(constPath)) {
    t.skip("client/firefox/manifest.json or release/constants.json not present yet");
    return;
  }
  const MATCHES = [
    "https://pusharmor.com/fx/setup", "https://pusharmor.com/fx/setup?*",
    "https://pusharmor.com/fx/open", "https://pusharmor.com/fx/open?*",
    "https://pusharmor.com/auth/done", "https://pusharmor.com/auth/done?*"
  ];
  const HOSTS = ["https://api.pusharmor.com/*", "https://pusharmor.com/fx/fwd"];
  const man = JSON.parse(readFileSync(manifestPath, "utf8"));
  const consts = JSON.parse(readFileSync(constPath, "utf8"));
  const manMatches = (man.content_scripts || []).flatMap((c) => c.matches);
  // MV2: host permissions are the URL entries in "permissions".
  const manHosts = (man.permissions || []).filter((x) => typeof x === "string" && x.includes("://"));
  assert.deepEqual(manMatches, consts.firefox_content_scripts_matches);
  assert.deepEqual(manHosts, consts.firefox_host_permissions);
  assert.deepEqual(manMatches, MATCHES);
  assert.deepEqual(manHosts, HOSTS);
  for (const m of MATCHES) assert.ok(!m.includes("delete-account"));
  let found = false;
  for (const rel of listFiles(join(REPO, "client", "firefox"))) {
    if (rel.includes("node_modules/") || !/\.(m?js|json)$/.test(rel)) continue;
    const s = readFileSync(join(REPO, "client", "firefox", rel), "utf8");
    if (s.includes("pusharmor.com/fx/fwd")) {
      found = true;
      for (const m of s.matchAll(/https:\/\/pusharmor\.com\/fx\/fwd[^"'\s]*/g)) assert.equal(m[0], fwd, rel);
    }
  }
  assert.ok(found, "client/firefox does not name the forward URL");
});

test("every page embedding /turnstile is named in the privacy text", () => {
  const pages = htmlFiles.filter((f) => /<iframe[^>]*src="\/turnstile[#"]/.test(read(f)));
  assert.ok(pages.includes("delete-account.html"));
  const p = text("privacy.html");
  assert.ok(p.includes("Cloudflare's bot check (Turnstile) runs on the email login page, on the command line login page (/auth/cli), and on the delete-account page only"));
  for (const f of pages) {
    const name = f.replace(/\.html$/, "");
    if (name === "delete-account") continue;
    assert.ok(p.includes(name), "privacy does not name " + name);
  }
});

test("delete-account init: a hash without ticket= is cleared with a retry message", () => {
  const js = read("js/delete-account.js");
  assert.ok(/h\.length > 1\) \{\s*history\.replaceState\(null, "", location\.pathname\);\s*await restart\("Login did not finish/.test(js));
});

test("delete-account init: an OAuth #error=<word> hash is handled by the generic hash branch", () => {
  const js = read("js/delete-account.js");
  // The ticket branch is keyed on "ticket="; any other non-empty hash (#error=cancelled, #error=failed) is cleared with the retry text.
  assert.ok(js.indexOf('h.indexOf("ticket=") >= 0') < js.indexOf("h.length > 1"));
  assert.ok(!/ticket=/.test(js.slice(js.indexOf("h.length > 1"), js.indexOf('await restart("");'))));
  assert.ok(js.includes('"Login did not finish. Try again."'));
});

test("/auth/cli: headers, labelled inputs, Turnstile iframe, no jargon", () => {
  const h = headersFor(rules, "/auth/cli");
  assert.deepEqual(h["cache-control"], ["no-store"]);
  assert.deepEqual(h["x-robots-tag"], ["noindex"]);
  const d = cspDirectives(h["content-security-policy"][0]);
  assert.deepEqual(d["connect-src"], ["https://api.pusharmor.com"]);
  assert.deepEqual(d["frame-src"], ["'self'"]);
  const html = read("auth/cli.html");
  for (const t of tags(html, "input")) assert.ok(tags(html, "label").some((l) => l.attrs.for === t.attrs.id), "label for " + t.attrs.id);
  assert.match(html, /id="status"[^>]*aria-live="polite"/);
  assert.equal(tags(html, "iframe")[0].attrs["data-src"], "/turnstile#o=https://pusharmor.com");
  const t = text("auth/cli.html");
  for (const s of ["Continue with Google", "Continue with Apple", "Email me a code", "Paste this code into your terminal."]) assert.ok(t.includes(s), s);
  assert.ok(!/Sign in|Worker|ticket|peer/.test(t));
});

test("/auth/cli: warning before login and next to the code", () => {
  const html = read("auth/cli.html");
  const section = (id) => html.slice(html.indexOf('<section id="' + id + '"'), html.indexOf("</section>", html.indexOf('<section id="' + id + '"')));
  const prove = section("prove");
  assert.ok(prove.indexOf('<h2>Log in</h2>\n<p class="sub">Only continue if you ran "pusharmor login" yourself.</p>') >= 0);
  assert.ok(prove.indexOf("Only continue") < prove.indexOf('id="start"'));
  const done = section("done");
  assert.ok(done.includes('<p class="da-who"><span id="cli-code" class="mono"></span></p>\n<p class="sub">Never give this code to anyone. Anyone who has it can log in to your account.</p>'));
  assert.ok(!/fingerprint/i.test(text("auth/cli.html")));
});

test("/auth/cli script: /v1/ paths, fragment cleared, cli_code used", () => {
  const js = read("js/auth-cli.js");
  assert.ok(js.includes('"/v1/auth/email"') && js.includes('"/v1/auth/email/verify"'));
  assert.ok(js.includes("r.data.cli_code"));
  assert.ok(js.indexOf("history.replaceState") < js.indexOf("PA.parseCliResult(h)"));
  assert.ok(js.includes("navigator.clipboard.writeText"));
  for (const m of ['toast("Copied")', 'toast("Unable to copy")', "Select the code and copy it by hand", "window.close()", "300);"]) assert.ok(js.includes(m), m);
  const html = read("auth/cli.html");
  assert.match(html, /id="copy-toast"[^>]*role="status"/);
  assert.ok(html.includes("Close tab") && html.includes("You can close this tab now."));
  assert.match(read("css/site.css"), /#cli-code \{[^}]*white-space: nowrap/);
});

test("about page mentions the command line client", () => {
  const html = read("about.html");
  assert.ok(html.includes("<h2 id=\"cli\">Command line</h2>") && html.includes("pusharmor send -d ID https://example.com"));
});

test("Turnstile frame has no src until the email field is used", () => {
  for (const [page, js] of [["delete-account.html", "js/delete-account.js"], ["auth/cli.html", "js/auth-cli.js"]]) {
    const f = tags(read(page), "iframe")[0];
    assert.ok(!("src" in f.attrs), page + ": iframe must not load before focus");
    assert.ok("hidden" in f.attrs, page + ": frame hidden until loaded");
    const code = read(js);
    assert.ok(code.includes('$("email").addEventListener("focus", loadTurnstile)'), js);
    assert.ok(code.includes('$("email").addEventListener("input", loadTurnstile)'), js);
    assert.ok(code.includes("waiting = true"), js + ": submit waits for the token");
    assert.ok(!/Turnstile|challenges\.cloudflare/.test(read("js/pa-web.js").replace(/turnstile(:| failed)/g, "")), "pa-web.js loads nothing");
  }
});

test("fx/setup: a refusal says what to do, and success offers Close this tab", () => {
  const js = readFileSync(join(PUB, "js", "fx-setup.js"), "utf8");
  const html = readFileSync(join(PUB, "fx", "setup.html"), "utf8");
  assert.ok(js.includes('"Firefox did not allow notifications. If this is a private tab, open PushArmor.com/fx/setup in a normal tab. " +\n' +
    '          "Otherwise, allow notifications for PushArmor.com in Firefox Settings > Site permissions, then tap Retry."'));
  assert.ok(js.includes('"Allow notifications for PushArmor.com in the address bar, then Retry."'));
  assert.ok(html.includes('<button id="close" type="button" hidden>Close this tab</button>'));
  assert.ok(js.includes('window.postMessage({ pa: "fx-close" }, location.origin);'));
  assert.ok(js.includes("window.close();"));
});

/** Runs fx-setup.js on stub elements; marked: the add-on content script flagged a private tab. */
function fxSetup(marked) {
  const el = () => {
    const ls = {};
    const cls = new Set();
    return { hidden: false, textContent: "", ls, cls, classList: { toggle: (c, on) => void (on ? cls.add(c) : cls.delete(c)) }, addEventListener: (t, f) => void (ls[t] = f) };
  };
  const els = { status: el(), start: el(), retry: el(), close: el() };
  const calls = [];
  const ctx = {
    navigator: { userAgent: "Mozilla/5.0 (Android 14; Mobile) Firefox/140.0", serviceWorker: { register: async () => void calls.push("register") } },
    document: { getElementById: (id) => els[id], documentElement: { hasAttribute: (a) => marked && a === "data-pa-private" } },
    Notification: { requestPermission: async () => (calls.push("permission"), "granted") },
    window: { postMessage: (m) => void calls.push("post:" + m.pa) },
    setTimeout, clearTimeout, Promise, Error,
  };
  vm.createContext(ctx);
  vm.runInContext(readFileSync(join(PUB, "js", "fx-setup.js"), "utf8"), ctx, { filename: "fx-setup.js" });
  return { els, calls };
}

test("fx/setup in a private tab asks for a normal tab and makes no push subscription", async () => {
  const { els, calls } = fxSetup(true);
  assert.equal(els.status.textContent, "Open this page in a normal tab to turn on notifications.");
  assert.equal(els.start.hidden, true);
  assert.equal(els.retry.hidden, true);
  assert.equal(els.status.cls.has("fail"), false);
  await els.start.ls.click();
  assert.deepEqual(calls, []); // no permission prompt, no service worker, no fx-sub
  const normal = fxSetup(false);
  assert.equal(normal.els.status.textContent, "");
  assert.equal(normal.els.start.hidden, false);
  await normal.els.start.ls.click().catch(() => undefined); // stops at the stub service worker
  assert.deepEqual(normal.calls.slice(0, 2), ["permission", "register"]);
});

test("site failure status lines get the red error color; progress and success lines do not", () => {
  const css = readFileSync(join(PUB, "css", "site.css"), "utf8");
  assert.match(css, /\.status\.fail, \.copied\.fail \{ color: var\(--error\); \}/);
  for (const f of ["auth-cli.js", "delete-account.js"]) assert.match(readFileSync(join(PUB, "js", f), "utf8"), /status\.classList\.toggle\("fail", !!fail\);/);
  const setup = readFileSync(join(PUB, "js", "fx-setup.js"), "utf8");
  assert.equal((setup.match(/, true\);/g) || []).length, 4);
  assert.match(readFileSync(join(PUB, "js", "copyqr.js"), "utf8"), /"Unable to copy", true\)/);
  assert.match(readFileSync(join(PUB, "js", "fx-open.js"), "utf8"), /status\.classList\.add\("fail"\);\n\s*status\.textContent = "Unable to pass/);
});

test("Firefox hand-over failure says the add-on did not answer as the second line", () => {
  assert.ok(readFileSync(join(PUB, "js", "fx-open.js"), "utf8").includes('status.textContent = "Unable to pass the messages to PushArmor.\\nThe PushArmor add-on did not answer. Try again.";'));
});

test("site build fails when the APK hashes file lacks the APK version of the tag", () => {
  const tmp = mkdtempSync(join(tmpdir(), "pa-public-"));
  const lp = placeholderPublic(tmp);
  assert.equal(spawnSync("node", [join(REPO, "release", "ci-dummy.mjs"), lp]).status, 0);
  const rel = releaseDir(tmp, { apkVersion: "0.0.0" });
  try {
    const { dir, r } = buildCopy(lp, { PA_CI_DUMMY: "1" }, ["--versions", VERSIONS, "--release-dir", rel]);
    rmSync(dir, { recursive: true, force: true });
    assert.equal(r.status, 1);
    assert.match(r.stderr, /no SHA-256 line for pusharmor-1\.2\.3-foss\.apk/);
  } finally { rmSync(tmp, { recursive: true, force: true }); }
});
