// No live env files, site or Supabase project. Serve an in-memory test bundle in a fresh browser.
import test from "node:test";
import assert from "node:assert/strict";
import { build } from "vite";
import { chromium } from "playwright-core";

const png = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAE0lEQVR4nGNkaGBgYGBgAhEMDAAGKgCE2O/yUgAAAABJRU5ErkJggg==";
const id = "11111111-1111-4111-8111-111111111111";
const api = "https://intake.invalid";
const entry = `
  import { createRoot } from "react-dom/client";
  import Contact from "/src/pages/ContactPage";
  import Estimate from "/src/features/estimates/EstimatePage";
  import { InquiryQueue, StaffPhotos } from "/src/features/intake/StaffIntake";
  const noop = () => {};
  const role = location.hash.slice(1);
  createRoot(document.body.appendChild(document.createElement("main"))).render(
    role === "contact" ? <Contact setPage={noop} /> :
    role === "estimate" ? <Estimate onSubmitTicket={noop} onUpdateTicket={noop} onReturnHome={noop} /> :
    <><InquiryQueue role={role} /><StaffPhotos role={role} estimateId="${id}" /></>
  );`;

test("isolated intake browser", { timeout: 60000 }, async t => {
  const bundle = await build({
    configFile: false, envDir: false, publicDir: false, logLevel: "error",
    define: {
      "import.meta.env.VITE_SUPABASE_URL": JSON.stringify(api),
      "import.meta.env.VITE_SUPABASE_PUBLISHABLE_KEY": JSON.stringify("sb_publishable_" + "x".repeat(30)),
    },
    plugins: [{ name: "fixture", resolveId: name => name === "fixture.tsx" ? name : null,
      load: name => name === "fixture.tsx" ? entry : null }],
    build: { write: false, rolldownOptions: { input: "fixture.tsx" } },
  });
  const browser = await chromium.launch({ channel: "chrome" });
  t.after(() => browser.close());
  const page = await browser.newPage({ serviceWorkers: "block" });
  page.setDefaultTimeout(4000);
  const calls = [];
  const requests = method => calls.filter(c => c.method === method).map(c => c.body);
  let followed = false;
  let holdUpload;
  await page.route("**/*", async route => {
    const request = route.request();
    const url = new URL(request.url());
    if (url.origin === "https://site.invalid") {
      if (url.pathname === "/bundle.js") return route.fulfill({ contentType: "text/javascript",
        body: bundle.output.find(o => o.isEntry).code });
      return route.fulfill({ contentType: "text/html", body: '<script type="module" src="/bundle.js"></script>' });
    }
    if (url.origin !== api) return route.abort();
    const method = url.pathname.split("/").pop();
    const body = request.postDataJSON();
    calls.push({ method, body });
    if (method === "save_estimate_photo" && holdUpload) await holdUpload;
    if ((method === "submit_contact_inquiry" || method === "submit_estimate_intake") && requests(method).length === 1
      || method === "save_estimate_photo" && requests(method).length === 2) {
      return route.fulfill({ status: 400, json: { message: "private diagnostic" } });
    }
    if (method === "mark_inquiry_followed_up") followed = true;
    const result = {
      public_asphalt_intake_available: false,
      submit_contact_inquiry: true, submit_estimate_intake: id, save_estimate_photo: true,
      remove_estimate_photo: true, save_intake_feedback: true, mark_inquiry_followed_up: true,
      contact_inquiries: followed ? [] : [{ id, name: "Person", phone: "4045550100", message: "Test inquiry", created_at: "2026-01-01" }],
      list_estimate_photos: [{ id, filename: "fixture.png", size_bytes: Buffer.from(png, "base64").length }],
      read_estimate_photo: png,
    };
    return method in result ? route.fulfill({ json: result[method] }) : route.abort();
  });
  const open = name => page.goto("https://site.invalid/" + name + "?run=" + calls.length + "#" + name);
  const click = name => page.getByRole("button", { name }).click();
  const visible = text => page.getByText(text).first().waitFor();

  await t.test("invalid input, double submit, retained data and idempotent retry", async () => {
    await open("contact");
    await click("Send Message");
    await visible("Enter your name");
    await page.getByLabel("Name").fill("Fixture");
    await page.getByLabel("Phone").fill("12");
    await click("Send Message");
    await visible("10-digit");
    await page.getByLabel("Phone").fill("4045550100");
    await page.locator("textarea").fill("x".repeat(2001));
    assert.equal((await page.locator("textarea").inputValue()).length, 2000);
    await page.locator("textarea").fill("Test message");
    assert.equal(calls.length, 0);
    await page.locator("form").evaluate(f => { f.requestSubmit(); f.requestSubmit(); });
    await visible("confirm your message");
    assert.equal(await page.locator("textarea").inputValue(), "Test message");
    assert.equal(requests("submit_contact_inquiry").length, 1);
    await click("Send Message");
    await visible("Your message is saved");
    const [a, b] = requests("submit_contact_inquiry");
    assert.ok(a.p_request_id);
    assert.deepEqual(a, b);
  });

  async function project() {
    await open("estimate");
    await page.getByText("Driveway", { exact: true }).click();
    await click("Next: Project Details");
    await page.getByPlaceholder("e.g. 20").fill("20");
    await page.getByPlaceholder("e.g. 12").fill("12");
    await click("Next: Photos");
  }
  async function calculate() {
    await click("Next: Your Info");
    await page.getByPlaceholder("First and last name").fill("Fixture");
    await page.getByPlaceholder("(555) 555-5555").fill("4045550100");
    await click("Calculate My Estimate");
  }

  await t.test("save before upload, partial failure, retry and removal", async () => {
    await project();
    const input = page.locator('input[type="file"]');
    const photo = { name: "a.png", mimeType: "image/png", buffer: Buffer.from(png, "base64") };
    await input.setInputFiles({ ...photo, name: "a.pdf" });
    await visible("Selection unchanged");
    await input.setInputFiles(photo);
    await click("Remove");
    await input.setInputFiles([photo, { ...photo, name: "b.png" }]);
    await calculate();
    await click("Yes, I'd like");
    await visible("confirm your request");
    assert.equal(requests("save_estimate_photo").length, 0);
    await click("Yes, I'd like");
    await visible("Upload unconfirmed");
    const [a, b] = requests("submit_estimate_intake");
    assert.deepEqual(a, b);
    assert.equal(a.payload.job_type, "driveway");
    assert.ok(!("attachments" in a.payload));
    await click("Retry pending photos");
    await visible("b.png — Saved");
    const uploads = requests("save_estimate_photo");
    assert.equal(uploads.length, 3);
    assert.deepEqual(uploads[1], uploads[2]);
    assert.equal(uploads[0].p_base64, png);
    assert.equal(uploads[0].p_token, a.p_token);
    assert.equal(uploads[0].p_estimate_id, id);
    await page.getByText("b.png — Saved").getByRole("button").click();
    await visible("b.png — Removed");
    assert.equal(requests("remove_estimate_photo")[0].p_request_id, uploads[1].p_request_id);
    await click("Continue");
    await visible("Estimate request submitted for review.");
  });

  await t.test("stop after current upload and continue with the estimate", async () => {
    await project();
    const photo = { name: "a.png", mimeType: "image/png", buffer: Buffer.from(png, "base64") };
    await page.locator('input[type="file"]').setInputFiles([photo, { ...photo, name: "skip.png" }]);
    await calculate();
    const before = requests("save_estimate_photo").length;
    let release;
    holdUpload = new Promise(resolve => { release = resolve; });
    try {
      const started = page.waitForRequest("**/rpc/save_estimate_photo");
      await click("Yes, I'd like");
      await started;
      await click("Stop after current photo");
    } finally {
      release();
      holdUpload = undefined;
    }
    await visible("a.png — Saved");
    await visible("skip.png — Waiting");
    await click("Continue without retrying");
    await visible("Estimate request submitted for review.");
    assert.equal(requests("save_estimate_photo").length, before + 1);
  });

  await t.test("negative decision persists optional feedback", async () => {
    await project();
    await calculate();
    await click("No, not at this time");
    await page.getByRole("radio").first().check();
    await page.getByPlaceholder("Additional feedback").fill("Later");
    await click("Submit Feedback");
    await visible("No email has been sent");
    assert.equal(requests("save_intake_feedback")[0].p_comment, "Later");
  });

  await t.test("field hidden, office queue, follow-up and private download", async () => {
    const before = calls.length;
    await open("field");
    await page.waitForLoadState("networkidle");
    assert.equal(calls.length, before);
    await open("office");
    await page.locator("summary").click();
    await visible("Test inquiry");
    await click("Mark followed up");
    await visible("No inquiries on this page");
    assert.equal(requests("mark_inquiry_followed_up")[0].p_id, id);
    const download = page.waitForEvent("download");
    await click("Download");
    assert.equal((await download).suggestedFilename(), "photo-" + id + ".png");
  });
});
