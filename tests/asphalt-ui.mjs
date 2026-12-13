import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium } from "playwright-core";
import { createServer } from "vite";

const entry = String.raw`
import React from "react";
import { createRoot } from "react-dom/client";
import EstimatePage from "/src/features/estimates/EstimatePage.tsx";
createRoot(document.getElementById("root")).render(React.createElement(EstimatePage, {
  onSubmitTicket() {}, onUpdateTicket() {}, onReturnHome() {},
}));
`;
const client = String.raw`
export const supabase = {
  rpc(name, args) {
    if (name === "public_asphalt_intake_available") {
      return { abortSignal: async () => {
        window.asphaltAvailabilityRequested = true;
        return window.asphaltAvailability === "error"
          ? { error: { message: "Synthetic availability failure" } }
          : { data: window.asphaltAvailability === "on" };
      } };
    }
    window.lastIntake = { name, ...args };
    return { abortSignal: async () => window.asphaltDeactivateOnSubmit
      ? { error: { code: "P3901" } }
      : { data: "11111111-1111-1111-1111-111111111111" } };
  }
};
`;
for (const { mode, availability, deactivate = false } of [
  { mode: "staging", availability: "off" },
  { mode: "staging", availability: "on" },
  { mode: "release", availability: "off" },
  { mode: "release", availability: "on", deactivate: true },
  { mode: "release", availability: "error" },
]) {
  test(`asphalt intake in ${mode} with availability ${availability}${deactivate ? " then disabled" : ""}`,
    { timeout: 45000 }, async t => {
    const cacheDir = mkdtempSync(join(tmpdir(), "socc-asphalt-vite-"));
    const server = await createServer({
      mode, cacheDir, configFile: false, envDir: false,
      server: { host: "127.0.0.1", port: 0, hmr: false },
      plugins: [{
        name: "asphalt-fixture",
        enforce: "pre",
        resolveId(id) { if (id === "/asphalt-fixture.js") return id; },
        load(id) { if (id === "/asphalt-fixture.js") return entry; },
        transform(_, id) { if (id.endsWith("/src/lib/supabase.ts")) return client; },
        configureServer(vite) {
          vite.middlewares.use((req, res, next) => {
            if (req.url !== "/asphalt-test") return next();
            res.setHeader("Content-Type", "text/html");
            res.end('<div id="root"></div><script type="module" src="/asphalt-fixture.js"></script>');
          });
        },
      }],
    });
    t.after(async () => { try { await server.close(); } finally { rmSync(cacheDir, { recursive: true, force: true }); } });
    await server.listen();
    const origin = server.resolvedUrls.local[0];
    const browser = await chromium.launch({ channel: "chrome" });
    t.after(() => browser.close());
    const widths = mode === "staging" && availability === "on" ? [390, 1366] : [1366];
    for (const width of widths) {
      const page = await browser.newPage({ viewport: { width, height: 900 }, serviceWorkers: "block" });
      page.setDefaultTimeout(5000);
      await page.addInitScript(({ availability, deactivate }) => {
        window.asphaltAvailability = availability;
        window.asphaltDeactivateOnSubmit = deactivate;
      }, { availability, deactivate });
      await page.route("**/*", route => route.request().url().startsWith(origin) ? route.continue() : route.abort());
      await page.goto(origin + "asphalt-test");
      await page.getByRole("heading", { name: "What type of project?" }).waitFor();
      const asphalt = page.getByRole("button", { name: "Asphalt inquiry", exact: true });
      await page.waitForFunction(() => window.asphaltAvailabilityRequested);
      if (availability !== "on") {
        assert.equal(await asphalt.count(), 0);
        assert.equal(await page.getByRole("button", { name: "Driveway", exact: true }).count(), 1);
      } else {
        await asphalt.focus();
        await page.keyboard.press("Enter");
        assert.equal(await asphalt.getAttribute("aria-pressed"), "true");
        await page.getByRole("button", { name: /Next: Project Details/ }).click();
        await page.getByLabel("Length (ft)", { exact: true }).fill("20");
        await page.getByLabel("Width (ft)", { exact: true }).fill("12");
        await page.getByLabel(/Known thickness/).fill("2.5");
        assert.equal(await page.getByText("Concrete thickness", { exact: true }).count(), 0);
        await page.getByRole("button", { name: /Next: Photos/ }).click();
        await page.getByRole("button", { name: /Next: Your Info/ }).click();
        await page.getByLabel("Full name", { exact: true }).fill("Fixture");
        await page.getByLabel("Email", { exact: true }).fill("fixture@example.invalid");
        await page.getByRole("button", { name: "Review Asphalt Inquiry" }).click();
        await page.getByText(/Online asphalt pricing is unavailable/).waitFor();
        assert.equal(await page.getByText(/Rough Starting Price Range/).count(), 0);
        await page.getByRole("button", { name: "Submit Asphalt Inquiry" }).click();
        if (deactivate) {
          await page.getByText(/New asphalt inquiries are unavailable online/).waitFor();
          assert.equal(await page.getByRole("heading", { name: "Asphalt inquiry submitted" }).count(), 0);
        } else {
          await page.getByRole("heading", { name: "Asphalt inquiry submitted" }).waitFor();
        }
        const { name, payload } = await page.evaluate(() => window.lastIntake);
        assert.equal(name, "submit_estimate_intake");
        assert.deepEqual([payload.job_type, payload.square_feet, payload.thickness_in, payload.rough_estimate_low, payload.final_quote_amount],
          ["asphalt", 240, 2.5, null, null]);
        assert.equal(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth), true);
      }
      await page.close();
    }
  });
}
