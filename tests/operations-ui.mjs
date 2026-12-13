import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium } from "playwright-core";
import { createServer } from "vite";

const fixture = String.raw`
import React from "react";
import { createRoot } from "react-dom/client";
import AdminWorkspace from "/src/adminDashboard.tsx";

const role = new URLSearchParams(location.search).get("role");
createRoot(document.getElementById("root")).render(React.createElement(AdminWorkspace, {
  appRole: role, tickets: [], ticketsLoading: false, ticketsError: "",
  session: { user: { id: "fixture-user", email: "staff@fixture.invalid" } },
  onLogout() {}, onUpdateTicket() {}, setPage() {},
}));
`;

const supabaseFixture = String.raw`
const date = new Date().toISOString().slice(0, 10);
const customer = { first_name: "Synthetic", last_name: "Residence" };
const job = { id: "res-job", job_name: "Synthetic Residence", job_type: "driveway",
  purchase_order_number: "PO-2027-0001", status: "scheduled", customer };
const lot = { id: "lot", job_name: "Fixture Builder", builder_id: "builder",
  community: "Fixture Community", lot_number: "12", status: "scheduled", job_type: "slab",
  customer: { first_name: "Fixture", company_name: "Fixture Builder", customer_type: "builder" } };
const rows = [
  { id: "res-event", job_id: job.id, job, builder_step: "residential_job" },
  { id: "form", job_id: lot.id, job: lot, builder_step: "form_slab", work_order_number: "WO-2027-0001" },
].map(item => ({ ...item, scheduled_date: date, start_time: "07:00:00", status: "scheduled", created_at: date }));
window.fixtureWrites = 0;
export const supabase = {
  channel() { const channel = { on: () => channel, subscribe: () => channel }; return channel; },
  removeChannel() {},
  from(table) {
    let id, single = false, write = false;
    const query = {
      select: () => query, order: () => query, in: () => query,
      update: () => { write = true; return query; },
      eq: (column, value) => { if (column === "id") id = value; return query; },
      single: () => { single = true; return query; },
      then(resolve) {
        if (write) {
          window.fixtureWrites++;
          return resolve({ error: { message: "Synthetic database failure", code: "P0001" } });
        }
        const list = table === "schedule_events" ? rows : [];
        return resolve({ data: single ? list.find(row => row.id === id) : list, error: null });
      }
    };
    return query;
  }
};
`;

test("field calendar and phase details have no mutation actions; staff write errors stay visible", { timeout: 45000 }, async t => {
  const cacheDir = mkdtempSync(join(tmpdir(), "socc-operations-vite-"));
  const server = await createServer({
    cacheDir, configFile: false, envFile: false,
    server: { host: "127.0.0.1", port: 0, hmr: false },
    plugins: [{
      name: "operations-fixture",
      enforce: "pre",
      transform(_, id) {
        if (id.endsWith("/src/lib/supabase.ts")) return supabaseFixture;
      },
      resolveId(id) {
        if (id === "/operations-fixture.js") return id;
      },
      load(id) {
        if (id === "/operations-fixture.js") return fixture;
      },
      configureServer(vite) {
        vite.middlewares.use((request, response, next) => {
          if (!request.url?.startsWith("/operations-test?")) return next();
          response.setHeader("Content-Type", "text/html");
          response.end('<div id="root"></div><script type="module" src="/operations-fixture.js"></script>');
        });
      }
    }],
  });
  await server.listen();
  t.after(async () => {
    try { await server.close(); } finally { rmSync(cacheDir, { recursive: true, force: true }); }
  });
  const origin = server.resolvedUrls.local[0];
  const browser = await chromium.launch({ channel: "chrome" });
  t.after(() => browser.close());
  for (const role of ["field", "office"]) {
    const page = await browser.newPage({ serviceWorkers: "block" });
    page.setDefaultTimeout(5000);
    await page.route("**/*", route => route.request().url().startsWith(origin) ? route.continue() : route.abort());
    await page.addInitScript(() => sessionStorage.setItem("southern-oak-admin-section", "calendar"));
    await page.goto(origin + "operations-test?role=" + role);
    await page.getByText("Synthetic Residence", { exact: true }).first().click();
    await page.getByRole("heading", { name: "Synthetic Residence" }).waitFor();
    if (role === "field") {
      assert.equal(await page.getByRole("button", { name: /Mark Completed|Mark Delayed|Reschedule Job/ }).count(), 0);
      await page.getByRole("button", { name: "Back to Calendar" }).click();
      await page.getByRole("button", { name: /Fixture Builder.*Form Slab/ }).click();
      await page.getByRole("button", { name: "View Details" }).first().click();
      await page.getByText("WO-2027-0001", { exact: true }).last().waitFor();
      assert.equal(await page.getByRole("button", { name: /Schedule Phase|Edit Phase/ }).count(), 0);
      assert.equal(await page.evaluate(() => window.fixtureWrites), 0);
    } else {
      await page.getByRole("button", { name: "Mark Completed" }).click();
      await page.getByText(/Synthetic database failure/).waitFor();
      assert.equal(await page.evaluate(() => window.fixtureWrites), 1);
      assert.equal(await page.getByText("Completed", { exact: true }).count(), 0);
    }
    await page.close();
  }
});
