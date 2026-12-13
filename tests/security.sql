-- psql -X -f tests/security.sql on an EMPTY disposable local database through 033.
-- Requires the migration owner, auth.users signup trigger and auth.uid() JWT setting.
\set ON_ERROR_STOP on
begin;
set local plpgsql.check_asserts = on;
do $$
begin
  assert not exists (select from public.profiles) and not exists (select from public.customers)
    and not exists (select from public.estimate_rate_sets), 'Requires an empty test database';
end $$;

insert into auth.users(id,email)
select md5(r)::uuid, r || '@example.invalid' from unnest(array['owner','admin','office','field']) r;
update profiles set role = split_part(email,'@',1);

create function pg_temp.denied(statement text, expected text default '42501')
returns void language plpgsql as $$
begin
  execute statement;
  raise exception 'Unexpected success: %', statement using errcode = 'ZX001';
exception when others then
  if sqlstate <> expected then raise; end if;
end $$;

set local role anon;
select pg_temp.denied('select * from finance_dashboard_summary');
select pg_temp.denied('select * from invoice_payment_summary');
select pg_temp.denied('select * from schedule_calendar_view');
select pg_temp.denied('select * from expenses');
select pg_temp.denied('select * from estimate_calculations');
select pg_temp.denied('select * from estimate_calculation_line_items');
select pg_temp.denied('select * from estimate_rate_items');
select pg_temp.denied('select * from estimate_rate_sets');
select pg_temp.denied('select calculate_estimate_pricing(null,null)');
select pg_temp.denied('select activate_estimate_rate_set(null)');
select submit_public_estimate('{"name":"Test User","job_type":"driveway"}') as estimate_id \gset
select set_config('test.estimate', :'estimate_id', true);

set local role authenticated;
select set_config('request.jwt.claim.sub',md5('owner'),true);
do $$
declare
  book uuid;
begin
  perform set_profile_role(md5('office')::uuid,'field');
  assert (select role from profiles where id=md5('office')::uuid)='field';
  perform set_profile_role(md5('office')::uuid,'office');
  book := (upsert_estimate_rate_set(null,'{"name":"Fixture","version_number":1}')->>'id')::uuid;
  perform upsert_estimate_rate_item(book,null,
    '{"rate_key":"config.minimum_job_price","label":"Minimum","pricing_method":"flat","rate_amount":10}');
  perform upsert_estimate_rate_item(book,null,
    '{"rate_key":"config.rounding_increment","label":"Round","pricing_method":"flat","rate_amount":5}');
  perform upsert_estimate_rate_item(book,null,
    '{"rate_key":"test.base","label":"Internal","pricing_method":"flat","rate_amount":123,
      "metadata":{"engine_mode":"fallback","fallback_role":"base","private":{"cost":123}}}');
  perform upsert_estimate_rate_item(book,null,
    '{"rate_key":"config.default_margin_pct","label":"Margin","pricing_method":"flat","rate_amount":20}');
  perform upsert_estimate_rate_item(book,null,
    '{"rate_key":"config.contingency_pct","label":"Contingency","pricing_method":"flat","rate_amount":0}');
  perform upsert_estimate_rate_item(book,null,
    '{"rate_key":"config.overhead_pct","label":"Overhead","pricing_method":"flat","rate_amount":0}');
  perform upsert_estimate_rate_item(book,null,
    '{"rate_key":"test.labor","label":"Internal","pricing_method":"flat","rate_amount":80,
      "metadata":{"engine_mode":"cost","cost_category":"labor","private":{"cost":80}}}');
  assert (select count(*) from estimate_rate_items) = 7;
  insert into expenses(description, amount) values ('Test', 20);
end $$;

select set_config('request.jwt.claim.sub',md5('admin'),true);
select pg_temp.denied('select set_profile_role(md5(''office'')::uuid,''admin'')','P0001');
select activate_estimate_rate_set(id)->>'status' from estimate_rate_sets;

select set_config('request.jwt.claim.sub',md5('office'),true);
do $$
declare
  eid uuid := current_setting('test.estimate')::uuid;
  payload jsonb := '{"payment_method":"cash"}';
  extra jsonb;
begin
  begin
    perform calculate_estimate_pricing(eid,payload);
    raise exception 'Expected safe pricing error';
  exception when raise_exception then
    assert sqlerrm = 'ESTIMATE_CALCULATION_VALIDATION: Pricing unavailable. Request admin review.';
  end;
  perform upsert_estimate_actual_project_details(eid,'{"project_type":"driveway"}');
  assert calculate_estimate_pricing(eid,payload) = '{"final_customer_price":100,"status":"complete"}'::jsonb;
  perform upsert_estimate_actual_project_details(eid,'{"tear_out_required":true}');
  foreach extra in array array['{"manual_cost_lines":[{"cost_rate":42}]}','{"target_margin_pct":0}',
    '{"override_customer_price":20}','{"override_reason":"test"}','{"customer_summary_lines":[{}]}',
    '{"payment_method":{"cost":1}}']::jsonb[] loop
    perform pg_temp.denied(format('select calculate_estimate_pricing(%L,%L)',eid,payload || extra));
  end loop;
  assert calculate_estimate_pricing(eid,payload) = '{"final_customer_price":125,"status":"review_required"}'::jsonb;
end $$;

select set_config('request.jwt.claim.sub',md5('admin'),true);
do $$
declare
  result jsonb;
begin
  result := calculate_estimate_pricing(current_setting('test.estimate')::uuid,
    '{"payment_method":"cash","override_customer_price":150,"override_reason":"Fixture"}');
  assert result #>> '{calculation,input_snapshot}' is not null and jsonb_array_length(result->'line_items') > 0;
  perform approve_estimate_calculation((result #>> '{calculation,id}')::uuid);
  assert exists(select from estimate_calculations where status='approved' and final_customer_price=150);
  assert exists(select from estimate_calculation_line_items);
end $$;

select set_config('request.jwt.claim.sub',md5('office'),true);
do $$
begin
  assert not exists(select from estimate_rate_sets) and not exists(select from estimate_rate_items)
    and not exists(select from estimate_calculations) and not exists(select from estimate_calculation_line_items)
    and not exists(select from expenses);
  perform pg_temp.denied('insert into estimate_rate_sets(name,version_number) values (''Test'',2)');
  perform pg_temp.denied('update estimate_calculations set status=''approved''');
  perform pg_temp.denied('select upsert_estimate_rate_set(null,null)');
  perform pg_temp.denied('select upsert_estimate_rate_item(null,null,null)');
  perform pg_temp.denied('select delete_estimate_rate_item(null)');
  perform pg_temp.denied('select activate_estimate_rate_set(null)');
  perform pg_temp.denied('select approve_estimate_calculation(null)','P0001');
  perform pg_temp.denied('select estimate_internal.calculate_estimate_pricing(null,null)');
  perform pg_temp.denied('select get_estimate_rate_config_amount(null,null)');
  perform pg_temp.denied('insert into expenses(description,amount) values (''Test'',1)');
  update customers set first_name='Fixture';
  assert found;
  update estimates set description='Test';
  assert found;
  perform set_config('test.token',publish_final_estimate(current_setting('test.estimate')::uuid,
    '{"customer_name":"Test","scope_description":"Test","total_amount":150,"payment_terms":"On completion"}')->>'access_token',true);
end $$;

set local role anon;
set local request.jwt.claim.sub = '';
do $$
begin
  assert get_public_final_estimate(current_setting('test.token')) is not null;
  perform submit_final_estimate_decision(current_setting('test.token'),
    '{"decision":"accepted","decision_name":"Test","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}');
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub',md5('office'),true);
do $$
declare
  job jobs%rowtype;
  bill uuid;
begin
  select * into strict job from jobs where estimate_id=current_setting('test.estimate')::uuid;
  assert job.purchase_order_number is not null;
  begin
    perform publish_final_estimate(job.estimate_id,'{}');
    raise exception 'Expected publication lock';
  exception when raise_exception then
    assert sqlerrm like '%already been accepted and is locked%';
  end;
  insert into schedule_events(job_id,scheduled_date) values(job.id,current_date);
  insert into invoices(customer_id,job_id,total_amount) values(job.customer_id,job.id,150) returning id into bill;
  insert into payments(invoice_id,amount) values(bill,60);
  assert exists(select from finance_dashboard_summary where total_revenue=60 and unpaid_balance=90
    and total_expenses is null and net_profit is null);
end $$;

select set_config('request.jwt.claim.sub',md5('field'),true);
do $$
begin
  perform pg_temp.denied('select upsert_estimate_rate_set(null,null)');
  perform pg_temp.denied('insert into payments(amount) values (1)');
  assert not exists(select from estimate_rate_sets) and not exists(select from estimate_rate_items)
    and not exists(select from estimate_calculation_line_items);
  assert exists(select from schedule_calendar_view) and exists(select from schedule_events);
  update schedule_events set scheduled_date=current_date;
  assert not found;
  delete from schedule_events;
  assert not found;
  perform pg_temp.denied('insert into schedule_events(scheduled_date) values(current_date)');
  perform pg_temp.denied('select calculate_estimate_pricing(null,null)');
  assert not exists(select from invoice_payment_summary) and not exists(select from finance_dashboard_summary)
    and not exists(select from expenses) and not exists(select from estimate_calculations)
    and not exists(select from payments) and not exists(select from invoices);
end $$;

select set_config('request.jwt.claim.sub',md5('owner'),true);
do $$
begin
  assert exists(select from finance_dashboard_summary where total_expenses=20 and net_profit=40);
  assert (select count(*) from estimate_calculations)=3;
  assert (select count(*) from estimate_calculations where status='approved')=1;
  perform approve_estimate_calculation((select id from estimate_calculations where calculation_version=1));
  assert exists(select from estimate_calculations where calculation_version=1 and status='approved');
  assert exists(select from estimate_calculations where calculation_version=3 and status='superseded');
  assert (select role from profiles where id=md5('office')::uuid)='office';
end $$;
rollback;
