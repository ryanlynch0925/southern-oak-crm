begin;
insert into auth.users(id, email) values
  (md5('finance-owner')::uuid,'owner@finance.invalid'), (md5('finance-admin')::uuid,'admin@finance.invalid'),
  (md5('finance-office')::uuid,'office@finance.invalid'), (md5('finance-field')::uuid,'field@finance.invalid');
update profiles set role = 'owner' where id=md5('finance-owner')::uuid;
update profiles set role = 'admin' where id=md5('finance-admin')::uuid;
update profiles set role = 'office' where id=md5('finance-office')::uuid;
update profiles set role = 'field' where id=md5('finance-field')::uuid;

create function pg_temp.reject(statement text, expected text default null) returns void language plpgsql as $$
begin
  begin
    execute statement;
  exception when others then
    assert expected is null or sqlerrm like expected, sqlerrm;
    return;
  end;
  raise exception 'Fixture unexpectedly accepted: %', statement;
end;
$$;

create function pg_temp.reject_expense_job_fk(statement text, allow_restrict boolean default false) returns void language plpgsql as $$
declare
  failed_constraint text;
  failed_state text;
begin
  execute statement;
  raise exception 'Fixture unexpectedly accepted: %', statement;
exception when sqlstate '23503' or sqlstate '23001' then
  get stacked diagnostics failed_constraint = constraint_name, failed_state = returned_sqlstate;
  if failed_constraint is distinct from 'expenses_job_id_fkey'
    or (failed_state = '23001' and allow_restrict is not true) then
    raise;
  end if;
end;
$$;

insert into customers(id, first_name, customer_type) values
  (md5('fin-quote-customer')::uuid, 'Quote fixture', 'residential'),
  (md5('fin-bill-customer')::uuid, 'Billing fixture', 'residential');
insert into builders(id, name) values (md5('fin-builder')::uuid, 'Finance Builder Fixture');
insert into jobs(id, customer_id, job_name, job_type)
  values (md5('fin-expense-job')::uuid, md5('fin-bill-customer')::uuid, 'Expense fixture', 'driveway');
insert into estimates(id, customer_id, job_type) values
  (md5('fin-quote')::uuid, md5('fin-quote-customer')::uuid, 'driveway');

set local role authenticated;
select set_config('request.jwt.claim.sub', md5('finance-admin')::uuid::text,true) as claim \gset
select publish_final_estimate(md5('fin-quote')::uuid,
  '{"pricing_source":"manual","manual_reason":"Finance test","customer_name":"Finance fixture",
    "scope_description":"Agreed synthetic scope","total_amount":120.25,"payment_terms":"Accepted fixture terms",
    "deposit_type":"fixed","deposit_value":35.50}')->>'access_token' as review \gset

set local role anon;
select submit_final_estimate_decision(:'review',
  '{"decision":"accepted","decision_name":"Fixture","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}') as accepted \gset

set local role authenticated;
select set_config('request.jwt.claim.sub', md5('finance-office')::uuid::text,true) as claim \gset
do $$
declare
  job_row jobs;
  publication estimate_publications;
  builder_job uuid;
  draft uuid;
begin
  select * into strict job_row from jobs where estimate_id=md5('fin-quote')::uuid;
  select * into strict publication from estimate_publications where estimate_id=job_row.estimate_id;
  assert (select count(*)=2 and sum(amount)=120.25 from prepare_quote_invoice_drafts(job_row.id));
  assert (select count(*)=2 and sum(amount)=publication.total_amount from prepare_quote_invoice_drafts(job_row.id));
  assert (select count(*)=2 and count(distinct invoice_number)=2 and bool_and(i.status='draft'
          and i.invoice_number like 'DRAFT-%' and due_date is null and invoice_date=finance_business_date()
          and i.customer_id=job_row.customer_id and i.job_id=job_row.id and i.total_amount=l.amount
          and i.subtotal+i.tax_amount=i.total_amount and l.description like '%Agreed synthetic scope')
          from invoices i join invoice_line_items l on l.invoice_id=i.id where quote_publication_id=publication.id);
  assert (select total_amount=35.50 from invoices where quote_publication_id=publication.id and allocation_kind='deposit');
  assert (select total_amount=84.75 from invoices where quote_publication_id=publication.id and allocation_kind='balance');
  assert (select status='accepted' and decision='accepted' and total_amount=120.25 and deposit_amount=35.50 from estimate_publications where id=publication.id);
  assert (select unpaid_balance=0 and billed_total=0 and total_revenue=0 from finance_dashboard_summary);
  select id into draft from invoices where quote_publication_id=publication.id and allocation_kind='deposit';
  perform pg_temp.reject(format('select record_invoice_receipt(%L,gen_random_uuid(),current_date - 1,1,''check'',null,null)',draft), 'This invoice cannot%');
  perform pg_temp.reject(format('update invoices set status=''sent'' where id=%L',draft), 'permission denied%');

  builder_job := create_operations_builder_lot(md5('fin-builder')::uuid,'Fixtures','7',null,null);
  perform save_builder_schedule_batch(builder_job,
    '[{"builder_step":"form_slab","scheduled_date":"2027-01-04"},
      {"builder_step":"slab_prep","scheduled_date":"2027-01-05"},
      {"builder_step":"pour_slab","scheduled_date":"2027-01-06"}]',true);
  perform pg_temp.reject(format('select prepare_quote_invoice_drafts(%L)',builder_job), 'Select a residential job%');
  assert (select count(distinct work_order_number)=3 from schedule_events where job_id=builder_job);
  assert not exists (select 1 from invoices where job_id=builder_job);
end;
$$;

-- Seed already-issued legacy-style invoices under the migration owner fixture.
reset role;
insert into invoices(id, job_id, customer_id, invoice_number, invoice_date, due_date, subtotal, tax_amount, total_amount, status)
select md5('fin-old')::uuid, id, customer_id, 'FIXTURE-100', finance_business_date()-20, finance_business_date()-2, 90, 10, 100, 'sent'
from jobs where builder_id=md5('fin-builder')::uuid;
insert into invoices(id, customer_id, invoice_number, invoice_date, due_date, subtotal, total_amount, status)
values (md5('fin-recent')::uuid, md5('fin-bill-customer')::uuid,'FIXTURE-101',finance_business_date()-1,
  finance_business_date()+5,40,40,'sent'),
       (md5('fin-cancelled')::uuid, md5('fin-bill-customer')::uuid,'FIXTURE-102',finance_business_date()-1,
  finance_business_date()+5,55,55,'cancelled');
select pg_temp.reject(
  $$insert into invoices(customer_id,subtotal,total_amount,status) values(md5('fin-bill-customer')::uuid,10,10,'sent')$$,
  'An issued invoice requires%');
select pg_temp.reject(
  $$update invoices set total_amount=400 where id=md5('fin-old')::uuid$$, 'Invoice identity%');
select pg_temp.reject(
  $$delete from invoices where id=md5('fin-old')::uuid$$, 'Issued invoices%');
select pg_temp.reject(
  $$insert into invoices(customer_id,invoice_date,due_date,subtotal,total_amount) values
    (md5('fin-bill-customer')::uuid,current_date,current_date-1,12,12)$$, 'Invoice dates%');
select pg_temp.reject(
  $$insert into invoices(customer_id,subtotal,total_amount) values(md5('fin-bill-customer')::uuid,10,11)$$,
  'Invoice dates%');

set local role authenticated;
do $$
declare
  bill uuid := md5('fin-old')::uuid;
  recent uuid := md5('fin-recent')::uuid;
  receipt uuid;
  final_receipt uuid;
  newer_receipt uuid;
  today date := finance_business_date();
begin
  assert (select status='overdue' and balance_due=100 from invoice_payment_summary where invoice_id=bill);
  receipt := record_invoice_receipt(bill,md5('fin-first')::uuid,today,30.25,'Check','fixture A',null);
  assert (select status='partial' and balance_due=69.75 and amount_paid=30.25 from invoice_payment_summary where invoice_id=bill);
  assert record_invoice_receipt(bill,md5('fin-first')::uuid,today,30.25,'check','fixture A',null)=receipt;
  perform pg_temp.reject(format('select record_invoice_receipt(%L,gen_random_uuid(),%L,30.25,''check'',''FIXTURE A'',null)',bill,today), 'A matching receipt%');
  perform pg_temp.reject(format('select record_invoice_receipt(%L,gen_random_uuid(),%L,70,''check'',null,null)',bill,today), 'Payment exceeds%');
  perform pg_temp.reject(format('select record_invoice_receipt(%L,gen_random_uuid(),%L,0.001,''check'',null,null)',bill,today), 'Enter a positive%');
  perform pg_temp.reject(format('select record_invoice_receipt(%L,gen_random_uuid(),%L,''NaN'',''check'',null,null)',bill,today), 'Enter a positive%');
  perform pg_temp.reject(format('select record_invoice_receipt(%L,gen_random_uuid(),%L,1,''check'',null,null)',bill,today+1), 'Enter a positive%');
  perform pg_temp.reject(format('select record_invoice_receipt(%L,gen_random_uuid(),%L,1,''check'',null,null)',md5('fin-cancelled')::uuid,today), 'This invoice cannot%');

  final_receipt := record_invoice_receipt(bill,gen_random_uuid(),today,69.75,'ach','fixture B',null);
  assert (select status='paid' from invoices where id=bill);
  assert (select status='paid' and balance_due=0 from invoice_payment_summary where invoice_id=bill);
  assert reverse_invoice_receipt(final_receipt,'Synthetic correction B')=final_receipt;
  assert (select status='partial' from invoices where id=bill);
  assert reverse_invoice_receipt(receipt,'Synthetic correction A')=receipt;
  assert reverse_invoice_receipt(receipt,'Synthetic correction A')=receipt;
  assert (select status='overdue' from invoices where id=bill);
  assert (select status='overdue' and amount_paid=0 and balance_due=100 from invoice_payment_summary where invoice_id=bill);
  assert (select amount=30.25 and reversed_by=md5('finance-office')::uuid and recorded_by=reversed_by
          and reversal_reason='Synthetic correction A' from payments where id=receipt);
  perform pg_temp.reject(format('update payments set invoice_id=%L where id=%L',recent,receipt), 'permission denied%');
  perform pg_temp.reject(format('delete from payments where id=%L',receipt), 'permission denied%');

  newer_receipt := record_invoice_receipt(recent,gen_random_uuid(),today,40,'cash',null,null);
  perform reverse_invoice_receipt(newer_receipt,'Synthetic return to sent');
  assert (select status='sent' from invoices where id=recent);
  assert (select balance_due=40 from invoice_payment_summary where invoice_id=recent);
  perform record_invoice_receipt(bill,gen_random_uuid(),today,15,'ach','fixture C',null);

  update schedule_events set status='completed'
    where job_id=(select job_id from invoices where id=bill);
  assert (select status='completed' from jobs where id=(select job_id from invoices where id=bill));
  assert (select status='partial' and balance_due=85 from invoice_payment_summary where invoice_id=bill);

  assert (select billed_total=140 and unpaid_balance=125 and total_revenue=15
          and total_expenses is null and net_profit is null from finance_dashboard_summary);
  assert (select count(*)=0 from expenses);
  perform pg_temp.reject($sql$select record_business_expense('{"amount":1}')$sql$, 'insufficient_privilege');
end;
$$;

select set_config('request.jwt.claim.sub', md5('finance-owner')::uuid::text,true) as claim \gset
select record_business_expense(jsonb_build_object('job_id',md5('fin-expense-job')::uuid,'request_id',md5('fin-expense')::uuid,
  'expense_date',finance_business_date(),'category','material','description','Fixture job expense','amount',6.75)) as expense \gset
select record_business_expense(jsonb_build_object('expense_date',finance_business_date(),'request_id',gen_random_uuid(),
  'category','office','description','Fixture general expense','amount',1.25)) as overhead \gset
select pg_temp.reject($sql$select record_business_expense('{"amount":0.001}')$sql$, 'Enter a positive%');
select pg_temp.reject($sql$select record_business_expense('{"amount":12}')$sql$, 'An expense request ID is required.');
select pg_temp.reject($sql$select record_business_expense('{"request_id":"00000000-0000-0000-0000-000000000002","amount":12,"expense_date":"infinity","category":"office","description":"bad"}')$sql$, '%violates check constraint%');
select pg_temp.reject($sql$select record_business_expense('{"request_id":"00000000-0000-0000-0000-000000000002","amount":12,"expense_date":"2027-01-05","category":"office","description":"  "}')$sql$, '%violates check constraint%');
select pg_temp.reject_expense_job_fk($sql$select record_business_expense('{"request_id":"00000000-0000-0000-0000-000000000002","job_id":"00000000-0000-0000-0000-000000000001","amount":12,"expense_date":"2027-01-05","category":"office","description":"bad job"}')$sql$);

do $$
declare
  actor text;
  original_job jobs%rowtype;
  original_expense expenses%rowtype;
begin
  select * into strict original_job from jobs where id=md5('fin-expense-job')::uuid;
  select * into strict original_expense from expenses where request_id=md5('fin-expense')::uuid;
  foreach actor in array array['finance-owner','finance-admin'] loop
    perform set_config('request.jwt.claim.sub',md5(actor)::uuid::text,true);
    assert (select billed_total=140 and unpaid_balance=125 and total_revenue=15 and total_expenses=8 and net_profit=7
            from finance_dashboard_summary);
    assert (select count(*)=2 and count(job_id)=1 from expenses);
    assert (select recorded_by=md5('finance-owner')::uuid and amount=6.75
            and job_id=md5('fin-expense-job')::uuid from expenses where request_id=md5('fin-expense')::uuid);
    perform pg_temp.reject('update expenses set amount=0.01, request_id=null, recorded_by=null','permission denied%');
    perform pg_temp.reject('update expenses set notes=''modified''','permission denied%');
    perform pg_temp.reject('delete from expenses','permission denied%');
    perform pg_temp.reject('truncate expenses','permission denied%');
    perform pg_temp.reject_expense_job_fk(format('delete from jobs where id=%L',original_job.id), true);
    assert exists (
      select from jobs j join expenses e on e.job_id=j.id
      where j.id=original_job.id and e.id=original_expense.id
        and j is not distinct from original_job and e is not distinct from original_expense
    ), 'A rejected job deletion must preserve the original job, expense and association';
  end loop;
  perform pg_temp.reject($q$select record_business_expense(jsonb_build_object('job_id',md5('fin-expense-job')::uuid,
    'request_id',md5('fin-expense')::uuid,'expense_date',finance_business_date(),'category','material',
    'description','Fixture job expense','amount',6.75))$q$, 'This expense request was already used%');
end;
$$;

select set_config('request.jwt.claim.sub', md5('finance-field')::uuid::text,true) as claim \gset
do $$
begin
  assert not exists (select from finance_dashboard_summary);
  assert not exists (select from invoice_payment_summary);
  assert not exists (select from invoice_line_items);
  assert not exists (select from payments);
  assert not exists (select from expenses);
  perform pg_temp.reject('select record_business_expense(null)','insufficient_privilege');
  perform pg_temp.reject('select prepare_quote_invoice_drafts(gen_random_uuid())','insufficient_privilege');
  perform pg_temp.reject('select reverse_invoice_receipt(gen_random_uuid(),''fixture'')','insufficient_privilege');
end;
$$;
set local role anon;
select pg_temp.reject('select * from finance_dashboard_summary','permission denied%');
select pg_temp.reject('select * from invoice_line_items','permission denied%');
select pg_temp.reject('select record_invoice_receipt(null,null,null,null,null,null,null)','permission denied%');
select pg_temp.reject('select record_business_expense(null)','permission denied%');
rollback;
