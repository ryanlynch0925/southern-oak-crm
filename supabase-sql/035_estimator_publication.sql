begin;

-- Shared estimate row locking serializes detail saves, calculations, approvals
-- and publication. Migration 032 already takes this lock for calculations.
alter function public.calculate_estimate_pricing(uuid,jsonb) rename to calculate_estimate_pricing_for_role;
alter function public.calculate_estimate_pricing_for_role(uuid,jsonb) set schema estimate_internal;
alter function public.upsert_estimate_actual_project_details(uuid,jsonb) set schema estimate_internal;
alter function public.approve_estimate_calculation(uuid) set schema estimate_internal;
alter function public.publish_final_estimate(uuid,jsonb) set schema estimate_internal;
alter function public.submit_final_estimate_decision(text,jsonb) set schema estimate_internal;
revoke all on function estimate_internal.upsert_estimate_actual_project_details(uuid,jsonb),
  estimate_internal.approve_estimate_calculation(uuid), estimate_internal.publish_final_estimate(uuid,jsonb),
  estimate_internal.submit_final_estimate_decision(text,jsonb) from public, anon, authenticated;
revoke insert, update, delete, truncate on public.estimate_actual_project_details from public, anon, authenticated;

create table estimate_internal.calculation_approvals (
  calculation_id uuid primary key references public.estimate_calculations(id),
  reason text,
  approved_by uuid not null,
  approved_at timestamptz not null,
  customer_summary jsonb not null
);

-- Intentionally empty. Populate only through a reviewed configuration change
-- after approval of the rate book, fee and tax treatment. No pass-through
-- arithmetic is enabled here. The engine has no approved implementation for it.
create table estimate_internal.publication_pricing_policies (
  rate_set_id uuid primary key references public.estimate_rate_sets(id),
  approval_reference text not null check (length(btrim(approval_reference)) between 1 and 500),
  card_allowed boolean not null default false
);

create table estimate_internal.publication_pricing_audit (
  publication_id uuid primary key references public.estimate_publications(id),
  calculation_id uuid references public.estimate_calculations(id),
  calculation_version integer,
  rate_set_id uuid,
  pricing_policy_reference text,
  manual_reason text,
  authorized_by uuid not null,
  project_snapshot jsonb,
  total_amount numeric(12,2) not null,
  check ((calculation_id is null) = (manual_reason is not null))
);

-- Keep the role-aware 033 wrapper as the only route to the existing engine.
create function public.calculate_estimate_pricing(p_estimate_id uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare result jsonb;
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  perform 1 from public.estimates where id=p_estimate_id for update;
  perform 1 from public.estimate_rate_sets where status='active' for update;
  if exists (select from public.estimate_rate_items i join public.estimate_rate_sets r on r.id=i.rate_set_id
    where r.status='active' and lower(btrim(i.metadata->>'charge_treatment'))='pass_through') then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Pricing unavailable. Request admin review.';
  end if;
  result := estimate_internal.calculate_estimate_pricing_for_role(p_estimate_id,p_payload);
  if exists (
    select from public.estimate_calculations c where c.estimate_id=p_estimate_id
      and c.calculation_version=(select max(v.calculation_version) from public.estimate_calculations v where v.estimate_id=p_estimate_id)
      and (exists (select from public.estimate_rate_items i where i.rate_set_id=c.rate_set_id
        and lower(btrim(i.metadata->>'charge_treatment'))='pass_through')
        or exists (select from public.estimate_calculation_line_items i where i.calculation_id=c.id
        and lower(btrim(i.metadata->>'charge_treatment'))='pass_through'))
  ) then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Pricing unavailable. Request admin review.';
  end if;
  return result;
end $$;

create function public.upsert_estimate_actual_project_details(p_estimate_id uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  perform 1 from public.estimates where id=p_estimate_id for update;
  return estimate_internal.upsert_estimate_actual_project_details(p_estimate_id,p_payload);
end $$;

create function estimate_internal.project_snapshot(p_estimate_id uuid)
returns jsonb language sql stable set search_path = pg_catalog, pg_temp as $$
  select to_jsonb(d) - array['estimate_id','created_at','updated_at','created_by','updated_by']
  from public.estimate_actual_project_details d where estimate_id=p_estimate_id
$$;

create function estimate_internal.require_current_calculation(p_calc public.estimate_calculations)
returns void language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if ((p_calc.input_snapshot -> 'actual_project_details') - 'concrete_cubic_yards')
       is distinct from estimate_internal.project_snapshot(p_calc.estimate_id)
     or exists (select from public.estimate_calculations c where c.estimate_id=p_calc.estimate_id
       and c.calculation_version>p_calc.calculation_version)
     or not exists (select from public.estimate_rate_sets r where r.id=p_calc.rate_set_id
       and r.status='active'
       and (r.effective_from is null or r.effective_from <= (clock_timestamp() at time zone 'America/New_York')::date)
       and (r.effective_to is null or r.effective_to >= (clock_timestamp() at time zone 'America/New_York')::date)
       for share) then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Pricing is stale. Recalculate with current project details and rates.';
  end if;
end $$;

create function public.approve_estimate_calculation(p_calculation_id uuid, p_reason text default null, p_customer_summary jsonb default null)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  calc public.estimate_calculations%rowtype;
  result jsonb;
  reason text := nullif(btrim(p_reason),'');
  original_summary jsonb;
  summary jsonb;
  line jsonb;
  line_amount text;
  summary_total numeric := 0;
begin
  if not public.is_admin() then raise insufficient_privilege; end if;
  select c.* into calc from public.estimate_calculations c where c.id=p_calculation_id;
  if not found then raise exception 'ESTIMATE_CALCULATION_NOT_FOUND: Calculation not found.'; end if;
  perform 1 from public.estimates where id=calc.estimate_id for update;
  select c.* into calc from public.estimate_calculations c where c.id=p_calculation_id for update;
  perform estimate_internal.require_current_calculation(calc);
  if calc.final_customer_price is null or calc.final_customer_price <= 0 then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: A positive customer price is required.';
  end if;
  if length(reason)>1000 or (reason is null and (
    calc.pricing_mode='fallback' or calc.completeness_status<>'complete'
    or calc.override_customer_price is not null
    or jsonb_array_length(coalesce(calc.calculation_snapshot->'warnings','[]'))>0
    or jsonb_array_length(coalesce(calc.input_snapshot->'request'->'manual_cost_lines','[]'))>0
  )) then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Record why the warnings, fallback or manual adjustment are acceptable.';
  end if;
  original_summary := coalesce(calc.calculation_snapshot->'customer_summary_lines','[]');
  summary := coalesce(p_customer_summary, original_summary);
  if jsonb_typeof(summary) is distinct from 'array' or octet_length(summary::text)>32768 then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Invalid customer summary.';
  end if;
  if jsonb_array_length(summary)>50 or (summary='[]' and
       (original_summary<>'[]' or calc.override_customer_price is not null)) then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Keep a customer summary of up to 50 lines.';
  end if;
  for line in select value from jsonb_array_elements(summary) loop
    line_amount := line->>'amount';
    if jsonb_typeof(line) <> 'object' or line - array['label','amount','description'] <> '{}'
      or coalesce(length(btrim(line->>'label')),0) not between 1 and 200
      or length(line->>'description')>1000
      or line_amount is null or line_amount !~ '^[0-9]{1,10}([.][0-9]{1,4})?$' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Enter a label and nonnegative currency amount for each customer summary line.';
    end if;
    if line_amount::numeric <> round(line_amount::numeric,2) then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Customer summary amounts allow two decimal places.';
    end if;
    summary_total := summary_total + line_amount::numeric;
  end loop;
  if summary<>'[]' and summary_total<>calc.final_customer_price then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Customer summary must equal the final customer price.';
  end if;
  result := estimate_internal.approve_estimate_calculation(p_calculation_id);
  insert into estimate_internal.calculation_approvals values
    (p_calculation_id,reason,auth.uid(),(result->'calculation'->>'approved_at')::timestamptz,summary);
  return result;
end $$;

-- One status check for the office read and the authoritative publication.
create function estimate_internal.publication_readiness(p_calc public.estimate_calculations)
returns text language plpgsql set search_path = pg_catalog, pg_temp as $$
declare
  policy estimate_internal.publication_pricing_policies%rowtype;
  summary jsonb;
begin
  if p_calc.id is null then return 'missing_approval'; end if;
  if p_calc.status <> 'approved' then return 'stale_approval'; end if;
  begin
    perform estimate_internal.require_current_calculation(p_calc);
  exception when raise_exception then
    return 'stale_approval';
  end;
  select a.customer_summary into summary from estimate_internal.calculation_approvals a
    where a.calculation_id=p_calc.id;
  if not found then return 'review_required'; end if;
  if p_calc.final_customer_price is null or p_calc.final_customer_price<=0 then return 'unavailable'; end if;
  if jsonb_array_length(summary)>0 and
      (select sum((x->>'amount')::numeric) from jsonb_array_elements(summary) x)
        is distinct from p_calc.final_customer_price then
    return 'review_required';
  end if;
  select * into policy from estimate_internal.publication_pricing_policies p
    where p.rate_set_id=p_calc.rate_set_id for share;
  if not found or (p_calc.payment_method='card' and not policy.card_allowed)
    or exists (select from public.estimate_rate_items i where i.rate_set_id=p_calc.rate_set_id
      and lower(btrim(i.metadata->>'charge_treatment'))='pass_through')
    or exists (select from public.estimate_calculation_line_items i where i.calculation_id=p_calc.id
      and lower(btrim(i.metadata->>'charge_treatment'))='pass_through') then
    return 'policy_uncleared';
  end if;
  return 'ready';
end $$;

create function public.get_approved_estimate_price(p_estimate_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  calc public.estimate_calculations%rowtype;
  readiness text;
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  perform 1 from public.estimates where id=p_estimate_id for share;
  if not found then return jsonb_build_object('status','unavailable','final_customer_price',null); end if;
  select c.* into calc from public.estimate_calculations c
    where c.estimate_id=p_estimate_id and c.status='approved';
  if found then
    readiness := estimate_internal.publication_readiness(calc);
  elsif (
    select c.status='draft' and (c.completeness_status<>'complete' or c.override_customer_price is not null
      or jsonb_array_length(coalesce(c.calculation_snapshot->'warnings','[]'))>0)
    from public.estimate_calculations c where c.estimate_id=p_estimate_id
    order by c.calculation_version desc limit 1
  ) then
    readiness := 'review_required';
  else
    readiness := 'missing_approval';
  end if;
  return jsonb_build_object('status',readiness,
    'final_customer_price',case when readiness='ready' then calc.final_customer_price end);
end $$;

create function public.publish_final_estimate(p_estimate_id uuid,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  calc public.estimate_calculations%rowtype;
  policy estimate_internal.publication_pricing_policies%rowtype;
  calc_id uuid;
  reason text := nullif(btrim(p_payload->>'manual_reason'),'');
  amount text := btrim(p_payload->>'total_amount');
  readiness text;
  result jsonb;
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  perform 1 from public.estimates where id=p_estimate_id for update;
  if not found then raise exception 'FINAL_ESTIMATE_NOT_FOUND: Estimate not found.'; end if;
  if amount is null or amount !~ '^[0-9]{1,10}([.][0-9]{1,2})?$' or amount::numeric<=0 then
    raise exception 'FINAL_ESTIMATE_VALIDATION: Enter a positive currency amount.';
  end if;

  case p_payload->>'pricing_source'
  when 'manual' then
    if not public.is_admin() then
      raise exception 'FINAL_ESTIMATE_FORBIDDEN: Request owner or admin authorization for manual pricing.';
    end if;
    if reason is null or length(reason)>1000 or p_payload->>'calculation_id' is not null then
      raise exception 'FINAL_ESTIMATE_VALIDATION: Record a manual quote reason of up to 1,000 characters.';
    end if;
  when 'calculation' then
    if reason is not null then raise exception 'FINAL_ESTIMATE_VALIDATION: Choose one pricing source.'; end if;
    -- Office uses an approved price by estimate, without receiving a calculation ID.
    if p_payload->>'calculation_id' is not null and not public.is_admin() then raise insufficient_privilege; end if;
    calc_id := nullif(p_payload->>'calculation_id','')::uuid;
    select c.* into calc from public.estimate_calculations c
    where c.estimate_id=p_estimate_id and (c.status='approved' or calc_id is not null)
      and (calc_id is null or c.id=calc_id)
    for share of c;
    readiness := estimate_internal.publication_readiness(calc);
    case readiness
    when 'ready' then null;
    when 'missing_approval' then raise exception 'FINAL_ESTIMATE_VALIDATION: Request approval of current pricing.';
    when 'stale_approval' then raise exception 'FINAL_ESTIMATE_VALIDATION: Pricing is stale. Request a new calculation and approval.';
    when 'policy_uncleared' then raise exception 'FINAL_ESTIMATE_VALIDATION: This pricing policy has not cleared publication review.';
    else raise exception 'FINAL_ESTIMATE_VALIDATION: Approved pricing is unavailable or requires review.';
    end case;
    if calc.final_customer_price is distinct from amount::numeric then
      raise exception 'FINAL_ESTIMATE_VALIDATION: Final total must equal the approved customer price.';
    end if;
    select * into policy from estimate_internal.publication_pricing_policies p where p.rate_set_id=calc.rate_set_id;
  else
    raise exception 'FINAL_ESTIMATE_VALIDATION: Select approved calculation or authorized manual quote.';
  end case;

  result := estimate_internal.publish_final_estimate(p_estimate_id,p_payload);
  insert into estimate_internal.publication_pricing_audit values (
    (result->>'publication_id')::uuid, calc.id, calc.calculation_version, calc.rate_set_id,
    policy.approval_reference, reason, auth.uid(), estimate_internal.project_snapshot(p_estimate_id),amount::numeric);
  return result;
end $$;

-- Use the same lock order as publication before entering the existing final
-- decision routine. Token checks and exactly-once job creation stay in 027–029.
create function public.submit_final_estimate_decision(p_access_token text,p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  perform 1 from public.estimates e where e.id=(
    select p.estimate_id from public.estimate_publications p
    where p.access_token_hash=public.final_estimate_hash_token(btrim(p_access_token))
  ) for update;
  return estimate_internal.submit_final_estimate_decision(p_access_token,p_payload);
end $$;

create function estimate_internal.protect_accepted_publication()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if old.status='accepted' or old.decision='accepted' then
    raise exception 'FINAL_ESTIMATE_VALIDATION: Accepted publications are immutable.';
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
create trigger protect_accepted_publication before update or delete on public.estimate_publications
for each row execute function estimate_internal.protect_accepted_publication();

revoke all on all functions in schema estimate_internal from public, anon, authenticated;
revoke all on estimate_internal.calculation_approvals, estimate_internal.publication_pricing_policies,
  estimate_internal.publication_pricing_audit from public, anon, authenticated;
revoke all on function public.calculate_estimate_pricing(uuid,jsonb), public.upsert_estimate_actual_project_details(uuid,jsonb),
  public.approve_estimate_calculation(uuid,text,jsonb), public.publish_final_estimate(uuid,jsonb),
  public.get_approved_estimate_price(uuid),
  public.submit_final_estimate_decision(text,jsonb) from public, anon, authenticated;
grant execute on function public.calculate_estimate_pricing(uuid,jsonb), public.upsert_estimate_actual_project_details(uuid,jsonb),
  public.approve_estimate_calculation(uuid,text,jsonb), public.publish_final_estimate(uuid,jsonb),
  public.get_approved_estimate_price(uuid) to authenticated;
grant execute on function public.submit_final_estimate_decision(text,jsonb) to anon, authenticated;
commit;
