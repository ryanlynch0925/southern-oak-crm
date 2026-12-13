begin;

-- Keep completed events intact, including updates/deletes caused by a foreign key.
create function estimate_internal.guard_completed_schedule()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if old.status = 'completed' then
    raise exception using errcode = 'P4101',
      message = 'Completed schedule history cannot be changed or deleted.';
  end if;
  if tg_op = 'DELETE' then
    if old.work_order_number is not null then
      raise exception 'A phase with an issued work order cannot be deleted. Use cancellation for work that is not complete.';
    end if;
    return old;
  end if;
  return new;
end $$;

create trigger a_schedule_guard_completed_history
before update or delete on public.schedule_events
for each row execute function estimate_internal.guard_completed_schedule();

-- Run after zz_schedule_lock_parent has serialized changes on the estimate.
create function estimate_internal.guard_completed_site_visit_replacement()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if exists (select 1 from public.schedule_events where estimate_id = new.estimate_id
    and builder_step = 'site_visit' and status = 'completed') then
    raise exception using errcode = 'P4101',
      message = 'This estimate already has a completed site visit. Reopening is unavailable.';
  end if;
  return new;
end $$;

create trigger zzz_schedule_guard_completed_site_visit
before insert or update on public.schedule_events
for each row when (new.builder_step = 'site_visit' and new.status in ('scheduled','in_progress','delayed'))
execute function estimate_internal.guard_completed_site_visit_replacement();

create or replace function public.guard_operations_job_status()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if tg_op = 'UPDATE' and old.status = 'completed' then
    if new.status is distinct from old.status or new.completed_at is distinct from old.completed_at then
      raise exception using errcode = 'P4101', message = 'Completed job status and completion date cannot be changed.';
    end if;
    -- A missing legacy completion date needs historical evidence, even on a no-op update.
    return new;
  end if;
  if new.status is distinct from public.operations_job_status(new, new.status) then
    raise exception 'Update the linked schedule event or phase to change this job status.';
  end if;
  if new.status = 'completed' then
    new.completed_at := coalesce(new.completed_at, now());
  else
    new.completed_at := null;
  end if;
  return new;
end $$;

create function estimate_internal.guard_job_history()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if tg_op = 'DELETE' then
    if old.status = 'completed' or old.estimate_id is not null or old.purchase_order_number is not null then
      raise exception 'Completed jobs and jobs linked to estimate or purchase-order history cannot be deleted.';
    end if;
    return old;
  end if;

  if tg_op = 'UPDATE' then
    if new.estimate_id is distinct from old.estimate_id or (
      (old.status = 'completed' or old.estimate_id is not null)
      and row(new.id, new.customer_id, new.builder_id, new.job_type)
        is distinct from row(old.id, old.customer_id, old.builder_id, old.job_type)
    ) then
      raise exception 'An existing job cannot be relinked to another estimate or change its recorded work identity.';
    end if;
  elsif new.estimate_id is not null and (new.builder_id is not null or not exists (
    select 1 from public.estimates e join public.estimate_publications p on p.estimate_id = e.id
    where e.id = new.estimate_id and e.customer_id = new.customer_id and e.status = 'accepted'
      and p.status = 'accepted' and p.decision = 'accepted'
  )) then
    raise exception 'An estimate-linked job requires the accepted final estimate and its customer.';
  end if;
  return new;
end $$;

create trigger a_jobs_guard_history
before insert or update or delete on public.jobs
for each row execute function estimate_internal.guard_job_history();

create or replace function public.enforce_final_estimate_acceptance_source()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if tg_op = 'DELETE' then
    if old.status = 'accepted' then raise exception 'Accepted estimates cannot be deleted.'; end if;
    return old;
  end if;
  if tg_op = 'UPDATE' and old.status = 'accepted' and (
    row(new.id, new.customer_id, new.status, new.accepted_at, new.declined_at)
      is distinct from row(old.id, old.customer_id, old.status, old.accepted_at, old.declined_at)
  ) then
    raise exception 'The accepted estimate identity, status and acceptance date cannot be changed.';
  end if;
  if (new.status = 'accepted' and (tg_op = 'INSERT' or old.status is distinct from 'accepted'))
    or (new.workflow_status = 'estimate_accepted'
      and (tg_op = 'INSERT' or old.workflow_status is distinct from 'estimate_accepted'))
  then
    if not exists (select 1 from public.estimate_publications p where p.estimate_id = new.id
      and p.status = 'accepted' and p.decision = 'accepted') then
      raise exception 'Estimate acceptance must be recorded through an accepted final-estimate publication.';
    end if;
  end if;
  return new;
end $$;

drop trigger enforce_final_estimate_acceptance_source_trigger on public.estimates;
create trigger enforce_final_estimate_acceptance_source_trigger
before insert or update or delete on public.estimates
for each row execute function public.enforce_final_estimate_acceptance_source();

-- The existing decision-date trigger may synthesize a date for a legacy accepted
-- row during an unrelated edit. Keep the recorded values after that trigger runs.
create function estimate_internal.keep_accepted_estimate_dates()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  new.accepted_at := old.accepted_at;
  new.declined_at := old.declined_at;
  return new;
end $$;

create trigger zz_estimate_keep_accepted_dates before update on public.estimates
for each row when (old.status = 'accepted')
execute function estimate_internal.keep_accepted_estimate_dates();

revoke all on function estimate_internal.guard_completed_schedule(),
  estimate_internal.guard_completed_site_visit_replacement(), estimate_internal.guard_job_history(),
  estimate_internal.keep_accepted_estimate_dates(), public.enforce_final_estimate_acceptance_source()
from public, anon, authenticated;

-- Supabase default table grants can include TRUNCATE, which bypasses row triggers.
revoke truncate on public.schedule_events, public.jobs, public.estimates, public.customers, public.crews,
  public.estimate_publications, public.invoices, public.payments from public, anon, authenticated;

commit;
