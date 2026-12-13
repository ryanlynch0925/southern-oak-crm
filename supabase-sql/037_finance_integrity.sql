-- WP-05: quote-backed draft preparation, receipt integrity and all-time reporting.
begin;

create sequence public.invoice_draft_reference_seq;
revoke all on sequence public.invoice_draft_reference_seq from public, anon, authenticated;

alter table public.invoices
  add column quote_publication_id uuid references public.estimate_publications(id) on delete restrict,
  add column allocation_kind text check (allocation_kind in ('deposit', 'balance', 'full')),
  add constraint invoices_quote_allocation_check
    check ((quote_publication_id is null) = (allocation_kind is null)),
  add constraint invoices_quote_allocation_unique unique (quote_publication_id, allocation_kind);

create table public.invoice_line_items (
  invoice_id uuid not null references public.invoices(id) on delete restrict,
  line_number integer not null check (line_number > 0),
  description text not null check (btrim(description) <> ''),
  amount numeric not null check (amount > 0 and amount < 10000000000 and amount = trunc(amount, 2)),
  primary key (invoice_id, line_number)
);
alter table public.invoice_line_items enable row level security;
create policy "Operational users can view invoice lines" on public.invoice_line_items
  for select to authenticated using (public.can_manage_operations());
revoke all on public.invoice_line_items from public, anon, authenticated;
grant select on public.invoice_line_items to authenticated;

alter table public.payments
  add column request_id uuid unique,
  add column recorded_by uuid,
  add column reversed_at timestamptz,
  add column reversed_by uuid,
  add column reversal_reason text,
  add constraint payment_reversal_audit_check check (
    (reversed_at is null and reversed_by is null and reversal_reason is null)
    or (reversed_at is not null and reversed_by is not null and reversal_reason is not null
        and length(btrim(reversal_reason)) between 1 and 500)
  );
create index if not exists payments_invoice_active_idx
  on public.payments(invoice_id) where reversed_at is null;

-- Users retain read access under the WP-01 policies. Financial writes use the
-- checked entry points below. Keep existing admin expense metadata access.
revoke insert, update, delete on public.invoices, public.payments from public, anon, authenticated;
revoke insert on public.expenses from public, anon, authenticated;

create function public.finance_business_date() returns date
language sql stable set search_path = pg_catalog, pg_temp as $$
  select (now() at time zone 'America/New_York')::date
$$;

create function public.finance_invoice_status(state text, due_on date, total numeric, received numeric)
returns text language sql stable set search_path = pg_catalog, pg_temp as $$
  select case
    when state in ('draft','cancelled') then state
    when received >= total and received > 0 then 'paid'
    when received > 0 then 'partial'
    when due_on < public.finance_business_date() then 'overdue'
    else 'sent'
  end
$$;

create function public.guard_invoice_financial_history()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if tg_op = 'DELETE' then
    if old.status <> 'draft' or old.quote_publication_id is not null then
      raise exception 'Issued invoices and quote-backed drafts retain their financial history.';
    end if;
    return old;
  end if;
  if tg_op = 'UPDATE' and (old.status <> 'draft' or old.quote_publication_id is not null)
     and row(new.customer_id, new.job_id, new.invoice_number, new.invoice_date, new.due_date, new.subtotal,
             new.tax_amount, new.total_amount, new.quote_publication_id, new.allocation_kind)
         is distinct from
         row(old.customer_id, old.job_id, old.invoice_number, old.invoice_date, old.due_date, old.subtotal,
             old.tax_amount, old.total_amount, old.quote_publication_id, old.allocation_kind) then
    raise exception 'Invoice identity, dates and amounts are locked.';
  end if;
  if tg_op = 'UPDATE' and new.status in ('draft','cancelled') and new.status is distinct from old.status
     and exists (select 1 from public.payments where invoice_id = old.id and reversed_at is null) then
    raise exception 'An invoice with recorded payments cannot be cancelled or returned to draft.';
  end if;
  if tg_op = 'INSERT' or row(new.invoice_date, new.due_date, new.subtotal, new.tax_amount, new.total_amount, new.customer_id, new.job_id)
      is distinct from row(old.invoice_date, old.due_date, old.subtotal, old.tax_amount, old.total_amount, old.customer_id, old.job_id) then
    if not isfinite(new.invoice_date) or (new.due_date is not null
         and (not isfinite(new.due_date) or new.due_date < new.invoice_date))
       or not (new.total_amount > 0 and new.total_amount < 10000000000
         and new.subtotal >= 0 and new.tax_amount >= 0 and new.subtotal + new.tax_amount = new.total_amount)
       or (new.job_id is not null and not exists
           (select 1 from public.jobs j where j.id = new.job_id and j.customer_id = new.customer_id)) then
      raise exception 'Invoice dates, amounts or customer/job association are invalid.';
    end if;
  end if;
  if new.status <> 'draft' and nullif(btrim(new.invoice_number), '') is null
     and (tg_op = 'INSERT' or old.status = 'draft') then
    raise exception 'An issued invoice requires an invoice number.';
  end if;
  return new;
end;
$$;
create trigger invoices_guard_financial_history before insert or update or delete on public.invoices
  for each row execute function public.guard_invoice_financial_history();

-- Legacy rows are unchanged. New receipts are immutable except for one audited void.
create function public.guard_payment_history()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'Reverse a payment entry to retain its history.';
  end if;
  if old.reversed_at is not null or new.reversed_at is null
     or row(new.invoice_id, new.amount, new.payment_date, new.payment_method, new.reference_number,
            new.notes, new.request_id, new.recorded_by, new.created_at, new.id)
        is distinct from row(old.invoice_id, old.amount, old.payment_date, old.payment_method, old.reference_number,
            old.notes, old.request_id, old.recorded_by, old.created_at, old.id) then
    raise exception 'A payment entry can only be reversed. Record a corrected receipt separately.';
  end if;
  return new;
end;
$$;
create trigger payments_guard_history before update or delete on public.payments
  for each row execute function public.guard_payment_history();

create or replace function public.update_invoice_status_from_payments()
returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  received numeric;
begin
  select coalesce(sum(amount), 0) into received
    from public.payments where invoice_id = new.invoice_id and reversed_at is null;
  update public.invoices
     set status = public.finance_invoice_status(status, due_date, total_amount, received)
   where id = new.invoice_id;
  return null;
end;
$$;
drop trigger update_invoice_status_after_payment_delete on public.payments;

create function public.prepare_quote_invoice_drafts(job_key uuid)
returns table (invoice_id uuid, reference text, allocation text, amount numeric)
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  job public.jobs;
  quote public.estimate_publications;
  deposit numeric;
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  select * into job from public.jobs where id = job_key for update;
  if not found or job.estimate_id is null or job.purchase_order_number is null or job.builder_id is not null then
    raise exception 'Select a residential job linked to an accepted final quote.';
  end if;
  begin
    select * into strict quote from public.estimate_publications where estimate_id = job.estimate_id
      and status = 'accepted' and decision = 'accepted';
  exception when no_data_found or too_many_rows then
    raise exception 'Exactly one accepted publication is required.';
  end;
  if not (quote.total_amount > 0 and quote.total_amount < 10000000000) then
    raise exception 'An accepted publication with a valid total is required.';
  end if;

  if exists (select 1 from public.invoices i where i.status <> 'cancelled'
      and ((i.job_id = job.id and i.quote_publication_id is distinct from quote.id)
           or (i.job_id is null and i.customer_id = job.customer_id))) then
    raise exception 'Review existing invoices for this job or unlinked invoices for this customer before preparing drafts.';
  end if;

  if not exists (select 1 from public.invoices i where i.quote_publication_id = quote.id) then
    deposit := coalesce(quote.deposit_amount, 0);
    with allocations(kind, value) as (
      select 'deposit', deposit where deposit > 0
      union all
      select case when deposit = 0 then 'full' else 'balance' end, quote.total_amount - deposit
        where quote.total_amount > deposit
    ), created as (
      insert into public.invoices (job_id, customer_id, quote_publication_id, allocation_kind,
                                   invoice_number, invoice_date, subtotal, tax_amount, total_amount)
      select job.id, job.customer_id, quote.id, kind,
        'DRAFT-' || nextval('public.invoice_draft_reference_seq'), public.finance_business_date(), value, 0, value
      from allocations
      returning id, total_amount, allocation_kind
    )
    insert into public.invoice_line_items (invoice_id, line_number, description, amount)
    select id, 1, initcap(allocation_kind) || ' for accepted quote: ' || quote.scope_description, total_amount
      from created;
  end if;

  return query select i.id, i.invoice_number, i.allocation_kind, i.total_amount
    from public.invoices i where i.quote_publication_id = quote.id
    order by case i.allocation_kind when 'deposit' then 0 else 1 end;
end;
$$;

create function public.record_invoice_receipt(
  invoice_key uuid, receipt_key uuid, received_on date, receipt_amount numeric,
  method text, receipt_reference text, receipt_notes text
) returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  bill public.invoices;
  receipt public.payments;
  received numeric;
  normalized_method text := lower(nullif(btrim(method), ''));
  normalized_reference text := nullif(btrim(receipt_reference), '');
  normalized_notes text := nullif(btrim(receipt_notes), '');
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  if receipt_key is null or received_on is null or not isfinite(received_on)
     or received_on > public.finance_business_date()
     or receipt_amount is null or not (receipt_amount > 0 and receipt_amount < 10000000000)
     or receipt_amount <> trunc(receipt_amount, 2) then
    raise exception 'Enter a positive payment amount in cents and a valid receipt date.';
  end if;
  select * into bill from public.invoices where id = invoice_key for update;
  if not found then raise exception 'Invoice not found.'; end if;

  select * into receipt from public.payments where request_id = receipt_key;
  if found then
    if row(receipt.invoice_id, receipt.payment_date, receipt.amount, receipt.payment_method, receipt.reference_number, receipt.notes)
        is distinct from row(invoice_key, received_on, receipt_amount, normalized_method, normalized_reference, normalized_notes) then
      raise exception 'This receipt request was already used with different details.';
    end if;
    return receipt.id;
  end if;

  if bill.status in ('draft','cancelled') or not (bill.total_amount > 0 and bill.total_amount < 10000000000)
     or bill.subtotal + bill.tax_amount <> bill.total_amount then
    raise exception 'This invoice cannot receive payments. Review its status and amounts.';
  end if;

  if exists (select 1 from public.payments p where p.invoice_id = invoice_key and p.reversed_at is null
    and lower(nullif(btrim(p.payment_method), '')) is not distinct from normalized_method
    and ((normalized_reference is not null and lower(btrim(p.reference_number)) = lower(normalized_reference))
         or (normalized_reference is null and nullif(btrim(p.reference_number), '') is null
             and p.payment_date = received_on and p.amount = receipt_amount))) then
    raise exception 'A matching receipt is already recorded. Verify it before recording another payment.';
  end if;

  select coalesce(sum(amount), 0) into received
    from public.payments where invoice_id = invoice_key and reversed_at is null;
  if received + receipt_amount > bill.total_amount then
    raise exception 'Payment exceeds the remaining invoice balance.';
  end if;

  insert into public.payments (invoice_id, request_id, payment_date, amount,
                               payment_method, reference_number, notes, recorded_by)
    values (invoice_key, receipt_key, received_on, receipt_amount,
            normalized_method, normalized_reference, normalized_notes, auth.uid())
    returning id into receipt.id;
  return receipt.id;
end;
$$;

create function public.reverse_invoice_receipt(payment_key uuid, reason text)
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  invoice_key uuid;
  normalized_reason text := nullif(btrim(reason), '');
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  if normalized_reason is null or length(normalized_reason) > 500 then
    raise exception 'Enter a reversal reason of 1 to 500 characters.';
  end if;
  select p.invoice_id into invoice_key from public.payments p where p.id = payment_key;
  if not found then raise exception 'Payment not found.'; end if;
  perform 1 from public.invoices where id = invoice_key for update;
  update public.payments
     set reversed_at = now(), reversed_by = auth.uid(), reversal_reason = normalized_reason
   where id = payment_key and reversed_at is null;
  if not found and not exists (select 1 from public.payments where id = payment_key
      and reversed_by = auth.uid() and reversal_reason = normalized_reason) then
    raise exception 'This receipt has already been reversed.';
  end if;
  return payment_key;
end;
$$;

alter table public.expenses add constraint expenses_record_valid_check
  check (isfinite(expense_date) and amount > 0 and amount < 10000000000 and btrim(description) <> '') not valid;

create function public.record_business_expense(payload jsonb)
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  expense_amount numeric;
  expense_key uuid;
begin
  if not public.is_admin() then raise insufficient_privilege; end if;
  expense_amount := (payload->>'amount')::numeric;
  if expense_amount is null or not (expense_amount > 0 and expense_amount < 10000000000)
     or expense_amount <> trunc(expense_amount, 2) then
    raise exception 'Enter a positive expense amount in cents.';
  end if;
  insert into public.expenses (job_id, expense_date, category, vendor, description, amount,
                               payment_method, receipt_url, notes)
    values ((payload->>'job_id')::uuid, (payload->>'expense_date')::date, payload->>'category',
      nullif(btrim(payload->>'vendor'), ''), btrim(payload->>'description'), expense_amount,
      nullif(btrim(payload->>'payment_method'), ''), nullif(btrim(payload->>'receipt_url'), ''),
      nullif(btrim(payload->>'notes'), ''))
    returning id into expense_key;
  return expense_key;
end;
$$;

create or replace view public.invoice_payment_summary with (security_invoker = true) as
select i.id as invoice_id, i.customer_id, i.job_id, i.invoice_number, i.invoice_date, i.due_date,
       i.total_amount, public.finance_invoice_status(i.status, i.due_date, i.total_amount, received.amount) as status,
       received.amount as amount_paid, i.total_amount - received.amount as balance_due,
       i.quote_publication_id, i.allocation_kind
from public.invoices i
cross join lateral (
  select coalesce(sum(p.amount), 0) as amount from public.payments p
    where p.invoice_id = i.id and p.reversed_at is null
) received;

-- Keep the existing API column names. Revenue here means collected receipts.
create or replace view public.finance_dashboard_summary with (security_invoker = true) as
select total_revenue, unpaid_balance, total_expenses, total_revenue - total_expenses as net_profit,
       billed_total
from (
  select
    coalesce((select sum(amount) from public.payments where reversed_at is null), 0) as total_revenue,
    coalesce(sum(balance_due) filter (where status not in ('draft','cancelled') and balance_due > 0), 0) as unpaid_balance,
    case when public.is_admin() then coalesce((select sum(amount) from public.expenses), 0) end as total_expenses,
    coalesce(sum(total_amount) filter (where status not in ('draft','cancelled')), 0) as billed_total
  from public.invoice_payment_summary
) totals where public.can_manage_operations();

revoke all on function public.guard_invoice_financial_history(), public.guard_payment_history(),
  public.update_invoice_status_from_payments(), public.prepare_quote_invoice_drafts(uuid),
  public.record_invoice_receipt(uuid, uuid, date, numeric, text, text, text),
  public.reverse_invoice_receipt(uuid, text), public.record_business_expense(jsonb)
from public, anon, authenticated;
grant execute on function public.prepare_quote_invoice_drafts(uuid),
  public.record_invoice_receipt(uuid, uuid, date, numeric, text, text, text),
  public.reverse_invoice_receipt(uuid, text), public.record_business_expense(jsonb)
to authenticated;

commit;
