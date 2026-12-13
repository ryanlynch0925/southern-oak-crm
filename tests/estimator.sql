-- Synthetic estimator regression on a disposable database through 035.
\set ON_ERROR_STOP on
begin;
set local plpgsql.check_asserts = on;
do $$
declare
  boundary record;
  session_day date;
  business_day date;
begin
  assert not exists (select from public.profiles) and not exists (select from public.customers)
    and not exists (select from public.estimate_rate_sets), 'Requires an empty test database';

  -- Project fixed instants as current_date and the Georgia business date would.
  for boundary in select * from (values
    ('2026-12-13 01:06:00+00'::timestamptz, date '2026-12-12', true),
    ('2026-12-13 05:00:00+00'::timestamptz, date '2026-12-13', false),
    ('2026-07-13 01:06:00+00'::timestamptz, date '2026-07-12', true),
    ('2026-07-13 04:00:00+00'::timestamptz, date '2026-07-13', false)
  ) as cases(instant, expected_business_day, utc_is_ahead) loop
    session_day := boundary.instant::date;
    business_day := (boundary.instant at time zone 'America/New_York')::date;
    assert business_day = boundary.expected_business_day;
    assert (session_day - 1 >= business_day) =
      (current_setting('TimeZone') = 'UTC' and boundary.utc_is_ahead),
      'The old fixture must demonstrate the inclusive end-date mismatch at the UTC boundary';
    assert business_day - 1 < boundary.expected_business_day,
      'The Georgia-relative fixture must be expired in either session timezone';
  end loop;
end $$;

insert into auth.users(id,email)
select md5(r)::uuid, r || '@example.invalid' from unnest(array['owner','admin','office','field']) r;
update profiles set role = split_part(email,'@',1);

create function pg_temp.denied(statement text, expected text default '42501', message text default null)
returns void language plpgsql as $$
begin
  execute statement;
  raise exception 'Unexpected success: %', statement using errcode = 'ZX001';
exception when others then
  if sqlstate <> expected or (message is not null and sqlerrm <> message) then raise; end if;
end $$;

set local role anon;
select submit_public_estimate('{"name":"Synthetic Review","job_type":"driveway","estimate_decision":"yes"}') as eid \gset
select set_config('test.eid', :'eid',true);
select pg_temp.denied('select publish_final_estimate(null,null)');
select pg_temp.denied('select get_approved_estimate_price(null)');
set local role authenticated;
select set_config('request.jwt.claim.sub',md5('owner'),true);

create function pg_temp.terms(amount numeric) returns jsonb language sql as $$
  select jsonb_build_object('customer_name','Synthetic Review','scope_description','Fixture driveway',
    'total_amount',amount,'payment_terms','On completion','deposit_type','fixed','deposit_value',10);
$$;
create function pg_temp.manual(amount numeric) returns jsonb language sql as $$
  select pg_temp.terms(amount) || '{"pricing_source":"manual","manual_reason":"Synthetic authorization"}';
$$;
create function pg_temp.calc(amount numeric) returns jsonb language sql as $$
  select pg_temp.terms(amount) || '{"pricing_source":"calculation"}';
$$;

do $$
declare b uuid; eid uuid:=current_setting('test.eid')::uuid; item record;
begin
  assert not exists (select from jobs);
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.terms(125))',eid),'P0001');
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.manual(-1))',eid),'P0001');
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.manual(125)-''manual_reason'')',eid),'P0001');
  b := (upsert_estimate_rate_set(null,'{"name":"Synthetic test only","version_number":1}')->>'id')::uuid;
  for item in select * from (values
    ('default_margin_pct',20),('contingency_pct',10),('overhead_pct',10),
    ('minimum_job_price',150),('rounding_increment',5),('concrete_waste_pct',0),('card_processing_pct',5)
  ) as cfg(key,amount) loop
    perform upsert_estimate_rate_item(b,null,jsonb_build_object('rate_key','config.'||item.key,
      'label',item.key,'pricing_method','flat','rate_amount',item.amount));
  end loop;
  perform upsert_estimate_rate_item(b,null,'{"rate_key":"fixture.concrete","label":"Synthetic concrete",
    "pricing_method":"per_unit","unit":"cy","rate_amount":81,"metadata":{"engine_mode":"cost",
    "quantity_source":"concrete_cubic_yards","cost_category":"materials"}}');
  perform upsert_estimate_rate_item(b,null,'{"rate_key":"fixture.fallback","label":"Synthetic fallback",
    "pricing_method":"flat","rate_amount":150,"metadata":{"engine_mode":"fallback","fallback_role":"base"}}');
  perform upsert_estimate_rate_item(b,null,'{"rate_key":"fixture.labor","label":"Synthetic labor",
    "pricing_method":"flat","rate_amount":20,"metadata":{"engine_mode":"cost","cost_category":"labor","requirement_key":"site_preparation"}}');
  perform activate_estimate_rate_set(b);
  perform set_config('test.book',b::text,true);
end $$;

select set_config('request.jwt.claim.sub',md5('office'),true);
do $$
declare eid uuid:=current_setting('test.eid')::uuid; saved jsonb;
begin
  perform pg_temp.denied(format('select upsert_estimate_actual_project_details(%L,%L)',eid,
    '{"measured_sections":[{"length_ft":-2}]}'::jsonb),'P0001');
  saved := upsert_estimate_actual_project_details(eid,'{"project_type":"driveway",
    "measured_sections":[{"label":"Pad","length_ft":9,"width_ft":9,"thickness_in":4}],
    "site_preparation_notes":"Synthetic preparation","finish_type":"broom","access_condition":"open"}');
  assert saved->>'finish_type'='broom';
  assert (select site_preparation_notes from estimate_actual_project_details where estimate_id=eid)='Synthetic preparation';
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.manual(155))',eid),
    'P0001','FINAL_ESTIMATE_FORBIDDEN: Request owner or admin authorization for manual pricing.');
  perform pg_temp.denied('select approve_estimate_calculation(null)');
  perform pg_temp.denied('select activate_estimate_rate_set(null)');
  perform pg_temp.denied('update estimate_actual_project_details set finish_type=null');
  assert not exists(select from estimate_calculations);
  assert get_approved_estimate_price(eid)='{"status":"missing_approval","final_customer_price":null}';
  assert get_approved_estimate_price(null)='{"status":"unavailable","final_customer_price":null}';
  perform pg_temp.denied('select * from estimate_internal.calculation_approvals');
  perform pg_temp.denied('select * from estimate_internal.publication_pricing_audit');
  perform pg_temp.denied('select * from estimate_internal.publication_pricing_policies');
  perform pg_temp.denied('insert into estimate_publications default values');
  perform pg_temp.denied('update estimate_publications set total_amount=1');
  perform pg_temp.denied('delete from estimate_publications');
  perform pg_temp.denied('select estimate_internal.publish_final_estimate(null,null)');
  perform pg_temp.denied('select estimate_internal.approve_estimate_calculation(null)');
  perform pg_temp.denied('update estimate_calculations set status=''approved''');
end $$;

select set_config('request.jwt.claim.sub',md5('admin'),true);
do $$
declare eid uuid:=current_setting('test.eid')::uuid; c jsonb; cid uuid;
begin
  c := calculate_estimate_pricing(eid,'{"payment_method":"card"}');
  assert get_approved_estimate_price(eid)='{"status":"missing_approval","final_customer_price":null}';
  assert (c#>>'{calculation,exact_selling_price}')::numeric=161.60, c::text;
  assert (c#>>'{calculation,final_customer_price}')::numeric=165, c::text;
  c := calculate_estimate_pricing(eid,'{"payment_method":"cash"}');
  cid := (c#>>'{calculation,id}')::uuid;
  assert (c#>>'{calculation,input_snapshot,actual_project_details,concrete_cubic_yards}')::numeric=1, c::text;
  assert (c#>>'{calculation,direct_cost_subtotal}')::numeric=101, c::text;
  assert (c#>>'{calculation,contingency_amount}')::numeric=10.10, c::text;
  assert (c#>>'{calculation,total_estimated_cost}')::numeric=121.20, c::text;
  assert (c#>>'{calculation,final_customer_price}')::numeric=155, c::text;
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(155))',eid),'P0001');
  perform approve_estimate_calculation(cid);
  perform pg_temp.denied(format('select calculate_estimate_pricing(%L,%L)',eid,
    '{"payment_method":"cash","override_customer_price":-10,"override_reason":"Fixture"}'::jsonb),'P0001');
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(155))',eid),'P0001');
  assert get_approved_estimate_price(eid)='{"status":"policy_uncleared","final_customer_price":null}';
  perform set_config('test.calc',cid::text,true);
end $$;

reset role;
insert into estimate_internal.publication_pricing_policies(rate_set_id,approval_reference)
values(current_setting('test.book')::uuid,'Synthetic policy only');
set local role authenticated;
select set_config('request.jwt.claim.sub',md5('office'),true);
do $$ begin
  assert get_approved_estimate_price(current_setting('test.eid')::uuid)='{"status":"ready","final_customer_price":155}';
end $$;
select pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(154))',current_setting('test.eid')),
  'P0001','FINAL_ESTIMATE_VALIDATION: Final total must equal the approved customer price.');
select pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(155)||jsonb_build_object(''calculation_id'',%L))',
  current_setting('test.eid'),current_setting('test.calc')));
reset role;
do $$ begin assert (select count(*)=2 from estimate_calculations); end $$;
set local role authenticated;
select publish_final_estimate(current_setting('test.eid')::uuid,pg_temp.calc(155))->>'access_token' as first \gset
select set_config('test.first', :'first',true);
savepoint rate_expired;
reset role;
-- Expire just the synthetic rate book while preserving its active status.
alter table estimate_rate_sets disable trigger estimate_rate_sets_lifecycle_guard;
with business_day as (
  select (clock_timestamp() at time zone 'America/New_York')::date as today
)
update estimate_rate_sets set effective_from=today-2,effective_to=today-1
from business_day where id=current_setting('test.book')::uuid;
alter table estimate_rate_sets enable trigger estimate_rate_sets_lifecycle_guard;
set local role authenticated;
do $$ begin
  assert get_approved_estimate_price(current_setting('test.eid')::uuid)='{"status":"stale_approval","final_customer_price":null}';
end $$;
select pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(155))',current_setting('test.eid')),
  'P0001','FINAL_ESTIMATE_VALIDATION: Pricing is stale. Request a new calculation and approval.');
set local role anon;
do $$
declare quote jsonb := get_public_final_estimate(current_setting('test.first'));
begin
  assert quote->>'status'='published';
  assert (quote->>'total_amount')::numeric=155;
end $$;
rollback to rate_expired;
select upsert_estimate_actual_project_details(current_setting('test.eid')::uuid,'{"actual_thickness_in":5}');
do $$ begin
  assert get_approved_estimate_price(current_setting('test.eid')::uuid)='{"status":"stale_approval","final_customer_price":null}';
  assert get_public_final_estimate(current_setting('test.first'))->>'status'='published';
end $$;
select pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(155))',current_setting('test.eid')),'P0001');

select set_config('request.jwt.claim.sub',md5('admin'),true);
do $$
declare eid uuid:=current_setting('test.eid')::uuid; c jsonb; cid uuid;
begin
  perform upsert_estimate_actual_project_details(eid,'{"tear_out_required":true}');
  c := calculate_estimate_pricing(eid,'{"payment_method":"cash"}');
  cid := (c#>>'{calculation,id}')::uuid;
  assert c#>>'{calculation,pricing_mode}'='fallback';
  perform pg_temp.denied(format('select approve_estimate_calculation(%L)',cid),'P0001');
  perform approve_estimate_calculation(cid,'Synthetic fallback reviewed');
  assert get_approved_estimate_price(eid)='{"status":"ready","final_customer_price":150}';
  c := calculate_estimate_pricing(eid,'{"payment_method":"cash","override_customer_price":175,"override_reason":"Fixture"}');
  cid := (c#>>'{calculation,id}')::uuid;
  perform pg_temp.denied(format('select approve_estimate_calculation(%L)',cid),'P0001');
  perform pg_temp.denied(format('select approve_estimate_calculation(%L,%L)',cid,'Fixture override approved'),
    'P0001','ESTIMATE_CALCULATION_VALIDATION: Customer summary must equal the final customer price.');
  perform approve_estimate_calculation(cid,'Fixture override approved',
    '[{"label":"Approved customer scope","amount":175,"description":"Synthetic override"}]');
  assert get_approved_estimate_price(eid)='{"status":"ready","final_customer_price":175}';
  perform publish_final_estimate(eid,pg_temp.calc(175));
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(155)||jsonb_build_object(''calculation_id'',%L))',
    eid,current_setting('test.calc')),'P0001','FINAL_ESTIMATE_VALIDATION: Pricing is stale. Request a new calculation and approval.');
  -- A newer draft makes even an approved version unavailable.
  perform calculate_estimate_pricing(eid,'{"payment_method":"cash"}');
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(150))',eid),
    'P0001','FINAL_ESTIMATE_VALIDATION: Pricing is stale. Request a new calculation and approval.');
  perform upsert_estimate_actual_project_details(eid,'{"tear_out_required":false}');
  c := calculate_estimate_pricing(eid,'{"payment_method":"card"}');
  cid := (c#>>'{calculation,id}')::uuid;
  perform approve_estimate_calculation(cid);
  assert get_approved_estimate_price(eid)='{"status":"policy_uncleared","final_customer_price":null}';
  perform pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.calc(165))',eid),
    'P0001','FINAL_ESTIMATE_VALIDATION: This pricing policy has not cleared publication review.');
end $$;
select publish_final_estimate(current_setting('test.eid')::uuid,pg_temp.manual(180))->>'access_token' as last \gset
select set_config('test.last', :'last',true);

reset role;
do $$ begin
  assert exists(select from estimate_internal.publication_pricing_audit where calculation_id=current_setting('test.calc')::uuid
    and total_amount=155 and pricing_policy_reference='Synthetic policy only' and project_snapshot is not null);
  assert exists(select from estimate_internal.publication_pricing_audit where authorized_by=md5('admin')::uuid
    and manual_reason='Synthetic authorization' and total_amount=180);
  assert exists(select from estimate_internal.calculation_approvals where reason='Synthetic fallback reviewed');
  assert exists(select from estimate_internal.publication_pricing_audit p
    join estimate_internal.calculation_approvals a using(calculation_id)
    where p.total_amount=175 and a.customer_summary->0->>'amount'='175');
end $$;

create function pg_temp.accept(token text) returns jsonb language sql as $$
  select submit_final_estimate_decision(token,
    '{"decision":"accepted","decision_name":"Synthetic Review","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}');
$$;
savepoint expiry_fixture;
update estimate_publications set expires_at=clock_timestamp()-interval '1 minute',
  published_at=clock_timestamp()-interval '2 minutes'
  where access_token_hash=final_estimate_hash_token(current_setting('test.last'));
set local role anon;
select pg_temp.denied(format('select pg_temp.accept(%L)',current_setting('test.first')),'P0001');
do $$ begin assert pg_temp.accept(current_setting('test.last'))->>'status'='expired'; end $$;
reset role;
rollback to expiry_fixture;
set local role anon;
do $$ begin
  assert (get_public_final_estimate(current_setting('test.last'))->>'total_amount')::numeric=180;
  perform pg_temp.accept(current_setting('test.last'));
  perform pg_temp.accept(current_setting('test.last'));
end $$;
reset role;
do $$ begin
  assert (select count(*)=1 and count(distinct purchase_order_number)=1 from jobs);
  assert (select total_amount=180 and deposit_amount=10 from estimate_publications where status='accepted');
  perform pg_temp.denied('update estimate_publications set total_amount=181 where status=''accepted''',
    'P0001','FINAL_ESTIMATE_VALIDATION: Accepted publications are immutable.');
  perform pg_temp.denied('delete from estimate_publications where status=''accepted''',
    'P0001','FINAL_ESTIMATE_VALIDATION: Accepted publications are immutable.');
end $$;
set local role authenticated;
select set_config('request.jwt.claim.sub',md5('admin'),true);
select pg_temp.denied(format('select publish_final_estimate(%L,pg_temp.manual(999))',current_setting('test.eid')),
  'P0001','FINAL_ESTIMATE_VALIDATION: This final estimate has already been accepted and is locked. Revisions require a future controlled revision or change-order workflow.');
select set_config('request.jwt.claim.sub',md5('field'),true);
select pg_temp.denied(format('select get_approved_estimate_price(%L)',current_setting('test.eid')));
select set_config('request.jwt.claim.sub',md5('admin'),true);
do $$
declare b uuid;
begin
  b := (upsert_estimate_rate_set(null,'{"name":"Synthetic gated pass-through","version_number":2}')->>'id')::uuid;
  perform upsert_estimate_rate_item(b,null,'{"rate_key":"fixture.permit","label":"Synthetic permit",
    "pricing_method":"flat","rate_amount":50,"metadata":{"charge_treatment":"pass_through"}}');
  perform activate_estimate_rate_set(b);
  perform pg_temp.denied(format('select calculate_estimate_pricing(%L,''{"payment_method":"cash"}'')',
    current_setting('test.eid')),'P0001');
end $$;
rollback;
