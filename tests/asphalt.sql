begin;
insert into auth.users(id,email) values
(md5('asphalt-owner')::uuid,'owner@asphalt.invalid'),
(md5('asphalt-admin')::uuid,'admin@asphalt.invalid'),
(md5('asphalt-office')::uuid,'office@asphalt.invalid'),
(md5('asphalt-field')::uuid,'field@asphalt.invalid');
update profiles set role='admin' where id=md5('asphalt-admin')::uuid;
update profiles set role='owner' where id=md5('asphalt-owner')::uuid;
update profiles set role='office' where id=md5('asphalt-office')::uuid;
update profiles set role='field' where id=md5('asphalt-field')::uuid;
insert into crews(id,crew_number) values(md5('asphalt-crew')::uuid,'asphalt-fixture');

create function pg_temp.reject_asphalt(statement text, expected text)
returns void language plpgsql as $$
begin
  begin
    execute statement;
  exception when others then
    assert sqlerrm like expected, sqlerrm;
    return;
  end;
  raise exception 'Fixture unexpectedly succeeded: %', statement;
end;
$$;
set local role anon;
do $$ begin
  assert not public_asphalt_intake_available();
  perform pg_temp.reject_asphalt($q$select submit_estimate_intake(
    '{"name":"Disabled","job_type":" asphalt "}',gen_random_uuid())$q$, 'Public asphalt inquiries are unavailable.');
  perform pg_temp.reject_asphalt($q$select submit_public_estimate(
    '{"name":"Disabled","job_type":"asphalt"}')$q$, 'Public asphalt inquiries are unavailable.');
  perform pg_temp.reject_asphalt($q$select set_public_asphalt_intake(true,'Unauthorized')$q$, 'permission denied%');
end $$;

set local role authenticated;
do $$
declare actor text;
begin
  foreach actor in array array['asphalt-admin','asphalt-office','asphalt-field'] loop
    perform set_config('request.jwt.claim.sub',md5(actor)::uuid::text,true);
    assert not public_asphalt_intake_available();
    perform pg_temp.reject_asphalt($q$select set_public_asphalt_intake(true,'Unauthorized')$q$, 'insufficient_privilege');
    perform pg_temp.reject_asphalt($q$select submit_public_estimate(
      '{"name":"Disabled","job_type":"asphalt"}')$q$, 'Public asphalt inquiries are unavailable.');
    perform pg_temp.reject_asphalt('select * from estimate_internal.public_asphalt_policy_history','permission denied%');
  end loop;
end $$;
select set_config('request.jwt.claim.sub',md5('asphalt-owner')::uuid::text,true) as owner \gset
select pg_temp.reject_asphalt($q$update estimate_internal.public_asphalt_policy set enabled=true$q$, 'permission denied%');
select pg_temp.reject_asphalt($q$select set_public_asphalt_intake(true,' ')$q$, 'Select an availability state%');
select set_public_asphalt_intake(true,'Synthetic isolated activation') as enabled \gset
select set_public_asphalt_intake(true,'Synthetic no-op') as unchanged \gset

set local role anon;
do $$ begin assert public_asphalt_intake_available(); end $$;
select submit_public_estimate('{"name":"Fixture","phone":"4045550188","job_type":"asphalt",
  "notes":"Synthetic legacy request"}') as legacy \gset
select set_config('fixture.legacy',:'legacy',true) as legacy_fixture \gset
select submit_estimate_intake('{"name":"Fixture","phone":"4045550188","job_type":"asphalt","length_ft":20,"width_ft":12,
  "square_feet":240,"thickness_in":2.5,"notes":"Synthetic asphalt work"}',md5('asphalt-token')::uuid) as visit \gset
select set_config('fixture.asphalt',:'visit',true) as fixture \gset
do $$
declare
  estimate_key uuid := current_setting('fixture.asphalt')::uuid;
  token uuid := md5('asphalt-token')::uuid;
  base jsonb := '{"name":"Fixture","phone":"4045550188","job_type":"asphalt","length_ft":20,"width_ft":12,
  "square_feet":240,"thickness_in":2.5,"notes":"Synthetic asphalt work"}';
  code text;
begin
  assert submit_estimate_intake(base, token)=estimate_key;
  perform pg_temp.reject_asphalt(format('select submit_estimate_intake(%L,%L)',base || '{"notes":"changed"}'::jsonb,token), 'Request changed');
  perform pg_temp.reject_asphalt(format('select submit_estimate_intake(%L,gen_random_uuid())',base || '{"rough_estimate_low":1}'::jsonb), '%violates check constraint%');
  perform pg_temp.reject_asphalt(format('select submit_estimate_intake(%L,gen_random_uuid())',base || '{"final_quote_amount":1}'::jsonb), 'An asphalt inquiry cannot%');
  perform pg_temp.reject_asphalt(format('select submit_estimate_intake(%L,gen_random_uuid())',base || '{"length_ft":0}'::jsonb), 'Asphalt measurements must%');
  perform pg_temp.reject_asphalt(format('select submit_estimate_intake(%L,gen_random_uuid())',base || '{"job_type":"asphalt_resurfacing"}'::jsonb), '%violates check constraint%');
  foreach code in array array['driveway','patio','sidewalk','slab','foundation','flatwork','repair','other'] loop
    assert submit_estimate_intake(base || jsonb_build_object('job_type',code),gen_random_uuid()) is not null;
  end loop;
  perform save_estimate_photo(estimate_key,token,md5('asphalt-photo')::uuid,'fixture.png',
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAE0lEQVR4nGNkaGBgYGBgAhEMDAAGKgCE2O/yUgAAAABJRU5ErkJggg==');
  perform pg_temp.reject_asphalt(format('select list_estimate_photos(%L)',estimate_key), 'permission denied%');
end;
$$;

set local role authenticated;
select set_config('request.jwt.claim.sub',md5('asphalt-owner')::uuid::text,true) as owner \gset
select set_public_asphalt_intake(false,'Synthetic deactivation') as disabled \gset
set local role anon;
do $$
declare
  modern uuid := current_setting('fixture.asphalt')::uuid;
  legacy uuid := current_setting('fixture.legacy')::uuid;
  token uuid := md5('asphalt-token')::uuid;
  body jsonb := '{"name":"Fixture","phone":"4045550188","job_type":"asphalt","length_ft":20,"width_ft":12,
    "square_feet":240,"thickness_in":2.5,"notes":"Synthetic asphalt work"}';
  legacy_body jsonb := '{"name":"Fixture","phone":"4045550188","job_type":"asphalt",
    "notes":"Synthetic legacy request"}';
begin
  assert not public_asphalt_intake_available();
  assert submit_estimate_intake(body,token)=modern;
  assert submit_public_estimate(legacy_body)=legacy;
  perform pg_temp.reject_asphalt(format('select submit_public_estimate(%L)',body), 'Duplicate request');
  perform pg_temp.reject_asphalt(format('select submit_estimate_intake(%L,gen_random_uuid())',legacy_body), 'Duplicate request');
  perform pg_temp.reject_asphalt(format('select submit_estimate_intake(%L,gen_random_uuid())',
    body || '{"notes":"New request"}'::jsonb), 'Public asphalt inquiries are unavailable.');
  perform pg_temp.reject_asphalt(format('select submit_public_estimate(%L)',
    legacy_body || '{"notes":"New legacy request"}'::jsonb), 'Public asphalt inquiries are unavailable.');
  perform pg_temp.reject_asphalt(format('select remove_estimate_photo(%L,gen_random_uuid(),gen_random_uuid())',
    legacy), 'Request unavailable');
end $$;
reset role;
do $$ begin
  assert (select count(*)=2 and bool_and(changed_by=md5('asphalt-owner')::uuid and changed_at is not null)
    and bool_and(enabled is distinct from previous_enabled)
    and count(*) filter (where enabled and reason='Synthetic isolated activation')=1
    and count(*) filter (where not enabled and reason='Synthetic deactivation')=1
    from estimate_internal.public_asphalt_policy_history);
end $$;
update estimate_internal.intake_requests set created_at=clock_timestamp()-interval '31 minutes'
  where estimate_id=current_setting('fixture.asphalt')::uuid;
set local role anon;
do $$
declare
  modern uuid := current_setting('fixture.asphalt')::uuid;
  token uuid := md5('asphalt-token')::uuid;
begin
  assert submit_estimate_intake('{"name":"Fixture","phone":"4045550188","job_type":"asphalt","length_ft":20,"width_ft":12,
    "square_feet":240,"thickness_in":2.5,"notes":"Synthetic asphalt work"}',token)=modern;
  perform pg_temp.reject_asphalt(format('select remove_estimate_photo(%L,%L,gen_random_uuid())',modern,token),
    'Request unavailable');
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub',md5('asphalt-office')::uuid::text,true) as office \gset
do $$
declare estimate_key uuid := current_setting('fixture.asphalt')::uuid;
begin
  assert (select count(*)=1 from customers);
  assert (select job_type='asphalt' and length_ft=20 and width_ft=12 and square_feet=240 and thickness_in=2.5
    and status='pending' and estimate_decision is null and rough_estimate_low is null and final_quote_amount is null
    from estimates where id=estimate_key);
  assert not exists(select 1 from jobs);
  assert (select count(*)=1 and count(*) filter (where filename='fixture.png')=1 from list_estimate_photos(estimate_key));
  perform upsert_estimate_actual_project_details(estimate_key,
    '{"project_type":"asphalt","actual_thickness_in":2.5,"measured_sections":[{"label":"Pad","length_ft":20,"width_ft":12,"square_feet":240,"thickness_in":2.5}],"site_preparation_notes":"Fixture prep"}');
  assert (select project_type='asphalt' and measured_sections->0->>'square_feet'='240' and actual_thickness_in=2.5
    from estimate_actual_project_details where estimate_id=estimate_key);
  perform pg_temp.reject_asphalt(format('select calculate_estimate_pricing(%L,%L)',estimate_key,'{"payment_method":"cash"}'),
    'ESTIMATE_CALCULATION_VALIDATION: Automatic asphalt pricing is unavailable.%');
  perform pg_temp.reject_asphalt(format('select publish_final_estimate(%L,%L)',estimate_key,
    '{"pricing_source":"manual","manual_reason":"fixture","total_amount":150}'),
    'FINAL_ESTIMATE_FORBIDDEN:%');
end;
$$;
select set_config('request.jwt.claim.sub',md5('asphalt-field')::uuid::text,true) as field \gset
select pg_temp.reject_asphalt(format('select calculate_estimate_pricing(%L,%L)',:'visit','{}'),'insufficient_privilege');

select set_config('request.jwt.claim.sub',md5('asphalt-admin')::uuid::text,true) as admin \gset
select pg_temp.reject_asphalt(format('select calculate_estimate_pricing(%L,%L)',:'visit','{}'),
    'ESTIMATE_CALCULATION_VALIDATION: Automatic asphalt pricing is unavailable.%');
select pg_temp.reject_asphalt(format('select publish_final_estimate(%L,%L)',:'visit','{"pricing_source":"calculation","total_amount":150}'),
    'FINAL_ESTIMATE_VALIDATION: Asphalt requires%');
select publish_final_estimate(:'visit',
  '{"pricing_source":"manual","manual_reason":"Synthetic authorized price","customer_name":"Fixture",
    "project_type":"Concrete Slab","scope_description":"Synthetic asphalt scope","total_amount":150,
    "payment_terms":"On completion"}')->>'access_token' as review \gset

set local role anon;
select get_public_final_estimate(:'review') as public_quote \gset
select set_config('fixture.public_quote',:'public_quote',true) as public_fixture \gset
do $$ begin
  assert current_setting('fixture.public_quote')::jsonb->>'project_type'='Asphalt';
end $$;

select submit_final_estimate_decision(:'review',
  '{"decision":"accepted","decision_name":"Fixture","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}') as accepted \gset
select submit_final_estimate_decision(:'review',
  '{"decision":"accepted","decision_name":"Fixture","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}') as retried \gset

set local role authenticated;
select set_config('request.jwt.claim.sub',md5('asphalt-office')::uuid::text,true) as office \gset
do $$
declare job_row jobs;
  job_key uuid;
begin
  select * into strict job_row from jobs where estimate_id=current_setting('fixture.asphalt')::uuid;
  job_key := job_row.id;
  assert job_row.job_type='asphalt' and job_row.purchase_order_number ~ '^PO-' and job_row.builder_id is null;
  insert into schedule_events(job_id,crew_id,scheduled_date,builder_step)
    values(job_key,md5('asphalt-crew')::uuid,'2027-01-04','residential_job');
  assert (select job_type='asphalt' and job_status='scheduled' from schedule_calendar_view where job_id=job_key);
  assert (select amount=150 from prepare_quote_invoice_drafts(job_key));
  assert (select i.status='draft' and j.job_type='asphalt' from invoice_payment_summary i join jobs j on i.job_id=j.id);
  assert (select total_revenue=0 and unpaid_balance=0 and total_expenses is null from finance_dashboard_summary);
end;
$$;
rollback;
