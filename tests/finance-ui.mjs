import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { chromium } from "playwright-core";
import { createServer } from "vite";

const fixture = String.raw`
import React, { useState } from "react";
import { createRoot } from "react-dom/client";
import Dashboard from "/src/adminFinanceDashboard.tsx";
function Fixture() {
  const owner = window.location.search === "?owner";
  const [financeView, setView] = useState(owner ? "expenses" : "revenue");
  return React.createElement(Dashboard, {
    appRole: owner ? "owner" : "office", financeView, jobsLoading: false, onFinanceViewChange: setView,
    jobs: [{ id: "quote-job", databaseId: "quote-job", schedule_type: "residential", estimate_database_id: "estimate",
      customer_name: "Synthetic Quote Customer", job_type: "Driveway", work_order_number: "PO-2027-0001" }],
  });
}
createRoot(document.getElementById("root")).render(React.createElement(Fixture));
`;

const client = String.raw`
const date = "2020-01-10";
window.financeCalls = [];
const invoice = { invoice_id: "bill", customer_id: "customer", job_id: null, invoice_number: "FIXTURE-1",
  invoice_date: date, due_date: null, total_amount: 40, status: "sent", amount_paid: 0, balance_due: 40 };
const receipt = { id: "receipt", invoice_id: "bill", payment_date: date, amount: 40, payment_method: "check", created_at: date };
let recorded = false, reversed = false;
export const supabase = {
  from(table) {
    const query = {
      select: () => query, order: () => query, in: () => query,
      maybeSingle: async () => ({ data: { billed_total: 40, total_revenue: invoice.amount_paid, unpaid_balance: invoice.balance_due } }),
      range: () => query,
      then(resolve) {
        const data = table === "invoice_payment_summary" ? [invoice]
          : table === "customers" ? [{ id: "customer", first_name: "Synthetic" }]
          : table === "payments" && recorded ? [{ ...receipt, reversed_at: reversed ? date : null,
            reversal_reason: reversed ? "Fixture correction" : null }]
          : [];
        return resolve({ data });
      }
    };
    return query;
  },
  async rpc(name, args) {
    window.financeCalls.push([name, args]);
    if (name === "record_business_expense") {
      if (window.financeCalls.filter(([method]) => method === name).length === 1) {
        return { error: { message: "Synthetic lost expense response" } };
      }
      return { data: "11111111-1111-1111-1111-111111111111" };
    }
    if (name === "prepare_quote_invoice_drafts") {
      return { data: [{ invoice_id: "draft", reference: "DRAFT-27", allocation: "full", amount: 120 }] };
    }
    if (name === "record_invoice_receipt") {
      if (window.financeCalls.filter(([name]) => name === "record_invoice_receipt").length === 1) {
        return { error: { message: "Synthetic transport failure" } };
      }
      recorded = true;
      Object.assign(invoice, { status: "paid", amount_paid: 40, balance_due: 0 });
    }
    if (name === "reverse_invoice_receipt") {
      reversed = true;
      Object.assign(invoice, { status: "sent", amount_paid: 0, balance_due: 40 });
    }
    return { data: "receipt" };
  }
};
`;

test("office prepares drafts and retries and reverses a recorded receipt through the finance UI", { timeout: 45000 }, async t => {
  const cacheDir = mkdtempSync(join(tmpdir(), "socc-finance-vite-"));
  const server = await createServer({
    cacheDir, configFile: false, envDir: false,
    server: { host: "127.0.0.1", port: 0, hmr: false },
    plugins: [{
      name: "finance-test-fixture",
      enforce: "pre",
      transform(_, id) {
        if (id.endsWith("/src/lib/supabase.ts")) return client;
      },
      resolveId(id) {
        if (id === "/finance-fixture.js") return id;
      },
      load(id) {
        if (id === "/finance-fixture.js") return fixture;
      },
      configureServer(vite) {
        vite.middlewares.use((request, response, next) => {
          if (request.url !== "/finance-test" && request.url !== "/finance-test?owner") return next();
          response.setHeader("Content-Type", "text/html");
          response.end('<div id="root"></div><script type="module" src="/finance-fixture.js"></script>');
        });
      },
    }],
  });
  t.after(async () => {
    try { await server.close(); } finally { rmSync(cacheDir, { recursive: true, force: true }); }
  });
  await server.listen();
  const origin = server.resolvedUrls.local[0];
  const browser = await chromium.launch({ channel: "chrome" });
  t.after(() => browser.close());
  const page = await browser.newPage({ serviceWorkers: "block" });
  page.setDefaultTimeout(5000);
  await page.route("**/*", route => route.request().url().startsWith(origin) ? route.continue() : route.abort());
  await page.goto(origin + "finance-test");
  await page.getByLabel("Residential job").selectOption("quote-job");
  await page.getByRole("button", { name: "Prepare Drafts" }).click();
  await page.getByLabel("Prepared drafts").waitFor();
  assert.match(await page.getByLabel("Prepared drafts").innerText(), /DRAFT-27.*120.00/);
  assert.equal(await page.getByRole("button", { name: /issue|send invoice/i }).count(), 0);
  await page.getByRole("button", { name: "Payments", exact: true }).click();
  await page.getByRole("button", { name: "Record Payment", exact: true }).click();
  await page.getByLabel("Payment Amount").fill("40");
  await page.getByRole("button", { name: "Save Payment" }).click();
  await page.getByText(/Synthetic transport failure/).waitFor();
  await page.getByRole("button", { name: "Save Payment" }).click();
  await page.getByText("No outstanding invoices.").waitFor();
  await page.getByRole("button", { name: "Reverse Entry" }).click();
  await page.getByLabel("Reason", { exact: true }).fill("Fixture correction");
  await page.getByRole("button", { name: "Confirm Reversal" }).click();
  await page.getByText(/Reversed.*Fixture correction/).waitFor();
  await page.getByRole("button", { name: "Record Payment", exact: true }).waitFor();
  const [draft, first, retry, reverse] = await page.evaluate(() => window.financeCalls);
  assert.deepEqual(draft, ["prepare_quote_invoice_drafts", { job_key: "quote-job" }]);
  assert.equal(first[0], "record_invoice_receipt");
  assert.match(first[1].receipt_key, /^[a-f0-9-]{36}$/);
  assert.deepEqual(first, retry);
  assert.deepEqual(reverse, ["reverse_invoice_receipt", { payment_key: "receipt", reason: "Fixture correction" }]);
  assert.equal(await page.getByText(/cash less recorded expenses/i).count(), 0);

  await t.test("owner retries without duplicating a save intent and can start an equal expense", async () => {
    await page.goto(origin + "finance-test?owner");
    const startExpense = async () => {
      await page.getByRole("button", { name: "Add Expense", exact: true }).click();
      await page.getByLabel("Category", { exact: true }).selectOption("material");
      await page.getByLabel("Description", { exact: true }).fill("Synthetic expense");
      await page.getByLabel("Amount", { exact: true }).fill("11.25");
      await page.getByRole("button", { name: "Save Expense" }).click();
    };
    await startExpense();
    await page.getByText(/Synthetic lost expense response/).waitFor();
    await page.getByRole("button", { name: "Save Expense" }).click();
    await page.getByRole("button", { name: "Save Expense" }).waitFor({ state: "hidden" });
    await startExpense();
    await page.getByRole("button", { name: "Save Expense" }).waitFor({ state: "hidden" });
    const [first, retry, next] = await page.evaluate(() => window.financeCalls);
    assert.equal(first[0], "record_business_expense");
    assert.match(first[1].payload.request_id, /^[a-f0-9-]{36}$/);
    assert.deepEqual(first, retry);
    assert.notEqual(first[1].payload.request_id, next[1].payload.request_id);
    assert.equal(next[1].payload.amount, first[1].payload.amount);
  });
});
