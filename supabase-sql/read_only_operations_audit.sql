-- Read-only WP-04 inventory. Run with a reviewer role that can see all rows.
-- Each returned row needs classification. No identifiers are changed.
with
residential_events as (
  select job_id, count(*) as event_count
  from public.schedule_events
  where builder_step is null or builder_step = 'residential_job'
  group by job_id
),
builder_phases as (
  select job_id, builder_step, count(*) as event_count
  from public.schedule_events
  where builder_step not in ('residential_job', 'site_visit')
  group by job_id, builder_step
),
active_visits as (
  select estimate_id, count(*) as event_count
  from public.schedule_events
  where builder_step = 'site_visit' and status in ('scheduled', 'in_progress', 'delayed')
  group by estimate_id
),
job_phase_counts as (
  select j.id, j.status, j.estimate_id, j.purchase_order_number,
    j.builder_id is not null or c.customer_type = 'builder' or count(bp.builder_step) > 0 as builder,
    count(bp.builder_step) filter (where bp.builder_step in ('form_slab','slab_prep','pour_slab')) as standard_count
  from public.jobs j
  join public.customers c on c.id = j.customer_id
  left join builder_phases bp on bp.job_id = j.id
  group by j.id, c.customer_type
)
select 'duplicate residential schedule' as finding, job_id as record_id, event_count::text as detail
from residential_events where event_count > 1
union all
select 'duplicate builder phase', job_id, builder_step from builder_phases where event_count > 1
union all
select 'duplicate active site visit', estimate_id, event_count::text from active_visits where event_count > 1
union all
select 'orphan schedule event', se.id, coalesce(se.builder_step, 'unlabelled')
from public.schedule_events se
left join public.jobs j on j.id = se.job_id
left join public.estimates e on e.id = se.estimate_id
where (se.builder_step = 'site_visit' and (e.id is null or se.job_id is not null))
   or (se.builder_step is distinct from 'site_visit' and j.id is null)
union all
select 'schedule type does not match job', se.id, coalesce(se.builder_step, 'unlabelled')
from public.schedule_events se join job_phase_counts j on j.id = se.job_id
where (j.estimate_id is not null and se.builder_step not in ('site_visit','residential_job'))
   or (j.estimate_id is null and j.purchase_order_number is null and j.builder and
       (se.builder_step is null or se.builder_step = 'residential_job'))
   or se.estimate_id is not null
union all
select 'residential job status mismatch', j.id, j.status || ' / ' || se.status
from public.jobs j join public.schedule_events se on se.job_id = j.id
where (se.builder_step is null or se.builder_step = 'residential_job') and j.status <> se.status
union all
select 'builder job needs workflow review', j.id, j.status
from job_phase_counts j
where j.builder and j.estimate_id is null and j.purchase_order_number is null and (
  (j.standard_count between 1 and 2)
  or (j.status = 'completed' and (j.standard_count < 3 or exists (
    select 1 from public.schedule_events se where se.job_id = j.id and se.status <> 'completed'
  )))
  or (exists (select 1 from public.schedule_events se where se.job_id = j.id and se.status = 'cancelled')
      and exists (select 1 from public.schedule_events se where se.job_id = j.id and se.status = 'completed'))
)
union all
select 'site visit workflow mismatch', e.id, e.workflow_status
from public.estimates e left join active_visits av on av.estimate_id = e.id
where (av.estimate_id is not null and (e.workflow_status <> 'site_visit_scheduled' or e.status = 'accepted'))
   or (e.workflow_status = 'site_visit_scheduled' and av.estimate_id is null)
union all
select 'accepted publication without linked job', p.estimate_id, p.status
from public.estimate_publications p
where p.status = 'accepted' and p.decision = 'accepted'
  and not exists (select 1 from public.jobs j where j.estimate_id = p.estimate_id)
union all
select 'estimate-linked job missing PO', id, status from public.jobs
where estimate_id is not null and purchase_order_number is null
union all
select 'builder phase missing WO', id, builder_step from public.schedule_events
where builder_step not in ('site_visit','residential_job') and work_order_number is null
order by finding, record_id;
