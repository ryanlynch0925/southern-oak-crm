-- WP-04: schedule rows own scheduled work status. Keep existing number and audit triggers.
begin;

-- Expand the sequence suffix past four digits without changing issued numbers.
create or replace function public.next_document_number(number_type_input text)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  normalized_number_type text;
  current_number_year integer;
  next_value bigint;
begin
  normalized_number_type := upper(trim(number_type_input));

  if normalized_number_type not in ('WO', 'PO') then
    raise exception 'Unsupported document number type: %', number_type_input;
  end if;

  current_number_year := extract(year from timezone('America/New_York', now()))::integer;

  insert into public.document_number_counters as counters (
    number_type,
    number_year,
    last_value
  )
  values (
    normalized_number_type,
    current_number_year,
    1
  )
  on conflict (number_type, number_year)
  do update
    set last_value = counters.last_value + 1,
        updated_at = now()
  returning last_value
  into next_value;

  return normalized_number_type
    || '-'
    || current_number_year::text
    || '-'
    || lpad(next_value::text, greatest(4, length(next_value::text)), '0');
end;
$$;

-- Include legacy unlabelled residential rows in the existing one-event invariant.
-- If this fails, inspect the WP-04 audit before choosing the historical row to retain.
drop index public.schedule_events_residential_job_unique_idx;
create unique index schedule_events_residential_job_unique_idx
  on public.schedule_events (job_id)
  where builder_step is null or builder_step = 'residential_job';

create function public.is_operations_builder_job(target public.jobs)
returns boolean language sql stable set search_path = public, pg_temp as $$
  select target.estimate_id is null and target.purchase_order_number is null and (
    target.builder_id is not null
    or exists (select 1 from customers where id = target.customer_id and customer_type = 'builder')
    or exists (select 1 from schedule_events where job_id = target.id
               and builder_step not in ('residential_job', 'site_visit'))
  );
$$;

create function public.operations_job_status(target public.jobs, without_schedule text)
returns text language plpgsql stable set search_path = public, pg_temp as $$
declare
  phase_count integer;
  standard_count integer;
  states text[];
begin
  if not public.is_operations_builder_job(target) then
    return coalesce((
      select status from schedule_events where job_id = target.id
        and (builder_step is null or builder_step = 'residential_job')
    ), without_schedule);
  end if;

  select count(*), count(*) filter (where builder_step in ('form_slab', 'slab_prep', 'pour_slab')),
         array_agg(status)
    into phase_count, standard_count, states
    from schedule_events where job_id = target.id
      and builder_step not in ('residential_job', 'site_visit');

  if 'delayed' = any(states) then return 'delayed'; end if;
  if 'in_progress' = any(states) then return 'in_progress'; end if;
  if 'scheduled' = any(states) then return 'scheduled'; end if;
  if phase_count = 0 or standard_count < 3 then return 'unscheduled'; end if;
  if states <@ array['completed'] then return 'completed'; end if;
  if states <@ array['cancelled'] then return 'cancelled'; end if;
  -- Hold mixed terminal work open until treatment of cancelled phases is approved.
  return 'in_progress';
end;
$$;

create function public.guard_operations_job_status()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
begin
  if new.status is distinct from public.operations_job_status(new, new.status) then
    raise exception 'Update the linked schedule event or phase to change this job status.';
  end if;
  if new.status = 'completed' then
    new.completed_at := coalesce(new.completed_at, now());
  else
    new.completed_at := null;
  end if;
  return new;
end;
$$;

create function public.lock_schedule_parent()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare
  parent_job public.jobs;
  parent_workflow text;
  accepted_estimate boolean;
begin
  if tg_op = 'UPDATE' and (
    new.job_id is distinct from old.job_id or new.estimate_id is distinct from old.estimate_id
    or new.builder_step is distinct from old.builder_step
  ) then
    raise exception 'An existing schedule event cannot change its job, estimate, or phase.';
  end if;

  if tg_op = 'DELETE' then
    perform 1 from jobs where id = old.job_id for update;
    perform 1 from estimates where id = old.estimate_id and old.builder_step = 'site_visit' for update;
    return old;
  end if;

  if new.job_id is not null then
    select * into parent_job from jobs where id = new.job_id for update;
    if not found then raise foreign_key_violation using message = 'Schedule job was not found.'; end if;

    if tg_op = 'INSERT' and (new.estimate_id is not null
      or public.is_operations_builder_job(parent_job) is distinct from
         (new.builder_step is not null and new.builder_step <> 'residential_job')) then
      raise exception 'Schedule event type does not match its job.';
    end if;
  elsif new.builder_step = 'site_visit' then
    select workflow_status, status = 'accepted' into parent_workflow, accepted_estimate
    from estimates where id = new.estimate_id for update;
    if new.status in ('scheduled', 'delayed', 'in_progress') and
       (accepted_estimate or parent_workflow in ('site_visit_completed', 'final_quote_sent', 'estimate_accepted',
                           'ready_to_schedule', 'won', 'lost', 'lead_declined')) then
      raise exception 'The estimate has already moved beyond site-visit scheduling.';
    end if;
  end if;
  return new;
end;
$$;

create function public.sync_operations_schedule_status()
returns trigger language plpgsql security definer set search_path = public, pg_temp as $$
declare
  event public.schedule_events;
  next_status text;
begin
  event := case when tg_op = 'DELETE' then old else new end;

  if event.job_id is not null then
    select public.operations_job_status(j, 'unscheduled') into next_status
      from jobs j where j.id = event.job_id;
    update jobs set status = next_status
      where id = event.job_id and status is distinct from next_status;

    if tg_op = 'INSERT' and event.builder_step = 'residential_job'
       and event.status in ('scheduled', 'in_progress', 'delayed') then
      update estimates set workflow_status = 'won'
        where id = (select estimate_id from jobs where id = event.job_id)
          and status = 'accepted' and workflow_status <> 'won'
          and exists (select 1 from estimate_publications ep where ep.estimate_id = estimates.id
                      and ep.status = 'accepted' and ep.decision = 'accepted');
    end if;
  elsif event.builder_step = 'site_visit' then
    if tg_op = 'DELETE' or event.status = 'cancelled' then
      update estimates set workflow_status = 'site_visit_needed'
        where id = event.estimate_id and workflow_status = 'site_visit_scheduled'
          and not exists (select 1 from schedule_events where estimate_id = event.estimate_id
                          and builder_step = 'site_visit' and status in ('scheduled', 'in_progress', 'delayed'));
    elsif event.status = 'completed' then
      update estimates set workflow_status = 'site_visit_completed'
        where id = event.estimate_id and status <> 'accepted' and workflow_status in
          ('site_visit_requested', 'site_visit_needed', 'site_visit_scheduled', 'site_visit_completed');
    else
      update estimates set workflow_status = 'site_visit_scheduled', follow_up_needed = false
        where id = event.estimate_id;
    end if;
  end if;
  return null;
end;
$$;

-- Backfill deterministically where a linked schedule exists. Preserve standalone residential states.
with canonical as (
  select j.id, public.operations_job_status(j, j.status) as status
  from jobs j
)
update jobs j
set status = canonical.status,
    completed_at = case when canonical.status = 'completed' then j.completed_at end
from canonical
where j.id = canonical.id and (j.status is distinct from canonical.status
  or (canonical.status <> 'completed' and j.completed_at is not null));

create trigger jobs_guard_operations_status
before insert or update of status, completed_at on public.jobs
for each row execute function public.guard_operations_job_status();

-- Run after existing phase normalization, before the row is written.
create trigger zz_schedule_lock_parent
before insert or update or delete on public.schedule_events
for each row execute function public.lock_schedule_parent();

create trigger schedule_sync_operations_status
after insert or update or delete on public.schedule_events
for each row execute function public.sync_operations_schedule_status();

-- Invoker RPCs retain table RLS, with explicit rejection for viewers.
create function public.complete_schedule_site_visit(estimate_key uuid, event_key uuid)
returns void language plpgsql set search_path = public, pg_temp as $$
begin
  if not public.can_manage_calendar() then raise insufficient_privilege; end if;
  update schedule_events set status = 'completed'
    where id = event_key and estimate_id = estimate_key and builder_step = 'site_visit'
      and status in ('scheduled', 'in_progress', 'delayed');
  if not found and not exists (
    select 1 from schedule_events se join estimates e on e.id = se.estimate_id
    where se.id = event_key and e.id = estimate_key and se.builder_step = 'site_visit'
      and se.status = 'completed' and e.workflow_status = 'site_visit_completed'
  ) then
    raise exception 'The linked site visit is no longer available for completion. Refresh the estimate.';
  end if;
  if not exists (select 1 from estimates where id = estimate_key and workflow_status = 'site_visit_completed') then
    raise exception 'The estimate is no longer at the site-visit stage. Refresh the estimate.';
  end if;
end;
$$;

-- Preserve the existing builder-customer lookup and create both records atomically.
create function public.create_operations_builder_lot(
  builder_key uuid, community_name text, lot_label text, job_location text, job_notes text
)
returns uuid language plpgsql set search_path = public, pg_temp as $$
declare
  selected_builder public.builders;
  customer_key uuid;
  job_key uuid;
begin
  if not public.can_manage_calendar() then raise insufficient_privilege; end if;
  perform pg_advisory_xact_lock(hashtextextended(builder_key::text, 36));
  select * into strict selected_builder from builders where id = builder_key;
  select (select id from customers where company_name = selected_builder.name
          and customer_type = 'builder') into customer_key;
  if customer_key is null then
    insert into customers (first_name, company_name, phone, customer_type)
      values (selected_builder.name, selected_builder.name, selected_builder.phone, 'builder')
      returning id into customer_key;
  end if;

  insert into jobs (customer_id, builder_id, job_name, job_address, job_type, description, notes, community, lot_number)
    values (customer_key, builder_key,
            selected_builder.name || coalesce(' Lot ' || nullif(btrim(lot_label), ''), ' Builder Job'),
            nullif(btrim(job_location), ''), 'slab', 'Builder slab workflow',
            nullif(btrim(job_notes), ''), nullif(btrim(community_name), ''), nullif(btrim(lot_label), ''))
    returning id into job_key;
  return job_key;
end;
$$;

-- Initial standard workflow and existing phase pushes each run in one transaction.
create function public.save_builder_schedule_batch(job_key uuid, changes jsonb, initial_schedule boolean)
returns void language plpgsql set search_path = public, pg_temp as $$
declare
  change record;
begin
  if not public.can_manage_calendar() then raise insufficient_privilege; end if;
  if jsonb_typeof(changes) is distinct from 'array' then
    raise exception 'Expected a list of builder phases.';
  end if;
  if not exists (select 1 from jobs j where j.id = job_key and public.is_operations_builder_job(j)) then
    raise exception 'Builder job was not found.';
  end if;

  if initial_schedule then
    if (select array_agg(phase->>'builder_step' order by phase->>'builder_step')
        from jsonb_array_elements(changes) phase) is distinct from array['form_slab','pour_slab','slab_prep'] then
      raise exception 'Initial scheduling requires the three standard builder phases.';
    end if;

    insert into schedule_events (job_id, builder_step, scheduled_date, start_time, crew_id, notes, status)
    select job_key, phase.builder_step, phase.scheduled_date, phase.start_time, phase.crew_id, phase.notes, 'scheduled'
    from jsonb_to_recordset(changes) as phase(builder_step text, scheduled_date date, start_time time, crew_id uuid, notes text);
    return;
  end if;

  if jsonb_array_length(changes) < 2 or jsonb_array_length(changes) <>
     (select count(distinct phase->>'id') from jsonb_array_elements(changes) phase) then
    raise exception 'A schedule push requires distinct existing phases.';
  end if;

  for change in
    select * from jsonb_to_recordset(changes) as phase(
      id uuid, expected_updated_at timestamptz, scheduled_date date, start_time time,
      crew_id uuid, notes text, status text, reschedule_reason text
    ) order by id
  loop
    update schedule_events
      set scheduled_date = change.scheduled_date,
          start_time = change.start_time,
          crew_id = change.crew_id,
          notes = change.notes,
          status = coalesce(change.status, schedule_events.status),
          reschedule_reason = change.reschedule_reason
      where id = change.id and job_id = job_key and builder_step not in ('residential_job', 'site_visit')
        and status in ('scheduled', 'in_progress', 'delayed')
        and updated_at is not distinct from change.expected_updated_at;
    if not found then raise exception 'A phase changed since preview. Refresh and reopen the schedule.'; end if;
  end loop;
end;
$$;

revoke all on function public.operations_job_status(public.jobs, text),
  public.guard_operations_job_status(), public.lock_schedule_parent(), public.sync_operations_schedule_status(),
  public.complete_schedule_site_visit(uuid, uuid), public.save_builder_schedule_batch(uuid, jsonb, boolean),
  public.create_operations_builder_lot(uuid, text, text, text, text)
  from public, anon, authenticated;
revoke all on function public.is_operations_builder_job(public.jobs) from public, anon;
grant execute on function public.is_operations_builder_job(public.jobs),
  public.complete_schedule_site_visit(uuid, uuid), public.save_builder_schedule_batch(uuid, jsonb, boolean),
  public.create_operations_builder_lot(uuid, text, text, text, text)
  to authenticated;

commit;
