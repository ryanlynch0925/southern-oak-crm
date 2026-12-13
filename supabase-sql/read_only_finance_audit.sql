-- Read-only inventory against the pre- or post-037 schema. Review with full finance access.
with active_receipts as (
  select p.* from public.payments p where to_jsonb(p)->>'reversed_at' is null
),
receipts_by_invoice as (
  select invoice_id, sum(amount) as amount from active_receipts group by invoice_id
)
select 'completed job missing completion timestamp' as finding, j.id as record_id
from public.jobs j where j.status = 'completed' and j.completed_at is null
union all
select 'invalid invoice totals or dates', i.id
from public.invoices i
where not (i.total_amount > 0 and i.total_amount < 10000000000
           and i.subtotal >= 0 and i.tax_amount >= 0 and i.subtotal + i.tax_amount = i.total_amount)
  or not isfinite(i.invoice_date)
  or (i.due_date is not null and (not isfinite(i.due_date) or i.due_date < i.invoice_date))
  or (i.status not in ('draft','cancelled') and nullif(btrim(i.invoice_number), '') is null)
union all
select 'invoice customer differs from linked job', i.id
from public.invoices i join public.jobs j on j.id = i.job_id where i.customer_id <> j.customer_id
union all
select 'unlinked noncancelled invoice needs billing review', i.id
from public.invoices i where i.job_id is null and i.status <> 'cancelled'
union all
select 'paid/partial invoice without active receipt', i.id
from public.invoices i left join receipts_by_invoice r on r.invoice_id = i.id
where i.status in ('paid','partial') and coalesce(r.amount, 0) = 0
union all
select 'overpayment or receipt on draft/cancelled invoice', i.id
from public.invoices i join receipts_by_invoice r on r.invoice_id = i.id
where r.amount > i.total_amount or i.status in ('draft','cancelled')
union all
select 'duplicate receipt to review', invoice_id
from active_receipts
group by invoice_id, lower(nullif(btrim(payment_method), '')), lower(nullif(btrim(reference_number), '')),
  case when nullif(btrim(reference_number), '') is null then payment_date end,
  case when nullif(btrim(reference_number), '') is null then amount end
having count(*) > 1
union all
select 'invalid receipt amount or date', p.id from public.payments p
where not (p.amount > 0 and p.amount < 10000000000) or not isfinite(p.payment_date)
union all
select 'invalid expense amount, date or description', e.id from public.expenses e
where not (e.amount > 0 and e.amount < 10000000000) or not isfinite(e.expense_date) or btrim(e.description) = ''
order by finding, record_id;
