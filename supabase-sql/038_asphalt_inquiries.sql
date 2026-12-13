begin;

alter table public.estimates drop constraint estimates_job_type_check,
  add constraint estimates_job_type_check
    check (job_type in ('driveway','patio','sidewalk','slab','foundation','flatwork','repair','other','asphalt')),
  add constraint estimates_asphalt_no_rough_price_check
    check (job_type <> 'asphalt' or (rough_estimate_low is null and rough_estimate_high is null));
alter table public.jobs drop constraint jobs_job_type_check,
  add constraint jobs_job_type_check
    check (job_type in ('driveway','patio','sidewalk','slab','foundation','flatwork','repair','other','asphalt'));

create or replace function public.normalize_estimate_job_type(raw_job_type text)
returns text language sql immutable set search_path = pg_catalog, pg_temp as $$
  select case when key in ('driveway','patio','sidewalk','slab','foundation','flatwork','repair','asphalt')
              then key else 'other' end
  from (select regexp_replace(lower(btrim(coalesce(raw_job_type,''))), '[^a-z]+', '', 'g') as key) normalized;
$$;

create function estimate_internal.guard_asphalt_intake()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if tg_op = 'UPDATE' then
    if (new.job_type = 'asphalt') is distinct from (old.job_type = 'asphalt') then
      raise exception 'Asphalt classification is fixed on the inquiry to preserve quote and job history.';
    end if;
  elsif new.job_type = 'asphalt' and (
      new.estimated_amount is not null or new.final_quote_amount is not null
      or new.estimate_decision is not null or new.decision_at is not null) then
    raise exception 'An asphalt inquiry cannot submit pricing or a price decision.';
  end if;

  if new.job_type = 'asphalt' and (
    new.length_ft <= 0 or new.width_ft <= 0 or new.square_feet <= 0 or new.thickness_in <= 0
    or new.length_ft >= 'Infinity'::numeric or new.width_ft >= 'Infinity'::numeric
    or new.square_feet >= 'Infinity'::numeric or new.thickness_in >= 'Infinity'::numeric
  ) then
    raise exception 'Asphalt measurements must be positive and finite when provided.';
  end if;
  return new;
end;
$$;
create trigger estimates_guard_asphalt_intake before insert or update on public.estimates
  for each row execute function estimate_internal.guard_asphalt_intake();

create function estimate_internal.guard_asphalt_measurements()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
declare asphalt boolean;
begin
  select job_type = 'asphalt' into asphalt from public.estimates where id = new.estimate_id;
  if asphalt then
    new.project_type := 'asphalt';
    if new.reinforcement_type is not null or new.reinforcement_notes is not null
       or new.pump_required is not null then
      raise exception 'Concrete reinforcement and pump fields are unavailable for asphalt.';
    end if;
  elsif lower(btrim(new.project_type)) = 'asphalt' then
    raise exception 'Asphalt measurements require an asphalt inquiry.';
  end if;
  return new;
end;
$$;
create trigger details_guard_asphalt before insert or update on public.estimate_actual_project_details
  for each row execute function estimate_internal.guard_asphalt_measurements();

-- Preserve the WP-03 entry points behind the additional service-specific gate.
alter function public.calculate_estimate_pricing(uuid,jsonb) rename to calculate_pricing_wp03;
alter function public.calculate_pricing_wp03(uuid,jsonb) set schema estimate_internal;
alter function public.publish_final_estimate(uuid,jsonb) rename to publish_final_estimate_wp03;
alter function public.publish_final_estimate_wp03(uuid,jsonb) set schema estimate_internal;

create function public.calculate_estimate_pricing(p_estimate_id uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  if exists (select 1 from public.estimates where id=p_estimate_id and job_type='asphalt') then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Automatic asphalt pricing is unavailable. Request a manual quote from an owner or admin.';
  end if;
  return estimate_internal.calculate_pricing_wp03(p_estimate_id,p_payload);
end;
$$;

create function public.publish_final_estimate(p_estimate_id uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  if exists (select 1 from public.estimates where id=p_estimate_id and job_type='asphalt') then
    if p_payload->>'pricing_source' is distinct from 'manual' then
      raise exception 'FINAL_ESTIMATE_VALIDATION: Asphalt requires an authorized manual quote.';
    end if;
    -- The delegated function still checks role, manual reason, total and history.
    p_payload := p_payload || jsonb_build_object('project_type','Asphalt');
  end if;
  return estimate_internal.publish_final_estimate_wp03(p_estimate_id,p_payload);
end;
$$;

revoke all on function estimate_internal.guard_asphalt_measurements(), estimate_internal.guard_asphalt_intake(),
  estimate_internal.calculate_pricing_wp03(uuid,jsonb), estimate_internal.publish_final_estimate_wp03(uuid,jsonb),
  public.calculate_estimate_pricing(uuid,jsonb), public.publish_final_estimate(uuid,jsonb)
  from public, anon, authenticated;
grant execute on function public.calculate_estimate_pricing(uuid,jsonb), public.publish_final_estimate(uuid,jsonb)
  to authenticated;

commit;
