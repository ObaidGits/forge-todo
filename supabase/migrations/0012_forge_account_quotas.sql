-- Forge backend — per-account quotas, upload rate limiting, account suspension
-- and a signup gate for a SHARED, operator-hosted deployment.
--
-- Why this exists. Migrations 0001–0011 make one account unable to read or write
-- another account's data (RLS on every table, ownership derived from auth.uid()).
-- That is tenant ISOLATION, and it was sufficient while each person ran their own
-- backend. It says nothing about tenant FAIRNESS.
--
-- The published release binds the app to one operator-owned Supabase project, and
-- the publishable key inside the APK is public by design, so anybody who installs
-- it can create an account and write into that one project. Isolation guarantees
-- they cannot read anyone else's rows. It does not stop one account from
-- exhausting the project's storage, egress or row budget for EVERY other account
-- — which is a denial of service against people whose data is perfectly isolated
-- and perfectly unreachable.
--
-- The four levers this adds, all enforced server-side because a client-side limit
-- is advice to an attacker:
--
--   1. a per-account cap on stored synced bytes;
--   2. a per-account cap on entity rows;
--   3. a rolling per-account hourly upload allowance;
--   4. per-account suspension, plus a switch that closes new signups.
--
-- Enforcement lives in TRIGGERS on `forge.change_feed` and `forge.entities`
-- rather than inside a rewritten `forge.push`. That is deliberate:
--
--   * `forge.push` applies each semantic group inside its own subtransaction
--     with `exception when others then ... 'rejection_reason', sqlerrm`. A
--     trigger that raises therefore rolls that group back and reports it to the
--     client as `outcome: 'rejected'` carrying this file's message — a path the
--     client already parses (`supabase_sync_transport.dart`) and reports as
--     undeliverable. No client change is needed for a quota refusal to surface.
--   * duplicating ~200 lines of `push` to add four `if`s would leave two copies
--     of the protocol to keep in step.
--   * a trigger also covers any future write path, not just today's RPC.
--
-- Accounting is therefore automatically consistent with acceptance: the counter
-- update happens in the same subtransaction as the write it accounts for, so a
-- rejected group leaves the counters untouched without any compensating logic.
--
-- Limits are DATA, not code: `forge.service_limits` holds the defaults and any
-- `forge.remote_profiles` override wins, so the operator retunes with an UPDATE
-- instead of a redeploy.
--
-- Reads are never blocked. A suspended or over-quota account can still pull, so
-- the remedy is always "stop uploading", never "your data is hostage".

begin;

-- ---------------------------------------------------------------------------
-- Operator-tunable service defaults. Exactly one row.
--
-- RLS is enabled with NO policy, so `authenticated` cannot read or change the
-- limits it is subject to. `service_role` bypasses RLS, which is how the
-- operator edits them; the triggers below are SECURITY DEFINER and so do not
-- need a grant either.
-- ---------------------------------------------------------------------------
create table if not exists forge.service_limits (
  id integer primary key default 1 check (id = 1),

  -- Total accepted `change_feed` payload bytes an account may hold. Forge's
  -- replicated entities are text (tasks, notes, goals, habits), so this is a
  -- large allowance in practice; files are governed separately by the Storage
  -- bucket's own per-object cap and `max_attachment_objects` below.
  default_max_stored_bytes bigint not null default 52428800
    check (default_max_stored_bytes > 0),

  -- Entity-row ceiling. Bounds index and vacuum cost, which bytes alone do not.
  default_max_entities bigint not null default 100000
    check (default_max_entities > 0),

  -- Rolling one-hour upload allowance. Counts ACCEPTED bytes only, so it caps
  -- sustained growth and egress rather than request volume; request-rate abuse
  -- is the platform's own concern (Supabase applies its own limits) and is not
  -- something a per-row trigger can see.
  default_max_bytes_per_hour bigint not null default 26214400
    check (default_max_bytes_per_hour > 0),

  -- Objects an account may keep in the `forge-attachments` bucket (ADR-0008).
  -- The bucket already caps each object at 50 MiB; this caps the count.
  default_max_attachment_objects integer not null default 2000
    check (default_max_attachment_objects > 0),

  -- The signup gate. False stops NEW accounts being provisioned; every existing
  -- account keeps working. This is the only lever that can close a public
  -- deployment, because the publishable key in a shipped build cannot be
  -- un-published.
  accepting_new_accounts boolean not null default true,

  updated_at timestamptz not null default statement_timestamp()
);

insert into forge.service_limits(id) values (1) on conflict (id) do nothing;

alter table forge.service_limits enable row level security;
revoke all on forge.service_limits from anon, authenticated;

comment on table forge.service_limits is
  'Single-row operator-tunable defaults for a shared deployment. service_role only.';

-- ---------------------------------------------------------------------------
-- Per-account overrides and suspension.
--
-- A null override means "use the service default", so raising a single account's
-- ceiling never means restating the others.
-- ---------------------------------------------------------------------------
alter table forge.remote_profiles
  add column if not exists quota_max_stored_bytes bigint
    check (quota_max_stored_bytes is null or quota_max_stored_bytes > 0),
  add column if not exists quota_max_entities bigint
    check (quota_max_entities is null or quota_max_entities > 0),
  add column if not exists quota_max_bytes_per_hour bigint
    check (quota_max_bytes_per_hour is null or quota_max_bytes_per_hour > 0),
  add column if not exists quota_max_attachment_objects integer
    check (quota_max_attachment_objects is null or quota_max_attachment_objects > 0),
  add column if not exists suspended_at timestamptz,
  add column if not exists suspension_reason text;

comment on column forge.remote_profiles.suspended_at is
  'When set, the account may still PULL but every write is refused (see forge.suspend_account).';

-- ---------------------------------------------------------------------------
-- Per-account usage counters.
--
-- Maintained by the triggers below, inside the same subtransaction as the write
-- being counted, so the numbers can never drift from what was accepted.
--
-- The owner may read their OWN row: a person is entitled to know how close they
-- are to a limit that will otherwise refuse their work with no warning. They can
-- read only their own, and cannot write it at all.
-- ---------------------------------------------------------------------------
create table if not exists forge.owner_usage (
  remote_profile_id uuid primary key
    references forge.remote_profiles(id) on delete cascade,
  stored_bytes bigint not null default 0 check (stored_bytes >= 0),
  entity_count bigint not null default 0 check (entity_count >= 0),
  window_started_at timestamptz not null default statement_timestamp(),
  window_bytes bigint not null default 0 check (window_bytes >= 0),
  updated_at timestamptz not null default statement_timestamp()
);

alter table forge.owner_usage enable row level security;

drop policy if exists owner_usage_owner_read on forge.owner_usage;
create policy owner_usage_owner_read on forge.owner_usage
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = owner_usage.remote_profile_id
      and p.owner_user_id = (select auth.uid())
  ));

revoke all on forge.owner_usage from anon, authenticated;
grant select on forge.owner_usage to authenticated;

comment on table forge.owner_usage is
  'Per-account accepted-byte/entity counters and the rolling hourly upload window.';

-- ---------------------------------------------------------------------------
-- The effective limits for one account: override if present, default otherwise.
-- ---------------------------------------------------------------------------
create or replace function forge.effective_limits(p_remote_profile_id uuid)
returns table (
  max_stored_bytes bigint,
  max_entities bigint,
  max_bytes_per_hour bigint,
  max_attachment_objects integer,
  suspended_at timestamptz,
  suspension_reason text
)
language sql
stable
security definer
set search_path = pg_catalog, forge
as $$
  select
    coalesce(rp.quota_max_stored_bytes, sl.default_max_stored_bytes),
    coalesce(rp.quota_max_entities, sl.default_max_entities),
    coalesce(rp.quota_max_bytes_per_hour, sl.default_max_bytes_per_hour),
    coalesce(rp.quota_max_attachment_objects, sl.default_max_attachment_objects),
    rp.suspended_at,
    rp.suspension_reason
  from forge.remote_profiles rp
  cross join forge.service_limits sl
  where rp.id = p_remote_profile_id;
$$;

-- ---------------------------------------------------------------------------
-- Byte quota, hourly allowance and suspension, enforced per accepted change.
--
-- Messages are written for the person who will read them in the app: they say
-- what happened and what to do, and name no internals. They travel verbatim as
-- `rejection_reason`.
-- ---------------------------------------------------------------------------
create or replace function forge.enforce_change_quota()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_bytes bigint := octet_length(new.payload::text)
                  + octet_length(new.field_versions::text);
  v_limits record;
  v_usage forge.owner_usage%rowtype;
  v_window_start timestamptz;
  v_window_bytes bigint;
begin
  select * into v_limits from forge.effective_limits(new.remote_profile_id);

  if v_limits.suspended_at is not null then
    raise exception using errcode = '42501',
      message = 'This account cannot upload on this Forge server'
        || coalesce(' (' || v_limits.suspension_reason || ')', '')
        || '. Your data on this device is unchanged and you can still download.';
  end if;

  insert into forge.owner_usage(remote_profile_id)
    values (new.remote_profile_id)
    on conflict (remote_profile_id) do nothing;

  -- Serialise concurrent devices belonging to the same account, so two pushes
  -- cannot each read the same pre-write total and both fit under the cap.
  select * into v_usage from forge.owner_usage
    where remote_profile_id = new.remote_profile_id
    for update;

  -- Roll the window rather than scheduling a reset: a rolling read costs nothing
  -- and a cron job that fails to run would silently grant an unlimited hour.
  if v_usage.window_started_at < statement_timestamp() - interval '1 hour' then
    v_window_start := statement_timestamp();
    v_window_bytes := 0;
  else
    v_window_start := v_usage.window_started_at;
    v_window_bytes := v_usage.window_bytes;
  end if;

  if v_usage.stored_bytes + v_bytes > v_limits.max_stored_bytes then
    raise exception using errcode = '53400',
      message = 'This account has reached its storage limit on this Forge '
        || 'server. Nothing was lost — your changes stay on this device. '
        || 'Delete some synced items, or ask the person who runs this server '
        || 'for more space.';
  end if;

  if v_window_bytes + v_bytes > v_limits.max_bytes_per_hour then
    raise exception using errcode = '53400',
      message = 'This account has uploaded a lot in the last hour, so syncing '
        || 'is paused for a while. Your changes are safe on this device and '
        || 'will upload automatically later.';
  end if;

  update forge.owner_usage
     set stored_bytes = stored_bytes + v_bytes,
         window_started_at = v_window_start,
         window_bytes = v_window_bytes + v_bytes,
         updated_at = statement_timestamp()
   where remote_profile_id = new.remote_profile_id;

  return new;
end;
$$;

drop trigger if exists change_feed_quota_guard on forge.change_feed;
create trigger change_feed_quota_guard
  before insert on forge.change_feed
  for each row execute function forge.enforce_change_quota();

-- Retention purge and epoch reset delete change_feed rows; the account should
-- get that space back. Without this, a long-lived account would ratchet towards
-- its cap on history it no longer has.
create or replace function forge.release_change_quota()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
begin
  update forge.owner_usage
     set stored_bytes = greatest(
           0,
           stored_bytes - (octet_length(old.payload::text)
                         + octet_length(old.field_versions::text))),
         updated_at = statement_timestamp()
   where remote_profile_id = old.remote_profile_id;
  return old;
end;
$$;

drop trigger if exists change_feed_quota_release on forge.change_feed;
create trigger change_feed_quota_release
  after delete on forge.change_feed
  for each row execute function forge.release_change_quota();

-- ---------------------------------------------------------------------------
-- Entity-row ceiling. Bytes alone do not bound index size, autovacuum cost or
-- pull-page count, so rows are capped separately.
--
-- Entities are never hard-deleted by the protocol (a delete is a tombstone), so
-- this counter only rises for a live account; an epoch purge that removes rows
-- releases it through the delete trigger below.
-- ---------------------------------------------------------------------------
create or replace function forge.enforce_entity_quota()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_limits record;
  v_usage forge.owner_usage%rowtype;
begin
  select * into v_limits from forge.effective_limits(new.remote_profile_id);

  insert into forge.owner_usage(remote_profile_id)
    values (new.remote_profile_id)
    on conflict (remote_profile_id) do nothing;

  select * into v_usage from forge.owner_usage
    where remote_profile_id = new.remote_profile_id
    for update;

  if v_usage.entity_count + 1 > v_limits.max_entities then
    raise exception using errcode = '53400',
      message = 'This account has reached the maximum number of items it can '
        || 'sync on this Forge server. Your changes stay on this device. '
        || 'Delete some synced items, or ask the person who runs this server '
        || 'to raise the limit.';
  end if;

  update forge.owner_usage
     set entity_count = entity_count + 1,
         updated_at = statement_timestamp()
   where remote_profile_id = new.remote_profile_id;

  return new;
end;
$$;

drop trigger if exists entities_quota_guard on forge.entities;
create trigger entities_quota_guard
  before insert on forge.entities
  for each row execute function forge.enforce_entity_quota();

create or replace function forge.release_entity_quota()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
begin
  update forge.owner_usage
     set entity_count = greatest(0, entity_count - 1),
         updated_at = statement_timestamp()
   where remote_profile_id = old.remote_profile_id;
  return old;
end;
$$;

drop trigger if exists entities_quota_release on forge.entities;
create trigger entities_quota_release
  after delete on forge.entities
  for each row execute function forge.release_entity_quota();

-- ---------------------------------------------------------------------------
-- Attachment object ceiling (ADR-0008 / migration 0011).
--
-- The bucket already caps each object at 50 MiB, which bounds one upload and
-- says nothing about ten thousand of them. Storage RLS is the only place this
-- can be enforced, because blobs never pass through `forge.push`.
--
-- Suspension is folded in here too: a suspended account must not be able to
-- keep uploading files just because the block it hit was on entity writes.
-- ---------------------------------------------------------------------------
create or replace function forge.attachment_upload_allowed(p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = pg_catalog, forge, storage
as $$
declare
  v_profile uuid;
  v_limits record;
  v_count integer;
begin
  -- The first path segment is the owning remote profile; 0011's
  -- `forge.owns_storage_path` has already established that it belongs to the
  -- caller, so this only has to decide whether there is room for one more.
  begin
    v_profile := (storage.foldername(p_name))[1]::uuid;
  exception when others then
    return false;
  end;

  select * into v_limits from forge.effective_limits(v_profile);
  if not found or v_limits.suspended_at is not null then
    return false;
  end if;

  select count(*) into v_count
    from storage.objects o
   where o.bucket_id = 'forge-attachments'
     and (storage.foldername(o.name))[1] = v_profile::text;

  return v_count < v_limits.max_attachment_objects;
end;
$$;

revoke all on function forge.attachment_upload_allowed(text) from anon;

-- Replace 0011's insert policy with the same ownership rule PLUS the ceiling.
-- Ownership stays first so a foreign path is refused before any counting.
drop policy if exists forge_attachments_insert on storage.objects;
create policy forge_attachments_insert on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'forge-attachments'
    and forge.owns_storage_path(name)
    and forge.attachment_upload_allowed(name)
  );

-- ---------------------------------------------------------------------------
-- The signup gate.
--
-- `forge.ensure_remote_profile` (0005/0008) is the only way an account acquires
-- a remote profile, but the gate is a trigger rather than an edit to that
-- function so that closing signups cannot be bypassed by any later provisioning
-- path, and so this migration does not restate 60 lines of a function it does
-- not otherwise change.
--
-- Default is OPEN: applying this migration changes nothing for an existing
-- deployment until the operator flips the switch.
-- ---------------------------------------------------------------------------
create or replace function forge.enforce_signup_gate()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_open boolean;
begin
  select accepting_new_accounts into v_open from forge.service_limits where id = 1;
  if v_open is false then
    raise exception using errcode = '42501',
      message = 'This Forge server is not accepting new accounts right now. '
        || 'Forge still works fully offline on this device, and you can turn on '
        || 'sync later.';
  end if;
  return new;
end;
$$;

drop trigger if exists remote_profiles_signup_gate on forge.remote_profiles;
create trigger remote_profiles_signup_gate
  before insert on forge.remote_profiles
  for each row execute function forge.enforce_signup_gate();

-- Seed the usage row with the profile. The quota triggers create it on demand
-- anyway, but a freshly linked account would otherwise have NO usage row until
-- its first upload — so anything that reads "how much have I used?" would have
-- to treat a missing row and a zero row as the same thing.
create or replace function forge.seed_owner_usage()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
begin
  insert into forge.owner_usage(remote_profile_id) values (new.id)
    on conflict (remote_profile_id) do nothing;
  return new;
end;
$$;

drop trigger if exists remote_profiles_seed_usage on forge.remote_profiles;
create trigger remote_profiles_seed_usage
  after insert on forge.remote_profiles
  for each row execute function forge.seed_owner_usage();

-- ---------------------------------------------------------------------------
-- Operator surface. service_role only — none of this is reachable by an app.
--
-- "No way to see or remove an abusive account" was the real gap: a limit with no
-- visibility is a limit nobody can administer.
-- ---------------------------------------------------------------------------
create or replace view forge.account_usage_report as
  select
    rp.id                         as remote_profile_id,
    rp.owner_user_id,
    u.email,
    u.last_sign_in_at,
    rp.created_at                 as account_created_at,
    rp.suspended_at,
    rp.suspension_reason,
    coalesce(ou.stored_bytes, 0)  as stored_bytes,
    coalesce(ou.entity_count, 0)  as entity_count,
    coalesce(ou.window_bytes, 0)  as bytes_this_hour,
    el.max_stored_bytes,
    el.max_entities,
    round(
      100.0 * coalesce(ou.stored_bytes, 0) / greatest(el.max_stored_bytes, 1), 1
    )                             as percent_of_storage_limit
  from forge.remote_profiles rp
  left join forge.owner_usage ou on ou.remote_profile_id = rp.id
  left join auth.users u on u.id = rp.owner_user_id
  cross join lateral forge.effective_limits(rp.id) el
  order by coalesce(ou.stored_bytes, 0) desc;

revoke all on forge.account_usage_report from anon, authenticated;

comment on view forge.account_usage_report is
  'Operator report: per-account usage against its effective limits. service_role only.';

-- Suspend / release. Writes are refused while suspended; reads keep working, so
-- this is a stop on abuse and not a way to hold a person's data hostage.
create or replace function forge.suspend_account(
  p_owner_user_id uuid,
  p_reason text
) returns void
language sql
security definer
set search_path = pg_catalog, forge
as $$
  update forge.remote_profiles
     set suspended_at = statement_timestamp(),
         suspension_reason = p_reason
   where owner_user_id = p_owner_user_id;
$$;

create or replace function forge.release_account(p_owner_user_id uuid)
returns void
language sql
security definer
set search_path = pg_catalog, forge
as $$
  update forge.remote_profiles
     set suspended_at = null,
         suspension_reason = null
   where owner_user_id = p_owner_user_id;
$$;

-- Rebuild the counters from the accepted rows. A migration lands on a database
-- that already holds data, and a fresh counter table starting at zero would
-- grant every existing account a free quota; this is also the repair path if a
-- counter is ever suspected of drifting.
create or replace function forge.recompute_owner_usage()
returns void
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
begin
  insert into forge.owner_usage(remote_profile_id)
    select id from forge.remote_profiles
    on conflict (remote_profile_id) do nothing;

  update forge.owner_usage ou
     set stored_bytes = coalesce(cf.total, 0),
         entity_count = coalesce(en.total, 0),
         updated_at = statement_timestamp()
    from (select id from forge.remote_profiles) rp
    left join (
      select remote_profile_id,
             sum(octet_length(payload::text) + octet_length(field_versions::text)) as total
        from forge.change_feed group by remote_profile_id
    ) cf on cf.remote_profile_id = rp.id
    left join (
      select remote_profile_id, count(*) as total
        from forge.entities group by remote_profile_id
    ) en on en.remote_profile_id = rp.id
   where ou.remote_profile_id = rp.id;
end;
$$;

-- These are operator tools, not app endpoints. The revoke targets PUBLIC, not
-- `authenticated`: PostgreSQL grants EXECUTE to PUBLIC on every new function, so
-- revoking from `authenticated` alone leaves the PUBLIC grant standing and the
-- function still callable — and because the `forge` schema is exposed to
-- PostgREST, "callable" means any signed-in user could POST
-- `/rest/v1/rpc/suspend_account` and suspend somebody, or un-suspend themselves.
-- Only `service_role` (which is not PUBLIC-limited) may run these.
revoke all on function forge.suspend_account(uuid, text) from public;
revoke all on function forge.release_account(uuid) from public;
revoke all on function forge.recompute_owner_usage() from public;
revoke all on function forge.effective_limits(uuid) from public;
grant execute on function forge.suspend_account(uuid, text) to service_role;
grant execute on function forge.release_account(uuid) to service_role;
grant execute on function forge.recompute_owner_usage() to service_role;
grant select on forge.account_usage_report to service_role;

select forge.recompute_owner_usage();

commit;
