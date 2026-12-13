// node --test tests/security.test.mjs
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import assert from "node:assert/strict";
import { after, test } from "node:test";
import { createElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { createServer } from "vite";

// Load the real TS/TSX modules without credentials, a listener or a network client.
const cacheDir = mkdtempSync(join(tmpdir(), "socc-security-vite-"));
const server = await createServer({
  cacheDir,
  optimizeDeps: { noDiscovery: true, include: [] },
  configFile: false,
  envFile: false,
  server: { middlewareMode: true, hmr: false, watch: null },
  plugins: [{
    name: "isolated-supabase",
    enforce: "pre",
    load(id) {
      if (id.endsWith("/src/lib/supabase.ts")) return "export const supabase = {}";
    },
  }],
});
after(async () => {
  try { await server.close(); } finally { rmSync(cacheDir, { recursive: true, force: true }); }
});
const load = path => server.ssrLoadModule("/src/" + path);
const { supabase } = await load("lib/supabase.ts");
const pricing = await load("features/admin/estimates/estimateCalculationService.ts");
const rates = await load("features/admin/estimates/estimateRateService.ts");
const finance = await load("features/admin/services/financeService.ts");
const { default: Dashboard } = await load("adminFinanceDashboard.tsx");

test("privileged services reject office, field and missing roles before querying", async () => {
  for (const role of ["office", "field", null]) {
    await assert.rejects(rates.fetchEstimateRateSets(role), { code: "FORBIDDEN" });
    await assert.rejects(rates.activateEstimateRateSet(role, "id"), { code: "FORBIDDEN" });
    await assert.rejects(pricing.calculateEstimatePricing(role, "id", {}), { code: "FORBIDDEN" });
    await assert.rejects(pricing.approveEstimateCalculation(role, "id"), { code: "FORBIDDEN" });
    await assert.rejects(finance.fetchFinanceExpensesSnapshot(role), /access denied/);
  }
});

test("office pricing only sends payment method and projects safe scalars", async () => {
  let sent;
  supabase.rpc = async (name, payload) => {
    sent = [name, payload];
    return { data: { final_customer_price: 125, status: "complete", snapshot: { cost: 90 } } };
  };
  assert.deepEqual(await pricing.calculateOfficePricing("office", "id", "cash"),
    { finalCustomerPrice: 125, status: "complete" });
  assert.deepEqual(sent, ["calculate_estimate_pricing", { p_estimate_id: "id", p_payload: { payment_method: "cash" } }]);
  supabase.rpc = async () => ({ data: { final_customer_price: null, status: "review_required", id: "internal" } });
  assert.deepEqual(await pricing.calculateOfficePricing("office", "id", "cash"),
    { finalCustomerPrice: null, status: "review_required" });
  for (const response of [{ error: { message: "private" } }, { data: { status: "private", final_customer_price: 1 } },
    { data: { status: "complete", final_customer_price: { cost: 90 } } }]) {
    supabase.rpc = async () => response;
    await assert.rejects(pricing.calculateOfficePricing("office", "id", "cash"),
      { message: "Pricing unavailable. Request admin review." });
  }
});

test("office requests revenue and balances only and never maps profit", async () => {
  let columns;
  supabase.from = () => ({
    select(selection) {
      columns = selection;
      return { maybeSingle: async () => ({
        data: { total_revenue: 60, unpaid_balance: 90, billed_total: 150, total_expenses: 20, net_profit: 40 },
      }) };
    },
  });
  assert.deepEqual(await finance.fetchFinanceOverviewSummary("office"),
    { totalRevenue: 60, unpaidBalance: 90, billedTotal: 150, totalExpenses: null, cashLessExpenses: null });
  assert.equal(columns, "total_revenue, unpaid_balance, billed_total");
  assert.equal((await finance.fetchFinanceOverviewSummary("admin")).cashLessExpenses, 40);
  await assert.rejects(finance.fetchFinanceOverviewSummary("field"), /access denied/);
});

test("reports and direct expense navigation respect the role", () => {
  const render = (appRole, financeView) => renderToStaticMarkup(createElement(Dashboard,
    { appRole, financeView, jobs: [], jobsLoading: false, onFinanceViewChange() {} }));
  for (const role of ["owner", "admin"]) {
    assert.match(render(role, "reports"), /All-time finance report/);
    assert.match(render(role, "expenses"), /Add Expense/);
  }
  assert.match(render("office", "reports"), /All-time finance report/);
  assert.equal(render("field", "reports"), "");
  assert.equal(render(null, "revenue"), "");
  for (const view of ["reports", "expenses", "overview"]) {
    assert.doesNotMatch(render("office", view), /margin jobs|gross margin|profit|total cost|cash less|recorded expenses|add expense/i);
  }
});
