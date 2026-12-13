begin;

alter table public.expenses
  add column request_id uuid unique,
  add column recorded_by uuid,
  add constraint expenses_request_actor_check check ((request_id is null) = (recorded_by is null)),
  drop constraint expenses_job_id_fkey,
  add constraint expenses_job_id_fkey foreign key (job_id) references public.jobs(id) on delete restrict;

create index expenses_job_id_idx on public.expenses(job_id) where job_id is not null;

drop policy if exists "Owners and admins can insert expenses" on public.expenses;
drop policy if exists "Owners and admins can update expenses" on public.expenses;
drop policy if exists "Owners and admins can delete expenses" on public.expenses;
revoke all on public.expenses from public, anon, authenticated;
grant select on public.expenses to authenticated;

create function estimate_internal.guard_expense_history()
returns trigger language plpgsql set search_path = pg_catalog, pg_temp as $$
begin
  raise exception 'Expense entries are immutable. A correction policy has not been approved.';
end $$;
revoke all on function estimate_internal.guard_expense_history() from public, anon, authenticated;
create trigger expenses_guard_history before update or delete on public.expenses
  for each row execute function estimate_internal.guard_expense_history();

-- Keep the RPC signature. Clients must supply a new UUID for each new intent.
create or replace function public.record_business_expense(payload jsonb)
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  actor uuid := auth.uid();
  expense_amount numeric;
  proposed public.expenses;
  saved public.expenses;
begin
  if actor is null or not public.is_admin() then raise insufficient_privilege; end if;
  expense_amount := (payload->>'amount')::numeric;
  if expense_amount is null or not (expense_amount > 0 and expense_amount < 10000000000)
     or expense_amount <> trunc(expense_amount, 2) then
    raise exception 'Enter a positive expense amount in cents.';
  end if;

  proposed.request_id := (payload->>'request_id')::uuid;
  if proposed.request_id is null then raise exception 'An expense request ID is required.'; end if;
  proposed.job_id := (payload->>'job_id')::uuid;
  proposed.expense_date := (payload->>'expense_date')::date;
  proposed.category := payload->>'category';
  proposed.vendor := nullif(btrim(payload->>'vendor'), '');
  proposed.description := btrim(payload->>'description');
  proposed.amount := expense_amount;
  proposed.payment_method := nullif(btrim(payload->>'payment_method'), '');
  proposed.receipt_url := nullif(btrim(payload->>'receipt_url'), '');
  proposed.notes := nullif(btrim(payload->>'notes'), '');

  insert into public.expenses (request_id, recorded_by, job_id, expense_date, category,
                               vendor, description, amount, payment_method, receipt_url, notes)
    values (proposed.request_id, actor, proposed.job_id, proposed.expense_date, proposed.category,
            proposed.vendor, proposed.description, proposed.amount, proposed.payment_method,
            proposed.receipt_url, proposed.notes)
    on conflict (request_id) do nothing
    returning id into saved.id;
  if found then return saved.id; end if;

  -- A concurrent insert can win the unique key. Read it in a separate statement.
  select * into strict saved from public.expenses where request_id = proposed.request_id;
  if row(saved.recorded_by, saved.job_id, saved.expense_date, saved.category, saved.vendor,
         saved.description, saved.amount, saved.payment_method, saved.receipt_url, saved.notes)
     is distinct from
     row(actor, proposed.job_id, proposed.expense_date, proposed.category, proposed.vendor,
         proposed.description, proposed.amount, proposed.payment_method, proposed.receipt_url, proposed.notes) then
    raise exception 'This expense request was already used with different details or by another user.';
  end if;
  return saved.id;
end $$;

commit;
