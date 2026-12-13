// Disposable PostgreSQL only. Never use a configured project, service or connection URL.
import { execFile, execFileSync } from "node:child_process";
import { randomBytes } from "node:crypto";
import { mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync, appendFileSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { promisify } from "node:util";
import assert from "node:assert/strict";

const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !/^PG/i.test(k)));
const bin = execFileSync("pg_config", ["--bindir"], { env, encoding: "utf8" }).trim();
const exe = name => join(bin, name + (process.platform === "win32" ? ".exe" : ""));
const socket = createServer();
await new Promise((resolve, reject) => socket.once("error", reject).listen(0, "127.0.0.1", resolve));
const port = socket.address().port;
await new Promise(resolve => socket.close(resolve));
const dir = mkdtempSync(join(tmpdir(), "intake-pg-"));
const data = join(dir, "data");
const password = join(dir, "password");
const opts = { env, encoding: "utf8", timeout: 60000 };
const run = (name, args, input) => execFileSync(exe(name), args, { ...opts, input, stdio: name === "pg_ctl" ? "ignore" : "pipe" });
const connection = ["-h", "127.0.0.1", "-p", String(port), "-U", "postgres", "-w"];
const psqlFlags = ["-XqAt", "-v", "ON_ERROR_STOP=1", ...connection];
const flags = [...psqlFlags, "-d", "postgres"];
const sql = query => run("psql", flags, query).trim();
const file = (path, ...sessionArgs) => run("psql", [...flags, ...sessionArgs, "-f", path]);
const asyncSql = (query, database = "postgres") =>
  promisify(execFile)(exe("psql"), [...psqlFlags, "-d", database, "-c", query], opts)
  .then(result => result.stdout.trim());
const bootstrap = `
create schema auth;
create schema extensions;
create extension pgcrypto with schema extensions;
create table auth.users(id uuid primary key, email text, raw_user_meta_data jsonb);
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
grant usage on schema auth,public to authenticated,anon;
alter default privileges in schema public grant all on tables to authenticated,anon;
alter default privileges in schema public grant all on functions to authenticated,anon;
`;
const migrationPaths = max => readdirSync("supabase-sql").sort()
  .filter(name => /^\d{3}_.*\.sql$/.test(name) && Number(name.slice(0, 3)) <= max && !/^(009_|010_|011_enable)/.test(name))
  .map(name => join("supabase-sql", name));

let started = false;
try {
  writeFileSync(password, randomBytes(32).toString("hex") + "\n", { mode: 0o600 });
  run("initdb", ["-D", data, "-A", "scram-sha-256", "--pwfile=" + password,
    "-U", "postgres", "--no-locale", "-E", "UTF8"]);
  appendFileSync(join(data, "postgresql.conf"),
    "\nlisten_addresses='127.0.0.1'\nunix_socket_directories=''\nport=" + port + "\n");
  run("pg_ctl", ["-D", data, "-l", join(dir, "server.log"), "-w", "start"]);
  started = true;
  env.PGPASSFILE = join(dir, "pgpass");
  env.PGCLIENTENCODING = "UTF8";
  env.PGOPTIONS = "-c client_min_messages=warning -c plpgsql.check_asserts=on";
  writeFileSync(env.PGPASSFILE, "127.0.0.1:" + port + ":*:postgres:" +
    readFileSync(password, "utf8"), { mode: 0o600 });
  console.log("Disposable PostgreSQL", sql("show server_version"), "default timezone:", sql("show TimeZone"));
  sql("create role authenticated; create role anon;" + bootstrap);
  for (const path of migrationPaths(33)) file(path);
  file("supabase-sql/034_customer_intake.sql");
  file("tests/security.sql");
  console.log("Security assertions passed");
  file("tests/intake.sql");
  console.log("Intake assertions passed");
  file("supabase-sql/035_estimator_publication.sql");
  if (process.argv.includes("--operations")) {
    const audit = readFileSync("supabase-sql/read_only_operations_audit.sql", "utf8");
    const legacyCustomer = "md5('legacy-ops-customer')::uuid";
    const legacyJob = "md5('legacy-ops-job')::uuid";
    sql(`
      insert into customers(id, first_name, customer_type) values (${legacyCustomer}, 'Legacy Fixture', 'residential');
      insert into jobs(id, customer_id, job_name, job_type) values (${legacyJob}, ${legacyCustomer}, 'Legacy Fixture', 'driveway');
      insert into schedule_events (job_id, scheduled_date, status) values (${legacyJob}, '2027-01-04', 'completed');
    `);
    const findings = sql(`begin;
      insert into schedule_events(job_id, scheduled_date, builder_step) values (${legacyJob}, '2027-01-04', 'residential_job');
      ${audit}
      rollback;`);
    assert.match(findings, /duplicate residential schedule/);
    assert.match(findings, /residential job status mismatch/);
    file("supabase-sql/036_operations_schedule_integrity.sql");
    assert.equal(sql(`select status || ':' || (completed_at is null) from jobs where id=${legacyJob}`), "completed:true");
    if (process.argv.includes("--finance")) {
      assert.match(sql(readFileSync("supabase-sql/read_only_finance_audit.sql", "utf8")), /completed job missing completion timestamp/);
      console.log("Finance audit flagged the missing completion timestamp without backfilling a date");
    }
    assert.equal(sql(audit), "");
    sql(`delete from jobs where id=${legacyJob}; delete from customers where id=${legacyCustomer};`);
    console.log("Legacy duplicate and mismatch detected; clean legacy job backfilled");
    file("supabase-sql/read_only_operations_audit.sql");
    console.log("Operations audit executed");
  }
  if (process.argv.includes("--finance")) {
    file("supabase-sql/037_finance_integrity.sql");
  }
  if (process.argv.includes("--finance") || process.argv.includes("--asphalt")) {
    file("supabase-sql/038_asphalt_inquiries.sql");
    verifyHardeningUpgrade();
    if (process.argv.includes("--asphalt")) await verifyDatabaseRecovery();
    file("supabase-sql/041_completed_work_history.sql");
    console.log("Cumulative application fixture schema is at 041");
  }
  if (process.argv.includes("--finance")) {
    file("tests/finance.sql");
    file("supabase-sql/read_only_finance_audit.sql");
    console.log("Finance assertions passed on the final schema through migration 041");
    if (process.argv.includes("--operations")) {
      file("tests/operations.sql");
      console.log("Operations assertions passed again on the final schema");
    }
  }
  if (process.argv.includes("--asphalt")) {
    file("tests/asphalt.sql");
    console.log("Asphalt activation, authorized retries and estimate-to-job workflow passed on the final schema");
  }
  file("tests/intake.sql");
  console.log("Intake assertions passed on the final test schema");
  for (const timezone of ["UTC", "America/New_York"]) {
    file("tests/estimator.sql", "-c", `set time zone '${timezone}'`);
    console.log(`Estimator assertions passed in ${timezone} (four controlled boundary cases, stale pricing, and issued quote validity)`);
  }
  await concurrency();
  await acceptanceConcurrency();
  if (process.argv.includes("--finance")) await financeConcurrency();
  if (process.argv.includes("--asphalt")) {
    const id = sql(`insert into estimates(customer_id,job_type)
      select id,'asphalt' from customers limit 1 returning id`);
    await acceptanceConcurrency(id);
  }
} finally {
  if (started) run("pg_ctl", ["-D", data, "-m", "fast", "-w", "stop"]);
  rmSync(dir, { recursive: true, force: true, maxRetries: 3 });
}

async function verifyDatabaseRecovery() {
  const upgrade = "rh03_upgrade";
  const restored = "rh03_restored";
  const migration = "supabase-sql/041_completed_work_history.sql";
  const db = (name, ...args) => run("psql", [...psqlFlags, "-d", name, ...args]).trim();
  db("template1", "-c", "create database rh03_clean template template0");
  const migrations = migrationPaths(41);
  db("rh03_clean", "-c", bootstrap, ...migrations.flatMap(path => ["-f", path]));
  assert.equal(db("rh03_clean", "-c", `
    select not public_asphalt_intake_available()
      and not exists(select from public.estimates)
      and not exists(select from public.expenses)
      and exists(select from pg_trigger where tgname='a_schedule_guard_completed_history');`), "t");
  console.log("Fresh database installed", migrations.length, "numbered schema migrations through 041");

  db("template1", "-c", "create database rh03_upgrade template postgres");
  db(upgrade, "-f", "tests/database-recovery-seed.sql");

  const baseline = db(upgrade, "-f", "tests/database-baseline.sql");
  for (const finding of [
    "duplicate residential schedule", "completed job missing completion timestamp",
    "unlinked noncancelled invoice needs billing review", "accepted estimate without accepted publication",
    "estimate-linked job differs from accepted estimate",
  ]) assert.ok(baseline.includes(finding), finding);
  // The accepted-estimate audit prints a bare row, unlike the labeled audits.
  assert.match(baseline, /^[a-f0-9-]{36}\|[a-f0-9-]{36}\|accepted\|estimate_accepted\|/m);
  console.log("040 reproduced completed event loss, cleared completion and premature acceptance/PO writes");
  console.log("Operations, finance, accepted-estimate and release-history audits detected seeded findings");

  const tables = ["customers", "estimates", "jobs", "schedule_events", "estimate_publications",
    "invoices", "invoice_line_items", "payments", "expenses", "estimate_internal.publication_pricing_audit",
    "estimate_internal.intake_requests", "estimate_internal.intake_files"];
  const snapshot = name => tables.map(table => db(name, "-c", `
    select count(*) || ':' || encode(sha256(convert_to(
      coalesce(string_agg(entry::text, E'\\n' order by entry::text),''), 'UTF8')), 'hex')
    from (select to_jsonb(row_data) as entry from ${table} row_data) entries;`));
  const before = snapshot(upgrade);
  db(upgrade, "-f", migration);
  assert.deepEqual(snapshot(upgrade), before);
  db(upgrade, "-f", "tests/database-recovery-check.sql");
  console.log("Populated 040-to-041 upgrade preserved row counts and contents across", tables.length, "tables");

  const office = db(upgrade, "-c", "select md5('recovery-office')::uuid");
  const schedule = job => `
    begin; set local role authenticated;
    set local "request.jwt.claim.sub" = '${office}';
    insert into schedule_events (job_id, crew_id, scheduled_date, start_time, end_time, builder_step)
      values (md5('${job}')::uuid, md5('recovery-crew')::uuid, '2027-01-11', '08:00', '11:00', 'residential_job');
    select pg_sleep(0.2); commit;`;
  await Promise.all(["recovery-race-job-a", "recovery-race-job-b"].map(job => asyncSql(schedule(job), upgrade)));
  assert.equal(db(upgrade, "-c", `select count(*) from schedule_events s join jobs j on j.id=s.job_id
    where s.crew_id=md5('recovery-crew')::uuid and s.scheduled_date='2027-01-11'
      and s.start_time='08:00' and s.end_time='11:00' and j.status='scheduled'`), "2");
  console.log("Two concurrent overlapping assignments to the same crew committed; O08 remains blocked on policy");

  const backup = join(dir, "rh03-synthetic.dump");
  run("pg_dump", [...connection, "-d", upgrade, "-Fc", "-f", backup]);
  db("template1", "-c", "create database rh03_restored template template0");
  run("pg_restore", [...connection, "-d", restored, "--exit-on-error", "--single-transaction", backup]);
  const snapshotCounts = snapshot(restored);
  assert.deepEqual(snapshotCounts, snapshot(upgrade));
  db(restored, "-f", "tests/database-recovery-check.sql");
  console.log("Custom-format dump and isolated restore passed (" + statSync(backup).size + " bytes)");
  console.log("Restored counts:", tables.map((table, index) =>
    table + "=" + snapshotCounts[index].split(":")[0]).join(", "));
  console.log("Restored attachment bytes, accepted quote/PO, WO, completion, finance and role checks passed");
}

function verifyHardeningUpgrade() {
  sql(`
    insert into customers (id, first_name) values (md5('rh02-customer')::uuid, 'Synthetic Upgrade');
    insert into estimates (id, customer_id, job_type)
      values (md5('rh02-estimate')::uuid, md5('rh02-customer')::uuid, 'asphalt');
    insert into jobs (id, customer_id, job_name, job_type)
      values (md5('rh02-job')::uuid, md5('rh02-customer')::uuid, 'Synthetic Upgrade', 'asphalt');
    insert into expenses (id, job_id, expense_date, category, description, amount, created_at)
      values (md5('rh02-expense')::uuid, md5('rh02-job')::uuid, '2026-07-10', 'material',
        'Synthetic historical expense', 13.75, '2026-07-10 12:00:00+00');
  `);
  const before = sql(`select to_jsonb(e) from expenses e where id=md5('rh02-expense')::uuid`);
  file("supabase-sql/039_public_asphalt_activation.sql");
  file("supabase-sql/040_expense_integrity.sql");
  assert.equal(sql(`select to_jsonb(e) - array['request_id','recorded_by'] from expenses e
    where id=md5('rh02-expense')::uuid`), before);
  assert.equal(sql(`select request_id is null and recorded_by is null from expenses where id=md5('rh02-expense')::uuid`), "t");
  assert.equal(sql(`select job_type from estimates where id=md5('rh02-estimate')::uuid`), "asphalt");
  assert.equal(sql(`select job_type from jobs where id=md5('rh02-job')::uuid`), "asphalt");
  assert.equal(sql("select public_asphalt_intake_available()"), "f");
  // Remove the synthetic upgrade rows before fixtures that require empty tables.
  sql(`truncate public.expenses;
    delete from public.jobs where id=md5('rh02-job')::uuid;
    delete from public.estimates where id=md5('rh02-estimate')::uuid;
    delete from public.customers where id=md5('rh02-customer')::uuid;`);
  console.log("038-to-040 upgrade preserved legacy expense values, job linkage, and asphalt records");
}

async function concurrency() {
  const body = `'{"name":"Concurrent","job_type":"driveway","phone":"4045550101"}'::jsonb`;
  const modern = "submit_estimate_intake(" + body + ",md5('test')::uuid)";
  const legacy = "submit_public_estimate(" + body + ` || '{"notes":"legacy"}')`;
  for (const call of [modern, legacy]) {
    const ids = await Promise.all(Array.from({ length: 4 }, () =>
      asyncSql("begin; set local role anon; select " + call + "; select pg_sleep(0.25); commit;")));
    assert.match(ids[0], /^[0-9a-f-]{36}$/);
    assert.equal(new Set(ids).size, 1);
  }
  assert.equal(sql("select count(*) from estimates"), "2");
  assert.equal(sql("select count(*) from customers"), "1");
  console.log("Four sessions per RPC returned one ID each and reused one customer");
  sql(`set role anon; select submit_public_estimate(` + body + ` ||
    jsonb_build_object('notes', i)) from generate_series(1,57) i;`);
  const results = await Promise.allSettled([
    asyncSql("set role anon; select submit_estimate_intake(" + body + ` || '{"notes":"A"}',gen_random_uuid())`),
    asyncSql("set role anon; select submit_public_estimate(" + body + ` || '{"notes":"B"}')`),
  ]);
  assert.equal(results.filter(r => r.status === "fulfilled").length, 1);
  assert.match(results.find(r => r.status === "rejected").reason.stderr, /Too many requests/);
  assert.equal(sql("select count(*) from estimates"), "60");
  console.log("Mixed RPC race at 59 admitted one and rejected one");
}

async function acceptanceConcurrency(asphaltEstimateId) {
  const estimateId = asphaltEstimateId || sql("select id from estimates limit 1");
  // The synthetic fixture uses an app role claim, just as tests/estimator.sql does.
  const token = sql(String.raw`
    insert into auth.users(id,email) values(md5('race-admin')::uuid,'race@example.invalid') on conflict do nothing;
    update profiles set role='admin' where id=md5('race-admin')::uuid;
    begin;
    set local role authenticated;
    select set_config('request.jwt.claim.sub',md5('race-admin'),true) as jwt \gset
    select publish_final_estimate('` + estimateId + `',
      '{"pricing_source":"manual","manual_reason":"Synthetic concurrency","customer_name":"Fixture",
        "scope_description":"Synthetic scope","total_amount":200,"payment_terms":"On completion"}')->>'access_token';
    commit;
  `);
  assert.match(token, /^[0-9a-f]{64}$/);
  const request = `begin; set local role anon;
    select submit_final_estimate_decision('` + token + `',
      '{"decision":"accepted","decision_name":"Fixture","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}');
    select pg_sleep(0.25); commit;`;
  const results = await Promise.all(Array.from({ length: 4 }, () => asyncSql(request)));
  const decisions = results.map(result => JSON.parse(result));
  for (const decision of decisions) {
    assert.equal(decision.status, "accepted");
    assert.ok(decision.job_id);
    assert.equal(decision.job_id, decisions[0].job_id);
  }
  assert.equal(decisions.filter(decision => !decision.already_recorded).length, 1);
  if (asphaltEstimateId) {
    assert.equal(sql("select count(*) || ':' || count(distinct purchase_order_number) || ':' || min(job_type) from jobs where estimate_id='" +
      asphaltEstimateId + "'"), "1:1:asphalt");
  } else {
    assert.equal(sql("select count(*) || ':' || count(distinct purchase_order_number) from jobs"), "1:1");
  }
  console.log(`Four concurrent ${asphaltEstimateId ? "asphalt" : "final"} acceptances produced one linked job and one PO`);
}

async function financeConcurrency() {
  const prefix = "begin; set local role authenticated; set local \"request.jwt.claim.sub\" = '" +
    sql("select md5('race-admin')::uuid") + "';";
  const originalJob = sql("select id from jobs");
  const prepare = prefix + " select count(*) from prepare_quote_invoice_drafts('" + originalJob +
    "'); select pg_sleep(0.2); commit;";
  assert.deepEqual(await Promise.all([asyncSql(prepare), asyncSql(prepare)]), ["1", "1"]);
  assert.equal(sql("select count(*) from invoices where quote_publication_id is not null"), "1");

  sql(`insert into invoices(id, customer_id, invoice_number, status, subtotal, total_amount)
    select md5('race-bill')::uuid, customer_id, 'Fixture concurrency', 'sent', 100, 100 from jobs limit 1;`);
  const request = (key, amount) => prefix + `
    select record_invoice_receipt(md5('race-bill')::uuid, md5('${key}')::uuid,
      current_date - 1, ${amount}, 'check', '${key}', null);
    select pg_sleep(0.2); commit;`;
  const receipts = await Promise.all([asyncSql(request("retry", 25)), asyncSql(request("retry", 25))]);
  assert.equal(receipts[0], receipts[1]);
  const attempts = await Promise.allSettled([asyncSql(request("left", 70)), asyncSql(request("right", 70))]);
  assert.equal(attempts.filter(result => result.status === "fulfilled").length, 1);
  assert.match(attempts.find(result => result.status === "rejected").reason.stderr, /exceeds the remaining/);
  assert.equal(sql("select count(*) || ':' || sum(amount) from payments"), "2:95.00");
  assert.equal(sql("select status || ':' || balance_due from invoice_payment_summary where invoice_id=md5('race-bill')::uuid"), "partial:5.00");
  console.log("Concurrent draft preparation, receipt replay and overpayment race passed");

  const expense = (key, amount) => prefix + `
    select record_business_expense(jsonb_build_object('request_id',md5('${key}')::uuid,
      'expense_date',finance_business_date(),'category','material','description','Synthetic expense',
      'job_id','${originalJob}'::uuid,'amount',${amount}));
    select pg_sleep(0.2); commit;`;
  const [first, retry] = await Promise.all([
    asyncSql(expense("expense-retry", 11.25)), asyncSql(expense("expense-retry", 11.25)),
  ]);
  assert.match(first, /^[0-9a-f-]{36}$/);
  assert.equal(first, retry);
  assert.equal(await asyncSql(expense("expense-retry", 11.25)), first);
  await assert.rejects(asyncSql(expense("expense-retry", 11.26)), error =>
    /already used with different details/.test(error.stderr));
  assert.notEqual(await asyncSql(expense("separate-equal-expense", 11.25)), first);
  assert.equal(sql("select count(*) || ':' || sum(amount) from expenses"), "2:22.50");
  assert.equal(await asyncSql(prefix + `
    select total_revenue || ':' || total_expenses || ':' || net_profit from finance_dashboard_summary;
    commit;`), "95.00:22.50:72.50");
  console.log("Concurrent expense replay, changed-request rejection, equal legitimate expenses and reconciliation passed");
}
