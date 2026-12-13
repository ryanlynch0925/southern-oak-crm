# Build and release runbook

The existing target is a GitHub Pages project site under `/southern-oak-crm/`. A dedicated domain normally serves this app at `/`. Confirm the actual mount with the host. A host change requires a new build. Never publish the checkout, test output, environment files, database dumps or planning documents.

## Local verification

Use Node 22.22.0, npm 10 and installed Google Chrome (the Playwright driver uses the Chrome channel). Install PostgreSQL server tools with pgcrypto and pg_config on PATH. Run verification as a non-root user. The intake SQL runner starts its own temporary loopback cluster and ignores external PostgreSQL settings. Start from the reviewed lockfile. Use only synthetic fixtures for verification. In a disposable shell, run the following commands (PowerShell).

```powershell
npm ci
$env:APP_BASE_PATH = '/southern-oak-crm/'
$env:VITE_SUPABASE_URL = 'http://127.0.0.1:54321'
$env:VITE_SUPABASE_PUBLISHABLE_KEY = 'sb_publishable_synthetic_build_only_000000'
npm run verify
```

This dummy pair is for compilation only. The route tests intercept browser requests and use synthetic responses. For interactive development, copy `.env.example` to ignored `.env.local` and replace the placeholders with an isolated test project. Clear shell overrides first. Use `npm run dev` locally. The verifier runs `npm test` (including intake browser tests), `npm run test:intake:sql`, `npm run build`, `npm run test:routes` and `npm run typecheck` in order. Any failure blocks release. Run individual commands for diagnosis. Never suppress compiler diagnostics to obtain a release build.

## Environment contract

The ordinary build is non-indexed. Managed staging and release builds require explicit process settings and ignore developer env files. Use a fresh shell or a protected host environment. Set the following values through the host, never in tracked files.

| Setting | Value |
| --- | --- |
| `APP_BASE_PATH` | Exact mount with leading and trailing slashes, or `/` |
| `STAGING_SUPABASE_URL` | `https://<staging-ref>.supabase.co` |
| `PRODUCTION_SUPABASE_URL` | `https://<production-ref>.supabase.co` |
| `VITE_SUPABASE_URL` | Exact corresponding HTTPS origin, no trailing slash |
| `VITE_SUPABASE_PUBLISHABLE_KEY` | Corresponding project’s `sb_publishable_...` client key |

Leave `NODE_ENV` unset or use `production` for hosted builds. The two origins must differ. The validator checks format and target selection. Confirm project identity and key pairing against the dashboard and an authenticated test. A publishable key is visible in browser code. Never use a secret key, service-role token or legacy JWT. Only the two listed `VITE_` settings are accepted. See [Vite environment settings](https://vite.dev/guide/env-and-mode) and [Supabase keys](https://supabase.com/docs/guides/api/api-keys).

## Isolated staging

1. Provision a separate HTTPS site behind an identity check. Protect the default host, preview aliases, assets and review pages. Require an unauthenticated denial. No public staging uploads through the production Pages workflow.
2. Use a separate Supabase project, synthetic records and designated test accounts. Set Auth Site URL and exact redirect allowlist to the staging origin and base. Disable real delivery, webhooks and payments. Use a mail sink, sandbox endpoints and test-only provider keys. Never copy production records or sessions.
3. Configure the settings above with the staging URL and staging key only. Run `npm ci`, `npm run verify`, then `npm run build:staging` after the checks pass. For an isolated diagnostic build, run the staging build separately and keep the output local. Preview with `npm run preview -- --mode staging --host 127.0.0.1`. A preview is not hosting authorization.
4. After authorization, serve only the resulting `dist/` with directory indexes and the supplied `404.html` as the custom error page. Use short caching for HTML, immutable caching only for hashed assets, and no caching of authenticated responses. Enforce a staging-wide noindex header where available. Noindex alone provides no access control.
5. Test the homepage, logo, fonts, favicon, public forms in sandbox mode, admin login, and direct role-specific API permissions. Run review and reload tests below through the actual proxy. Record the exact commit, build hash, database revision and redacted outcomes privately.

### Customer review links

The URL ends in `estimate/review/#<token>` under the configured base. Preserve the fragment across redirects, access challenges and email clients. The static review document and fallback have noindex metadata. The browser sends the token in the existing RPC request body. Exclude review pages from analytics, session replay, link tracking, referrer capture, request-body logging and caches. Treat copied links and browser history as confidential. Never paste links into logs or issue reports.

Old path links first reach the host with the token in the path. The [custom 404 page](https://docs.github.com/en/pages/getting-started-with-github-pages/creating-a-custom-404-page-for-your-github-pages-site) redirects recognized legacy links to the static fragment route. This cannot erase the initial request. Require path redaction at the host for outstanding links or approve a replacement-link plan before cutover. Do not use a blanket redirect that drops fragments. See [URI fragments](https://developer.mozilla.org/en-US/docs/Web/URI/Reference/Fragment).

Check new and previously issued synthetic links in a fresh browser and on refresh. Check valid, malformed, invalid, expired, revoked and already-decided cases, retries, and one synthetic decision. Verify no customer data or raw server messages on failure. Inspect only sanitized network and logging evidence. Confirm that the page renders with no third-party instrumentation.

## Production controls

Before integrating this workflow, disable or otherwise block the old main-push deployment and cancel any pending releases. Protect main and workflow changes with reviewed pull requests, required verification and restricted bypass. Use GitHub Actions as the Pages source. Disable other publishing integrations. Only the reviewed main SHA may ship.

- Configure repository variables `APP_BASE_PATH`, `STAGING_SUPABASE_URL` and `PRODUCTION_SUPABASE_URL`. Restrict who may administer these and `APPROVED_RELEASE_SHA`. Leave the approval variable empty between releases.
- Precreate both `production-build` and `github-pages` [protected environments](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments). Restrict both to main, require the release authority as reviewer, prevent self-review and disable bypass. Have a separate operator request the run. Store only the production client key as `SUPABASE_PUBLISHABLE_KEY` in production-build. If these controls are unavailable, leave deployment disabled.
- After independent staging acceptance, restore rehearsal and explicit release authorization, set `APPROVED_RELEASE_SHA` to the reviewed full main SHA. Manually dispatch the workflow on main with that exact `release_sha`. Confirm the SHA and approvals at both gates. The checked build uses `npm run build:production`. Only the deploy job receives Pages write and OIDC permissions. See [Pages workflows](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages).
- Clear approval after success or cancellation. Cancel stale runs explicitly. Record checksums and retain an access-controlled copy of the last compatible build. Smoke-test HTTPS, static assets, Auth and review navigation after release. Stop on unexpected data access or mismatched environments.

## Database compatibility and recovery

Inventory the exact candidate with `git ls-tree -r --name-only <sha> -- supabase-sql`. Compare approved file hashes with the migration ledger. For a clean isolated database with Supabase prerequisites, apply schema migrations 001–008, 011_crew_write_access, 012, 013, then 015–033 in numeric order. There is no 014. Exclude 009 demo seed, 010 test queries, 011 notes and the unnumbered diagnostic. Existing installations receive only reviewed missing migrations. Never replay historical files blindly. Apply 033 before the clients that depend on its role contract. Review later migrations separately.

Use matching PostgreSQL client versions and protected connection profiles. For an authorized read-only comparison, export `pg_dump --schema-only --schema=public --schema=estimate_internal --file=<private-path> <connection-profile>` from the candidate reference and target. Compare definitions, functions, owners, search paths, policies, grants, extensions and triggers, including Auth triggers outside those schemas. Ignore only generated headers and random dump delimiters. Review platform-managed differences and stop on unexplained drift. Keep dumps private.

Confirm the provider's [backup coverage](https://supabase.com/docs/guides/platform/backups), recovery point and retention. Include storage objects and external configuration separately. Rehearse restoration into a fresh isolated target before release. For a disposable local PostgreSQL fixture, use `pg_dump -Fc -f <private-dump> <fixture-db>` and `pg_restore --single-transaction --exit-on-error -d <empty-local-db> <private-dump>` with the matching roles. Check schema diff, data counts, accepted records, access controls and app compatibility. Never run fixture SQL against customer data.

For an app failure, freeze releases and restore the last reviewed compatible artifact through an authorized host rollback or a newly reviewed main revert. Verify the original base, environment, asset hashes, old and new links, and API contract. A pre-fragment client cannot serve new links without a compatibility fix. Keep the database intact. For a database incident, pause writes, preserve new transactions, prefer a reviewed forward fix and rehearse recovery in isolation. Restoring an earlier snapshot can lose later writes. Reconcile them before any separately authorized cutover. Never undo security controls as a routine app rollback.

## Domain and TLS

Obtain client confirmation of the canonical domain, registrar, DNS administrator and release window. Inventory existing records, TTLs and mail records. Obtain approval before any verification or DNS write. For Pages, follow [domain verification](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/verifying-your-custom-domain-for-github-pages) and [custom-domain setup](https://docs.github.com/en/pages/configuring-a-custom-domain-for-your-github-pages-site/managing-a-custom-domain-for-your-github-pages-site). Verify ownership first, configure the approved domain at the host, then use its current apex or subdomain records. Avoid wildcard mappings. Preserve the old zone for rollback. Confirm certificate issuance, enforce HTTPS, update the base and exact Auth redirects, and retest canonical and legacy links. Leave DNS unchanged without release authorization.
