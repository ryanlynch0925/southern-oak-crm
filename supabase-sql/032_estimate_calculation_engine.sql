-- 032_estimate_calculation_engine.sql
-- Adds the backend estimate calculation engine foundation without introducing
-- UI, publication integration, or change-order workflows.

begin;

create or replace function public.estimate_total_measured_square_feet(
  sections jsonb
)
returns numeric
language sql
immutable
set search_path = public
as $$
  with normalized_sections as (
    select case
      when jsonb_typeof(coalesce(sections, '[]'::jsonb)) = 'array' then coalesce(sections, '[]'::jsonb)
      else '[]'::jsonb
    end as value
  )
  select coalesce(sum(
    case
      when jsonb_typeof(elem.value) <> 'object' then 0::numeric
      when elem.value ? 'square_feet'
           and jsonb_typeof(elem.value -> 'square_feet') = 'number'
      then (elem.value ->> 'square_feet')::numeric
      when elem.value ? 'length_ft'
           and jsonb_typeof(elem.value -> 'length_ft') = 'number'
           and elem.value ? 'width_ft'
           and jsonb_typeof(elem.value -> 'width_ft') = 'number'
      then ((elem.value ->> 'length_ft')::numeric * (elem.value ->> 'width_ft')::numeric)
      else 0::numeric
    end
  ), 0::numeric)
  from normalized_sections
  cross join lateral jsonb_array_elements(normalized_sections.value) as elem(value);
$$;

create or replace function public.estimate_total_measured_linear_feet(
  sections jsonb
)
returns numeric
language sql
immutable
set search_path = public
as $$
  with normalized_sections as (
    select case
      when jsonb_typeof(coalesce(sections, '[]'::jsonb)) = 'array' then coalesce(sections, '[]'::jsonb)
      else '[]'::jsonb
    end as value
  )
  select coalesce(sum(
    case
      when jsonb_typeof(elem.value) = 'object'
           and elem.value ? 'linear_feet'
           and jsonb_typeof(elem.value -> 'linear_feet') = 'number'
      then (elem.value ->> 'linear_feet')::numeric
      else 0::numeric
    end
  ), 0::numeric)
  from normalized_sections
  cross join lateral jsonb_array_elements(normalized_sections.value) as elem(value);
$$;

create or replace function public.estimate_measured_section_count(
  sections jsonb
)
returns integer
language sql
immutable
set search_path = public
as $$
  with normalized_sections as (
    select case
      when jsonb_typeof(coalesce(sections, '[]'::jsonb)) = 'array' then coalesce(sections, '[]'::jsonb)
      else '[]'::jsonb
    end as value
  )
  select coalesce(count(*), 0)::integer
  from normalized_sections
  cross join lateral jsonb_array_elements(normalized_sections.value) as elem(value)
  where jsonb_typeof(elem.value) = 'object';
$$;

create or replace function public.estimate_total_measured_concrete_cubic_yards(
  sections jsonb,
  default_thickness_in numeric,
  waste_pct numeric
)
returns numeric
language sql
immutable
set search_path = public
as $$
  with normalized_sections as (
    select case
      when jsonb_typeof(coalesce(sections, '[]'::jsonb)) = 'array' then coalesce(sections, '[]'::jsonb)
      else '[]'::jsonb
    end as value
  ),
  section_values as (
    select
      case
        when jsonb_typeof(elem.value) <> 'object' then 0::numeric
        else (
          case
            when elem.value ? 'square_feet'
                 and jsonb_typeof(elem.value -> 'square_feet') = 'number'
            then (elem.value ->> 'square_feet')::numeric
            when elem.value ? 'length_ft'
                 and jsonb_typeof(elem.value -> 'length_ft') = 'number'
                 and elem.value ? 'width_ft'
                 and jsonb_typeof(elem.value -> 'width_ft') = 'number'
            then ((elem.value ->> 'length_ft')::numeric * (elem.value ->> 'width_ft')::numeric)
            else 0::numeric
          end
        ) * greatest(
          coalesce(
            case
              when elem.value ? 'thickness_in'
                   and jsonb_typeof(elem.value -> 'thickness_in') = 'number'
                   and (elem.value ->> 'thickness_in')::numeric > 0
              then (elem.value ->> 'thickness_in')::numeric
              else null::numeric
            end,
            case
              when default_thickness_in is not null and default_thickness_in > 0
              then default_thickness_in
              else null::numeric
            end,
            0::numeric
          ),
          0::numeric
        ) / 12::numeric / 27::numeric
      end as cubic_yards
    from normalized_sections
    cross join lateral jsonb_array_elements(normalized_sections.value) as elem(value)
  )
  select round(
    coalesce(sum(section_values.cubic_yards), 0::numeric)
    * (1::numeric + greatest(coalesce(waste_pct, 0::numeric), 0::numeric)),
    6
  )
  from section_values;
$$;

create or replace function public.normalize_estimate_percentage_value(
  raw_value numeric,
  field_label text
)
returns numeric
language plpgsql
immutable
set search_path = public
as $$
declare
  normalized_value numeric;
begin
  if raw_value is null then
    return null;
  end if;

  normalized_value := raw_value;

  if normalized_value > 1 and normalized_value <= 100 then
    normalized_value := normalized_value / 100;
  end if;

  if normalized_value < 0 or normalized_value >= 1 then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: % must be between 0 and 1 exclusive after normalization.', coalesce(field_label, 'percentage');
  end if;

  return normalized_value;
end;
$$;

create or replace function public.get_estimate_rate_config_amount(
  p_rate_set_id uuid,
  p_rate_key text
)
returns numeric
language sql
stable
set search_path = public
as $$
  select eri.rate_amount
  from public.estimate_rate_items eri
  where eri.rate_set_id = p_rate_set_id
    and eri.rate_key = p_rate_key
    and eri.project_type is null
  order by eri.created_at desc
  limit 1;
$$;

revoke all on function public.estimate_total_measured_square_feet(jsonb) from public;
revoke all on function public.estimate_total_measured_square_feet(jsonb) from anon;
revoke all on function public.estimate_total_measured_square_feet(jsonb) from authenticated;

revoke all on function public.estimate_total_measured_linear_feet(jsonb) from public;
revoke all on function public.estimate_total_measured_linear_feet(jsonb) from anon;
revoke all on function public.estimate_total_measured_linear_feet(jsonb) from authenticated;

revoke all on function public.estimate_measured_section_count(jsonb) from public;
revoke all on function public.estimate_measured_section_count(jsonb) from anon;
revoke all on function public.estimate_measured_section_count(jsonb) from authenticated;

revoke all on function public.estimate_total_measured_concrete_cubic_yards(jsonb, numeric, numeric) from public;
revoke all on function public.estimate_total_measured_concrete_cubic_yards(jsonb, numeric, numeric) from anon;
revoke all on function public.estimate_total_measured_concrete_cubic_yards(jsonb, numeric, numeric) from authenticated;

revoke all on function public.normalize_estimate_percentage_value(numeric, text) from public;
revoke all on function public.normalize_estimate_percentage_value(numeric, text) from anon;
revoke all on function public.normalize_estimate_percentage_value(numeric, text) from authenticated;

revoke all on function public.get_estimate_rate_config_amount(uuid, text) from public;
revoke all on function public.get_estimate_rate_config_amount(uuid, text) from anon;
revoke all on function public.get_estimate_rate_config_amount(uuid, text) from authenticated;

create table if not exists public.estimate_calculations (
  id uuid primary key default gen_random_uuid(),
  estimate_id uuid not null,
  calculation_version integer not null,
  rate_set_id uuid not null,
  status text not null default 'draft',
  pricing_mode text not null,
  payment_method text not null,
  target_margin_pct numeric,
  processing_fee_pct numeric,
  contingency_pct numeric,
  overhead_pct numeric,
  direct_cost_subtotal numeric,
  contingency_amount numeric,
  overhead_amount numeric,
  total_estimated_cost numeric,
  exact_selling_price numeric,
  minimum_charge numeric,
  minimum_applied boolean not null default false,
  rounded_customer_price numeric,
  override_customer_price numeric,
  override_reason text,
  final_customer_price numeric not null,
  gross_profit_amount numeric,
  gross_margin_pct numeric,
  completeness_status text not null,
  missing_inputs jsonb not null default '[]'::jsonb,
  input_snapshot jsonb not null default '{}'::jsonb,
  calculation_snapshot jsonb not null default '{}'::jsonb,
  approved_at timestamptz,
  approved_by uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid,
  updated_by uuid
);

alter table public.estimate_calculations
  add column if not exists estimate_id uuid,
  add column if not exists calculation_version integer,
  add column if not exists rate_set_id uuid,
  add column if not exists status text,
  add column if not exists pricing_mode text,
  add column if not exists payment_method text,
  add column if not exists target_margin_pct numeric,
  add column if not exists processing_fee_pct numeric,
  add column if not exists contingency_pct numeric,
  add column if not exists overhead_pct numeric,
  add column if not exists direct_cost_subtotal numeric,
  add column if not exists contingency_amount numeric,
  add column if not exists overhead_amount numeric,
  add column if not exists total_estimated_cost numeric,
  add column if not exists exact_selling_price numeric,
  add column if not exists minimum_charge numeric,
  add column if not exists minimum_applied boolean not null default false,
  add column if not exists rounded_customer_price numeric,
  add column if not exists override_customer_price numeric,
  add column if not exists override_reason text,
  add column if not exists final_customer_price numeric,
  add column if not exists gross_profit_amount numeric,
  add column if not exists gross_margin_pct numeric,
  add column if not exists completeness_status text,
  add column if not exists missing_inputs jsonb,
  add column if not exists input_snapshot jsonb,
  add column if not exists calculation_snapshot jsonb,
  add column if not exists approved_at timestamptz,
  add column if not exists approved_by uuid,
  add column if not exists created_at timestamptz not null default now(),
  add column if not exists updated_at timestamptz not null default now(),
  add column if not exists created_by uuid,
  add column if not exists updated_by uuid;

update public.estimate_calculations
set
  status = coalesce(status, 'draft'),
  minimum_applied = coalesce(minimum_applied, false),
  missing_inputs = coalesce(missing_inputs, '[]'::jsonb),
  input_snapshot = coalesce(input_snapshot, '{}'::jsonb),
  calculation_snapshot = coalesce(calculation_snapshot, '{}'::jsonb),
  completeness_status = coalesce(completeness_status, 'incomplete')
where status is null
   or minimum_applied is null
   or missing_inputs is null
   or input_snapshot is null
   or calculation_snapshot is null
   or completeness_status is null;

alter table public.estimate_calculations
  alter column estimate_id set not null,
  alter column calculation_version set not null,
  alter column rate_set_id set not null,
  alter column status set default 'draft',
  alter column status set not null,
  alter column minimum_applied set default false,
  alter column minimum_applied set not null,
  alter column final_customer_price set not null,
  alter column completeness_status set not null,
  alter column missing_inputs set default '[]'::jsonb,
  alter column missing_inputs set not null,
  alter column input_snapshot set default '{}'::jsonb,
  alter column input_snapshot set not null,
  alter column calculation_snapshot set default '{}'::jsonb,
  alter column calculation_snapshot set not null,
  alter column created_at set default now(),
  alter column created_at set not null,
  alter column updated_at set default now(),
  alter column updated_at set not null;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_estimate_id_fkey'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      drop constraint estimate_calculations_estimate_id_fkey;
  end if;

  alter table public.estimate_calculations
    add constraint estimate_calculations_estimate_id_fkey
    foreign key (estimate_id)
    references public.estimates(id)
    on delete cascade;
end;
$$;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_rate_set_id_fkey'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      drop constraint estimate_calculations_rate_set_id_fkey;
  end if;

  alter table public.estimate_calculations
    add constraint estimate_calculations_rate_set_id_fkey
    foreign key (rate_set_id)
    references public.estimate_rate_sets(id);
end;
$$;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_approved_by_fkey'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      drop constraint estimate_calculations_approved_by_fkey;
  end if;

  alter table public.estimate_calculations
    add constraint estimate_calculations_approved_by_fkey
    foreign key (approved_by)
    references public.profiles(id);
end;
$$;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_created_by_fkey'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      drop constraint estimate_calculations_created_by_fkey;
  end if;

  alter table public.estimate_calculations
    add constraint estimate_calculations_created_by_fkey
    foreign key (created_by)
    references public.profiles(id)
    on delete set null;
end;
$$;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_updated_by_fkey'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      drop constraint estimate_calculations_updated_by_fkey;
  end if;

  alter table public.estimate_calculations
    add constraint estimate_calculations_updated_by_fkey
    foreign key (updated_by)
    references public.profiles(id)
    on delete set null;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_status_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_status_check
      check (status in ('draft', 'approved', 'superseded'));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_pricing_mode_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_pricing_mode_check
      check (pricing_mode in ('cost_based', 'fallback'));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_payment_method_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_payment_method_check
      check (payment_method in ('cash', 'check', 'ach', 'card'));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_completeness_status_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_completeness_status_check
      check (completeness_status in ('complete', 'incomplete'));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_calculation_version_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_calculation_version_check
      check (calculation_version > 0);
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_target_margin_pct_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_target_margin_pct_check
      check (target_margin_pct is null or (target_margin_pct >= 0 and target_margin_pct < 1));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_processing_fee_pct_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_processing_fee_pct_check
      check (processing_fee_pct is null or (processing_fee_pct >= 0 and processing_fee_pct < 1));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_contingency_pct_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_contingency_pct_check
      check (contingency_pct is null or (contingency_pct >= 0 and contingency_pct < 1));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_overhead_pct_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_overhead_pct_check
      check (overhead_pct is null or (overhead_pct >= 0 and overhead_pct < 1));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_nonnegative_amounts_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_nonnegative_amounts_check
      check (
        (direct_cost_subtotal is null or direct_cost_subtotal >= 0)
        and (contingency_amount is null or contingency_amount >= 0)
        and (overhead_amount is null or overhead_amount >= 0)
        and (total_estimated_cost is null or total_estimated_cost >= 0)
        and (exact_selling_price is null or exact_selling_price >= 0)
        and (minimum_charge is null or minimum_charge >= 0)
        and (rounded_customer_price is null or rounded_customer_price >= 0)
        and (override_customer_price is null or override_customer_price >= 0)
        and final_customer_price >= 0
      );
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_override_reason_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_override_reason_check
      check (
        override_customer_price is null
        or char_length(btrim(coalesce(override_reason, ''))) > 0
      );
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_missing_inputs_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_missing_inputs_check
      check (jsonb_typeof(missing_inputs) = 'array');
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_input_snapshot_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_input_snapshot_check
      check (jsonb_typeof(input_snapshot) = 'object');
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_calculation_snapshot_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_calculation_snapshot_check
      check (jsonb_typeof(calculation_snapshot) = 'object');
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculations_approval_audit_check'
      and conrelid = 'public.estimate_calculations'::regclass
  ) then
    alter table public.estimate_calculations
      add constraint estimate_calculations_approval_audit_check
      check (
        (
          status = 'draft'
          and approved_at is null
          and approved_by is null
        )
        or (
          status in ('approved', 'superseded')
          and approved_at is not null
          and approved_by is not null
        )
      );
  end if;
end;
$$;

create unique index if not exists estimate_calculations_estimate_version_unique_idx
  on public.estimate_calculations (estimate_id, calculation_version);

create unique index if not exists estimate_calculations_one_approved_unique_idx
  on public.estimate_calculations (estimate_id)
  where status = 'approved';

create index if not exists estimate_calculations_estimate_created_idx
  on public.estimate_calculations (estimate_id, created_at desc);

create table if not exists public.estimate_calculation_line_items (
  id uuid primary key default gen_random_uuid(),
  calculation_id uuid not null,
  sort_order integer not null default 0,
  line_key text,
  label text not null,
  cost_category text not null,
  source_type text not null,
  quantity numeric,
  unit text,
  cost_rate numeric,
  extended_cost numeric not null,
  rate_item_id uuid,
  notes text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);

alter table public.estimate_calculation_line_items
  add column if not exists calculation_id uuid,
  add column if not exists sort_order integer not null default 0,
  add column if not exists line_key text,
  add column if not exists label text,
  add column if not exists cost_category text,
  add column if not exists source_type text,
  add column if not exists quantity numeric,
  add column if not exists unit text,
  add column if not exists cost_rate numeric,
  add column if not exists extended_cost numeric,
  add column if not exists rate_item_id uuid,
  add column if not exists notes text,
  add column if not exists metadata jsonb,
  add column if not exists created_at timestamptz not null default now();

update public.estimate_calculation_line_items
set metadata = '{}'::jsonb
where metadata is null;

alter table public.estimate_calculation_line_items
  alter column calculation_id set not null,
  alter column sort_order set default 0,
  alter column sort_order set not null,
  alter column label set not null,
  alter column cost_category set not null,
  alter column source_type set not null,
  alter column extended_cost set not null,
  alter column metadata set default '{}'::jsonb,
  alter column metadata set not null,
  alter column created_at set default now(),
  alter column created_at set not null;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_calculation_id_fkey'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      drop constraint estimate_calculation_line_items_calculation_id_fkey;
  end if;

  alter table public.estimate_calculation_line_items
    add constraint estimate_calculation_line_items_calculation_id_fkey
    foreign key (calculation_id)
    references public.estimate_calculations(id)
    on delete cascade;
end;
$$;

do $$
begin
  if exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_rate_item_id_fkey'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      drop constraint estimate_calculation_line_items_rate_item_id_fkey;
  end if;

  alter table public.estimate_calculation_line_items
    add constraint estimate_calculation_line_items_rate_item_id_fkey
    foreign key (rate_item_id)
    references public.estimate_rate_items(id);
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_line_key_check'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      add constraint estimate_calculation_line_items_line_key_check
      check (line_key is null or char_length(btrim(line_key)) > 0);
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_label_check'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      add constraint estimate_calculation_line_items_label_check
      check (char_length(btrim(label)) > 0);
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_cost_category_check'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      add constraint estimate_calculation_line_items_cost_category_check
      check (cost_category in ('materials', 'labor', 'equipment', 'subcontractors', 'disposal_fees', 'other'));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_source_type_check'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      add constraint estimate_calculation_line_items_source_type_check
      check (source_type in ('rate_book', 'actual_job_cost', 'manual_input', 'calculated_quantity'));
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_nonnegative_values_check'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      add constraint estimate_calculation_line_items_nonnegative_values_check
      check (
        (quantity is null or quantity >= 0)
        and (cost_rate is null or cost_rate >= 0)
        and extended_cost >= 0
      );
  end if;
end;
$$;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'estimate_calculation_line_items_metadata_check'
      and conrelid = 'public.estimate_calculation_line_items'::regclass
  ) then
    alter table public.estimate_calculation_line_items
      add constraint estimate_calculation_line_items_metadata_check
      check (jsonb_typeof(metadata) = 'object');
  end if;
end;
$$;

create index if not exists estimate_calculation_line_items_calculation_sort_idx
  on public.estimate_calculation_line_items (calculation_id, sort_order, created_at);

alter table public.estimate_calculations enable row level security;
alter table public.estimate_calculation_line_items enable row level security;

drop policy if exists "Operational users can view estimate calculations" on public.estimate_calculations;
drop policy if exists "Operational users can view estimate calculation line items" on public.estimate_calculation_line_items;

create policy "Operational users can view estimate calculations"
on public.estimate_calculations
for select
to authenticated
using (public.can_manage_operations());

create policy "Operational users can view estimate calculation line items"
on public.estimate_calculation_line_items
for select
to authenticated
using (public.can_manage_operations());

revoke all on table public.estimate_calculations from public;
revoke all on table public.estimate_calculations from anon;
revoke all on table public.estimate_calculations from authenticated;
grant select on table public.estimate_calculations to authenticated;

revoke all on table public.estimate_calculation_line_items from public;
revoke all on table public.estimate_calculation_line_items from anon;
revoke all on table public.estimate_calculation_line_items from authenticated;
grant select on table public.estimate_calculation_line_items to authenticated;

drop trigger if exists set_estimate_calculations_updated_at on public.estimate_calculations;
create trigger set_estimate_calculations_updated_at
before update on public.estimate_calculations
for each row
execute function public.set_updated_at();

create or replace function public.enforce_estimate_calculation_lifecycle()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if tg_op = 'DELETE' then
    if old.status <> 'draft' then
      raise exception 'ESTIMATE_CALCULATION_LIFECYCLE: Approved or superseded calculations cannot be deleted.';
    end if;

    return old;
  end if;

  if old.status = 'draft' and new.status = 'approved' then
    if new.estimate_id is distinct from old.estimate_id
       or new.calculation_version is distinct from old.calculation_version
       or new.rate_set_id is distinct from old.rate_set_id
       or new.pricing_mode is distinct from old.pricing_mode
       or new.payment_method is distinct from old.payment_method
       or new.target_margin_pct is distinct from old.target_margin_pct
       or new.processing_fee_pct is distinct from old.processing_fee_pct
       or new.contingency_pct is distinct from old.contingency_pct
       or new.overhead_pct is distinct from old.overhead_pct
       or new.direct_cost_subtotal is distinct from old.direct_cost_subtotal
       or new.contingency_amount is distinct from old.contingency_amount
       or new.overhead_amount is distinct from old.overhead_amount
       or new.total_estimated_cost is distinct from old.total_estimated_cost
       or new.exact_selling_price is distinct from old.exact_selling_price
       or new.minimum_charge is distinct from old.minimum_charge
       or new.minimum_applied is distinct from old.minimum_applied
       or new.rounded_customer_price is distinct from old.rounded_customer_price
       or new.override_customer_price is distinct from old.override_customer_price
       or new.override_reason is distinct from old.override_reason
       or new.final_customer_price is distinct from old.final_customer_price
       or new.gross_profit_amount is distinct from old.gross_profit_amount
       or new.gross_margin_pct is distinct from old.gross_margin_pct
       or new.completeness_status is distinct from old.completeness_status
       or new.missing_inputs is distinct from old.missing_inputs
       or new.input_snapshot is distinct from old.input_snapshot
       or new.calculation_snapshot is distinct from old.calculation_snapshot
       or new.created_by is distinct from old.created_by
    then
      raise exception 'ESTIMATE_CALCULATION_LIFECYCLE: Draft calculations cannot change core values during approval.';
    end if;

    if new.approved_at is null or new.approved_by is null then
      raise exception 'ESTIMATE_CALCULATION_LIFECYCLE: approved_at and approved_by are required when approving a calculation.';
    end if;

    return new;
  end if;

  if old.status = 'approved' then
    if new.status <> 'approved' and new.status <> 'superseded' then
      raise exception 'ESTIMATE_CALCULATION_LIFECYCLE: Approved calculations may only transition to superseded.';
    end if;

    if new.estimate_id is distinct from old.estimate_id
       or new.calculation_version is distinct from old.calculation_version
       or new.rate_set_id is distinct from old.rate_set_id
       or new.pricing_mode is distinct from old.pricing_mode
       or new.payment_method is distinct from old.payment_method
       or new.target_margin_pct is distinct from old.target_margin_pct
       or new.processing_fee_pct is distinct from old.processing_fee_pct
       or new.contingency_pct is distinct from old.contingency_pct
       or new.overhead_pct is distinct from old.overhead_pct
       or new.direct_cost_subtotal is distinct from old.direct_cost_subtotal
       or new.contingency_amount is distinct from old.contingency_amount
       or new.overhead_amount is distinct from old.overhead_amount
       or new.total_estimated_cost is distinct from old.total_estimated_cost
       or new.exact_selling_price is distinct from old.exact_selling_price
       or new.minimum_charge is distinct from old.minimum_charge
       or new.minimum_applied is distinct from old.minimum_applied
       or new.rounded_customer_price is distinct from old.rounded_customer_price
       or new.override_customer_price is distinct from old.override_customer_price
       or new.override_reason is distinct from old.override_reason
       or new.final_customer_price is distinct from old.final_customer_price
       or new.gross_profit_amount is distinct from old.gross_profit_amount
       or new.gross_margin_pct is distinct from old.gross_margin_pct
       or new.completeness_status is distinct from old.completeness_status
       or new.missing_inputs is distinct from old.missing_inputs
       or new.input_snapshot is distinct from old.input_snapshot
       or new.calculation_snapshot is distinct from old.calculation_snapshot
       or new.approved_at is distinct from old.approved_at
       or new.approved_by is distinct from old.approved_by
       or new.created_by is distinct from old.created_by
    then
      raise exception 'ESTIMATE_CALCULATION_LIFECYCLE: Approved calculations are immutable except for superseding status.';
    end if;

    return new;
  end if;

  if old.status = 'superseded' then
    if new.status <> 'superseded'
       or new.estimate_id is distinct from old.estimate_id
       or new.calculation_version is distinct from old.calculation_version
       or new.rate_set_id is distinct from old.rate_set_id
       or new.pricing_mode is distinct from old.pricing_mode
       or new.payment_method is distinct from old.payment_method
       or new.target_margin_pct is distinct from old.target_margin_pct
       or new.processing_fee_pct is distinct from old.processing_fee_pct
       or new.contingency_pct is distinct from old.contingency_pct
       or new.overhead_pct is distinct from old.overhead_pct
       or new.direct_cost_subtotal is distinct from old.direct_cost_subtotal
       or new.contingency_amount is distinct from old.contingency_amount
       or new.overhead_amount is distinct from old.overhead_amount
       or new.total_estimated_cost is distinct from old.total_estimated_cost
       or new.exact_selling_price is distinct from old.exact_selling_price
       or new.minimum_charge is distinct from old.minimum_charge
       or new.minimum_applied is distinct from old.minimum_applied
       or new.rounded_customer_price is distinct from old.rounded_customer_price
       or new.override_customer_price is distinct from old.override_customer_price
       or new.override_reason is distinct from old.override_reason
       or new.final_customer_price is distinct from old.final_customer_price
       or new.gross_profit_amount is distinct from old.gross_profit_amount
       or new.gross_margin_pct is distinct from old.gross_margin_pct
       or new.completeness_status is distinct from old.completeness_status
       or new.missing_inputs is distinct from old.missing_inputs
       or new.input_snapshot is distinct from old.input_snapshot
       or new.calculation_snapshot is distinct from old.calculation_snapshot
       or new.approved_at is distinct from old.approved_at
       or new.approved_by is distinct from old.approved_by
       or new.created_by is distinct from old.created_by
    then
      raise exception 'ESTIMATE_CALCULATION_LIFECYCLE: Superseded calculations are historically immutable.';
    end if;
  end if;

  return new;
end;
$$;

revoke all on function public.enforce_estimate_calculation_lifecycle() from public;
revoke all on function public.enforce_estimate_calculation_lifecycle() from anon;
revoke all on function public.enforce_estimate_calculation_lifecycle() from authenticated;

drop trigger if exists estimate_calculations_lifecycle_guard on public.estimate_calculations;
create trigger estimate_calculations_lifecycle_guard
before update or delete on public.estimate_calculations
for each row
execute function public.enforce_estimate_calculation_lifecycle();

create or replace function public.enforce_estimate_calculation_line_item_mutability()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
declare
  target_calculation_id uuid;
  target_status text;
begin
  if tg_op = 'UPDATE' and new.calculation_id is distinct from old.calculation_id then
    raise exception 'ESTIMATE_CALCULATION_LINE_ITEMS: Line items cannot be moved between calculations.';
  end if;

  target_calculation_id := case when tg_op = 'DELETE' then old.calculation_id else new.calculation_id end;

  select status
  into target_status
  from public.estimate_calculations
  where id = target_calculation_id;

  if not found then
    raise exception 'ESTIMATE_CALCULATION_LINE_ITEMS: Parent calculation could not be found.';
  end if;

  if target_status in ('approved', 'superseded') then
    raise exception 'ESTIMATE_CALCULATION_LINE_ITEMS: Line items for approved or superseded calculations are immutable.';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

revoke all on function public.enforce_estimate_calculation_line_item_mutability() from public;
revoke all on function public.enforce_estimate_calculation_line_item_mutability() from anon;
revoke all on function public.enforce_estimate_calculation_line_item_mutability() from authenticated;

drop trigger if exists estimate_calculation_line_items_lifecycle_guard on public.estimate_calculation_line_items;
create trigger estimate_calculation_line_items_lifecycle_guard
before insert or update or delete on public.estimate_calculation_line_items
for each row
execute function public.enforce_estimate_calculation_line_item_mutability();

create or replace function public.calculate_estimate_pricing(
  p_estimate_id uuid,
  p_payload jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  caller_id uuid := auth.uid();
  caller_is_admin boolean := public.is_admin();
  normalized_payload jsonb := coalesce(p_payload, '{}'::jsonb);
  estimate_record record;
  actual_record public.estimate_actual_project_details%rowtype;
  active_rate_set_record public.estimate_rate_sets%rowtype;
  calculation_record public.estimate_calculations%rowtype;
  next_version integer;
  calc_now timestamptz := clock_timestamp();
  georgia_business_date date := timezone('America/New_York', calc_now)::date;
  payment_method_value text;
  requested_margin_pct numeric;
  target_margin_pct numeric;
  default_margin_pct numeric;
  contingency_pct numeric;
  overhead_pct numeric;
  processing_fee_pct numeric := 0;
  concrete_waste_pct numeric := 0;
  concrete_cubic_yards numeric := 0;
  minimum_job_price numeric;
  rounding_increment numeric;
  raw_config_value numeric;
  raw_text text;
  raw_override_customer_price text;
  override_customer_price numeric;
  override_reason text;
  exact_selling_price numeric;
  rounded_customer_price numeric;
  minimum_adjusted_price numeric;
  final_customer_price numeric;
  minimum_applied boolean := false;
  direct_cost_subtotal numeric := 0;
  contingency_amount numeric;
  overhead_amount numeric;
  total_estimated_cost numeric;
  gross_profit_amount numeric;
  gross_margin_pct numeric;
  pricing_mode_value text := 'cost_based';
  completeness_status_value text := 'complete';
  measured_square_feet numeric := 0;
  measured_linear_feet numeric := 0;
  measured_section_count integer := 0;
  required_input_keys text[] := array[]::text[];
  provided_input_keys text[] := array[]::text[];
  allowed_margin_values numeric[] := array[]::numeric[];
  missing_inputs jsonb := '[]'::jsonb;
  warnings jsonb := '[]'::jsonb;
  prepared_cost_line_items jsonb := '[]'::jsonb;
  prepared_fallback_line_items jsonb := '[]'::jsonb;
  customer_summary_lines jsonb := '[]'::jsonb;
  normalized_customer_summary_lines jsonb := '[]'::jsonb;
  manual_cost_lines jsonb := coalesce(normalized_payload -> 'manual_cost_lines', '[]'::jsonb);
  cost_rate_item record;
  manual_line jsonb;
  manual_rate_item public.estimate_rate_items%rowtype;
  fallback_rate_item record;
  normalized_line_key text;
  normalized_line_label text;
  normalized_cost_category text;
  normalized_source_type text;
  normalized_line_unit text;
  normalized_line_notes text;
  normalized_line_metadata jsonb;
  normalized_line_rate_item_id uuid;
  normalized_line_quantity numeric;
  normalized_line_cost_rate numeric;
  normalized_line_extended_cost numeric;
  normalized_line_sort_order integer;
  normalized_line_coverage_keys text[] := array[]::text[];
  measured_section record;
  measured_section_square_feet numeric;
  measured_section_thickness numeric;
  measured_section_label text;
  summary_line jsonb;
  normalized_summary_label text;
  normalized_summary_description text;
  normalized_summary_amount numeric;
  cost_quantity_source text;
  cost_trigger_flag text;
  cost_project_detail_key text;
  cost_percentage_base text;
  cost_requirement_key text;
  cost_quantity numeric;
  cost_extended_cost numeric;
  cost_cost_category text;
  cost_line_sort integer := 0;
  generated_cost_running_total numeric := 0;
  generated_cost_line_count integer := 0;
  fallback_quantity_source text;
  fallback_trigger_flag text;
  fallback_project_detail_key text;
  fallback_percentage_base text;
  fallback_requirement_key text;
  fallback_customer_summary_label text;
  fallback_cost_category text;
  fallback_role text;
  fallback_quantity numeric;
  fallback_extended_price numeric;
  fallback_running_total numeric := 0;
  fallback_line_sort integer := 0;
  fallback_base_applied boolean := false;
  denominator numeric;
  processing_cost numeric;
  rate_set_snapshot jsonb;
  input_snapshot jsonb;
  calculation_snapshot jsonb;
  inserted_line jsonb;
begin
  if not public.can_manage_operations() then
    raise exception 'ESTIMATE_CALCULATION_FORBIDDEN: You do not have permission to calculate estimate pricing.';
  end if;

  if p_estimate_id is null then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Estimate ID is required.';
  end if;

  if p_payload is not null and jsonb_typeof(p_payload) <> 'object' then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Payload must be a JSON object.';
  end if;

  select
    e.id,
    e.job_type,
    e.description
  into estimate_record
  from public.estimates e
  where e.id = p_estimate_id
  for update;

  if not found then
    raise exception 'ESTIMATE_CALCULATION_NOT_FOUND: The estimate could not be found.';
  end if;

  select *
  into actual_record
  from public.estimate_actual_project_details
  where estimate_id = p_estimate_id;

  if not found then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Actual project details are required before calculating estimate pricing.';
  end if;

  select *
  into active_rate_set_record
  from public.estimate_rate_sets
  where status = 'active'
  order by effective_from desc nulls last, created_at desc
  limit 1
  for update;

  if not found then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: An active estimate rate set is required before calculating pricing.';
  end if;

  if jsonb_typeof(manual_cost_lines) <> 'array' then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: manual_cost_lines must be a JSON array.';
  end if;

  customer_summary_lines := coalesce(normalized_payload -> 'customer_summary_lines', '[]'::jsonb);
  if jsonb_typeof(customer_summary_lines) <> 'array' then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: customer_summary_lines must be a JSON array.';
  end if;

  payment_method_value := lower(nullif(trim(coalesce(normalized_payload ->> 'payment_method', '')), ''));
  if payment_method_value is null or payment_method_value not in ('cash', 'check', 'ach', 'card') then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: payment_method must be cash, check, ach, or card.';
  end if;

  raw_text := nullif(trim(coalesce(normalized_payload ->> 'target_margin_pct', '')), '');
  if raw_text is not null then
    if raw_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: target_margin_pct must be numeric.';
    end if;

    requested_margin_pct := public.normalize_estimate_percentage_value(raw_text::numeric, 'target margin');
  else
    requested_margin_pct := null;
  end if;

  raw_override_customer_price := nullif(trim(coalesce(normalized_payload ->> 'override_customer_price', '')), '');
  if raw_override_customer_price is not null then
    if raw_override_customer_price !~ '^-?[0-9]+([.][0-9]{1,2})?$' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: override_customer_price must be a valid currency amount.';
    end if;

    override_customer_price := raw_override_customer_price::numeric;
    if override_customer_price < 0 then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: override_customer_price cannot be negative.';
    end if;
  else
    override_customer_price := null;
  end if;

  override_reason := nullif(trim(coalesce(normalized_payload ->> 'override_reason', '')), '');

  if override_customer_price is not null and not caller_is_admin then
    raise exception 'ESTIMATE_CALCULATION_FORBIDDEN: Only owner/admin users may override the final customer price.';
  end if;

  if override_customer_price is not null and override_reason is null then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: override_reason is required when overriding the customer price.';
  end if;

  measured_square_feet := public.estimate_total_measured_square_feet(actual_record.measured_sections);
  measured_linear_feet := public.estimate_total_measured_linear_feet(actual_record.measured_sections);
  measured_section_count := public.estimate_measured_section_count(actual_record.measured_sections);

  raw_config_value := public.get_estimate_rate_config_amount(active_rate_set_record.id, 'config.default_margin_pct');
  if raw_config_value is null then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'config.default_margin_pct',
        'message', 'The active rate set is missing config.default_margin_pct.',
        'source', 'rate_set'
      )
    );
  else
    default_margin_pct := public.normalize_estimate_percentage_value(raw_config_value, 'default margin');
  end if;

  raw_config_value := public.get_estimate_rate_config_amount(active_rate_set_record.id, 'config.contingency_pct');
  if raw_config_value is null then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'config.contingency_pct',
        'message', 'The active rate set is missing config.contingency_pct.',
        'source', 'rate_set'
      )
    );
  else
    contingency_pct := public.normalize_estimate_percentage_value(raw_config_value, 'contingency percentage');
  end if;

  raw_config_value := public.get_estimate_rate_config_amount(active_rate_set_record.id, 'config.overhead_pct');
  if raw_config_value is null then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'config.overhead_pct',
        'message', 'The active rate set is missing config.overhead_pct.',
        'source', 'rate_set'
      )
    );
  else
    overhead_pct := public.normalize_estimate_percentage_value(raw_config_value, 'overhead percentage');
  end if;

  raw_config_value := public.get_estimate_rate_config_amount(active_rate_set_record.id, 'config.concrete_waste_pct');
  if raw_config_value is null then
    if measured_square_feet > 0
       or measured_section_count > 0
       or actual_record.actual_thickness_in is not null
    then
      missing_inputs := missing_inputs || jsonb_build_array(
        jsonb_build_object(
          'key', 'config.concrete_waste_pct',
          'message', 'The active rate set is missing config.concrete_waste_pct.',
          'source', 'rate_set'
        )
      );
    end if;
  else
    concrete_waste_pct := public.normalize_estimate_percentage_value(raw_config_value, 'concrete waste percentage');
  end if;

  raw_config_value := public.get_estimate_rate_config_amount(active_rate_set_record.id, 'config.card_processing_pct');
  if payment_method_value = 'card' then
    if raw_config_value is null then
      missing_inputs := missing_inputs || jsonb_build_array(
        jsonb_build_object(
          'key', 'config.card_processing_pct',
          'message', 'The active rate set is missing config.card_processing_pct.',
          'source', 'rate_set'
        )
      );
    else
      processing_fee_pct := public.normalize_estimate_percentage_value(raw_config_value, 'card processing percentage');
    end if;
  elsif raw_config_value is not null then
    processing_fee_pct := public.normalize_estimate_percentage_value(raw_config_value, 'card processing percentage');
  else
    processing_fee_pct := 0;
  end if;

  raw_config_value := public.get_estimate_rate_config_amount(active_rate_set_record.id, 'config.minimum_job_price');
  if raw_config_value is null then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'config.minimum_job_price',
        'message', 'The active rate set is missing config.minimum_job_price.',
        'source', 'rate_set'
      )
    );
  else
    minimum_job_price := raw_config_value;
    if minimum_job_price < 0 then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: config.minimum_job_price cannot be negative.';
    end if;
  end if;

  raw_config_value := public.get_estimate_rate_config_amount(active_rate_set_record.id, 'config.rounding_increment');
  if raw_config_value is null then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'config.rounding_increment',
        'message', 'The active rate set is missing config.rounding_increment.',
        'source', 'rate_set'
      )
    );
  else
    rounding_increment := raw_config_value;
    if rounding_increment <= 0 then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: config.rounding_increment must be greater than zero.';
    end if;
  end if;

  concrete_cubic_yards := public.estimate_total_measured_concrete_cubic_yards(
    actual_record.measured_sections,
    actual_record.actual_thickness_in,
    concrete_waste_pct
  );

  select coalesce(array_agg(public.normalize_estimate_percentage_value(rate_amount, rate_key) order by rate_amount), array[]::numeric[])
  into allowed_margin_values
  from public.estimate_rate_items
  where rate_set_id = active_rate_set_record.id
    and rate_key like 'config.allowed_margin_pct.owner_admin.%'
    and project_type is null;

  target_margin_pct := coalesce(requested_margin_pct, default_margin_pct);

  if target_margin_pct is null then
    target_margin_pct := 0;
  end if;

  if not caller_is_admin then
    if requested_margin_pct is not null
       and default_margin_pct is not null
       and requested_margin_pct is distinct from default_margin_pct
    then
      raise exception 'ESTIMATE_CALCULATION_FORBIDDEN: Only owner/admin users may change the configured default margin.';
    end if;

    target_margin_pct := coalesce(default_margin_pct, target_margin_pct);
  elsif requested_margin_pct is not null then
    if requested_margin_pct is distinct from default_margin_pct
       and not (requested_margin_pct = any(coalesce(allowed_margin_values, array[]::numeric[])))
    then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: The requested target margin is not allowed by the active rate set.';
    end if;

    target_margin_pct := requested_margin_pct;
  end if;

  required_input_keys := array['labor'];

  if measured_square_feet > 0
     or measured_section_count > 0
     or actual_record.actual_thickness_in is not null
  then
    required_input_keys := required_input_keys || array['concrete'];
  end if;

  if coalesce(actual_record.tear_out_required, false) then
    required_input_keys := required_input_keys || array['tear_out'];
  end if;

  if coalesce(actual_record.grading_required, false)
     or nullif(trim(coalesce(actual_record.site_preparation_notes, '')), '') is not null
  then
    required_input_keys := required_input_keys || array['site_preparation'];
  end if;

  if coalesce(actual_record.pump_required, false) then
    required_input_keys := required_input_keys || array['pump'];
  end if;

  if nullif(trim(coalesce(actual_record.reinforcement_type, '')), '') is not null then
    required_input_keys := required_input_keys || array['reinforcement'];
  end if;

  if lower(coalesce(actual_record.project_details ->> 'subcontractor_required', 'false')) in ('true', 't', '1', 'yes', 'y') then
    required_input_keys := required_input_keys || array['subcontractor'];
  end if;

  if lower(coalesce(actual_record.project_details ->> 'owned_equipment_required', 'false')) in ('true', 't', '1', 'yes', 'y') then
    required_input_keys := required_input_keys || array['equipment'];
  end if;

  select array_agg(distinct key_value order by key_value)
  into required_input_keys
  from unnest(required_input_keys) as key_value;

  if coalesce('concrete' = any(required_input_keys), false) then
    for measured_section in
      select elem.value, elem.ordinality
      from jsonb_array_elements(actual_record.measured_sections) with ordinality as elem(value, ordinality)
    loop
      measured_section_square_feet := case
        when jsonb_typeof(measured_section.value) <> 'object' then 0::numeric
        when measured_section.value ? 'square_feet'
             and jsonb_typeof(measured_section.value -> 'square_feet') = 'number'
        then (measured_section.value ->> 'square_feet')::numeric
        when measured_section.value ? 'length_ft'
             and jsonb_typeof(measured_section.value -> 'length_ft') = 'number'
             and measured_section.value ? 'width_ft'
             and jsonb_typeof(measured_section.value -> 'width_ft') = 'number'
        then ((measured_section.value ->> 'length_ft')::numeric * (measured_section.value ->> 'width_ft')::numeric)
        else 0::numeric
      end;

      if measured_section_square_feet <= 0 then
        continue;
      end if;

      measured_section_thickness := coalesce(
        case
          when jsonb_typeof(measured_section.value) = 'object'
               and measured_section.value ? 'thickness_in'
               and jsonb_typeof(measured_section.value -> 'thickness_in') = 'number'
               and (measured_section.value ->> 'thickness_in')::numeric > 0
          then (measured_section.value ->> 'thickness_in')::numeric
          else null::numeric
        end,
        case
          when actual_record.actual_thickness_in is not null and actual_record.actual_thickness_in > 0
          then actual_record.actual_thickness_in
          else null::numeric
        end
      );

      if measured_section_thickness is not null and measured_section_thickness > 0 then
        continue;
      end if;

      measured_section_label := nullif(trim(coalesce(measured_section.value ->> 'label', '')), '');
      missing_inputs := missing_inputs || jsonb_build_array(
        jsonb_build_object(
          'key', format('actual_project_details.measured_sections.%s.thickness_in', measured_section.ordinality),
          'message', format(
            'Measured section %s requires a positive thickness to calculate concrete volume.',
            coalesce(measured_section_label, measured_section.ordinality::text)
          ),
          'source', 'actual_project_details'
        )
      );
    end loop;
  end if;

  if coalesce('concrete' = any(required_input_keys), false)
     and concrete_cubic_yards <= 0
  then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'actual_project_details.concrete_cubic_yards',
        'message', 'Concrete pricing requires measured sections with square footage and thickness to calculate concrete_cubic_yards.',
        'source', 'actual_project_details'
      )
    );
  end if;

  -- engine_mode = cost handling for backend-generated true-cost rate items.
  -- rate_book lines are generated from database estimate_rate_items and preserve rate_item_id.
  for cost_rate_item in
    with ranked_rate_items as (
      select
        eri.*,
        row_number() over (
          partition by
            lower(btrim(eri.rate_key)),
            lower(coalesce(nullif(trim(coalesce(eri.metadata ->> 'engine_mode', '')), ''), ''))
          order by
            case
              when eri.project_type is not null
                   and lower(btrim(eri.project_type)) = lower(btrim(actual_record.project_type))
              then 0
              else 1
            end,
            eri.sort_order,
            eri.created_at,
            eri.id
        ) as rate_key_rank
      from public.estimate_rate_items eri
      where eri.rate_set_id = active_rate_set_record.id
        and (
          eri.project_type is null
          or (
            eri.project_type is not null
            and lower(btrim(eri.project_type)) = lower(btrim(actual_record.project_type))
          )
        )
    )
    select
      rri.id,
      rri.rate_key,
      rri.label,
      rri.category,
      rri.project_type,
      rri.pricing_method,
      rri.unit,
      rri.rate_amount,
      rri.minimum_charge,
      rri.description,
      rri.sort_order,
      rri.metadata,
      rri.created_at
    from ranked_rate_items rri
    where rri.rate_key_rank = 1
    order by rri.sort_order, rri.created_at, rri.id
  loop
    if coalesce(lower(cost_rate_item.metadata ->> 'engine_mode'), '') <> 'cost' then
      continue;
    end if;

    cost_trigger_flag := nullif(trim(coalesce(cost_rate_item.metadata ->> 'trigger_flag', '')), '');
    if cost_trigger_flag = 'tear_out_required' and not coalesce(actual_record.tear_out_required, false) then
      continue;
    elsif cost_trigger_flag = 'grading_required' and not coalesce(actual_record.grading_required, false) then
      continue;
    elsif cost_trigger_flag = 'pump_required' and not coalesce(actual_record.pump_required, false) then
      continue;
    elsif cost_trigger_flag = 'reinforcement_required'
          and nullif(trim(coalesce(actual_record.reinforcement_type, '')), '') is null
    then
      continue;
    end if;

    cost_quantity_source := nullif(trim(coalesce(cost_rate_item.metadata ->> 'quantity_source', '')), '');
    cost_project_detail_key := nullif(trim(coalesce(cost_rate_item.metadata ->> 'project_detail_key', '')), '');
    cost_percentage_base := nullif(trim(coalesce(cost_rate_item.metadata ->> 'percentage_base', '')), '');
    cost_requirement_key := nullif(trim(coalesce(cost_rate_item.metadata ->> 'requirement_key', '')), '');
    cost_cost_category := lower(coalesce(
      nullif(trim(coalesce(cost_rate_item.metadata ->> 'cost_category', '')), ''),
      nullif(trim(coalesce(cost_rate_item.category, '')), ''),
      'other'
    ));

    if cost_cost_category not in ('materials', 'labor', 'equipment', 'subcontractors', 'disposal_fees', 'other') then
      cost_cost_category := 'other';
    end if;

    if cost_quantity_source is null or cost_quantity_source = 'job' then
      cost_quantity := 1;
    elsif cost_quantity_source = 'measured_square_feet' then
      cost_quantity := measured_square_feet;
    elsif cost_quantity_source = 'measured_linear_feet' then
      cost_quantity := measured_linear_feet;
    elsif cost_quantity_source = 'section_count' then
      cost_quantity := measured_section_count;
    elsif cost_quantity_source = 'tear_out_quantity' then
      cost_quantity := coalesce(actual_record.tear_out_quantity, 0);
    elsif cost_quantity_source = 'concrete_cubic_yards' then
      cost_quantity := concrete_cubic_yards;
    elsif cost_quantity_source = 'project_detail_number' then
      raw_text := nullif(trim(coalesce(actual_record.project_details ->> cost_project_detail_key, '')), '');
      if raw_text is null or raw_text !~ '^-?[0-9]+([.][0-9]+)?$' then
        cost_quantity := null;
      else
        cost_quantity := raw_text::numeric;
      end if;
    else
      cost_quantity := null;
    end if;

    if cost_rate_item.pricing_method = 'flat' then
      cost_extended_cost := cost_rate_item.rate_amount;
    elsif cost_rate_item.pricing_method = 'per_unit' then
      if cost_quantity is null or cost_quantity <= 0 then
        if cost_requirement_key is not null then
          missing_inputs := missing_inputs || jsonb_build_array(
            jsonb_build_object(
              'key', format('rate_book.%s', cost_requirement_key),
              'message', format('Configured rate-book cost item %s is missing a usable quantity.', cost_rate_item.label),
              'source', 'rate_set'
            )
          );
        end if;
        continue;
      end if;

      cost_extended_cost := round(cost_quantity * cost_rate_item.rate_amount, 2);
    elsif cost_rate_item.pricing_method = 'percentage' then
      if cost_percentage_base <> 'running_total' then
        missing_inputs := missing_inputs || jsonb_build_array(
          jsonb_build_object(
            'key', format('rate_book.%s', coalesce(cost_rate_item.rate_key, 'percentage_item')),
            'message', 'Rate-book percentage cost items require metadata.percentage_base = running_total.',
            'source', 'rate_set'
          )
        );
        continue;
      end if;

      cost_extended_cost := round(
        generated_cost_running_total
        * public.normalize_estimate_percentage_value(cost_rate_item.rate_amount, cost_rate_item.rate_key),
        2
      );
    else
      continue;
    end if;

    if cost_rate_item.minimum_charge is not null
       and cost_extended_cost is not null
       and cost_extended_cost < cost_rate_item.minimum_charge
    then
      cost_extended_cost := cost_rate_item.minimum_charge;
    end if;

    if cost_extended_cost is null or cost_extended_cost < 0 then
      continue;
    end if;

    generated_cost_line_count := generated_cost_line_count + 1;
    cost_line_sort := cost_line_sort + 1;
    generated_cost_running_total := generated_cost_running_total + cost_extended_cost;
    direct_cost_subtotal := direct_cost_subtotal + cost_extended_cost;

    normalized_line_coverage_keys := array[]::text[];
    if cost_requirement_key is not null then
      normalized_line_coverage_keys := normalized_line_coverage_keys || array[cost_requirement_key];
    end if;

    normalized_line_coverage_keys := normalized_line_coverage_keys
      || case
        when cost_cost_category = 'labor' then array['labor']
        when cost_cost_category = 'subcontractors' then array['subcontractor']
        when cost_cost_category = 'equipment' then array['equipment']
        else array[]::text[]
      end;

    if cost_quantity_source = 'concrete_cubic_yards' then
      normalized_line_coverage_keys := normalized_line_coverage_keys || array['concrete'];
    elsif cost_quantity_source = 'tear_out_quantity' then
      normalized_line_coverage_keys := normalized_line_coverage_keys || array['tear_out'];
    end if;

    if cost_trigger_flag = 'grading_required' then
      normalized_line_coverage_keys := normalized_line_coverage_keys || array['site_preparation'];
    elsif cost_trigger_flag = 'pump_required' then
      normalized_line_coverage_keys := normalized_line_coverage_keys || array['pump'];
    elsif cost_trigger_flag = 'reinforcement_required' then
      normalized_line_coverage_keys := normalized_line_coverage_keys || array['reinforcement'];
    end if;

    select coalesce(array_agg(distinct key_value order by key_value), array[]::text[])
    into normalized_line_coverage_keys
    from unnest(normalized_line_coverage_keys) as key_value
    where key_value is not null and char_length(btrim(key_value)) > 0;

    if array_length(normalized_line_coverage_keys, 1) is not null then
      provided_input_keys := provided_input_keys || normalized_line_coverage_keys;
      select coalesce(array_agg(distinct key_value order by key_value), array[]::text[])
      into provided_input_keys
      from unnest(provided_input_keys) as key_value
      where key_value is not null and char_length(btrim(key_value)) > 0;
    end if;

    prepared_cost_line_items := prepared_cost_line_items || jsonb_build_array(
      jsonb_build_object(
        'line_key', cost_rate_item.rate_key,
        'label', cost_rate_item.label,
        'cost_category', cost_cost_category,
        'source_type', 'rate_book',
        'quantity', cost_quantity,
        'unit', cost_rate_item.unit,
        'cost_rate', cost_rate_item.rate_amount,
        'extended_cost', cost_extended_cost,
        'rate_item_id', cost_rate_item.id,
        'notes', cost_rate_item.description,
        'sort_order', cost_line_sort,
        'metadata', coalesce(cost_rate_item.metadata, '{}'::jsonb)
      )
    );
  end loop;

  if generated_cost_line_count = 0 then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'rate_book.cost_items',
        'message', 'At least one applicable engine_mode = cost rate-book item is required for a complete cost-based calculation.',
        'source', 'rate_set'
      )
    );
  end if;

  for manual_line in
    select value
    from jsonb_array_elements(manual_cost_lines)
  loop
    if jsonb_typeof(manual_line) <> 'object' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Each manual_cost_lines entry must be an object.';
    end if;

    normalized_line_label := nullif(trim(coalesce(manual_line ->> 'label', '')), '');
    if normalized_line_label is null then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line label is required.';
    end if;

    normalized_cost_category := lower(nullif(trim(coalesce(manual_line ->> 'cost_category', '')), ''));
    if normalized_cost_category is null
       or normalized_cost_category not in ('materials', 'labor', 'equipment', 'subcontractors', 'disposal_fees', 'other')
    then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line cost_category is invalid.';
    end if;

    normalized_source_type := lower(nullif(trim(coalesce(manual_line ->> 'source_type', '')), ''));
    if normalized_source_type = 'rate_book' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost lines cannot use source_type = rate_book because rate-book pricing is generated only by the backend.';
    end if;

    if normalized_source_type is null
       or normalized_source_type not in ('actual_job_cost', 'manual_input', 'calculated_quantity')
    then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line source_type is invalid.';
    end if;

    normalized_line_key := nullif(trim(coalesce(manual_line ->> 'line_key', '')), '');
    normalized_line_unit := nullif(trim(coalesce(manual_line ->> 'unit', '')), '');
    normalized_line_notes := nullif(trim(coalesce(manual_line ->> 'notes', '')), '');
    normalized_line_metadata := coalesce(manual_line -> 'metadata', '{}'::jsonb);

    if jsonb_typeof(normalized_line_metadata) <> 'object' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line metadata must be a JSON object.';
    end if;

    raw_text := nullif(trim(coalesce(manual_line ->> 'quantity', '')), '');
    if raw_text is null then
      normalized_line_quantity := null;
    elsif raw_text !~ '^-?[0-9]+([.][0-9]+)?$' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line quantity must be numeric.';
    else
      normalized_line_quantity := raw_text::numeric;
      if normalized_line_quantity < 0 then
        raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line quantity cannot be negative.';
      end if;
    end if;

    raw_text := nullif(trim(coalesce(manual_line ->> 'cost_rate', '')), '');
    if raw_text is null then
      normalized_line_cost_rate := null;
    elsif raw_text !~ '^-?[0-9]+([.][0-9]{1,4})?$' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line cost_rate must be numeric.';
    else
      normalized_line_cost_rate := raw_text::numeric;
      if normalized_line_cost_rate < 0 then
        raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line cost_rate cannot be negative.';
      end if;
    end if;

    raw_text := nullif(trim(coalesce(manual_line ->> 'extended_cost', '')), '');
    if raw_text is not null then
      if raw_text !~ '^-?[0-9]+([.][0-9]{1,2})?$' then
        raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line extended_cost must be numeric.';
      end if;

      normalized_line_extended_cost := raw_text::numeric;
    elsif normalized_line_quantity is not null and normalized_line_cost_rate is not null then
      normalized_line_extended_cost := round(normalized_line_quantity * normalized_line_cost_rate, 2);
    else
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Each manual cost line requires extended_cost or quantity plus cost_rate.';
    end if;

    if normalized_line_extended_cost < 0 then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line extended_cost cannot be negative.';
    end if;

    raw_text := nullif(trim(coalesce(manual_line ->> 'sort_order', '')), '');
    if raw_text is null then
      normalized_line_sort_order := jsonb_array_length(prepared_cost_line_items);
    elsif raw_text !~ '^-?[0-9]+$' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line sort_order must be a whole number.';
    else
      normalized_line_sort_order := raw_text::integer;
    end if;

    normalized_line_rate_item_id := null;
    raw_text := nullif(trim(coalesce(manual_line ->> 'rate_item_id', '')), '');
    if raw_text is not null then
      begin
        normalized_line_rate_item_id := raw_text::uuid;
      exception
        when others then
          raise exception 'ESTIMATE_CALCULATION_VALIDATION: Manual cost line rate_item_id must be a valid UUID.';
      end;

      select *
      into manual_rate_item
      from public.estimate_rate_items eri
      where eri.id = normalized_line_rate_item_id
        and eri.rate_set_id = active_rate_set_record.id;

      if not found then
        raise exception 'ESTIMATE_CALCULATION_VALIDATION: Referenced rate_item_id does not belong to the active rate set.';
      end if;
    end if;

    -- manual coverage cannot be satisfied by arbitrary caller coverage_keys.
    normalized_line_coverage_keys := array[]::text[];
    if normalized_line_rate_item_id is not null then
      raw_text := nullif(trim(coalesce(manual_rate_item.metadata ->> 'requirement_key', '')), '');
      if raw_text is not null then
        normalized_line_coverage_keys := normalized_line_coverage_keys || array[raw_text];
      end if;

      if lower(coalesce(manual_rate_item.metadata ->> 'quantity_source', '')) = 'concrete_cubic_yards' then
        normalized_line_coverage_keys := normalized_line_coverage_keys || array['concrete'];
      elsif lower(coalesce(manual_rate_item.metadata ->> 'quantity_source', '')) = 'tear_out_quantity' then
        normalized_line_coverage_keys := normalized_line_coverage_keys || array['tear_out'];
      end if;

      if lower(coalesce(manual_rate_item.metadata ->> 'trigger_flag', '')) = 'grading_required' then
        normalized_line_coverage_keys := normalized_line_coverage_keys || array['site_preparation'];
      elsif lower(coalesce(manual_rate_item.metadata ->> 'trigger_flag', '')) = 'pump_required' then
        normalized_line_coverage_keys := normalized_line_coverage_keys || array['pump'];
      elsif lower(coalesce(manual_rate_item.metadata ->> 'trigger_flag', '')) = 'reinforcement_required' then
        normalized_line_coverage_keys := normalized_line_coverage_keys || array['reinforcement'];
      end if;
    end if;

    normalized_line_coverage_keys := normalized_line_coverage_keys
      || case
        when normalized_cost_category = 'labor' then array['labor']
        when normalized_cost_category = 'subcontractors' then array['subcontractor']
        when normalized_cost_category = 'equipment' then array['equipment']
        else array[]::text[]
      end;

    select coalesce(array_agg(distinct key_value order by key_value), array[]::text[])
    into normalized_line_coverage_keys
    from unnest(normalized_line_coverage_keys) as key_value
    where key_value is not null and char_length(btrim(key_value)) > 0;

    if array_length(normalized_line_coverage_keys, 1) is not null then
      provided_input_keys := provided_input_keys || normalized_line_coverage_keys;
      select array_agg(distinct key_value order by key_value)
      into provided_input_keys
      from unnest(provided_input_keys) as key_value
      where key_value is not null and char_length(btrim(key_value)) > 0;
    end if;

    direct_cost_subtotal := direct_cost_subtotal + normalized_line_extended_cost;

    prepared_cost_line_items := prepared_cost_line_items || jsonb_build_array(
      jsonb_build_object(
        'line_key', normalized_line_key,
        'label', normalized_line_label,
        'cost_category', normalized_cost_category,
        'source_type', normalized_source_type,
        'quantity', normalized_line_quantity,
        'unit', normalized_line_unit,
        'cost_rate', normalized_line_cost_rate,
        'extended_cost', normalized_line_extended_cost,
        'rate_item_id', normalized_line_rate_item_id,
        'notes', normalized_line_notes,
        'sort_order', normalized_line_sort_order,
        'metadata', normalized_line_metadata
      )
    );
  end loop;

  if direct_cost_subtotal <= 0 then
    missing_inputs := missing_inputs || jsonb_build_array(
      jsonb_build_object(
        'key', 'cost_lines',
        'message', 'A cost-based calculation requires at least one positive backend-generated rate-book cost line or manual cost adjustment.',
        'source', 'calculation'
      )
    );
  end if;

  for raw_text in
    select requirement_key
    from unnest(required_input_keys) as requirement_key
  loop
    if not (raw_text = any(coalesce(provided_input_keys, array[]::text[]))) then
      missing_inputs := missing_inputs || jsonb_build_array(
        jsonb_build_object(
          'key', format('requirement.%s', raw_text),
          'message', format('A %s input is required for a complete cost-based calculation.', replace(raw_text, '_', ' ')),
          'source', 'calculation'
        )
      );
    end if;
  end loop;

  select coalesce(jsonb_agg(jsonb_build_object(
    'label', nullif(trim(coalesce(summary_line.value ->> 'label', '')), ''),
    'amount', case
      when nullif(trim(coalesce(summary_line.value ->> 'amount', '')), '') ~ '^-?[0-9]+([.][0-9]{1,2})?$'
      then (summary_line.value ->> 'amount')::numeric
      else null
    end,
    'description', nullif(trim(coalesce(summary_line.value ->> 'description', '')), '')
  )), '[]'::jsonb)
  into normalized_customer_summary_lines
  from jsonb_array_elements(customer_summary_lines) as summary_line(value)
  where jsonb_typeof(summary_line.value) = 'object';

  for summary_line in
    select value
    from jsonb_array_elements(normalized_customer_summary_lines)
  loop
    normalized_summary_label := nullif(trim(coalesce(summary_line ->> 'label', '')), '');
    normalized_summary_description := nullif(trim(coalesce(summary_line ->> 'description', '')), '');
    raw_text := nullif(trim(coalesce(summary_line ->> 'amount', '')), '');

    if normalized_summary_label is null then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Each customer summary line requires a label.';
    end if;

    if raw_text is null or raw_text !~ '^-?[0-9]+([.][0-9]{1,2})?$' then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Each customer summary line requires a numeric amount.';
    end if;

    normalized_summary_amount := raw_text::numeric;
    if normalized_summary_amount < 0 then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Customer summary line amounts cannot be negative.';
    end if;
  end loop;

  if jsonb_array_length(missing_inputs) > 0 then
    completeness_status_value := 'incomplete';
    pricing_mode_value := 'fallback';
  end if;

  if pricing_mode_value = 'cost_based' then
    contingency_amount := round(direct_cost_subtotal * coalesce(contingency_pct, 0), 2);
    overhead_amount := round(direct_cost_subtotal * coalesce(overhead_pct, 0), 2);
    total_estimated_cost := direct_cost_subtotal + contingency_amount + overhead_amount;

    if payment_method_value = 'card' then
      denominator := 1 - coalesce(target_margin_pct, 0) - coalesce(processing_fee_pct, 0);
    else
      denominator := 1 - coalesce(target_margin_pct, 0);
    end if;

    if denominator <= 0 then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Selected margin and processing fee create an invalid selling-price denominator.';
    end if;

    exact_selling_price := round(total_estimated_cost / denominator, 4);
  else
    contingency_amount := null;
    overhead_amount := null;
    total_estimated_cost := null;
    gross_profit_amount := null;
    gross_margin_pct := null;

    if minimum_job_price is null then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Fallback pricing requires config.minimum_job_price.';
    end if;

    if rounding_increment is null then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Fallback pricing requires config.rounding_increment.';
    end if;

    for fallback_rate_item in
      with ranked_rate_items as (
        select
          eri.*,
          row_number() over (
            partition by
              lower(btrim(eri.rate_key)),
              lower(coalesce(nullif(trim(coalesce(eri.metadata ->> 'engine_mode', '')), ''), ''))
            order by
              case
                when eri.project_type is not null
                     and lower(btrim(eri.project_type)) = lower(btrim(actual_record.project_type))
                then 0
                else 1
              end,
              eri.sort_order,
              eri.created_at,
              eri.id
          ) as rate_key_rank
        from public.estimate_rate_items eri
        where eri.rate_set_id = active_rate_set_record.id
          and (
            eri.project_type is null
            or (
              eri.project_type is not null
              and lower(btrim(eri.project_type)) = lower(btrim(actual_record.project_type))
            )
          )
      )
      select
        rri.id,
        rri.rate_key,
        rri.label,
        rri.project_type,
        rri.pricing_method,
        rri.unit,
        rri.rate_amount,
        rri.description,
        rri.sort_order,
        rri.metadata,
        rri.created_at
      from ranked_rate_items rri
      where rri.rate_key_rank = 1
      order by rri.sort_order, rri.created_at, rri.id
    loop
      if coalesce(lower(fallback_rate_item.metadata ->> 'engine_mode'), '') <> 'fallback' then
        continue;
      end if;

      -- fallback_role = base items establish the fallback starting price.
      -- fallback_role = adder items append to that base.
      fallback_role := lower(nullif(trim(coalesce(fallback_rate_item.metadata ->> 'fallback_role', '')), ''));
      if fallback_role is null or fallback_role not in ('base', 'adder') then
        raise exception 'ESTIMATE_CALCULATION_VALIDATION: Fallback item % must declare metadata.fallback_role as base or adder.', fallback_rate_item.rate_key;
      end if;

      fallback_trigger_flag := nullif(trim(coalesce(fallback_rate_item.metadata ->> 'trigger_flag', '')), '');
      if fallback_trigger_flag = 'tear_out_required' and not coalesce(actual_record.tear_out_required, false) then
        continue;
      elsif fallback_trigger_flag = 'grading_required' and not coalesce(actual_record.grading_required, false) then
        continue;
      elsif fallback_trigger_flag = 'pump_required' and not coalesce(actual_record.pump_required, false) then
        continue;
      end if;

      fallback_quantity_source := nullif(trim(coalesce(fallback_rate_item.metadata ->> 'quantity_source', '')), '');
      fallback_project_detail_key := nullif(trim(coalesce(fallback_rate_item.metadata ->> 'project_detail_key', '')), '');
      fallback_percentage_base := nullif(trim(coalesce(fallback_rate_item.metadata ->> 'percentage_base', '')), '');
      fallback_requirement_key := nullif(trim(coalesce(fallback_rate_item.metadata ->> 'requirement_key', '')), '');
      fallback_customer_summary_label := coalesce(
        nullif(trim(coalesce(fallback_rate_item.metadata ->> 'customer_summary_label', '')), ''),
        fallback_rate_item.label
      );
      fallback_cost_category := lower(coalesce(nullif(trim(coalesce(fallback_rate_item.metadata ->> 'cost_category', '')), ''), 'other'));

      if fallback_cost_category not in ('materials', 'labor', 'equipment', 'subcontractors', 'disposal_fees', 'other') then
        fallback_cost_category := 'other';
      end if;

      if fallback_quantity_source is null or fallback_quantity_source = 'job' then
        fallback_quantity := 1;
      elsif fallback_quantity_source = 'measured_square_feet' then
        fallback_quantity := measured_square_feet;
      elsif fallback_quantity_source = 'measured_linear_feet' then
        fallback_quantity := measured_linear_feet;
      elsif fallback_quantity_source = 'section_count' then
        fallback_quantity := measured_section_count;
      elsif fallback_quantity_source = 'tear_out_quantity' then
        fallback_quantity := coalesce(actual_record.tear_out_quantity, 0);
      elsif fallback_quantity_source = 'project_detail_number' then
        raw_text := nullif(trim(coalesce(actual_record.project_details ->> fallback_project_detail_key, '')), '');
        if raw_text is null or raw_text !~ '^-?[0-9]+([.][0-9]+)?$' then
          fallback_quantity := null;
        else
          fallback_quantity := raw_text::numeric;
        end if;
      else
        fallback_quantity := null;
      end if;

      if fallback_rate_item.pricing_method = 'flat' then
        fallback_extended_price := fallback_rate_item.rate_amount;
      elsif fallback_rate_item.pricing_method = 'per_unit' then
        if fallback_quantity is null or fallback_quantity <= 0 then
          if fallback_requirement_key is not null then
            raise exception 'ESTIMATE_CALCULATION_VALIDATION: Fallback item % requires % before fallback pricing can be calculated.',
              fallback_rate_item.rate_key,
              replace(fallback_requirement_key, '_', ' ');
          end if;
          continue;
        end if;

        fallback_extended_price := round(fallback_quantity * fallback_rate_item.rate_amount, 2);
      elsif fallback_rate_item.pricing_method = 'percentage' then
        if fallback_percentage_base <> 'running_total' then
          raise exception 'ESTIMATE_CALCULATION_VALIDATION: Fallback percentage item % requires metadata.percentage_base = running_total.',
            coalesce(fallback_rate_item.rate_key, 'percentage_item');
        end if;

        fallback_extended_price := round(fallback_running_total * public.normalize_estimate_percentage_value(fallback_rate_item.rate_amount, fallback_rate_item.rate_key), 2);
      else
        continue;
      end if;

      if fallback_extended_price is null or fallback_extended_price < 0 then
        continue;
      end if;

      if fallback_role = 'base' then
        fallback_base_applied := true;
      end if;

      fallback_running_total := fallback_running_total + fallback_extended_price;
      fallback_line_sort := fallback_line_sort + 1;

      prepared_fallback_line_items := prepared_fallback_line_items || jsonb_build_array(
        jsonb_build_object(
          'line_key', fallback_rate_item.rate_key,
          'label', fallback_rate_item.label,
          'cost_category', fallback_cost_category,
          'source_type', 'rate_book',
          'quantity', fallback_quantity,
          'unit', fallback_rate_item.unit,
          'cost_rate', fallback_rate_item.rate_amount,
          'extended_cost', fallback_extended_price,
          'rate_item_id', fallback_rate_item.id,
          'notes', fallback_rate_item.description,
          'sort_order', fallback_line_sort,
          'metadata', coalesce(fallback_rate_item.metadata, '{}'::jsonb)
        )
      );

      normalized_customer_summary_lines := normalized_customer_summary_lines || jsonb_build_array(
        jsonb_build_object(
          'label', fallback_customer_summary_label,
          'amount', fallback_extended_price,
          'description', nullif(trim(coalesce(fallback_rate_item.description, '')), '')
        )
      );
    end loop;

    -- fallback must raise if there is no applicable fallback base item.
    if not fallback_base_applied then
      raise exception 'ESTIMATE_CALCULATION_VALIDATION: Fallback pricing requires at least one applicable fallback base item.';
    end if;

    exact_selling_price := fallback_running_total;
  end if;

  if minimum_job_price is not null and exact_selling_price is not null then
    minimum_adjusted_price := greatest(exact_selling_price, minimum_job_price);
    minimum_applied := minimum_adjusted_price > exact_selling_price;
  else
    minimum_adjusted_price := exact_selling_price;
    minimum_applied := false;
  end if;

  if rounding_increment is not null and minimum_adjusted_price is not null then
    rounded_customer_price := ceil(minimum_adjusted_price / rounding_increment) * rounding_increment;
  else
    rounded_customer_price := minimum_adjusted_price;
  end if;

  if override_customer_price is not null then
    final_customer_price := override_customer_price;
    if minimum_job_price is not null and override_customer_price < minimum_job_price then
      warnings := warnings || jsonb_build_array(
        jsonb_build_object(
          'key', 'override.below_minimum',
          'message', 'Override customer price is below the configured minimum job price.',
          'source', 'calculation',
          'severity', 'warning'
        )
      );
    end if;
  else
    final_customer_price := coalesce(rounded_customer_price, exact_selling_price, 0);
  end if;

  if pricing_mode_value = 'cost_based'
     and final_customer_price > 0
     and total_estimated_cost is not null
  then
    processing_cost := case
      when payment_method_value = 'card'
      then round(final_customer_price * coalesce(processing_fee_pct, 0), 2)
      else 0
    end;

    gross_profit_amount := round(final_customer_price - total_estimated_cost - processing_cost, 2);
    gross_margin_pct := round(gross_profit_amount / final_customer_price, 6);
  else
    gross_profit_amount := null;
    gross_margin_pct := null;
  end if;

  select coalesce(max(calculation_version), 0) + 1
  into next_version
  from public.estimate_calculations
  where estimate_id = p_estimate_id;

  rate_set_snapshot := jsonb_build_object(
    'id', active_rate_set_record.id,
    'name', active_rate_set_record.name,
    'version_number', active_rate_set_record.version_number,
    'status', active_rate_set_record.status,
    'effective_from', active_rate_set_record.effective_from,
    'effective_to', active_rate_set_record.effective_to
  );

  input_snapshot := jsonb_build_object(
    'estimate_id', p_estimate_id,
    'generated_at', calc_now,
    'generated_on_business_date', georgia_business_date,
    'actual_project_details', jsonb_build_object(
      'id', actual_record.id,
      'project_type', actual_record.project_type,
      'measured_sections', actual_record.measured_sections,
      'concrete_cubic_yards', concrete_cubic_yards,
      'actual_thickness_in', actual_record.actual_thickness_in,
      'tear_out_required', actual_record.tear_out_required,
      'tear_out_quantity', actual_record.tear_out_quantity,
      'tear_out_unit', actual_record.tear_out_unit,
      'grading_required', actual_record.grading_required,
      'grading_notes', actual_record.grading_notes,
      'reinforcement_type', actual_record.reinforcement_type,
      'reinforcement_notes', actual_record.reinforcement_notes,
      'finish_type', actual_record.finish_type,
      'finish_notes', actual_record.finish_notes,
      'pump_required', actual_record.pump_required,
      'equipment_notes', actual_record.equipment_notes,
      'access_condition', actual_record.access_condition,
      'access_notes', actual_record.access_notes,
      'site_preparation_notes', actual_record.site_preparation_notes,
      'estimator_notes', actual_record.estimator_notes,
      'project_details', actual_record.project_details
    ),
    'request', jsonb_build_object(
      'payment_method', payment_method_value,
      'requested_target_margin_pct', requested_margin_pct,
      'override_customer_price', override_customer_price,
      'override_reason', override_reason,
      'manual_cost_lines', manual_cost_lines,
      'customer_summary_lines', normalized_customer_summary_lines
    )
  );

  calculation_snapshot := jsonb_build_object(
    'rate_set', rate_set_snapshot,
    'config', jsonb_build_object(
      'default_margin_pct', default_margin_pct,
      'allowed_margin_pct_owner_admin', coalesce(to_jsonb(allowed_margin_values), '[]'::jsonb),
      'target_margin_pct', target_margin_pct,
      'contingency_pct', contingency_pct,
      'overhead_pct', overhead_pct,
      'concrete_waste_pct', concrete_waste_pct,
      'card_processing_pct', processing_fee_pct,
      'minimum_job_price', minimum_job_price,
      'rounding_increment', rounding_increment
    ),
    'pricing_mode', pricing_mode_value,
    'required_input_keys', coalesce(to_jsonb(required_input_keys), '[]'::jsonb),
    'provided_input_keys', coalesce(to_jsonb(provided_input_keys), '[]'::jsonb),
    'warnings', warnings,
    'customer_summary_lines', normalized_customer_summary_lines
  );

  insert into public.estimate_calculations (
    estimate_id,
    calculation_version,
    rate_set_id,
    status,
    pricing_mode,
    payment_method,
    target_margin_pct,
    processing_fee_pct,
    contingency_pct,
    overhead_pct,
    direct_cost_subtotal,
    contingency_amount,
    overhead_amount,
    total_estimated_cost,
    exact_selling_price,
    minimum_charge,
    minimum_applied,
    rounded_customer_price,
    override_customer_price,
    override_reason,
    final_customer_price,
    gross_profit_amount,
    gross_margin_pct,
    completeness_status,
    missing_inputs,
    input_snapshot,
    calculation_snapshot,
    created_by,
    updated_by
  )
  values (
    p_estimate_id,
    next_version,
    active_rate_set_record.id,
    'draft',
    pricing_mode_value,
    payment_method_value,
    target_margin_pct,
    case when payment_method_value = 'card' then processing_fee_pct else 0 end,
    contingency_pct,
    overhead_pct,
    case when pricing_mode_value = 'cost_based' then direct_cost_subtotal else null end,
    contingency_amount,
    overhead_amount,
    total_estimated_cost,
    exact_selling_price,
    minimum_job_price,
    minimum_applied,
    rounded_customer_price,
    override_customer_price,
    override_reason,
    final_customer_price,
    gross_profit_amount,
    gross_margin_pct,
    completeness_status_value,
    missing_inputs,
    input_snapshot,
    calculation_snapshot,
    caller_id,
    caller_id
  )
  returning * into calculation_record;

  for inserted_line in
    select value
    from jsonb_array_elements(
      case
        when pricing_mode_value = 'cost_based' then prepared_cost_line_items
        else prepared_fallback_line_items
      end
    )
  loop
    insert into public.estimate_calculation_line_items (
      calculation_id,
      sort_order,
      line_key,
      label,
      cost_category,
      source_type,
      quantity,
      unit,
      cost_rate,
      extended_cost,
      rate_item_id,
      notes,
      metadata
    )
    values (
      calculation_record.id,
      coalesce((inserted_line ->> 'sort_order')::integer, 0),
      nullif(trim(coalesce(inserted_line ->> 'line_key', '')), ''),
      inserted_line ->> 'label',
      inserted_line ->> 'cost_category',
      inserted_line ->> 'source_type',
      case when nullif(trim(coalesce(inserted_line ->> 'quantity', '')), '') is null then null else (inserted_line ->> 'quantity')::numeric end,
      nullif(trim(coalesce(inserted_line ->> 'unit', '')), ''),
      case when nullif(trim(coalesce(inserted_line ->> 'cost_rate', '')), '') is null then null else (inserted_line ->> 'cost_rate')::numeric end,
      (inserted_line ->> 'extended_cost')::numeric,
      case when nullif(trim(coalesce(inserted_line ->> 'rate_item_id', '')), '') is null then null else (inserted_line ->> 'rate_item_id')::uuid end,
      nullif(trim(coalesce(inserted_line ->> 'notes', '')), ''),
      coalesce(inserted_line -> 'metadata', '{}'::jsonb)
    );
  end loop;

  return jsonb_build_object(
    'calculation', to_jsonb(calculation_record),
    'line_items', coalesce((
      select jsonb_agg(to_jsonb(li) order by li.sort_order, li.created_at, li.id)
      from public.estimate_calculation_line_items li
      where li.calculation_id = calculation_record.id
    ), '[]'::jsonb),
    'warnings', warnings
  );
end;
$$;

create or replace function public.approve_estimate_calculation(
  p_calculation_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = public, extensions, pg_temp
as $$
declare
  caller_id uuid := auth.uid();
  approval_now timestamptz := clock_timestamp();
  target_record public.estimate_calculations%rowtype;
begin
  if not public.is_admin() then
    raise exception 'ESTIMATE_CALCULATION_FORBIDDEN: Only owner/admin users may approve estimate calculations.';
  end if;

  if p_calculation_id is null then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Calculation ID is required.';
  end if;

  select *
  into target_record
  from public.estimate_calculations
  where id = p_calculation_id
  for update;

  if not found then
    raise exception 'ESTIMATE_CALCULATION_NOT_FOUND: The estimate calculation could not be found.';
  end if;

  if target_record.status <> 'draft' then
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Only draft calculations can be approved.';
  end if;

  update public.estimate_calculations
  set
    status = 'superseded',
    updated_by = caller_id
  where estimate_id = target_record.estimate_id
    and status = 'approved'
    and id <> p_calculation_id;

  update public.estimate_calculations
  set
    status = 'approved',
    approved_at = approval_now,
    approved_by = caller_id,
    updated_by = caller_id
  where id = p_calculation_id
  returning * into target_record;

  return jsonb_build_object(
    'calculation', to_jsonb(target_record),
    'line_items', coalesce((
      select jsonb_agg(to_jsonb(li) order by li.sort_order, li.created_at, li.id)
      from public.estimate_calculation_line_items li
      where li.calculation_id = target_record.id
    ), '[]'::jsonb)
  );
end;
$$;

revoke all on function public.calculate_estimate_pricing(uuid, jsonb) from public;
revoke all on function public.calculate_estimate_pricing(uuid, jsonb) from anon;
revoke all on function public.calculate_estimate_pricing(uuid, jsonb) from authenticated;
grant execute on function public.calculate_estimate_pricing(uuid, jsonb) to authenticated;

revoke all on function public.approve_estimate_calculation(uuid) from public;
revoke all on function public.approve_estimate_calculation(uuid) from anon;
revoke all on function public.approve_estimate_calculation(uuid) from authenticated;
grant execute on function public.approve_estimate_calculation(uuid) to authenticated;

commit;
