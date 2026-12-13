begin;
create function pg_temp.denied(statement text, expected text) returns void language plpgsql as $$
begin
  begin
    execute statement;
  exception when others then
    assert sqlerrm like expected, sqlerrm;
    return;
  end;
  raise exception 'Unexpected success in recovery permission check';
end $$;

do $$
declare
  accepted estimate_publications := (select p from estimate_publications p where status='accepted');
  linked jobs := (select j from jobs j where estimate_id=accepted.estimate_id);
begin
  assert accepted.decision='accepted' and accepted.total_amount=125 and accepted.deposit_amount=25;
  assert (select status='accepted' and customer_id=linked.customer_id from estimates where id=accepted.estimate_id);
  assert linked.status='completed' and linked.completed_at is not null and linked.purchase_order_number ~ '^PO-';
  assert (select status='completed' from schedule_events where id=md5('recovery-visit')::uuid);
  assert (select status='completed' and crew_id=md5('recovery-crew')::uuid
    from schedule_events where id=md5('recovery-residential')::uuid);
  assert (select count(*)=3 and count(distinct se.work_order_number)=3 and bool_and(j.purchase_order_number is null)
    from schedule_events se join jobs j on j.id=se.job_id where se.builder_step in ('form_slab','slab_prep','pour_slab'));
  assert (select status='completed' and completed_at is null from jobs where id=md5('recovery-legacy-job')::uuid);
  update jobs set completed_at=completed_at where id=md5('recovery-legacy-job')::uuid;
  assert (select completed_at is null from jobs where id=md5('recovery-legacy-job')::uuid);
end $$;

set local role authenticated;
select set_config('request.jwt.claim.sub',md5('recovery-owner'),true) as actor \gset
do $$
declare
  estimate_key uuid := (select estimate_id from estimate_publications where status='accepted');
  customer_key uuid := (select customer_id from estimates where id=estimate_key);
  pending_job uuid := md5('recovery-race-job-a')::uuid;
begin
  assert (select count(*)=2 and sum(total_amount)=125 from invoices where quote_publication_id is not null);
  assert (select count(*)=1 and sum(amount)=23 from payments);
  assert (select count(*)=1 and sum(amount)=7.50 from expenses);
  assert (select total_revenue=23 and unpaid_balance=22 and billed_total=45
    and total_expenses=7.50 and net_profit=15.50 from finance_dashboard_summary);
  assert not has_table_privilege(current_user, 'public.schedule_events', 'TRUNCATE');
  assert not has_table_privilege(current_user, 'public.customers', 'TRUNCATE');

  perform pg_temp.denied(format('insert into estimates(customer_id,job_type,status) values(%L,''driveway'',''accepted'')',
    customer_key), 'Estimate acceptance must%');
  perform pg_temp.denied(format('update estimates set status=''pending'' where id=%L',estimate_key),
    'The accepted estimate identity%');
  perform pg_temp.denied(format('update estimates set accepted_at=accepted_at+interval ''1 day'' where id=%L',estimate_key),
    'The accepted estimate identity%');
  perform pg_temp.denied(format('delete from estimates where id=%L',estimate_key),'Accepted estimates cannot be deleted.');
  perform pg_temp.denied(format('update jobs set estimate_id=%L where id=%L',estimate_key,pending_job),
    'An existing job cannot be relinked%');
  perform pg_temp.denied(format('update jobs set estimate_id=null where estimate_id=%L',estimate_key),
    'An existing job cannot be relinked%');
  perform pg_temp.denied('update estimate_publications set total_amount=1','permission denied%');
  perform pg_temp.denied('update expenses set amount=1','permission denied%');
  perform pg_temp.denied('delete from payments','permission denied%');
  perform pg_temp.denied('delete from invoices','permission denied%');
  insert into estimates(customer_id,job_type) values(customer_key,'driveway') returning id into estimate_key;
  perform pg_temp.denied(format('insert into jobs(customer_id,estimate_id,job_name,job_type) values(%L,%L,''Fixture'',''driveway'')',
    customer_key,estimate_key), 'An estimate-linked job requires the accepted final estimate%');
end $$;

select set_config('request.jwt.claim.sub',md5('recovery-office'),true) as actor \gset
do $$
declare
  estimate_key uuid := (select estimate_id from estimate_publications where status='accepted');
  photo uuid := (select id from list_estimate_photos(estimate_key));
begin
  assert (select total_revenue=23 and unpaid_balance=22 and total_expenses is null
    and net_profit is null from finance_dashboard_summary);
  assert (select size_bytes=76 from list_estimate_photos(estimate_key) where id=photo);
  assert sha256(decode(read_estimate_photo(estimate_key,photo),'base64')) =
    sha256(decode('iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAE0lEQVR4nGNkaGBgYGBgAhEMDAAGKgCE2O/yUgAAAABJRU5ErkJggg==','base64'));
  assert read_estimate_photo(md5('wrong-estimate')::uuid,photo) is null;
  assert (get_approved_estimate_price(estimate_key) - array['status','final_customer_price']) = '{}'::jsonb;
  perform pg_temp.denied('select * from estimate_internal.publication_pricing_audit','permission denied%');
  perform pg_temp.denied('select * from estimate_internal.intake_files','permission denied%');
end $$;

select set_config('request.jwt.claim.sub',md5('recovery-field'),true) as actor \gset
do $$ begin
  assert exists (select from schedule_calendar_view where schedule_event_id=md5('recovery-residential')::uuid);
  update schedule_events set notes='unauthorized' where id=md5('recovery-residential')::uuid;
  assert not found;
  assert not exists (select from finance_dashboard_summary);
  perform pg_temp.denied('select list_estimate_photos(null)','insufficient_privilege');
end $$;

set local role anon;
select pg_temp.denied('select * from estimate_internal.intake_files','permission denied%');
select pg_temp.denied('select read_estimate_photo(null,null)','permission denied%');
select pg_temp.denied('select * from estimate_publications','permission denied%');
select pg_temp.denied('select * from finance_dashboard_summary','permission denied%');
rollback;
