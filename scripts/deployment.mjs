import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";

const publicNames = ["VITE_SUPABASE_URL", "VITE_SUPABASE_PUBLISHABLE_KEY"];
const hosted = /^https:\/\/[a-z0-9-]+\.supabase\.co$/;
const robots = '<meta name="robots" content="noindex,nofollow,noarchive" />';

export function deploymentConfig(mode, env) {
  const { VITE_SUPABASE_URL: url, VITE_SUPABASE_PUBLISHABLE_KEY: key } = env;
  const managed = mode === "staging" || mode === "release";
  const base = env.APP_BASE_PATH ?? "/southern-oak-crm/";
  if (!/^\/(?:[a-zA-Z0-9_-]+\/)*$/.test(base)) {
    throw new Error("APP_BASE_PATH must be / or a slash-delimited path like /southern-oak-crm/.");
  }
  if (Object.keys(env).some(name => name.startsWith("VITE_") && !publicNames.includes(name))) {
    throw new Error("Remove unexpected VITE_ variables. Only the two public Supabase settings are allowed.");
  }
  if (!hosted.test(url) && (managed || !/^http:\/\/(localhost|127\.0\.0\.1):\d+$/.test(url))) {
    throw new Error("Set VITE_SUPABASE_URL to the HTTPS project origin without a trailing slash.");
  }
  if (!/^sb_publishable_[A-Za-z0-9_-]{20,}$/.test(key)) {
    throw new Error("Set VITE_SUPABASE_PUBLISHABLE_KEY to a Supabase publishable key. Never use a secret or JWT.");
  }
  if (managed) {
    if (env.NODE_ENV && env.NODE_ENV !== "production") {
      throw new Error("Hosted builds require NODE_ENV=production.");
    }
    const { STAGING_SUPABASE_URL: stage, PRODUCTION_SUPABASE_URL: prod } = env;
    if (!hosted.test(stage) || !hosted.test(prod) || stage === prod ||
        url !== (mode === "staging" ? stage : prod)) {
      throw new Error("Set distinct STAGING_SUPABASE_URL and PRODUCTION_SUPABASE_URL and match the target project.");
    }
    if (!env.APP_BASE_PATH) throw new Error("Set APP_BASE_PATH explicitly for this host.");
  }
  return { base, indexable: mode === "release" };
}

export function privateHtml(html) {
  return html.includes(robots) ? html : html.replace("<head>", "<head>\n    " + robots);
}

export function finishSite(dir, base) {
  const route = base + "estimate/review/";
  const review = join(dir, "estimate", "review");
  mkdirSync(review, { recursive: true });
  writeFileSync(join(review, "index.html"), privateHtml(readFileSync(join(dir, "index.html"), "utf8")));

  // Previously issued links reached the static host with the token in the path.
  // Keep ordinary misses as 404s and never copy the old query or path to a referrer.
  writeFileSync(join(dir, "404.html"), `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="referrer" content="no-referrer">
${robots}<title>Page not found</title></head><body>
<p>Page not found. <a href="${base}">Return home</a></p>
<script>
const route = ${JSON.stringify(route)};
if (location.pathname.startsWith(route)) {
  const token = location.pathname.slice(route.length);
  location.replace(route + "#" + (/^[0-9a-f]{64}$/.test(token) ? token : "invalid"));
}
</script></body></html>`);

  // Fail before upload on unexpected public files, symlinks or privileged key material.
  const allowed = /^(?:index\.html|404\.html|estimate\/review\/index\.html|branding\/(?:favicon|main_logo)\.png|assets\/[\w.-]+\.(?:js|css|woff2?|ttf)|\.gitkeep)$/;
  for (const entry of readdirSync(dir, { recursive: true, withFileTypes: true })) {
    if (entry.isDirectory()) continue;
    const file = join(entry.parentPath, entry.name);
    const name = file.slice(dir.length + 1).replaceAll("\\", "/");
    if (!entry.isFile() || !allowed.test(name)) throw new Error("Unexpected deployment file. Review dist before publishing.");
    const content = readFileSync(file, "latin1");
    // Also reject legacy Supabase JWTs, even if accidentally hard-coded.
    if (/eyJ[\w-]+\.eyJ[\w-]+\.[\w-]{16,}/.test(content) ||
        /sb_secret_|-----BEGIN [A-Z ]*PRIVATE KEY-----|Codex Prompts|10_DEFECT_REGISTER|WP-01 Technical Evidence/i.test(content)) {
      throw new Error("Blocked private material in deployment output.");
    }
  }
}
