-- Reproduce checkpoint behavior and seed audit findings, all rolled back.
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub',md5('recovery-admin'),true) as actor \gset
do $$
declare
  customer_key uuid := (select id from customers where customer_type='residential');
  estimate_key uuid;
  pending_key uuid;
  job_key uuid := (select job_id from schedule_events where id=md5('recovery-residential')::uuid);
begin
  delete from schedule_events where id=md5('recovery-residential')::uuid;
  assert found and (select status='unscheduled' and completed_at is null from jobs where id=job_key);
  update schedule_events set status='cancelled' where builder_step='form_slab';
  assert found;
  delete from schedule_events where id=md5('recovery-visit')::uuid;
  assert found;

  insert into estimates(customer_id,job_type,status,workflow_status)
    values(customer_key,'driveway','accepted','estimate_accepted') returning id into estimate_key;
  assert not exists(select from estimate_publications where estimate_id=estimate_key);
  delete from jobs where estimate_id=estimate_key;

  insert into estimates(customer_id,job_type) values(customer_key,'driveway') returning id into pending_key;
  insert into jobs(customer_id,estimate_id,job_name,job_type)
    values(customer_key,pending_key,'Baseline premature PO fixture','driveway');
  assert (select purchase_order_number is not null from jobs where estimate_id=pending_key);
  begin
    delete from jobs where estimate_id=pending_key;
    assert found;
    raise exception using errcode='ZX041', message='Rollback baseline deletion for the audit fixture';
  exception when sqlstate 'ZX041' then null;
  end;
end $$;

reset role;
-- Index removal is confined to this synthetic audit transaction.
drop index public.schedule_events_residential_job_unique_idx;
alter table public.schedule_events disable trigger schedule_sync_operations_status;
insert into schedule_events(job_id,scheduled_date,builder_step) values
  (md5('recovery-race-job-a')::uuid,'2027-01-09','residential_job'),
  (md5('recovery-race-job-a')::uuid,'2027-01-10','residential_job');

\ir ../supabase-sql/read_only_operations_audit.sql
\ir ../supabase-sql/read_only_finance_audit.sql
\ir ../supabase-sql/read_only_accepted_estimates_missing_jobs.sql
\ir ../supabase-sql/read_only_release_history_audit.sql
rollback;
