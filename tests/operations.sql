begin;

do $$
declare number_year integer := extract(year from timezone('America/New_York', now()))::integer;
begin
  insert into document_number_counters(number_type, number_year, last_value)
    values ('PO', number_year, 9999);
  assert next_document_number('PO') = 'PO-' || number_year || '-10000';
  assert next_document_number('PO') = 'PO-' || number_year || '-10001';
end $$;

insert into auth.users(id, email) values
  (md5('ops-office')::uuid, 'office@fixture.invalid'),
  (md5('ops-field')::uuid, 'field@fixture.invalid'),
  (md5('ops-admin')::uuid, 'admin@fixture.invalid'),
  (md5('ops-owner')::uuid, 'owner@fixture.invalid');
update profiles set role = 'office' where id = md5('ops-office')::uuid;
update profiles set role = 'field' where id = md5('ops-field')::uuid;
update profiles set role = 'admin' where id = md5('ops-admin')::uuid;
update profiles set role = 'owner' where id = md5('ops-owner')::uuid;

insert into customers(id, first_name, company_name, customer_type) values
  (md5('ops-house-customer')::uuid, 'Fixture', null, 'residential');
insert into builders(id, name) values (md5('ops-builder')::uuid, 'Synthetic Builder');
insert into crews(id, crew_number) values
  (md5('ops-crew-a')::uuid, 'fixture-a'), (md5('ops-crew-b')::uuid, 'fixture-b');

insert into estimates(id, customer_id, job_type, workflow_status) values
  (md5('ops-estimate')::uuid, md5('ops-house-customer')::uuid, 'driveway', 'site_visit_needed'),
  (md5('ops-visit')::uuid, md5('ops-house-customer')::uuid, 'driveway', 'site_visit_needed');

set local role authenticated;
select set_config('request.jwt.claim.sub', md5('ops-admin')::uuid::text, true) as publisher \gset
select publish_final_estimate(md5('ops-estimate')::uuid,
  '{"pricing_source":"manual","manual_reason":"Synthetic fixture","customer_name":"Fixture",
    "scope_description":"Synthetic scope","total_amount":200,"payment_terms":"On completion"}')->>'access_token' as review \gset

set local role anon;
select submit_final_estimate_decision(:'review',
  '{"decision":"accepted","decision_name":"Fixture","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}') as decision \gset

set local role authenticated;
select set_config('request.jwt.claim.sub', md5('ops-office')::uuid::text, true) as office \gset
do $$
declare
  job_key uuid;
  po text;
  manager text;
  completed_on timestamptz;
  event_key uuid := md5('ops-res-event')::uuid;
  crew_a uuid := md5('ops-crew-a')::uuid;
  crew_b uuid := md5('ops-crew-b')::uuid;
begin
  select id, purchase_order_number into strict job_key, po from jobs where estimate_id = md5('ops-estimate')::uuid;
  assert po ~ '^PO-[0-9]{4}-[0-9]{4,}$';
  insert into schedule_events(id, job_id, crew_id, scheduled_date, start_time, builder_step)
    values(event_key, job_key, crew_a, '2027-01-04', '07:00', 'residential_job');
  assert (select status = 'scheduled' from jobs where id = job_key);
  assert (select workflow_status = 'won' from estimates where id = md5('ops-estimate')::uuid);
  begin
    insert into schedule_events(job_id, scheduled_date) values(job_key, '2027-01-05');
    assert false, 'Legacy unlabelled duplicate was accepted';
  exception when unique_violation then null;
  end;

  begin
    update schedule_events set scheduled_date = '2027-01-06' where id = event_key;
    assert false, 'Rescheduled without a reason';
  exception when raise_exception then
    assert sqlerrm like 'Reschedule reason is required%';
  end;

  update schedule_events set scheduled_date='2027-01-05', reschedule_reason='Fixture rain', crew_id=crew_b where id=event_key;
  assert (select reason='Fixture rain' and old_crew_id=crew_a and new_crew_id=crew_b and
          changed_by=md5('ops-office')::uuid from schedule_event_reschedule_audit where schedule_event_id=event_key);
  update schedule_events set crew_id=crew_a where id=event_key;
  assert (select count(*)=1 from schedule_event_reschedule_audit where schedule_event_id=event_key);
  begin
    update schedule_event_reschedule_audit set reason='rewritten' where schedule_event_id=event_key;
    assert false, 'Audit changed';
  exception when insufficient_privilege then null;
  end;
  update schedule_events set status='cancelled' where id=event_key;
  assert (select status='cancelled' from jobs where id=job_key);
  update schedule_events set status='in_progress' where id=event_key;
  update schedule_events set status='delayed' where id=event_key;
  assert (select status='delayed' from jobs where id=job_key);
  foreach manager in array array['ops-owner','ops-admin','ops-office'] loop
    perform set_config('request.jwt.claim.sub',md5(manager)::uuid::text,true);
    update schedule_events set notes=manager where id=event_key;
    assert found;
  end loop;
  update schedule_events set status='completed' where id=event_key;
  select completed_at into strict completed_on from jobs where id=job_key;
  assert (select status='completed' and purchase_order_number=po and completed_at is not null from jobs where id=job_key);
  assert (select schedule_status='completed' and job_status='completed' from schedule_calendar_view where schedule_event_id=event_key);
  assert (select completed_jobs=1 from job_dashboard_summary);
  begin
    update jobs set status='scheduled' where id=job_key;
    assert false, 'Direct update detached job status';
  exception when sqlstate 'P4101' then null;
  end;
  begin
    update jobs set completed_at=completed_on+interval '1 day' where id=job_key;
    assert false, 'Direct completion-date edit was accepted';
  exception when sqlstate 'P4101' then null;
  end;
  begin
    update schedule_events set scheduled_date='2027-01-07', reschedule_reason='Fixture rewrite' where id=event_key;
    assert false, 'Completed residential event was rescheduled';
  exception when sqlstate 'P4101' then null;
  end;
  assert (select completed_at=completed_on and purchase_order_number=po from jobs where id=job_key);
  assert (select count(*)=1 from schedule_event_reschedule_audit where schedule_event_id=event_key);
end $$;

do $$
declare
  lot uuid;
  crew_a uuid := md5('ops-crew-a')::uuid;
  initial jsonb := jsonb_build_array(
    jsonb_build_object('builder_step','form_slab','scheduled_date','2027-01-04','crew_id',crew_a),
    jsonb_build_object('builder_step','slab_prep','scheduled_date','2027-01-05','crew_id',crew_a),
    jsonb_build_object('builder_step','pour_slab','scheduled_date','2027-01-06','crew_id',crew_a)
  );
  form schedule_events;
  prep schedule_events;
  pour schedule_events;
  changes jsonb;
begin
  lot := create_operations_builder_lot(md5('ops-builder')::uuid, 'Fixture Community', '12', 'Fixture location', null);
  assert (select count(*)=1 from customers where company_name='Synthetic Builder' and customer_type='builder');
  assert (select status='unscheduled' and purchase_order_number is null and community='Fixture Community' and lot_number='12' and builder_id=md5('ops-builder')::uuid
    from jobs where id=lot);
  begin
    perform save_builder_schedule_batch(lot, jsonb_set(initial, '{2,crew_id}', to_jsonb(md5('missing-crew')::uuid)), true);
    assert false, 'Invalid crew was accepted';
  exception when foreign_key_violation then null;
  end;
  assert (select count(*)=0 from schedule_events where job_id=lot);
  assert (select status='unscheduled' from jobs where id=lot);
  perform save_builder_schedule_batch(lot, initial, true);
  assert (select count(*)=3 and count(distinct work_order_number)=3 from schedule_events where job_id=lot);
  begin
    perform save_builder_schedule_batch(lot, initial, true);
    assert false, 'Duplicate builder workflow was accepted';
  exception when unique_violation then null;
  end;

  select * into strict form from schedule_events where job_id=lot and builder_step='form_slab';
  select * into strict prep from schedule_events where job_id=lot and builder_step='slab_prep';
  select * into strict pour from schedule_events where job_id=lot and builder_step='pour_slab';
  begin
    delete from schedule_events where id=pour.id;
    assert false, 'An issued phase WO was lost';
  exception when raise_exception then
    assert sqlerrm like 'A phase with an issued work order cannot be deleted.%';
  end;
  changes := jsonb_build_array(
    jsonb_build_object('id',prep.id,'expected_updated_at',prep.updated_at,'scheduled_date','2027-01-07',
      'crew_id',crew_a,'reschedule_reason','Fixture push'),
    jsonb_build_object('id',pour.id,'expected_updated_at',pour.updated_at,'scheduled_date','2027-01-08',
      'crew_id',crew_a,'reschedule_reason','Fixture push')
  );
  begin
    perform save_builder_schedule_batch(lot, jsonb_set(changes,
      case when prep.id < pour.id then '{1,crew_id}'::text[] else '{0,crew_id}'::text[] end,
      to_jsonb(md5('missing-crew')::uuid)), false);
    assert false, 'Invalid push was accepted';
  exception when foreign_key_violation then null;
  end;
  assert (select scheduled_date=prep.scheduled_date from schedule_events where id=prep.id);
  assert (select scheduled_date=pour.scheduled_date from schedule_events where id=pour.id);
  assert (select count(*)=0 from schedule_event_reschedule_audit where job_id=lot);

  update schedule_events set status='completed' where id=form.id;
  begin
    perform save_builder_schedule_batch(lot, jsonb_build_array(
      jsonb_build_object('id',form.id,'scheduled_date','2027-01-07'),changes->0
    ), false);
    assert false, 'Completed phase was included in a push';
  exception when raise_exception then
    assert sqlerrm like 'A phase changed since preview.%';
  end;
  assert (select scheduled_date=prep.scheduled_date from schedule_events where id=prep.id);
  perform save_builder_schedule_batch(lot, changes, false);
  assert (select status='completed' and scheduled_date=form.scheduled_date and work_order_number=form.work_order_number
          from schedule_events where id=form.id);
  assert (select status='scheduled' and scheduled_date='2027-01-07' and work_order_number=prep.work_order_number
          from schedule_events where id=prep.id);
  assert (select status='scheduled' and scheduled_date='2027-01-08' and work_order_number=pour.work_order_number
          from schedule_events where id=pour.id);
  assert (select count(*)=2 from schedule_event_reschedule_audit where job_id=lot);
  update schedule_events set status='completed' where id=prep.id;
  assert (select status='scheduled' from jobs where id=lot);
  update schedule_events set status='cancelled' where id=pour.id;
  assert (select status='in_progress' and completed_at is null from jobs where id=lot);
  update schedule_events set status='completed' where id=pour.id;
  assert (select status='completed' and completed_at is not null from jobs where id=lot);
  begin
    update schedule_events set status='cancelled' where job_id=lot;
    assert false, 'A completed builder job was cancelled in bulk';
  exception when sqlstate 'P4101' then null;
  end;
  assert (select status='completed' and completed_at is not null and purchase_order_number is null from jobs where id=lot);
  assert (select count(*)=3 and count(distinct work_order_number)=3
    from schedule_events where job_id=lot and status='completed');
end $$;

-- Deliberate downstream failure must unwind the calendar write as well.
reset role;
create function pg_temp.fail_visit_completion() returns trigger language plpgsql as $$
begin
  if new.workflow_status='site_visit_completed' then
    raise exception 'Fixture estimate update failure';
  end if;
  return new;
end $$;
create trigger test_fail_completion before update on estimates for each row execute function pg_temp.fail_visit_completion();

set local role authenticated;
do $$
declare visit uuid := md5('ops-visit-event')::uuid; estimate_key uuid := md5('ops-visit')::uuid;
begin
  insert into schedule_events(id, estimate_id, scheduled_date, builder_step)
    values(visit, estimate_key, '2027-01-04', 'site_visit');
  assert (select workflow_status='site_visit_scheduled' from estimates where id=estimate_key);
  begin
    insert into schedule_events(estimate_id, scheduled_date, builder_step) values(estimate_key, '2027-01-05', 'site_visit');
    assert false, 'Duplicate active site visit was accepted';
  exception when unique_violation then null;
  end;
  update schedule_events set status='cancelled' where id=visit;
  assert (select workflow_status='site_visit_needed' from estimates where id=estimate_key);
  update schedule_events set status='scheduled' where id=visit;
  begin
    perform complete_schedule_site_visit(estimate_key, visit);
    assert false, 'Estimate trigger failed without rolling back completion';
  exception when raise_exception then
    assert sqlerrm = 'Fixture estimate update failure';
  end;
  assert (select status='scheduled' from schedule_events where id=visit);
  assert (select workflow_status='site_visit_scheduled' from estimates where id=estimate_key);
end $$;

reset role;
drop trigger test_fail_completion on estimates;
set local role authenticated;
do $$
declare visit uuid := md5('ops-visit-event')::uuid; estimate_key uuid := md5('ops-visit')::uuid;
begin
  perform complete_schedule_site_visit(estimate_key, visit);
  perform complete_schedule_site_visit(estimate_key, visit);
  assert (select status='completed' from schedule_events where id=visit);
  assert (select workflow_status='site_visit_completed' from estimates where id=estimate_key);
  begin
    update schedule_events set status='scheduled' where id=visit;
    assert false, 'Completed visit reverted';
  exception when sqlstate 'P4101' then null;
  end;
  begin
    delete from schedule_events where id=visit;
    assert false, 'Completed site visit was deleted';
  exception when sqlstate 'P4101' then null;
  end;
  update estimates set workflow_status='site_visit_needed' where id=estimate_key;
  begin
    insert into schedule_events(estimate_id, scheduled_date, builder_step) values(estimate_key, '2027-01-05', 'site_visit');
    assert false, 'An active visit replaced completed history';
  exception when sqlstate 'P4101' then null;
  end;
  update estimates set workflow_status='site_visit_completed' where id=estimate_key;
end $$;

select set_config('request.jwt.claim.sub', md5('ops-field')::uuid::text, true) as field \gset
do $$
declare event_key uuid := md5('ops-res-event')::uuid; job_key uuid;
begin
  select job_id into strict job_key from schedule_events where id=event_key;
  assert (select count(*)=1 from schedule_calendar_view where schedule_event_id=event_key);
  update schedule_events set scheduled_date='2027-01-07' where id=event_key;
  assert not found;
  update schedule_events set status='cancelled' where id=event_key;
  assert not found;
  delete from schedule_events where id=event_key;
  assert not found;
  begin
    insert into schedule_events(job_id, scheduled_date, builder_step) values(job_key, '2027-01-04', 'residential_job');
    assert false, 'Field insert was allowed';
  exception when insufficient_privilege then null;
  end;
  begin
    perform complete_schedule_site_visit(md5('ops-visit')::uuid, md5('ops-visit-event')::uuid);
    assert false, 'Field site-visit mutation was allowed';
  exception when insufficient_privilege then null;
  end;
  begin
    perform save_builder_schedule_batch(md5('ops-lot')::uuid, '[]', true);
    assert false, 'Field builder batch was allowed';
  exception when insufficient_privilege then null;
  end;
end $$;

do $$
declare
  manager text;
  visit uuid := md5('ops-visit-event')::uuid;
  event_key uuid := md5('ops-res-event')::uuid;
  job_key uuid := (select job_id from schedule_events where id=event_key);
  open_job uuid;
begin
  foreach manager in array array['ops-owner','ops-admin','ops-office'] loop
    perform set_config('request.jwt.claim.sub',md5(manager)::uuid::text,true);
    begin
      delete from schedule_events where id=event_key;
      assert false, 'Manager deleted completed residential event';
    exception when sqlstate 'P4101' then null;
    end;
  end loop;
  perform set_config('request.jwt.claim.sub',md5('ops-owner')::uuid::text,true);
  begin
    delete from estimates where id=md5('ops-visit')::uuid;
    assert false, 'Cascade deleted a completed site visit';
  exception when sqlstate 'P4101' then null;
  end;
  begin
    delete from crews where id=md5('ops-crew-a')::uuid;
    assert false, 'Crew deletion cleared completed schedule assignment';
  exception when sqlstate 'P4101' then null;
  end;
  begin
    delete from jobs where id=job_key;
    assert false, 'Manager deleted a completed accepted job';
  exception when raise_exception then
    assert sqlerrm like 'Completed jobs and jobs linked%';
  end;
  assert (select status='completed' from schedule_events where id=visit);
  assert (select count(*)=1 from jobs where estimate_id=md5('ops-estimate')::uuid and status='completed');
  insert into jobs(customer_id, job_name, job_type)
    values(md5('ops-house-customer')::uuid, 'Unstarted fixture', 'driveway') returning id into open_job;
  insert into schedule_events(job_id, scheduled_date, builder_step) values(open_job, '2027-01-04', 'residential_job');
  delete from schedule_events where job_id=open_job;
  assert found;
  assert (select status='unscheduled' and completed_at is null from jobs where id=open_job);
end $$;
rollback;
