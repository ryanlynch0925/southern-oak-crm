// Run against built files in a fresh browser. Intercept every request, including
// assets, so neither a real Supabase project nor a real website can be contacted.
import { test } from "node:test";
import assert from "node:assert/strict";
import { createServer } from "vite";
import { chromium } from "playwright-core";
import { execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, existsSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";

const fixture = {
  status: "published", decision: null, customer_name: "Synthetic review",
  scope_description: "Fixture scope", total_amount: 100, deposit_amount: 0,
  version_number: 1, published_at: "2026-01-01T12:00:00Z",
};
const stage = "https://stage-fixture.supabase.co";
const prod = "https://release-fixture.supabase.co";
const origin = "https://site.invalid";
const token = "a".repeat(64);
const headings = {
  VALID: "Review Your Southern Oak Final Estimate",
  INVALID: "Invalid Estimate Link",
  EXPIRED: "Estimate Link Expired",
  REVOKED: "Estimate Link Revoked",
  UNKNOWN: "Unable To Load Estimate",
};

for (const [base, mode] of [["/southern-oak-crm/", "staging"], ["/", "release"]]) {
  test(`static navigation and reload at ${base} (${mode})`, { timeout: 60000 }, async t => {
    const dir = mkdtempSync(join(tmpdir(), "review-build-"));
    t.after(() => rmSync(dir, { recursive: true, force: true }));
    const api = mode === "release" ? prod : stage;
    execFileSync(process.execPath, ["node_modules/vite/bin/vite.js", "build", "--mode", mode, "--outDir", dir], {
      env: { ...process.env, NODE_ENV: "production", APP_BASE_PATH: base, STAGING_SUPABASE_URL: stage, PRODUCTION_SUPABASE_URL: prod,
        VITE_SUPABASE_URL: api, VITE_SUPABASE_PUBLISHABLE_KEY: "sb_publishable_synthetic_build_only_000000" },
    });

    const browser = await chromium.launch({ channel: "chrome" });
    t.after(() => browser.close());
    const page = await browser.newPage({ serviceWorkers: "block" });
    page.setDefaultTimeout(5000);
    const failures = [];
    let response = "VALID";
    let calls = 0;
    let legacy = false;
    page.on("pageerror", () => failures.push("uncaught page error"));
    page.on("console", msg => {
      if (msg.text().includes(token) || msg.text().includes("PRIVATE_DETAIL")) failures.push("console leak");
    });
    await page.route("**/*", async route => {
      const req = route.request();
      const url = new URL(req.url());
      if (req.headers().referer?.includes(token)) failures.push("referrer leak");
      if (url.pathname.includes(token) && !legacy) failures.push("token in request path");
      if (url.search.includes(token)) failures.push("token in request query");
      if (url.origin === api && url.pathname === "/rest/v1/rpc/get_public_final_estimate") {
        const headers = { "access-control-allow-origin": origin, "access-control-allow-headers": "*" };
        if (req.method() === "OPTIONS") return route.fulfill({ status: 204, headers });
        if (req.method() !== "POST" || req.postDataJSON().p_access_token !== token) failures.push("RPC mismatch");
        calls++;
        return route.fulfill(response === "VALID" ? { headers, json: fixture } : {
          status: 400, headers, json: { message: "FINAL_ESTIMATE_" + response + ": PRIVATE_DETAIL" },
        });
      }
      if (url.origin !== origin || !url.pathname.startsWith(base)) {
        failures.push("unexpected request");
        return route.abort();
      }
      const name = url.pathname.slice(base.length) + (url.pathname.endsWith("/") ? "index.html" : "");
      const path = join(dir, name);
      if (existsSync(path)) return route.fulfill({ path });
      if (!legacy) failures.push("missing asset");
      return route.fulfill({ status: 404, path: join(dir, "404.html") });
    });

    await page.goto(origin + base);
    await page.waitForSelector("#root > *");
    assert.equal(await page.locator('meta[name="robots"]').count(), mode === "release" ? 0 : 1);
    // Use the actual link builder used after publication, with no live client.
    const server = await createServer({
      configFile: false, envFile: false, base,
      server: { middlewareMode: true, hmr: false, watch: null },
      plugins: [{
        name: "no-review-network", enforce: "pre",
        load(id) {
          if (id.endsWith("/src/lib/supabase.ts")) return "export const supabase = {}";
        },
      }],
    });
    t.after(() => server.close());
    const { buildFinalEstimateReviewUrl } = await server.ssrLoadModule("/src/features/estimates/finalEstimateService.ts");
    const review = origin + base + "estimate/review/";
    const link = origin + buildFinalEstimateReviewUrl(token);
    assert.equal(link, review + "#" + token);
    for (response of Object.keys(headings)) {
      await page.goto("about:blank");
      await page.goto(link);
      for (let attempt = 0; attempt < 2; attempt++) {
        if (attempt) await page.reload();
        await page.getByRole("heading", { name: headings[response], exact: true }).waitFor();
        assert.match(await page.locator('meta[name="robots"]').getAttribute("content"), /noindex/);
        assert.equal(await page.locator('meta[name="referrer"]').getAttribute("content"), "no-referrer");
        assert.doesNotMatch(await page.locator("body").innerText(), /PRIVATE_DETAIL/);
        await page.waitForFunction(() => Array.from(document.images).every(img => img.naturalWidth > 0));
      }
    }
    assert.equal(calls, 10);
    for (const fragment of ["#%ZZ", "#short", ""]) {
      await page.goto(review + fragment);
      await page.getByRole("heading", { name: headings.INVALID }).waitFor();
    }
    assert.equal(calls, 10);
    response = "VALID";
    legacy = true;
    await page.goto(review + token, { waitUntil: "commit" });
    await page.getByRole("heading", { name: headings.VALID }).waitFor();
    assert.equal(page.url(), review + "#" + token);
    assert.equal(calls, 11);
    assert.deepEqual(failures, []);
  });
}
