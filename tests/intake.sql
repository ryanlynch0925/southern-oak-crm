-- Disposable empty local database only, after 034. All changes roll back.
\set ON_ERROR_STOP on
begin;
set local plpgsql.check_asserts = on;
do $$
begin
  assert not exists (select from public.profiles) and not exists (select from public.customers)
    and not exists (select from public.contact_inquiries), 'Requires empty test database';
end $$;
insert into auth.users(id,email)
select md5(r)::uuid, r || '@example.invalid' from unnest(array['owner','admin','office','field']) r;
update profiles set role = split_part(email,'@',1);

create function pg_temp.denied(statement text, expected text default '42501')
returns void language plpgsql as $$
begin
  execute statement;
  raise exception 'Unexpected success' using errcode = 'ZX001';
exception when others then
  if sqlstate <> expected then raise; end if;
end $$;

create function pg_temp.png() returns text language sql as $$ select 'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAE0lEQVR4nGNkaGBgYGBgAhEMDAAGKgCE2O/yUgAAAABJRU5ErkJggg=='::text $$;
create function pg_temp.jpg() returns text language sql as $$ select '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/2wBDAQkJCQwLDBgNDRgyIRwhMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjIyMjL/wAARCAACAAIDASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwDiqKKK+aPjz//Z'::text $$;

-- Both public contracts must pass through the same guard. This savepoint keeps
-- the capacity test independent of the photo and role fixtures below.
savepoint endpoint_checks;
set local role anon;
do $$
declare
  body jsonb := '{"first_name":"Legacy","phone":"4045550190","job_type":"patio"}';
  large jsonb := body || jsonb_build_object('notes', repeat('x', 33000));
  token uuid := gen_random_uuid();
  legacy uuid;
  keyed uuid;
begin
  perform pg_temp.denied('insert into estimates(job_type) values (''patio'')');
  perform pg_temp.denied('select estimate_internal.submit_public_estimate(null)');
  perform pg_temp.denied('select estimate_internal.create_intake(null,null)');
  perform pg_temp.denied(format('select submit_public_estimate(%L)',large),'P0001');
  perform pg_temp.denied(format('select submit_estimate_intake(%L,gen_random_uuid())',large),'P0001');
  perform pg_temp.denied('select submit_public_estimate(''[]'')','P0001');
  perform pg_temp.denied(format('select submit_estimate_intake(%L,null)',body),'P0001');
  legacy := submit_public_estimate(body);
  assert legacy = submit_public_estimate(body || '{"attachments":[{"name":"hint.png"}]}');
  perform pg_temp.denied(format('select submit_estimate_intake(%L,gen_random_uuid())',body),'P0001');
  perform pg_temp.denied(format('select remove_estimate_photo(%L,null,gen_random_uuid())',legacy));
  body := body || '{"notes":"new"}';
  keyed := submit_estimate_intake(body,token);
  assert keyed <> legacy;
  perform pg_temp.denied(format('select submit_public_estimate(%L)',body),'P0001');
  perform pg_temp.denied(format('select submit_estimate_intake(%L,gen_random_uuid())',body),'P0001');
  for i in 1..58 loop
    perform submit_public_estimate(body || jsonb_build_object('notes',i));
  end loop;
  assert keyed = submit_estimate_intake(body,token);
  assert legacy = submit_public_estimate(body - 'notes');
  body := body || '{"notes":"over quota"}';
  perform pg_temp.denied(format('select submit_public_estimate(%L)',body),'P0001');
  perform pg_temp.denied(format('select submit_estimate_intake(%L,gen_random_uuid())',body),'P0001');
end $$;
reset role;
do $$ begin
  assert (select count(*)=60 from estimates);
  assert (select count(*)=60 from estimate_internal.intake_requests);
  assert (select count(*)=1 from customers);
  assert not exists (select from jobs);
  assert not has_function_privilege('anon','estimate_internal.submit_public_estimate(jsonb)','execute');
  assert not has_function_privilege('authenticated','estimate_internal.create_intake(jsonb,uuid)','execute');
end $$;
set local role authenticated;
select pg_temp.denied($q$select submit_public_estimate('{"name":"Over","job_type":"slab"}')$q$,'P0001');
select pg_temp.denied($q$select submit_estimate_intake('{"name":"Over","job_type":"slab"}',gen_random_uuid())$q$,'P0001');
reset role;
update estimate_internal.intake_requests set created_at=now()-interval '61 minutes';
set local role anon;
select submit_public_estimate('{"first_name":"Legacy","phone":"4045550190","job_type":"patio"}');
reset role;
do $$ begin assert (select count(*)=61 from estimates); end $$;
-- A submitted phone and email that point to different customers remain ambiguous.
set local role anon;
select submit_public_estimate('{"name":"Other","email":"other@example.invalid","job_type":"repair"}');
do $$
declare mixed jsonb := '{"name":"Mixed","phone":"4045550190","email":"other@example.invalid","job_type":"repair"}';
begin
  perform pg_temp.denied(format('select submit_public_estimate(%L)',mixed),'P0001');
  perform pg_temp.denied(format('select submit_estimate_intake(%L,gen_random_uuid())',mixed),'P0001');
end $$;
reset role;
do $$ begin
  assert (select count(*)=62 from estimates);
  assert (select count(*)=2 from customers);
end $$;
rollback to endpoint_checks;

set local role anon;
do $$
declare k uuid := gen_random_uuid();
begin
  perform pg_temp.denied('select name from contact_inquiries');
  perform pg_temp.denied('select * from estimate_internal.intake_files');
  perform pg_temp.denied('select mark_inquiry_followed_up(null)');
  perform pg_temp.denied('select list_estimate_photos(null)');
  perform pg_temp.denied('select read_estimate_photo(null,null)');
  perform pg_temp.denied($q$select submit_contact_inquiry(gen_random_uuid(),' ','4045550100','Hello')$q$,'P0001');
  perform pg_temp.denied($q$select submit_contact_inquiry(gen_random_uuid(),'Fixture','123','Hello')$q$,'P0001');
  perform pg_temp.denied($q$select submit_contact_inquiry(gen_random_uuid(),'Fixture','4045550100',E'\t    ')$q$,'P0001');
  perform pg_temp.denied($q$select submit_contact_inquiry(gen_random_uuid(),'Fixture','4045550100',repeat('a',2001))$q$,'P0001');
  assert submit_contact_inquiry(k,' Fixture ','+1 (404) 555-0100','Hello');
  assert submit_contact_inquiry(k,'Fixture','4045550100','Hello');
  perform pg_temp.denied(format('select submit_contact_inquiry(%L,''Other'',''4045550100'',''Hello'')',k),'P0001');
  assert submit_contact_inquiry(gen_random_uuid(),'Fixture','4045550100','Again');
  assert submit_contact_inquiry(gen_random_uuid(),'Fixture','4045550100','Third');
  perform pg_temp.denied($q$select submit_contact_inquiry(gen_random_uuid(),'Fixture','4045550100','Fourth')$q$,'P0001');
end $$;
reset role;
do $$ begin
  assert (select count(*)=3 from contact_inquiries);
  assert not exists (select from customers) and not exists (select from estimates);
end $$;

set local role anon;
do $$
declare
  payload jsonb := '{"name":"Fixture","phone":"4045550111","email":"fixture@example.invalid","job_type":"driveway","estimate_decision":"yes","customer_type":"residential"}';
  a uuid := md5('token-a')::uuid;
  b uuid := md5('token-b')::uuid;
  first_id uuid := submit_estimate_intake(payload,a);
  second_id uuid;
  slot uuid := gen_random_uuid();
  cancelled uuid := gen_random_uuid();
  big text;
begin
  assert first_id = submit_estimate_intake(payload,a);
  perform pg_temp.denied(format('select submit_estimate_intake(%L,%L)',payload - 'phone',a),'P0001');
  second_id := submit_estimate_intake(payload || '{"estimate_decision":"no","decision_feedback_reason":""}',b);
  assert second_id <> first_id;
  perform submit_public_estimate(payload || '{"phone":"+1 (404) 555-0111","email":""}');
  assert save_intake_feedback(second_id,b,'Timing','Later');
  assert save_intake_feedback(second_id,b,'Timing','Later');
  assert not save_intake_feedback(first_id,a,'Timing','Later');
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,gen_random_uuid(),''a.png'',pg_temp.png())',first_id,b));
  perform pg_temp.denied(format('select remove_estimate_photo(%L,%L,gen_random_uuid())',second_id,a));
  assert save_estimate_photo(first_id,a,slot,'a.png',pg_temp.png());
  assert save_estimate_photo(first_id,a,slot,'a.png',pg_temp.png());
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,%L,''b.jpg'',pg_temp.jpg())',first_id,a,slot),'P0001');
  assert save_estimate_photo(first_id,a,gen_random_uuid(),'b.jpg',pg_temp.jpg());
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,gen_random_uuid(),''a.jpg'',pg_temp.png())',first_id,a),'P0001');
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,gen_random_uuid(),''../a.png'',pg_temp.png())',first_id,a),'P0001');
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,gen_random_uuid(),''a.png'',repeat(''A'',200))',first_id,a),'P0001');
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,gen_random_uuid(),''a.png'',repeat(''A'',5592409))',first_id,a),'P0001');
  assert remove_estimate_photo(first_id,a,cancelled);
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,%L,''a.png'',pg_temp.png())',first_id,a,cancelled),'P0001');
  for i in 1..7 loop
    assert save_estimate_photo(first_id,a,gen_random_uuid(),'extra.png',pg_temp.png());
  end loop;
  perform pg_temp.denied(format('select save_estimate_photo(%L,%L,gen_random_uuid(),''extra.png'',pg_temp.png())',first_id,a),'P0001');
  -- Synthetic JPEG with 63 valid 64 KiB comment segments.
  big := replace(encode(overlay(decode(pg_temp.jpg(),'base64') placing
    decode(repeat('fffefffe'||repeat('00',65532),63),'hex') from 3 for 0),'base64'),E'\n','');
  for i in 1..3 loop
    assert save_estimate_photo(second_id,b,gen_random_uuid(),'large.jpg',big);
  end loop;
  begin
    perform save_estimate_photo(second_id,b,gen_random_uuid(),'large.jpg',big);
    assert false;
  exception when raise_exception then assert sqlerrm='Attachment limit reached'; end;
  assert save_estimate_photo(second_id,b,slot,'remove.png',pg_temp.png());
  assert remove_estimate_photo(second_id,b,slot);
end $$;
reset role;

do $$ begin
  assert (select count(*)=1 from customers);
  assert (select count(*)=3 and bool_and(status='pending') and count(distinct customer_id)=1 from estimates);
  assert not exists (select from jobs);
  assert (select count(*)=1 from estimates where decision_feedback_reason='Timing');
  assert (select count(*)=12 from estimate_internal.intake_files where body is not null);
end $$;
set local role authenticated;
do $$
declare r text; a uuid; b uuid; picture uuid; inquiry uuid;
begin
  perform set_config('request.jwt.claim.sub',md5('field')::uuid::text,true);
  assert not exists(select id from contact_inquiries);
  perform pg_temp.denied('select mark_inquiry_followed_up(null)');
  perform pg_temp.denied('select list_estimate_photos(null)');
  perform pg_temp.denied('select read_estimate_photo(null,null)');
  foreach r in array array['owner','office','admin'] loop
    perform set_config('request.jwt.claim.sub',md5(r)::uuid::text,true);
    assert (select count(id)=3 from contact_inquiries where name='Fixture' and phone='4045550100');
    select id into inquiry from contact_inquiries where followed_up_at is null limit 1;
    assert mark_inquiry_followed_up(inquiry);
    assert (select followed_up_by=auth.uid() from contact_inquiries where id=inquiry);
    perform pg_temp.denied('select request_id from contact_inquiries');
    perform pg_temp.denied('update contact_inquiries set name=null');
    perform pg_temp.denied('select * from estimate_internal.intake_requests');
    select id into a from estimates where estimate_decision='yes' and exists(select from list_estimate_photos(estimates.id));
    select id into b from estimates where estimate_decision='no';
    assert a is not null and b is not null;
    assert (select count(*)=9 from list_estimate_photos(a));
    assert (select count(*)=3 from list_estimate_photos(b));
    select id into picture from list_estimate_photos(a) where filename='a.png';
    assert decode(read_estimate_photo(a,picture),'base64')=decode(pg_temp.png(),'base64');
    assert read_estimate_photo(b,picture) is null;
    select id into picture from list_estimate_photos(a) where filename='b.jpg';
    assert decode(read_estimate_photo(a,picture),'base64')=decode(pg_temp.jpg(),'base64');
  end loop;
end $$;
reset role;
update estimate_internal.intake_requests set created_at=now()-interval '31 minutes';
select estimate_id as expired from estimate_internal.intake_requests where token_hash=sha256(uuid_send(md5('token-a')::uuid)) \gset
set local role anon;
select pg_temp.denied(format('select remove_estimate_photo(%L,md5(''token-a'')::uuid,gen_random_uuid())',:'expired'));
select pg_temp.denied(format('select save_estimate_photo(%L,md5(''token-a'')::uuid,gen_random_uuid(),''a.png'',pg_temp.png())',:'expired'));
do $$ begin
  for i in 1..27 loop
    assert submit_contact_inquiry(gen_random_uuid(),'Fixture','40455501'||lpad(i::text,2,'0'),'Hello');
  end loop;
  perform pg_temp.denied($q$select submit_contact_inquiry(gen_random_uuid(),'Fixture','4045550199','Hello')$q$,'P0001');
end $$;
reset role;
delete from estimates where id=:'expired';
do $$ begin assert (select count(*)=3 from estimate_internal.intake_files where body is not null); end $$;
rollback;
\echo Intake assertions passed and rolled back.
