-- Requires PostgreSQL 15+ and migrations through 032. Apply once as migration owner.
begin;

alter policy "Operational users can view estimate rate sets"
  on public.estimate_rate_sets using (public.is_admin());
alter policy "Operational users can view estimate rate items"
  on public.estimate_rate_items using (public.is_admin());
alter policy "Operational users can view estimate calculations"
  on public.estimate_calculations using (public.is_admin());
alter policy "Operational users can view estimate calculation line items"
  on public.estimate_calculation_line_items using (public.is_admin());

-- Supabase default grants can include privileges outside row-level security.
revoke truncate, references, trigger on
  public.profiles, public.customers, public.estimates, public.jobs, public.builders,
  public.schedule_events, public.crews, public.schedule_event_reschedule_audit,
  public.invoices, public.payments, public.expenses
from public, anon, authenticated;
revoke all on public.document_number_counters from public, anon, authenticated;
revoke all on public.expenses, public.payments, public.invoices from public, anon;
revoke create on schema public from public, anon, authenticated;

-- Preserve the original implementations and signatures without exposing the
-- engine as a second API. Only the wrapper owner may call these functions.
create schema estimate_internal;
revoke all on schema estimate_internal from public, anon, authenticated;
alter function public.upsert_estimate_rate_set(uuid, jsonb) set schema estimate_internal;
alter function public.upsert_estimate_rate_item(uuid, uuid, jsonb) set schema estimate_internal;
alter function public.delete_estimate_rate_item(uuid) set schema estimate_internal;
alter function public.activate_estimate_rate_set(uuid) set schema estimate_internal;
alter function public.calculate_estimate_pricing(uuid, jsonb) set schema estimate_internal;
revoke all on all functions in schema estimate_internal from public, anon, authenticated;

create function public.upsert_estimate_rate_set(p_rate_set_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
  if not public.is_admin() then
    raise exception 'ESTIMATE_RATE_SET_FORBIDDEN: Access denied.' using errcode = '42501';
  end if;
  return estimate_internal.upsert_estimate_rate_set(p_rate_set_id, p_payload);
end;
$$;

create function public.upsert_estimate_rate_item(p_rate_set_id uuid, p_rate_item_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
  if not public.is_admin() then
    raise exception 'ESTIMATE_RATE_ITEM_FORBIDDEN: Access denied.' using errcode = '42501';
  end if;
  return estimate_internal.upsert_estimate_rate_item(p_rate_set_id, p_rate_item_id, p_payload);
end;
$$;

create function public.delete_estimate_rate_item(p_rate_item_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
  if not public.is_admin() then
    raise exception 'ESTIMATE_RATE_ITEM_FORBIDDEN: Access denied.' using errcode = '42501';
  end if;
  return estimate_internal.delete_estimate_rate_item(p_rate_item_id);
end;
$$;

create function public.activate_estimate_rate_set(p_rate_set_id uuid)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
begin
  if not public.is_admin() then
    raise exception 'ESTIMATE_RATE_SET_FORBIDDEN: Access denied.' using errcode = '42501';
  end if;
  return estimate_internal.activate_estimate_rate_set(p_rate_set_id);
end;
$$;

create function public.calculate_estimate_pricing(p_estimate_id uuid, p_payload jsonb)
returns jsonb language plpgsql security definer set search_path = pg_catalog, pg_temp
as $$
declare
  result jsonb;
  method text := p_payload ->> 'payment_method';
begin
  if public.is_admin() then
    return estimate_internal.calculate_estimate_pricing(p_estimate_id, p_payload);
  end if;

  if not public.has_app_role(array['office'])
     or method is null or method not in ('cash', 'check', 'ach', 'card')
     or p_payload is distinct from jsonb_build_object('payment_method', method) then
    raise exception 'ESTIMATE_CALCULATION_FORBIDDEN: Access denied.' using errcode = '42501';
  end if;

  begin
    result := estimate_internal.calculate_estimate_pricing(
      p_estimate_id, jsonb_build_object('payment_method', method)
    ) -> 'calculation';
    return jsonb_build_object(
      'final_customer_price', (result ->> 'final_customer_price')::numeric,
      'status', case when result ->> 'completeness_status' = 'complete'
                     then 'complete' else 'review_required' end
    );
  exception when others then
    -- Never forward engine messages, details, snapshots or warnings.
    raise exception 'ESTIMATE_CALCULATION_VALIDATION: Pricing unavailable. Request admin review.';
  end;
end;
$$;

-- Approval already checks is_admin() before looking up any calculation.
revoke all on function
  public.upsert_estimate_rate_set(uuid, jsonb),
  public.upsert_estimate_rate_item(uuid, uuid, jsonb),
  public.delete_estimate_rate_item(uuid),
  public.activate_estimate_rate_set(uuid),
  public.calculate_estimate_pricing(uuid, jsonb),
  public.approve_estimate_calculation(uuid)
from public, anon;
grant execute on function
  public.upsert_estimate_rate_set(uuid, jsonb),
  public.upsert_estimate_rate_item(uuid, uuid, jsonb),
  public.delete_estimate_rate_item(uuid),
  public.activate_estimate_rate_set(uuid),
  public.calculate_estimate_pricing(uuid, jsonb),
  public.approve_estimate_calculation(uuid)
to authenticated;

-- Run every report under the caller's underlying table policies, including
-- the field user's scheduled job/customer restrictions.
alter view public.invoice_payment_summary set (security_invoker = true);
alter view public.schedule_calendar_view set (security_invoker = true);
alter view public.estimate_dashboard_summary set (security_invoker = true);
alter view public.job_dashboard_summary set (security_invoker = true);
alter view public.customer_type_summary set (security_invoker = true);

create or replace view public.finance_dashboard_summary
with (security_invoker = true) as
select total_revenue, unpaid_balance, total_expenses,
       total_revenue - total_expenses as net_profit
from (
  select
    coalesce((select sum(amount) from public.payments), 0) as total_revenue,
    coalesce((select sum(balance_due) from public.invoice_payment_summary), 0) as unpaid_balance,
    case when public.is_admin() then
      coalesce((select sum(amount) from public.expenses), 0)
    end as total_expenses
  where public.can_manage_operations()
) totals;

revoke all on public.invoice_payment_summary, public.finance_dashboard_summary,
  public.schedule_calendar_view, public.estimate_dashboard_summary,
  public.job_dashboard_summary, public.customer_type_summary
from public, anon, authenticated;
grant select on public.invoice_payment_summary, public.finance_dashboard_summary,
  public.schedule_calendar_view, public.estimate_dashboard_summary,
  public.job_dashboard_summary, public.customer_type_summary
to authenticated;

commit;
