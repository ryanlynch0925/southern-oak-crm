-- Synthetic representative data on schema 040, before the RH-03 upgrade.
begin;
insert into auth.users(id,email) select md5(r)::uuid, r || '@example.invalid'
  from unnest(array['recovery-owner','recovery-admin','recovery-office','recovery-field']) r;
update profiles set role=split_part(split_part(email,'@',1),'-',2);

insert into crews(id,crew_number) values (md5('recovery-crew')::uuid,'recovery-fixture');
insert into builders(id,name) values (md5('recovery-builder')::uuid,'Synthetic Recovery Builder');

set local role anon;
select submit_estimate_intake('{"name":"Synthetic Recovery","phone":"4045550142","job_type":"driveway"}',
  md5('recovery-capability')::uuid) as estimate_key \gset
select save_estimate_photo(:'estimate_key',md5('recovery-capability')::uuid,md5('recovery-photo')::uuid,'fixture.png',
  'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAE0lEQVR4nGNkaGBgYGBgAhEMDAAGKgCE2O/yUgAAAABJRU5ErkJggg==') as photo \gset
set local role authenticated;
select set_config('request.jwt.claim.sub',md5('recovery-office'),true) as actor \gset
insert into schedule_events (id,estimate_id,builder_step,scheduled_date)
  values (md5('recovery-visit')::uuid,:'estimate_key','site_visit','2027-01-04');
select complete_schedule_site_visit(:'estimate_key',md5('recovery-visit')::uuid) as completed \gset
select set_config('request.jwt.claim.sub',md5('recovery-admin'),true) as actor \gset
select publish_final_estimate(:'estimate_key',
  '{"pricing_source":"manual","manual_reason":"Synthetic recovery fixture","customer_name":"Synthetic Recovery",
    "scope_description":"Synthetic driveway","total_amount":125,"deposit_type":"fixed","deposit_value":25,
    "payment_terms":"On completion"}')->>'access_token' as review \gset
set local role anon;
select submit_final_estimate_decision(:'review',
  '{"decision":"accepted","decision_name":"Fixture","agreement_confirmed":true,"amount_acknowledged":true,"deposit_acknowledged":true}') as accepted \gset
set local role authenticated;
select set_config('request.jwt.claim.sub',md5('recovery-office'),true) as actor \gset
select id as job_key, customer_id as customer_key from jobs where estimate_id=:'estimate_key' \gset
insert into schedule_events (id,job_id,builder_step,crew_id,scheduled_date,status)
  values (md5('recovery-residential')::uuid,:'job_key','residential_job',md5('recovery-crew')::uuid,'2027-01-05','completed');
select count(*) as drafts from prepare_quote_invoice_drafts(:'job_key') \gset
select create_operations_builder_lot(md5('recovery-builder')::uuid,'Fixture Community','4',null,null) as lot \gset
select save_builder_schedule_batch(:'lot','[
 {"builder_step":"form_slab","scheduled_date":"2027-01-04"},
 {"builder_step":"slab_prep","scheduled_date":"2027-01-05"},
 {"builder_step":"pour_slab","scheduled_date":"2027-01-06"}]',true) as scheduled \gset
update schedule_events set status='completed' where job_id=:'lot' and builder_step='form_slab';

reset role;
insert into invoices(id,customer_id,invoice_number,invoice_date,status,subtotal,total_amount)
  values(md5('recovery-invoice')::uuid,:'customer_key','SYNTHETIC-RECOVERY',finance_business_date(),'sent',45,45);
insert into jobs(id,customer_id,job_name,job_type,status) values
  (md5('recovery-legacy-job')::uuid,:'customer_key','Legacy completed fixture','driveway','completed'),
  (md5('recovery-race-job-a')::uuid,:'customer_key','Race fixture A','driveway','unscheduled'),
  (md5('recovery-race-job-b')::uuid,:'customer_key','Race fixture B','driveway','unscheduled');
-- Model a completion whose original date was never recorded.
alter table jobs disable trigger jobs_guard_operations_status;
update jobs set completed_at=null where id=md5('recovery-legacy-job')::uuid;
alter table jobs enable trigger jobs_guard_operations_status;

set local role authenticated;
select record_invoice_receipt(md5('recovery-invoice')::uuid,md5('recovery-payment')::uuid,
  finance_business_date(),23,'check','Synthetic recovery',null) as payment \gset
select set_config('request.jwt.claim.sub',md5('recovery-owner'),true) as actor \gset
select record_business_expense(jsonb_build_object('request_id',md5('recovery-expense')::uuid,
  'job_id',:'job_key','expense_date',finance_business_date(),'category','material','description','Synthetic expense','amount',7.50)) as expense \gset
commit;
