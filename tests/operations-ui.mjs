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
const finished = { ...job, id: "completed-job", job_name: "Completed Fixture Residence",
  purchase_order_number: "PO-2027-0002", status: "completed", customer: { first_name: "Completed", last_name: "Fixture Residence" } };
const lot = { id: "lot", job_name: "Fixture Builder", builder_id: "builder",
  community: "Fixture Community", lot_number: "12", status: "scheduled", job_type: "slab",
  customer: { first_name: "Fixture", company_name: "Fixture Builder", customer_type: "builder" } };
const rows = [
  { id: "res-event", job_id: job.id, job, builder_step: "residential_job" },
  { id: "form", job_id: lot.id, job: lot, builder_step: "form_slab", work_order_number: "WO-2027-0001" },
  { id: "completed-event", job_id: finished.id, job: finished, builder_step: "residential_job", status: "completed" },
  { id: "prep", job_id: lot.id, job: lot, builder_step: "slab_prep", work_order_number: "WO-2027-0002", status: "completed" },
].map(item => ({ scheduled_date: date, start_time: "07:00:00", status: "scheduled", created_at: date, ...item }));
const visibleRows = new URLSearchParams(location.search).has("history")
  ? rows.filter(row => row.status === "completed")
  : rows.filter(row => row.status !== "completed");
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
          return resolve({ error: { message: "Completed schedule history cannot be changed or deleted.", code: "P4101" } });
        }
        const list = table === "schedule_events" ? visibleRows : [];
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
    cacheDir, configFile: false, envDir: false,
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
      await page.getByText(/Completed schedule history cannot be changed or deleted/).waitFor();
      assert.equal(await page.evaluate(() => window.fixtureWrites), 1);
      assert.equal(await page.getByText("Completed", { exact: true }).count(), 0);
      await page.goto(origin + "operations-test?role=office&history=1");
      await page.getByText("Completed Fixture Residence", { exact: true }).first().click();
      await page.getByRole("heading", { name: "Completed Fixture Residence" }).waitFor();
      assert.equal(await page.getByRole("button", { name: /Mark Completed|Mark Delayed|Reschedule Job/ }).count(), 0);
      await page.getByRole("button", { name: "Back to Calendar" }).click();
      await page.getByRole("button", { name: /Fixture Builder/ }).click();
      await page.locator(".builder-workflow-row").filter({ hasText: "WO-2027-0002" })
        .getByRole("button", { name: "View Details" }).click();
      const modal = page.getByRole("dialog");
      await modal.getByText("WO-2027-0002", { exact: true }).waitFor();
      assert.equal(await modal.getByRole("button", { name: /^(Edit|Reschedule) Phase$/ }).count(), 0);
    }
    await page.close();
  }
});
