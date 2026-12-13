-- After 033. No bucket, public object URLs or temporary objects. Each committed
-- attachment belongs to one saved estimate. Historical filename hints stay intact.
begin;

create table public.contact_inquiries (
  id uuid primary key default gen_random_uuid(),
  request_id uuid unique not null,
  name text not null,
  phone text not null,
  message text not null,
  created_at timestamptz not null default clock_timestamp(),
  followed_up_at timestamptz,
  followed_up_by uuid references public.profiles(id) on delete set null
);
create index contact_received on public.contact_inquiries(created_at desc);
create index contact_phone_received on public.contact_inquiries(phone, created_at desc);
alter table public.contact_inquiries enable row level security;
revoke all on public.contact_inquiries from public, anon, authenticated;
grant select (id, name, phone, message, created_at, followed_up_at, followed_up_by)
  on public.contact_inquiries to authenticated;
create policy "Operations can read contact inquiries" on public.contact_inquiries
  for select to authenticated using (public.can_manage_operations());

create function public.submit_contact_inquiry(
  p_request_id uuid, p_name text, p_phone text, p_message text
) returns boolean language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  v_name text := regexp_replace(p_name, '^[[:space:]]+|[[:space:]]+$', '', 'g');
  v_phone text := public.normalize_customer_phone_for_match(p_phone);
  v_message text := regexp_replace(p_message, '^[[:space:]]+|[[:space:]]+$', '', 'g');
  previous public.contact_inquiries%rowtype;
begin
  if p_request_id is null or coalesce(length(v_name),0) not between 2 and 100
     or length(p_name) > 100 or v_name ~ '[[:cntrl:]]'
     or coalesce(length(v_phone),0) <> 10 or length(p_phone) > 30
     or p_phone !~ '^[+]?[0-9 ().-]+$'
     or coalesce(length(v_message),0) not between 5 and 2000 or length(p_message) > 2000
     or translate(v_message, E'\n\r\t', '') ~ '[[:cntrl:]]' then
    raise exception 'Invalid contact details';
  end if;

  -- Serialize the duplicate check and both rolling limits. Replays cost no slot.
  perform pg_advisory_xact_lock(34001);
  select * into previous from public.contact_inquiries where request_id = p_request_id;
  if found then
    if (previous.name, previous.phone, previous.message) is distinct from
       (v_name, v_phone, v_message) then raise exception 'Request changed'; end if;
    return true;
  end if;
  if (select count(*) from public.contact_inquiries
      where created_at > now() - interval '1 minute') >= 30
     or (select count(*) from public.contact_inquiries
         where phone = v_phone and created_at > now() - interval '15 minutes') >= 3 then
    raise exception 'Too many messages. Try later.';
  end if;
  insert into public.contact_inquiries(request_id, name, phone, message)
    values (p_request_id, v_name, v_phone, v_message);
  return true;
end $$;

create function public.mark_inquiry_followed_up(p_id uuid)
returns boolean language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  update public.contact_inquiries set followed_up_at = clock_timestamp(), followed_up_by = auth.uid()
    where id = p_id and followed_up_at is null;
  return exists(select from public.contact_inquiries where id = p_id and followed_up_at is not null);
end $$;

-- A random per-submission capability doubles as the idempotency key. Store only
-- its digest. Replays recover the same estimate, never renew the upload window.
create table estimate_internal.intake_requests (
  estimate_id uuid primary key references public.estimates(id) on delete cascade,
  token_hash bytea unique, -- NULL only for legacy requests, never authorizes uploads
  payload_hash bytea not null,
  created_at timestamptz not null default clock_timestamp()
);
create index intake_received on estimate_internal.intake_requests(created_at);
create table estimate_internal.intake_files (
  id uuid primary key default gen_random_uuid(),
  estimate_id uuid not null references estimate_internal.intake_requests on delete cascade,
  request_id uuid not null,
  filename text,
  body bytea,
  unique (estimate_id, request_id),
  check ((body is null) = (filename is null)),
  check (octet_length(body) between 1 and 4194304)
);
alter table estimate_internal.intake_requests enable row level security;
alter table estimate_internal.intake_files enable row level security;
revoke all on estimate_internal.intake_requests, estimate_internal.intake_files
  from public, anon, authenticated;

-- Keep 024's matching and insert implementation intact behind both public RPCs.
-- ALTER preserves the original ACL, so remove those EXECUTE grants explicitly.
alter function public.submit_public_estimate(jsonb) set schema estimate_internal;
revoke all on function estimate_internal.submit_public_estimate(jsonb)
  from public, anon, authenticated;
revoke insert, truncate on public.estimates from public, anon;

create function estimate_internal.create_intake(payload jsonb, p_token uuid)
returns uuid language plpgsql set search_path = pg_catalog, pg_temp as $$
declare
  key_hash bytea := sha256(uuid_send(p_token));
  fingerprint bytea;
  prior estimate_internal.intake_requests%rowtype;
  saved uuid;
begin
  if jsonb_typeof(payload) is distinct from 'object'
     or octet_length(payload::text) > 32768 then raise exception 'Invalid request'; end if;
  -- Filename hints never represent stored bytes and cannot vary the replay key.
  payload := payload - 'attachments';
  fingerprint := sha256(convert_to(payload::text, 'UTF8'));
  perform pg_advisory_xact_lock(34002);
  select * into prior from estimate_internal.intake_requests where token_hash = key_hash;
  if found then
    if fingerprint <> prior.payload_hash then raise exception 'Request changed'; end if;
    return prior.estimate_id;
  end if;

  -- Legacy clients have no request key. Collapse identical retries for 30 minutes.
  -- Do not return a token-bound ID or grant upload rights for a matching payload.
  select * into prior from estimate_internal.intake_requests
    where payload_hash = fingerprint and created_at > clock_timestamp() - interval '30 minutes'
    order by created_at desc limit 1;
  if found then
    if p_token is null and prior.token_hash is null then return prior.estimate_id; end if;
    raise exception 'Duplicate request';
  end if;
  if (select count(*) from estimate_internal.intake_requests
      where created_at > clock_timestamp() - interval '1 hour') >= 60 then
    raise exception 'Too many requests. Try later.';
  end if;
  saved := estimate_internal.submit_public_estimate(payload);
  insert into estimate_internal.intake_requests(estimate_id, token_hash, payload_hash)
    values (saved, key_hash, fingerprint);
  return saved;
end $$;
revoke all on function estimate_internal.create_intake(jsonb,uuid)
  from public, anon, authenticated;

create function public.submit_public_estimate(payload jsonb)
returns uuid language sql security definer set search_path = pg_catalog, pg_temp as $$
  select estimate_internal.create_intake(payload, null);
$$;

create function public.submit_estimate_intake(payload jsonb, p_token uuid)
returns uuid language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if p_token is null then raise exception 'Invalid request'; end if;
  return estimate_internal.create_intake(payload, p_token);
end $$;

create function estimate_internal.lock_intake(p_estimate_id uuid, p_token uuid)
returns void language plpgsql set search_path = pg_catalog, pg_temp as $$
declare
  started timestamptz;
begin
  select created_at into started from estimate_internal.intake_requests
    where estimate_id = p_estimate_id and token_hash = sha256(uuid_send(p_token)) for update;
  if not found or started <= clock_timestamp() - interval '30 minutes' then
    raise insufficient_privilege using message = 'Request unavailable';
  end if;
end $$;

-- Bound dimensions and inspect binary structure independently of browser MIME.
-- The client also decodes images before sending and before staff download.
create function estimate_internal.image_type(b bytea)
returns text language plpgsql immutable strict set search_path = pg_catalog, pg_temp as $$
declare
  n int := octet_length(b);
  pos int;
  len int;
  marker int;
  w bigint;
  h bigint;
  seen_data boolean := false;
  chunks int := 0;
begin
  if n < 64 then return null; end if;
  if substring(b from 1 for 16) = '\x89504e470d0a1a0a0000000d49484452'::bytea then
    w := ('x' || encode(substring(b from 17 for 4),'hex'))::bit(32)::bigint;
    h := ('x' || encode(substring(b from 21 for 4),'hex'))::bit(32)::bigint;
    if w not between 1 and 16384 or h not between 1 and 16384 or w*h > 25000000
       or get_byte(b,24) not in (1,2,4,8,16) or get_byte(b,25) not in (0,2,3,4,6)
       or get_byte(b,26) <> 0 or get_byte(b,27) <> 0 or get_byte(b,28) > 1 then return null; end if;
    pos := 33;
    while pos + 12 <= n and chunks < 4096 loop
      chunks := chunks + 1;
      len := ('x' || encode(substring(b from pos+1 for 4),'hex'))::bit(32)::int;
      if len not between 0 and n-pos-12 then return null; end if;
      if substring(b from pos+5 for 4) = '\x49444154'::bytea and len > 0 then
        if not seen_data and (get_byte(b,pos+8) & 15) <> 8 then return null; end if;
        seen_data := true;
      elsif substring(b from pos+5 for 4) = '\x49454e44'::bytea then
        if seen_data and pos+12=n and substring(b from pos+1) = '\x0000000049454e44ae426082'::bytea then
          return 'png';
        end if;
        return null;
      end if;
      pos := pos + 12 + len;
    end loop;
  elsif substring(b from 1 for 2) = '\xffd8'::bytea and substring(b from n-1) = '\xffd9'::bytea then
    pos := 2;
    while pos+4 < n and chunks < 1024 loop
      chunks := chunks + 1;
      if get_byte(b,pos) <> 255 then return null; end if;
      marker := get_byte(b,pos+1);
      len := get_byte(b,pos+2)*256 + get_byte(b,pos+3);
      if len < 2 or pos+2+len > n-2 then return null; end if;
      if marker in (192,193,194) and len >= 11 then
        h := get_byte(b,pos+5)*256 + get_byte(b,pos+6);
        w := get_byte(b,pos+7)*256 + get_byte(b,pos+8);
        if w not between 1 and 16384 or h not between 1 and 16384 or w*h > 25000000 then return null; end if;
      elsif marker = 218 and len >= 8 and w is not null and pos+2+len < n-2 then
        return 'jpeg';
      end if;
      pos := pos+2+len;
    end loop;
  end if;
  return null;
end $$;

create function public.save_estimate_photo(
  p_estimate_id uuid, p_token uuid, p_request_id uuid, p_name text, p_base64 text
) returns boolean language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  content bytea;
  kind text;
  previous estimate_internal.intake_files%rowtype;
  slots int;
  used_bytes bigint;
begin
  perform estimate_internal.lock_intake(p_estimate_id,p_token);
  if p_request_id is null or coalesce(length(p_name),0) not between 5 and 120
     or p_name ~ '[[:cntrl:]/\\]' or p_name like '%..%' or p_name like '.%'
     or coalesce(octet_length(p_base64),0) not between 1 and 5592408 then
    raise exception 'Invalid attachment';
  end if;
  begin
    content := decode(p_base64,'base64');
  exception when data_exception then
    raise exception 'Invalid attachment';
  end;
  if octet_length(content) > 4194304 then raise exception 'Photo too large'; end if;
  kind := estimate_internal.image_type(content);
  if kind is null or (kind = 'png' and p_name !~* '\.png$')
     or (kind = 'jpeg' and p_name !~* '\.jpe?g$') then raise exception 'Invalid photo'; end if;

  select * into previous from estimate_internal.intake_files
    where estimate_id = p_estimate_id and request_id = p_request_id;
  if found then
    if previous.filename is distinct from p_name or previous.body is distinct from content then
      raise exception 'Attachment cannot be replaced';
    end if;
    return true;
  end if;
  select count(*), coalesce(sum(octet_length(body)),0) into slots, used_bytes
    from estimate_internal.intake_files where estimate_id = p_estimate_id;
  if slots >= 10 or used_bytes + octet_length(content) > 12582912 then
    raise exception 'Attachment limit reached';
  end if;
  insert into estimate_internal.intake_files(estimate_id,request_id,filename,body)
    values(p_estimate_id,p_request_id,p_name,content);
  return true;
end $$;

-- Reserve the slot even when a cancelled POST is still in flight. A late retry
-- cannot recreate removed bytes. No estimate or other file is deleted.
create function public.remove_estimate_photo(p_estimate_id uuid, p_token uuid, p_request_id uuid)
returns boolean language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  perform estimate_internal.lock_intake(p_estimate_id,p_token);
  if (select count(*) from estimate_internal.intake_files where estimate_id = p_estimate_id) < 10 then
    insert into estimate_internal.intake_files(estimate_id,request_id)
      values(p_estimate_id,p_request_id) on conflict do nothing;
  end if;
  update estimate_internal.intake_files set body=null, filename=null
    where estimate_id=p_estimate_id and request_id=p_request_id;
  return found;
end $$;

create function public.list_estimate_photos(p_estimate_id uuid)
returns table(id uuid, filename text, size_bytes int)
language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  return query select f.id, f.filename, octet_length(f.body) from estimate_internal.intake_files f
    where f.estimate_id = p_estimate_id and f.body is not null order by f.filename, f.id;
end $$;

create function public.read_estimate_photo(p_estimate_id uuid, p_id uuid)
returns text language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  if not public.can_manage_operations() then raise insufficient_privilege; end if;
  return (select encode(body,'base64') from estimate_internal.intake_files
          where estimate_id = p_estimate_id and id = p_id);
end $$;

-- The public "no" flow previously edited only a browser ticket. Never allow
-- this capability to change a decision, job, price or final publication.
create function public.save_intake_feedback(
  p_estimate_id uuid, p_token uuid, p_reason text, p_comment text
) returns boolean language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
begin
  perform estimate_internal.lock_intake(p_estimate_id,p_token);
  if coalesce(length(trim(p_reason)),0) not between 1 and 100 or length(p_comment)>1000 then
    raise exception 'Invalid feedback';
  end if;
  update public.estimates set decision_feedback_reason=p_reason, decision_feedback_comment=p_comment
    where id=p_estimate_id and estimate_decision='no' and status='pending'
      and (decision_feedback_reason is null or
        (decision_feedback_reason=p_reason and decision_feedback_comment is not distinct from p_comment));
  return found;
end $$;

revoke all on function estimate_internal.lock_intake(uuid,uuid), estimate_internal.image_type(bytea),
  public.submit_public_estimate(jsonb), public.submit_contact_inquiry(uuid,text,text,text), public.submit_estimate_intake(jsonb,uuid),
  public.save_estimate_photo(uuid,uuid,uuid,text,text), public.remove_estimate_photo(uuid,uuid,uuid),
  public.save_intake_feedback(uuid,uuid,text,text), public.mark_inquiry_followed_up(uuid),
  public.list_estimate_photos(uuid), public.read_estimate_photo(uuid,uuid)
  from public, anon, authenticated;
grant execute on function public.submit_public_estimate(jsonb), public.submit_contact_inquiry(uuid,text,text,text),
  public.submit_estimate_intake(jsonb,uuid), public.save_estimate_photo(uuid,uuid,uuid,text,text),
  public.remove_estimate_photo(uuid,uuid,uuid), public.save_intake_feedback(uuid,uuid,text,text)
  to anon, authenticated;
grant execute on function public.mark_inquiry_followed_up(uuid), public.list_estimate_photos(uuid),
  public.read_estimate_photo(uuid,uuid) to authenticated;

commit;
