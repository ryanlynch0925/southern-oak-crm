import test from "node:test";
import assert from "node:assert/strict";
import { build } from "vite";
import { chromium } from "playwright-core";

test("final estimate panel enforces measurement, pricing and approval workflow", { timeout: 30000 }, async t => {
  const entry = `
    import { createRoot } from "react-dom/client";
    import { useState } from "react";
    import FinalEstimatePanel from "/src/features/admin/estimates/FinalEstimatePanel";
    function Fixture() {
      const [ticket, setTicket] = useState({ id:"T-1", databaseId:"synthetic", ptype:"driveway",
        finalEstimateDraft:{ customerName:"Fixture", customerEmail:"", projectAddress:"", projectType:"",
          scopeDescription:"Synthetic scope", totalAmount:null, depositType:"none", depositValue:null,
          paymentTerms:"On completion", schedulingTerms:"", exclusions:"", expiresAt:"" }
      });
      return <FinalEstimatePanel ticket={ticket} setTicket={setTicket}
        appRole={location.pathname==="/admin" ? "admin" : "office"} onRefreshTicket={async () => ticket} />;
    }
    createRoot(document.body).render(<Fixture />);
  `;
  const api = "https://estimator.invalid";
  const bundle = await build({ configFile: false, envFile: false, publicDir: false, logLevel: "error",
    define: {
      "import.meta.env.VITE_SUPABASE_URL": JSON.stringify(api),
      "import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY": JSON.stringify("sb_publishable_" + "x".repeat(30)),
    },
    plugins: [{ name: "estimator-fixture", resolveId: name => name === "fixture.tsx" ? name : null,
      load: name => name === "fixture.tsx" ? entry : null }],
    build: { write: false, rolldownOptions: { input: "fixture.tsx" } },
  });
  const browser = await chromium.launch({ channel: "chrome" });
  t.after(() => browser.close());
  const page = await browser.newPage({ serviceWorkers: "block" });
  page.setDefaultTimeout(5000);
  let record;
  let calls = 0;
  let lookupCalls = 0;
  let adminVersion = 0;
  let failSave = false;
  const approvalRequests = [];
  const publications = [];
  const calculation = () => ({
    id: "internal-" + adminVersion, estimate_id: "synthetic", status: "draft", calculation_version: adminVersion,
    final_customer_price: 175, input_snapshot: {}, pricing_mode: "fallback", completeness_status: "incomplete",
    calculation_snapshot: { customer_summary_lines: [{ label: "Customer scope", amount: 150 }] },
  });
  await page.route("**/*", async route => {
    const request = route.request();
    const url = new URL(request.url());
    if (url.origin === "https://site.invalid") {
      if (url.pathname === "/bundle.js") return route.fulfill({ contentType: "text/javascript", body: bundle.output.find(o => o.isEntry).code });
      return route.fulfill({ contentType: "text/html", body: '<body><script type="module" src="/bundle.js"></script></body>' });
    }
    if (url.origin !== api) return route.abort();
    if (url.pathname.endsWith("/estimate_actual_project_details")) return route.fulfill({ json: record ? [record] : [] });
    if (url.pathname.endsWith("/upsert_estimate_actual_project_details")) {
      if (failSave) return route.fulfill({ status: 400, json: { message: "Fixture measurement save failed" } });
      record = { ...request.postDataJSON().p_payload, id: "fixture", estimate_id: "synthetic" };
      return route.fulfill({ json: record });
    }
    if (url.pathname.endsWith("/get_approved_estimate_price")) {
      assert.deepEqual(request.postDataJSON(), { p_estimate_id: "synthetic" });
      const statuses = ["missing_approval", "stale_approval", "review_required", "unavailable", "policy_uncleared", "ready"];
      const status = statuses[Math.min(lookupCalls++, statuses.length - 1)];
      return route.fulfill({ json: { status, final_customer_price: status === "ready" ? 155 : null, id: "internal" } });
    }
    if (url.pathname.endsWith("/estimate_calculations")) return route.fulfill({ json: [calculation()] });
    if (url.pathname.endsWith("/approve_estimate_calculation")) {
      approvalRequests.push(request.postDataJSON());
      return route.fulfill({ json: { calculation: { ...calculation(), status: "approved" }, line_items: [] } });
    }
    if (url.pathname.endsWith("/publish_final_estimate")) {
      publications.push(request.postDataJSON().p_payload);
      return route.fulfill({ json: { publication_id:"publication", version_number:publications.length,
        status:"published", published_at:"2026-12-12T12:00:00Z", access_token:"a".repeat(64) } });
    }
    if (url.pathname.endsWith("/calculate_estimate_pricing")) {
      if (request.postDataJSON().p_payload.override_customer_price) {
        adminVersion += 1;
        return route.fulfill({ json: { calculation: calculation(), line_items: [] } });
      }
      assert.deepEqual(request.postDataJSON(), { p_estimate_id: "synthetic", p_payload: { payment_method: "cash" } });
      calls += 1;
      if (calls === 3) return route.fulfill({ status: 400, json: { message: "Private diagnostic" } });
      return route.fulfill({ json: calls === 1
        ? { final_customer_price: 999, status: "review_required", id: "private" }
        : calls === 2 ? { final_customer_price: null, status: "complete" }
          : { final_customer_price: 155, status: "complete" } });
    }
    return route.abort();
  });
  await page.goto("https://site.invalid/");
  await page.getByRole("button", { name: "Add section" }).click();
  await page.getByRole("button", { name: "Save measurements" }).click();
  await page.getByText("Enter a project type").waitFor();
  await page.getByLabel("Name", { exact: true }).fill("Pad");
  await page.getByLabel("Length (ft)").fill("9");
  await page.getByLabel("Width (ft)").fill("9");
  await page.getByLabel("Preparation notes").fill("Synthetic");
  await page.getByRole("button", { name: "Save measurements" }).click();
  await page.getByText("Measurements saved").waitFor();
  assert.equal(record.measured_sections[0].length_ft, 9);
  await page.reload();
  await page.getByLabel("Length (ft)").waitFor();
  assert.equal(await page.getByLabel("Length (ft)").inputValue(), "9");
  assert.equal(await page.getByLabel("Preparation notes").inputValue(), "Synthetic");
  assert.equal(await page.getByText("Internal rate books").count(), 0);
  const calculate = page.getByRole("button", { name: "Calculate draft" });
  await calculate.click();
  await page.getByText("Pricing requires owner or admin review").waitFor();
  assert.equal(await page.getByText("999").count(), 0);
  await calculate.click();
  await page.getByText("Pricing unavailable").waitFor();
  await calculate.click();
  await page.getByText("Pricing unavailable").waitFor();
  assert.equal(await page.getByText("Private diagnostic").count(), 0);
  await calculate.click();
  await page.getByText("Draft customer price $155.00").waitFor();
  const apply = page.getByRole("button", { name: "Apply current approved price" });
  const publish = page.getByRole("button", { name: "Publish Final Estimate", exact: true });
  const total = page.getByLabel("Final Total *", { exact: true });
  for (const text of ["No approved price.", "Approved pricing is stale.", "Pricing requires owner or admin review.",
    "Approved pricing is unavailable.", "Pricing policy has not cleared publication review.", "Approved total $155.00 applied"]) {
    await apply.click();
    await page.getByText(text).waitFor();
  }
  assert.equal(calls, 4);
  assert.equal(await total.inputValue(), "155");
  assert.equal(await page.getByRole("option", { name: "Authorize manual quote" }).count(), 0);
  await page.getByLabel("Length (ft)").fill("10");
  for (const control of [apply, calculate, publish]) assert.equal(await control.isDisabled(), true);
  failSave = true;
  await page.getByRole("button", { name: "Save measurements" }).click();
  await page.getByText("Fixture measurement save failed").waitFor();
  assert.equal(await calculate.isDisabled(), true);
  assert.equal(await page.getByLabel("Length (ft)").inputValue(), "10");
  await page.getByRole("button", { name: "Discard measurement changes" }).click();
  assert.equal(await page.getByLabel("Length (ft)").inputValue(), "9");
  await publish.click();
  await page.getByRole("button", { name: "Confirm Publish" }).click();
  await page.getByText("Version 1 published").waitFor();
  assert.equal(publications[0].pricing_source, "calculation");
  assert.equal(Number(publications[0].total_amount), 155);
  assert.equal(Object.hasOwn(publications[0], "calculation_id"), false);
  failSave = false;
  await page.getByLabel("Length (ft)").fill("11");
  await page.getByRole("button", { name: "Save measurements" }).click();
  await page.getByText("Measurements saved").waitFor();
  assert.equal(await total.inputValue(), "");
  assert.equal(await page.getByLabel("Pricing source").inputValue(), "");

  await page.goto("https://site.invalid/admin");
  await page.getByLabel("Override amount").fill("175");
  await page.getByLabel("Override reason").fill("Synthetic scope");
  await calculate.click();
  const reason = page.getByLabel("Approval reason for warnings");
  await reason.fill("Do not reuse");
  await calculate.click();
  await page.getByText(/Version 2.*fallback/).waitFor();
  assert.equal(await reason.inputValue(), "");
  const approve = page.getByRole("button", { name: "Approve this version" });
  await page.getByLabel("Length (ft)").fill("12");
  assert.equal(await approve.isDisabled(), true);
  await page.getByRole("button", { name: "Discard measurement changes" }).click();
  await reason.fill("Reviewed synthetic scope");
  await approve.click();
  await page.getByText("Customer summary must equal").waitFor();
  assert.equal(approvalRequests.length, 0);
  await page.getByLabel("Summary amount 1").fill("175");
  await approve.click();
  await page.getByRole("button", { name: "Use approved total in quote" }).click();
  assert.equal(approvalRequests[0].p_reason, "Reviewed synthetic scope");
  assert.equal(Number(approvalRequests[0].p_customer_summary[0].amount), 175);
  await publish.click();
  await page.getByRole("button", { name: "Confirm Publish" }).click();
  await page.getByText("Version 2 published").waitFor();
  assert.equal(publications[1].calculation_id, "internal-2");
  await page.getByLabel("Pricing source").selectOption("manual");
  await publish.click();
  await page.getByText("record owner or admin authorization").waitFor();
  await page.getByLabel("Manual authorization reason").fill("Written synthetic authorization");
  await publish.click();
  await page.getByRole("button", { name: "Confirm Publish" }).click();
  await page.getByText("Version 3 published").waitFor();
  assert.equal(publications[2].manual_reason, "Written synthetic authorization");
});
