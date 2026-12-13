begin;

create table estimate_internal.public_asphalt_policy (
  singleton boolean primary key default true check (singleton),
  enabled boolean not null default false
);
insert into estimate_internal.public_asphalt_policy default values;

create table estimate_internal.public_asphalt_policy_history (
  id uuid primary key default gen_random_uuid(),
  previous_enabled boolean not null,
  enabled boolean not null check (enabled <> previous_enabled),
  changed_by uuid not null,
  changed_at timestamptz not null default clock_timestamp(),
  reason text not null check (length(reason) between 1 and 500)
);
alter table estimate_internal.public_asphalt_policy enable row level security;
alter table estimate_internal.public_asphalt_policy_history enable row level security;
revoke all on estimate_internal.public_asphalt_policy, estimate_internal.public_asphalt_policy_history
  from public, anon, authenticated;

create function public.public_asphalt_intake_available()
returns boolean language sql stable security definer set search_path = pg_catalog, pg_temp as $$
  select coalesce((select enabled from estimate_internal.public_asphalt_policy where singleton), false);
$$;

create function public.set_public_asphalt_intake(p_enabled boolean, p_reason text)
returns boolean language plpgsql security definer set search_path = pg_catalog, pg_temp as $$
declare
  actor uuid := auth.uid();
  normalized_reason text := nullif(btrim(p_reason), '');
  was_enabled boolean;
begin
  if actor is null or not public.is_owner() then raise insufficient_privilege; end if;
  if p_enabled is null or normalized_reason is null or length(normalized_reason) > 500 then
    raise exception 'Select an availability state and enter a reason of 1 to 500 characters.';
  end if;

  select enabled into strict was_enabled from estimate_internal.public_asphalt_policy
    where singleton for update;
  if p_enabled <> was_enabled then
    update estimate_internal.public_asphalt_policy set enabled = p_enabled where singleton;
    insert into estimate_internal.public_asphalt_policy_history
      (previous_enabled, enabled, changed_by, reason)
    values (was_enabled, p_enabled, actor, normalized_reason);
  end if;
  return p_enabled;
end $$;

revoke all on function public.public_asphalt_intake_available(), public.set_public_asphalt_intake(boolean, text)
  from public, anon, authenticated;
grant execute on function public.public_asphalt_intake_available() to anon, authenticated;
grant execute on function public.set_public_asphalt_intake(boolean, text) to authenticated;

create or replace function estimate_internal.create_intake(payload jsonb, p_token uuid)
returns uuid language plpgsql set search_path = pg_catalog, pg_temp as $$
declare
  key_hash bytea := sha256(uuid_send(p_token));
  fingerprint bytea;
  prior estimate_internal.intake_requests%rowtype;
  asphalt_enabled boolean;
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

  if btrim(payload->>'job_type') = 'asphalt' then
    -- Share the policy row lock with the owner RPC so new intake and deactivation serialize.
    select enabled into asphalt_enabled from estimate_internal.public_asphalt_policy
      where singleton for share;
    if asphalt_enabled is distinct from true then
      raise exception using errcode = 'P3901', message = 'Public asphalt inquiries are unavailable.';
    end if;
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

commit;
