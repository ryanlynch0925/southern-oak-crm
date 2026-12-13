import assert from "node:assert/strict";
import { test } from "node:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { deploymentConfig, finishSite } from "../scripts/deployment.mjs";

const stage = "https://stage-fixture.supabase.co";
const prod = "https://release-fixture.supabase.co";
const env = {
  VITE_SUPABASE_URL: stage,
  VITE_SUPABASE_PUBLISHABLE_KEY: "sb_publishable_synthetic_build_only_000000",
  APP_BASE_PATH: "/southern-oak-crm/",
  STAGING_SUPABASE_URL: stage,
  PRODUCTION_SUPABASE_URL: prod,
};

test("hosted builds reject missing, mismatched and ambiguous settings", () => {
  assert.equal(deploymentConfig("staging", env).indexable, false);
  assert.equal(deploymentConfig("release", { ...env, VITE_SUPABASE_URL: prod, APP_BASE_PATH: "/" }).indexable, true);
  for (const name of Object.keys(env)) {
    assert.throws(() => deploymentConfig("staging", { ...env, [name]: undefined }));
  }
  assert.throws(() => deploymentConfig("release", env));
  for (const override of [
    { VITE_SUPABASE_URL: prod }, { PRODUCTION_SUPABASE_URL: stage },
    { VITE_SUPABASE_URL: "https://user:pass@example.invalid/" },
    { APP_BASE_PATH: "//example.invalid/" }, { APP_BASE_PATH: "/../" },
    { NODE_ENV: "development" }, { VITE_PRIVATE_VALUE: "fixture" },
  ]) assert.throws(() => deploymentConfig("staging", { ...env, ...override }));
});

test("invalid keys fail without reflecting their value", () => {
  for (const value of ["sb_secret_fixture", "eyJ.fake.jwt", "sb_publishable_short"]) {
    assert.throws(() => deploymentConfig("development", { ...env, VITE_SUPABASE_PUBLISHABLE_KEY: value }),
      error => error.message.includes("VITE_SUPABASE_PUBLISHABLE_KEY") && !error.message.includes(value));
  }
});

test("artifact guard blocks private files and privileged material", () => {
  const dir = mkdtempSync(join(tmpdir(), "site-guard-"));
  try {
    writeFileSync(join(dir, "index.html"), "<head>sb_secret_fixture</head>");
    assert.throws(() => finishSite(dir, "/"), /private material/);
    writeFileSync(join(dir, "index.html"), "<head></head>");
    writeFileSync(join(dir, "notes.docx"), "private");
    assert.throws(() => finishSite(dir, "/"), /Unexpected deployment file/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test("verification stays deploy-free and both production jobs require the reviewed main SHA", () => {
  const verification = readFileSync(".github/workflows/verify.yml", "utf8");
  assert.match(verification, /^on:\n  pull_request:\n  push:\n  workflow_call:/m);
  assert.match(verification, /permissions:\n  contents: read/);
  assert.match(verification, /npm run verify/);
  assert.match(verification, /test "\$\(git rev-parse HEAD\)" = "\$GITHUB_SHA"/);
  assert.doesNotMatch(verification, /pages: write|id-token: write|actions\/(?:deploy-pages|upload-pages-artifact)|environment:|secrets\./);

  const workflow = readFileSync(".github/workflows/deploy.yml", "utf8");
  assert.match(workflow, /^on:\n  workflow_dispatch:/m);
  assert.doesNotMatch(workflow, /^  (?:push|pull_request|pull_request_target|workflow_run):/m);
  const [checks, release] = workflow.split("\n  production-build:");
  const [build, deploy] = release.split("\n  deploy:");
  assert.match(checks, /uses: \.\/\.github\/workflows\/verify\.yml/);
  assert.doesNotMatch(checks, /secrets: inherit/);
  assert.doesNotMatch(checks + build, /pages: write|id-token: write|actions\/deploy-pages/);
  assert.match(build, /needs: verify/);
  for (const job of [build, deploy]) {
    assert.match(job, /github.event_name == 'workflow_dispatch'/);
    assert.match(job, /github.ref == 'refs\/heads\/main'/);
    assert.match(job, /github.repository == 'ryanlynch0925\/southern-oak-crm'/);
    assert.match(job, /inputs.release_sha == github.sha/);
    assert.match(job, /vars.APPROVED_RELEASE_SHA == github.sha/);
  }
  assert.match(build, /environment: production-build/);
  assert.match(deploy, /needs: production-build/);
  assert.match(deploy, /git ls-remote --exit-code/);
  assert.match(deploy, /name: github-pages/);
});
