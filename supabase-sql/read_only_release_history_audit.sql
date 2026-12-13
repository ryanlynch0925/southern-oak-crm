-- RH-03 supplemental inventory. Use a trusted read-only session with full visibility.
select 'accepted estimate without accepted publication' as finding, e.id as record_id
from public.estimates e where e.status = 'accepted' and not exists (
  select 1 from public.estimate_publications p where p.estimate_id = e.id
  and p.status = 'accepted' and p.decision = 'accepted'
)
union all
select 'estimate-linked job differs from accepted estimate', j.id
from public.jobs j join public.estimates e on e.id = j.estimate_id
where j.customer_id <> e.customer_id or e.status <> 'accepted' or j.builder_id is not null
union all
select 'completed visit has an active replacement', active.id
from public.schedule_events active where active.builder_step = 'site_visit'
  and active.status in ('scheduled','in_progress','delayed') and exists (
    select 1 from public.schedule_events history where history.estimate_id = active.estimate_id
    and history.builder_step = 'site_visit' and history.status = 'completed'
  )
union all
select 'completed job date retained on non-completed status', j.id
from public.jobs j where j.status <> 'completed' and j.completed_at is not null
order by finding, record_id;
