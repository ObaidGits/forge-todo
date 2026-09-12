]633;E;echo "-- Forge backend setup — all migrations, in order, in one file.";d1096cdc-ff79-41cd-b377-61ebd34da662]633;C-- Forge backend setup — all migrations, in order, in one file.
--
-- Paste this whole file into the Supabase SQL Editor and Run.
-- Generated from supabase/migrations/ on 2026-08-10 (0001–0012).
--
-- NOTE: this file previously stopped at 0008 and so omitted focus-session
-- replication, explicit restore, attachment storage and the per-account quotas.
-- Anyone who set up a backend from it was missing four migrations.
--
-- Each migration keeps its own begin/commit, so they apply as separate
-- transactions in sequence. If one fails, the ones before it stay applied
-- and you can re-run from that point.
--
-- AFTER running this, two dashboard steps remain (SQL cannot do them):
--   1. Settings -> API -> Exposed schemas: add  forge
--   2. Authentication -> URL Configuration -> Redirect URLs:
--        add  forge://auth/callback
--   3. Authentication -> Providers -> Google: enable + paste your
--        Google Cloud OAuth client ID and secret
--
-- If you are hosting this backend for OTHER PEOPLE, also read
-- docs/support/operator-runbook.md: 0012 installs per-account storage, item and
-- hourly-upload limits, account suspension and a signup gate, and that runbook is
-- how you inspect and tune them.


-- ============================================================
-- 0001_forge_sync_schema.sql
-- ============================================================

-- Forge protocol-v2 sync backend — schema, sequencing, epochs, RLS, grants.
--
-- Task 9.2 (R-SYNC-003, R-SYNC-004, NFR-SEC-002). This is the server side of
-- the protocol whose client contracts landed in task 9.1
-- (lib/features/sync/**). It is intentionally entity-generic: PostgreSQL owns
-- only server-accepted replication state (per-owner sequencing, epochs, row and
-- per-field versions, tombstones, durable conflict artifacts and one ordered
-- change feed). It never interprets a feature's payload — the client's typed
-- appliers do that — so the server stays stable as features evolve.
--
-- Authority model (data-model.md §6): the active local Drift generation is the
-- client source of truth and includes unaccepted local work; this database owns
-- only accepted state. Server acceptance order resolves conflicts; client
-- timestamps are audit data only.
--
-- Security model (NFR-SEC-002): every table forces RLS restricting each row to
-- its owner (auth.uid()); the only sanctioned write path is the reviewed
-- SECURITY DEFINER RPCs in 0002; broad direct writes are denied. Service-role
-- credentials are server-only and never ship in clients.
--
-- Apply as a migration owner, never as a client role.

begin;

create schema if not exists forge;
revoke all on schema forge from public;
grant usage on schema forge to authenticated;

-- ---------------------------------------------------------------------------
-- Remote profiles: one authenticated account owns at most one Forge profile in
-- V1 (R-SYNC-001). The remote profile id is immutable and equals some device's
-- local profile id; client entity ids are never rekeyed.
-- ---------------------------------------------------------------------------
create table forge.remote_profiles (
  id uuid primary key,
  owner_user_id uuid not null unique,
  protocol_version integer not null default 2 check (protocol_version = 2),
  -- Monotonic snapshot epoch. A retention purge increments this; a device on an
  -- earlier epoch may pull/bootstrap but cannot push first (R-SYNC-003).
  snapshot_epoch bigint not null default 0 check (snapshot_epoch >= 0),
  created_at timestamptz not null default statement_timestamp(),
  constraint remote_profile_id_nonzero
    check (id <> '00000000-0000-0000-0000-000000000000')
);

comment on table forge.remote_profiles is
  'One remote Forge profile per authenticated owner (R-SYNC-001). Immutable id; owner derives from auth.uid().';

-- ---------------------------------------------------------------------------
-- Per-owner gap-free sequence allocator. A single row per owner is locked
-- FOR UPDATE inside the push transaction to produce contiguous accepted
-- ordering (data-model.md §6 "One per-owner sequence allocator and transaction
-- produces gap-free accepted ordering"). A plain identity/sequence would leave
-- gaps on rollback, which the contiguous pull cursor forbids.
-- ---------------------------------------------------------------------------
create table forge.owner_sequences (
  remote_profile_id uuid primary key
    references forge.remote_profiles(id) on delete cascade,
  next_server_seq bigint not null default 1 check (next_server_seq >= 1)
);

comment on table forge.owner_sequences is
  'Per-owner gap-free server_seq allocator; locked FOR UPDATE within the push transaction.';

-- ---------------------------------------------------------------------------
-- Entity allowlist: the replicated protocol-v2 entity types. Mirrors the
-- client manifest (kReplicatedV1Entities in forge_replication_manifest.dart);
-- tool/sync_server_lint.py asserts the two sets are identical. The server
-- rejects any operation whose entity_type is not allowlisted before mutation.
-- ---------------------------------------------------------------------------
create table forge.replicated_entity_types (
  entity_type text primary key,
  introduced_protocol_version integer not null default 2
);

insert into forge.replicated_entity_types(entity_type) values
  ('profile_metadata'),
  ('life_area'),
  ('tag'),
  ('entity_tag'),
  ('entity_link'),
  ('task'),
  ('recurrence_rule'),
  ('task_occurrence'),
  ('task_occurrence_event'),
  ('reminder'),
  ('goal'),
  ('milestone'),
  ('roadmap'),
  ('roadmap_section'),
  ('roadmap_topic'),
  ('checklist_item'),
  ('course'),
  ('learning_item'),
  ('study_session'),
  ('study_session_event'),
  ('habit'),
  ('habit_schedule'),
  ('habit_occurrence'),
  ('habit_checkin'),
  ('habit_pause'),
  ('note'),
  ('note_link'),
  ('planning_period'),
  ('planning_entry'),
  ('planning_close_event'),
  ('planning_close_item'),
  ('planning_close_adjustment'),
  ('focus_event'),
  ('settings_portable');

comment on table forge.replicated_entity_types is
  'Server allowlist of replicated entity types; must equal the client manifest (task 9.1).';

-- ---------------------------------------------------------------------------
-- Accepted entity rows. Server-owned authority state per (owner, entity_id):
-- row version, tombstone, latest replicated payload and parent reference.
-- The ordinary local `profiles` table is never a replicated entity — remote
-- profile metadata is the special `profile_metadata` projection (R-SYNC-001).
-- ---------------------------------------------------------------------------
create table forge.entities (
  remote_profile_id uuid not null references forge.remote_profiles(id) on delete cascade,
  entity_id uuid not null,
  entity_type text not null references forge.replicated_entity_types(entity_type),
  server_version bigint not null default 1 check (server_version >= 1),
  tombstone boolean not null default false,
  parent_entity_id uuid,
  payload jsonb not null default '{}'::jsonb,
  snapshot_epoch bigint not null check (snapshot_epoch >= 0),
  -- server_seq of the change that last mutated this row.
  last_server_seq bigint not null check (last_server_seq >= 1),
  created_at timestamptz not null default statement_timestamp(),
  updated_at timestamptz not null default statement_timestamp(),
  primary key (remote_profile_id, entity_id),
  constraint entities_profile_never_ordinary
    check (entity_type <> 'profiles')
);

create index entities_parent_idx
  on forge.entities (remote_profile_id, parent_entity_id)
  where parent_entity_id is not null;

comment on table forge.entities is
  'Accepted entity rows with server row version, tombstone and latest replicated payload.';

-- Per-field versions sufficient for disjoint-field merge (R-SYNC-004). Each
-- field carries (version, last_operation_id).
create table forge.entity_field_versions (
  remote_profile_id uuid not null,
  entity_id uuid not null,
  field text not null,
  version bigint not null check (version >= 1),
  last_operation_id uuid not null,
  primary key (remote_profile_id, entity_id, field),
  foreign key (remote_profile_id, entity_id)
    references forge.entities(remote_profile_id, entity_id) on delete cascade
);

comment on table forge.entity_field_versions is
  'Per-field (version,last_operation_id) enabling disjoint-field merge (R-SYNC-004).';

-- ---------------------------------------------------------------------------
-- Ordered change feed: the authoritative per-owner pull stream ordered by
-- server_seq (R-SYNC-003). One accepted group appends a contiguous block, in
-- parent-before-child operation order. This is the cursor stream clients track.
-- ---------------------------------------------------------------------------
create table forge.change_feed (
  remote_profile_id uuid not null references forge.remote_profiles(id) on delete cascade,
  server_seq bigint not null,
  snapshot_epoch bigint not null check (snapshot_epoch >= 0),
  entity_type text not null,
  entity_id uuid not null,
  kind text not null check (kind in ('insert', 'patch', 'delete')),
  server_version bigint not null check (server_version >= 1),
  tombstone boolean not null default false,
  parent_entity_id uuid,
  payload jsonb not null default '{}'::jsonb,
  field_versions jsonb not null default '{}'::jsonb,
  group_id uuid not null,
  committed_at timestamptz not null default statement_timestamp(),
  primary key (remote_profile_id, server_seq)
);

create index change_feed_epoch_seq_idx
  on forge.change_feed (remote_profile_id, snapshot_epoch, server_seq);

comment on table forge.change_feed is
  'Authoritative ordered pull stream by server_seq; hint-only Realtime mirrors it.';

-- ---------------------------------------------------------------------------
-- Group receipts: idempotent dedupe of an accepted/rejected semantic group by
-- (owner, group_id). A replay with the same request hash returns the stored
-- result; a reused id with a different hash is rejected. Receipts survive at
-- least the supported 180-day offline window (data-model.md §6/§8).
-- ---------------------------------------------------------------------------
create table forge.group_receipts (
  remote_profile_id uuid not null references forge.remote_profiles(id) on delete cascade,
  group_id uuid not null,
  request_hash text not null check (request_hash ~ '^[0-9a-f]{64}$'),
  result jsonb not null,
  server_seq_start bigint,
  server_seq_end bigint,
  committed_at timestamptz not null default statement_timestamp(),
  primary key (remote_profile_id, group_id)
);

comment on table forge.group_receipts is
  'Idempotent per-group dedupe keyed by (owner, group_id) with stable result and request hash.';

-- Operation receipts: dedupe individual operations by (owner, operation_id) for
-- cross-group idempotence (data-model.md §6 "deduplicates by (owner,operation_id)").
create table forge.operation_receipts (
  remote_profile_id uuid not null references forge.remote_profiles(id) on delete cascade,
  operation_id uuid not null,
  group_id uuid not null,
  request_hash text not null check (request_hash ~ '^[0-9a-f]{64}$'),
  committed_at timestamptz not null default statement_timestamp(),
  primary key (remote_profile_id, operation_id)
);

comment on table forge.operation_receipts is
  'Per-operation dedupe keyed by (owner, operation_id); same id/different hash is rejected.';

-- ---------------------------------------------------------------------------
-- Durable conflict artifacts (R-SYNC-004). A same-field contention preserves
-- the exact base/local/remote values and is pullable and durable until resolved
-- plus retention expiry. Task 9.3 layers typed/entity policies on top; this
-- table is the generic durable store the server writes atomically with the
-- accepting group.
-- ---------------------------------------------------------------------------
create table forge.sync_conflicts (
  remote_profile_id uuid not null references forge.remote_profiles(id) on delete cascade,
  artifact_id uuid not null,
  entity_type text not null,
  entity_id uuid not null,
  fields jsonb not null default '[]'::jsonb,
  base_value jsonb,
  local_value jsonb,
  remote_value jsonb,
  policy text not null,
  status text not null default 'open' check (status in ('open', 'resolved')),
  resolution jsonb,
  created_server_seq bigint not null,
  snapshot_epoch bigint not null check (snapshot_epoch >= 0),
  created_at timestamptz not null default statement_timestamp(),
  resolved_at timestamptz,
  primary key (remote_profile_id, artifact_id)
);

create index sync_conflicts_open_idx
  on forge.sync_conflicts (remote_profile_id, created_server_seq)
  where status = 'open';

comment on table forge.sync_conflicts is
  'Durable, pullable conflict artifacts preserving exact base/local/remote values (R-SYNC-004).';

-- ---------------------------------------------------------------------------
-- Row Level Security. Every table forces RLS. Reads are owner-scoped; there are
-- NO write policies, so every direct INSERT/UPDATE/DELETE by the authenticated
-- role is denied — mutation happens only through the SECURITY DEFINER RPCs in
-- 0002 (NFR-SEC-002).
-- ---------------------------------------------------------------------------
do $$
declare
  t text;
begin
  foreach t in array array[
    'remote_profiles', 'owner_sequences', 'replicated_entity_types',
    'entities', 'entity_field_versions', 'change_feed', 'group_receipts',
    'operation_receipts', 'sync_conflicts'
  ] loop
    execute format('alter table forge.%I enable row level security', t);
    execute format('alter table forge.%I force row level security', t);
  end loop;
end;
$$;

-- Owner-scoped read policies. A row is visible only to its owner (auth.uid()).
create policy remote_profiles_owner_read on forge.remote_profiles
  for select to authenticated
  using (owner_user_id = (select auth.uid()));

create policy owner_sequences_owner_read on forge.owner_sequences
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = owner_sequences.remote_profile_id
      and p.owner_user_id = (select auth.uid())));

create policy entities_owner_read on forge.entities
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = entities.remote_profile_id
      and p.owner_user_id = (select auth.uid())));

create policy field_versions_owner_read on forge.entity_field_versions
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = entity_field_versions.remote_profile_id
      and p.owner_user_id = (select auth.uid())));

create policy change_feed_owner_read on forge.change_feed
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = change_feed.remote_profile_id
      and p.owner_user_id = (select auth.uid())));

create policy group_receipts_owner_read on forge.group_receipts
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = group_receipts.remote_profile_id
      and p.owner_user_id = (select auth.uid())));

create policy operation_receipts_owner_read on forge.operation_receipts
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = operation_receipts.remote_profile_id
      and p.owner_user_id = (select auth.uid())));

create policy sync_conflicts_owner_read on forge.sync_conflicts
  for select to authenticated
  using (exists (
    select 1 from forge.remote_profiles p
    where p.id = sync_conflicts.remote_profile_id
      and p.owner_user_id = (select auth.uid())));

-- The allowlist is world-readable reference data for the owner role (no owner
-- column); it is still RLS-forced and select-only.
create policy replicated_entity_types_read on forge.replicated_entity_types
  for select to authenticated using (true);

-- ---------------------------------------------------------------------------
-- Grants. Deny everything, then grant SELECT only (reads). No table-level
-- INSERT/UPDATE/DELETE is granted to clients; writes flow through RPCs (0002).
-- anon has no access at all.
-- ---------------------------------------------------------------------------
revoke all on all tables in schema forge from public, anon, authenticated;
revoke all on all sequences in schema forge from public, anon, authenticated;

grant select on
  forge.remote_profiles,
  forge.owner_sequences,
  forge.replicated_entity_types,
  forge.entities,
  forge.entity_field_versions,
  forge.change_feed,
  forge.group_receipts,
  forge.operation_receipts,
  forge.sync_conflicts
to authenticated;

commit;

-- ============================================================
-- 0002_forge_sync_rpc.sql
-- ============================================================

-- Forge protocol-v2 sync backend — RPC write/read surfaces and limits.
--
-- Task 9.2 (R-SYNC-003, R-SYNC-004, NFR-SEC-002). These SECURITY DEFINER
-- functions are the ONLY sanctioned mutation path (broad direct writes are
-- denied by RLS in 0001). They derive the authenticated owner from auth.uid()
-- and validate the request's remote_profile_id against that owner rather than
-- trusting any client-supplied ownership.
--
-- Wire vocabulary and limits mirror lib/features/sync/application/
-- sync_server_contract.dart; tool/sync_server_lint.py asserts they match.
--
-- Apply as a migration owner, never as a client role.

begin;

-- Hashing and UUIDs use core functions (sha256/convert_to/encode/
-- gen_random_uuid, all in pg_catalog on PostgreSQL 13+) so the SECURITY DEFINER
-- functions keep a tight pinned search_path without depending on where an
-- extension like pgcrypto happens to be installed.

-- ---------------------------------------------------------------------------
-- Protocol limits. These values MUST equal SyncProtocolLimits in the Dart
-- contract. The lint tool cross-checks the numeric literals.
-- ---------------------------------------------------------------------------
create or replace function forge.protocol_limits()
returns jsonb
language sql
immutable
set search_path = pg_catalog
as $$
  select jsonb_build_object(
    'max_groups_per_push', 128,
    'max_operations_per_group', 512,
    'max_operations_per_push', 2048,
    'max_changes_per_pull_page', 512,
    'max_operation_payload_bytes', 262144,
    'max_push_request_bytes', 4194304,
    'protocol_version', 2
  );
$$;

comment on function forge.protocol_limits() is
  'Canonical protocol-v2 limits; must equal SyncProtocolLimits (task 9.1/9.2).';

-- ---------------------------------------------------------------------------
-- Owner resolution helper. Raises insufficient_privilege (42501) unless the
-- authenticated user owns the remote profile. Never trusts client-supplied
-- ownership (NFR-SEC-002).
-- ---------------------------------------------------------------------------
create or replace function forge._require_owner(p_remote_profile_id uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_owner uuid;
  v_auth uuid := auth.uid();
begin
  if v_auth is null then
    raise exception using errcode = '42501', message = 'authentication required';
  end if;
  select owner_user_id into v_owner
    from forge.remote_profiles where id = p_remote_profile_id;
  if v_owner is null or v_owner <> v_auth then
    raise exception using errcode = '42501',
      message = 'remote profile ownership denied';
  end if;
end;
$$;

-- Builds the current per-field version map for one entity as
-- {field: {version, last_operation_id}}.
create or replace function forge._field_versions_json(
  p_remote_profile_id uuid,
  p_entity_id uuid
) returns jsonb
language sql
stable
security definer
set search_path = pg_catalog, forge
as $$
  select coalesce(jsonb_object_agg(
    fv.field,
    jsonb_build_object('version', fv.version, 'last_operation_id', fv.last_operation_id)
  ), '{}'::jsonb)
  from forge.entity_field_versions fv
  where fv.remote_profile_id = p_remote_profile_id
    and fv.entity_id = p_entity_id;
$$;

-- ---------------------------------------------------------------------------
-- Applies a single validated operation, allocating a server_seq, mutating the
-- entity + field versions, writing the change-feed row, and recording any
-- durable conflict artifact. Runs inside the per-group subtransaction of
-- forge.push. Raises to reject the whole group (data-model.md §6 all-or-reject).
-- ---------------------------------------------------------------------------
create or replace function forge._apply_operation(
  p_remote_profile_id uuid,
  p_epoch bigint,
  p_group_id uuid,
  p_op jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_operation_id uuid := (p_op->>'operation_id')::uuid;
  v_entity_type text := p_op->>'entity_type';
  v_entity_id uuid := (p_op->>'entity_id')::uuid;
  v_kind text := p_op->>'kind';
  v_parent uuid := nullif(p_op->>'parent_entity_id', '')::uuid;
  v_payload jsonb := coalesce(p_op->'payload', '{}'::jsonb);
  v_changed jsonb := coalesce(p_op->'changed_fields', '[]'::jsonb);
  v_base_fv jsonb := coalesce(p_op->'base_field_versions', '{}'::jsonb);
  v_limits jsonb := forge.protocol_limits();
  v_seq bigint;
  v_exists boolean;
  v_tombstone boolean;
  v_server_version bigint;
  v_field text;
  v_new_value jsonb;
  v_cur_ver bigint;
  v_base_ver bigint;
  v_prior_value jsonb;
  v_conflict_fields jsonb := '[]'::jsonb;
  v_conflict_base jsonb := '{}'::jsonb;
  v_conflict_local jsonb := '{}'::jsonb;
  v_conflict_remote jsonb := '{}'::jsonb;
  v_feed_payload jsonb := '{}'::jsonb;
  v_feed_kind text;
  v_feed_tombstone boolean := false;
  v_artifact_id uuid;
begin
  -- Payload byte bound before any mutation.
  if octet_length(v_payload::text) > (v_limits->>'max_operation_payload_bytes')::int then
    raise exception using errcode = '22023',
      message = 'operation payload exceeds limit';
  end if;

  -- Entity type must be allowlisted (mirrors client manifest).
  perform 1 from forge.replicated_entity_types where entity_type = v_entity_type;
  if not found then
    raise exception using errcode = '22023',
      message = format('entity type %s is not replicated', v_entity_type);
  end if;

  -- Allocate one gap-free server_seq for this operation. The allocator row is
  -- locked FOR UPDATE; a rejected group rolls the increment back.
  update forge.owner_sequences
    set next_server_seq = next_server_seq + 1
    where remote_profile_id = p_remote_profile_id
    returning next_server_seq - 1 into v_seq;
  if v_seq is null then
    raise exception using errcode = 'P0001', message = 'sequence allocator missing';
  end if;

  select true, e.tombstone, e.server_version
    into v_exists, v_tombstone, v_server_version
    from forge.entities e
    where e.remote_profile_id = p_remote_profile_id and e.entity_id = v_entity_id;
  v_exists := coalesce(v_exists, false);

  if v_kind = 'delete' then
    if not v_exists then
      raise exception using errcode = '23503',
        message = 'delete references unknown entity';
    end if;
    update forge.entities
      set tombstone = true,
          server_version = server_version + 1,
          snapshot_epoch = p_epoch,
          last_server_seq = v_seq,
          updated_at = statement_timestamp()
      where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id
      returning server_version into v_server_version;
    v_feed_kind := 'delete';
    v_feed_tombstone := true;
    v_feed_payload := '{}'::jsonb;

  elsif v_kind = 'insert' and not v_exists then
    insert into forge.entities(
      remote_profile_id, entity_id, entity_type, server_version, tombstone,
      parent_entity_id, payload, snapshot_epoch, last_server_seq)
    values (
      p_remote_profile_id, v_entity_id, v_entity_type, 1, false,
      v_parent, v_payload, p_epoch, v_seq);
    for v_field, v_new_value in select key, value from jsonb_each(v_payload) loop
      insert into forge.entity_field_versions(
        remote_profile_id, entity_id, field, version, last_operation_id)
      values (p_remote_profile_id, v_entity_id, v_field, 1, v_operation_id);
    end loop;
    v_feed_kind := 'insert';
    v_feed_payload := v_payload;
    v_server_version := 1;

  else
    -- patch, or an insert whose entity already exists (treated as an upsert
    -- merge). Determine the set of fields to reconcile.
    if v_kind = 'patch' then
      if not v_exists then
        raise exception using errcode = '23503',
          message = 'patch references unknown entity';
      end if;
    end if;

    -- Reconcile each changed field with per-field version arithmetic.
    for v_field in
      select value::text from jsonb_array_elements_text(
        case when jsonb_array_length(v_changed) > 0
             then v_changed
             else (select coalesce(jsonb_agg(key), '[]'::jsonb) from jsonb_each(v_payload))
        end)
    loop
      v_new_value := v_payload -> v_field;
      select fv.version into v_cur_ver
        from forge.entity_field_versions fv
        where fv.remote_profile_id = p_remote_profile_id
          and fv.entity_id = v_entity_id and fv.field = v_field;
      v_cur_ver := coalesce(v_cur_ver, 0);
      v_base_ver := coalesce((v_base_fv->>v_field)::bigint, 0);

      if v_cur_ver > v_base_ver then
        -- Same-field contention: later server acceptance (this push) wins; the
        -- prior server value is preserved as the losing value (R-SYNC-004).
        select e.payload -> v_field into v_prior_value
          from forge.entities e
          where e.remote_profile_id = p_remote_profile_id
            and e.entity_id = v_entity_id;
        v_conflict_fields := v_conflict_fields || to_jsonb(v_field);
        v_conflict_base := v_conflict_base || jsonb_build_object(v_field, null);
        v_conflict_local := v_conflict_local || jsonb_build_object(v_field, v_new_value);
        v_conflict_remote := v_conflict_remote || jsonb_build_object(v_field, v_prior_value);
      end if;

      -- Apply the incoming value and bump the field version regardless (clean
      -- apply, disjoint merge, or conflict winner all advance the field).
      update forge.entities
        set payload = jsonb_set(payload, array[v_field], coalesce(v_new_value, 'null'::jsonb), true),
            snapshot_epoch = p_epoch,
            last_server_seq = v_seq,
            updated_at = statement_timestamp()
        where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id;

      insert into forge.entity_field_versions(
        remote_profile_id, entity_id, field, version, last_operation_id)
      values (p_remote_profile_id, v_entity_id, v_field, v_cur_ver + 1, v_operation_id)
      on conflict (remote_profile_id, entity_id, field) do update
        set version = excluded.version, last_operation_id = excluded.last_operation_id;
    end loop;

    update forge.entities
      set server_version = server_version + 1,
          tombstone = false,
          snapshot_epoch = p_epoch,
          last_server_seq = v_seq,
          updated_at = statement_timestamp()
      where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id
      returning server_version into v_server_version;

    v_feed_kind := case when v_kind = 'insert' then 'insert' else 'patch' end;
    v_feed_payload := v_payload;

    -- Persist a durable conflict artifact when a same-field contention was
    -- detected. It is pullable and durable until resolved plus retention.
    if jsonb_array_length(v_conflict_fields) > 0 then
      v_artifact_id := gen_random_uuid();
      insert into forge.sync_conflicts(
        remote_profile_id, artifact_id, entity_type, entity_id, fields,
        base_value, local_value, remote_value, policy, status,
        created_server_seq, snapshot_epoch)
      values (
        p_remote_profile_id, v_artifact_id, v_entity_type, v_entity_id,
        v_conflict_fields, v_conflict_base, v_conflict_local, v_conflict_remote,
        'later_server_acceptance', 'open', v_seq, p_epoch);
    end if;
  end if;

  -- Append the ordered change-feed row for this accepted operation.
  insert into forge.change_feed(
    remote_profile_id, server_seq, snapshot_epoch, entity_type, entity_id,
    kind, server_version, tombstone, parent_entity_id, payload, field_versions,
    group_id)
  values (
    p_remote_profile_id, v_seq, p_epoch, v_entity_type, v_entity_id,
    v_feed_kind, v_server_version, v_feed_tombstone, v_parent, v_feed_payload,
    forge._field_versions_json(p_remote_profile_id, v_entity_id), p_group_id);

  -- Record per-operation dedupe (same id/different hash rejected by caller).
  insert into forge.operation_receipts(
    remote_profile_id, operation_id, group_id, request_hash)
  values (p_remote_profile_id, v_operation_id, p_group_id,
    encode(sha256(convert_to(p_op::text, 'UTF8')), 'hex'));

  return jsonb_build_object('server_seq', v_seq, 'conflict_artifact_id', v_artifact_id);
end;
$$;

-- ---------------------------------------------------------------------------
-- Group-atomic push. Rejects a stale epoch before any mutation; validates
-- request/group limits; deduplicates by group id; and applies each group in an
-- isolated subtransaction so one group is fully accepted or fully rejected
-- without affecting the others (R-SYNC-003).
-- ---------------------------------------------------------------------------
create or replace function forge.push(
  p_remote_profile_id uuid,
  p_device_id uuid,
  p_snapshot_epoch bigint,
  p_groups jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_limits jsonb := forge.protocol_limits();
  v_server_epoch bigint;
  v_results jsonb := '[]'::jsonb;
  v_group jsonb;
  v_group_id uuid;
  v_group_hash text;
  v_ops jsonb;
  v_op jsonb;
  v_op_count int;
  v_total_ops int := 0;
  v_receipt forge.group_receipts%rowtype;
  v_seen uuid[];
  v_parent uuid;
  v_seq_start bigint;
  v_seq_end bigint;
  v_op_result jsonb;
  v_idx int;
  v_op_hash text;
  v_existing_op forge.operation_receipts%rowtype;
  v_group_artifact uuid;
  v_group_result jsonb;
begin
  perform forge._require_owner(p_remote_profile_id);

  if jsonb_typeof(p_groups) <> 'array' then
    raise exception using errcode = '22023', message = 'groups must be an array';
  end if;
  if octet_length(p_groups::text) > (v_limits->>'max_push_request_bytes')::int then
    raise exception using errcode = '22023', message = 'push request exceeds byte limit';
  end if;
  if jsonb_array_length(p_groups) > (v_limits->>'max_groups_per_push')::int then
    raise exception using errcode = '22023', message = 'too many groups in push';
  end if;

  select snapshot_epoch into v_server_epoch
    from forge.remote_profiles where id = p_remote_profile_id;

  -- Stale-epoch rejection BEFORE any mutation: every group is reported
  -- stale_epoch and nothing is written (data-model.md §6).
  if p_snapshot_epoch < v_server_epoch then
    for v_group in select * from jsonb_array_elements(p_groups) loop
      v_results := v_results || jsonb_build_object(
        'group_id', v_group->>'group_id', 'outcome', 'stale_epoch');
    end loop;
    return jsonb_build_object(
      'protocol_version', 2, 'server_epoch', v_server_epoch, 'results', v_results);
  end if;
  if p_snapshot_epoch > v_server_epoch then
    raise exception using errcode = '22023',
      message = 'client epoch ahead of server';
  end if;

  -- Ensure the per-owner allocator exists.
  insert into forge.owner_sequences(remote_profile_id)
    values (p_remote_profile_id)
    on conflict (remote_profile_id) do nothing;

  -- Pre-count total operations across the batch.
  for v_group in select * from jsonb_array_elements(p_groups) loop
    v_total_ops := v_total_ops + jsonb_array_length(coalesce(v_group->'operations', '[]'::jsonb));
  end loop;
  if v_total_ops > (v_limits->>'max_operations_per_push')::int then
    raise exception using errcode = '22023', message = 'too many operations in push';
  end if;

  -- Process each group in its own subtransaction.
  for v_group in select * from jsonb_array_elements(p_groups) loop
    v_group_id := (v_group->>'group_id')::uuid;
    v_group_hash := encode(sha256(convert_to(v_group::text, 'UTF8')), 'hex');
    v_ops := coalesce(v_group->'operations', '[]'::jsonb);

    -- Idempotent replay: a known group id returns its stored result.
    select * into v_receipt from forge.group_receipts
      where remote_profile_id = p_remote_profile_id and group_id = v_group_id;
    if found then
      if v_receipt.request_hash <> v_group_hash then
        v_results := v_results || jsonb_build_object(
          'group_id', v_group_id::text, 'outcome', 'rejected',
          'rejection_reason', 'group id reused with a different request');
      else
        v_results := v_results || v_receipt.result;
      end if;
      continue;
    end if;

    begin
      v_op_count := jsonb_array_length(v_ops);
      if v_op_count = 0 then
        raise exception using errcode = '22023', message = 'empty group';
      end if;
      if v_op_count > (v_limits->>'max_operations_per_group')::int then
        raise exception using errcode = '22023', message = 'too many operations in group';
      end if;

      v_seen := array[]::uuid[];
      v_seq_start := null;
      v_seq_end := null;
      v_group_artifact := null;

      for v_idx in 0 .. v_op_count - 1 loop
        v_op := v_ops->v_idx;

        -- Contiguous 0-based indices.
        if (v_op->>'index')::int <> v_idx then
          raise exception using errcode = '22023',
            message = 'operation indices must be contiguous 0..n-1';
        end if;

        -- Parent-before-child / deferred-reference topology: a parent must
        -- already exist on the server or appear earlier in this same group.
        v_parent := nullif(v_op->>'parent_entity_id', '')::uuid;
        if v_parent is not null and v_parent <> (v_op->>'entity_id')::uuid then
          if not (v_parent = any(v_seen)) and not exists (
            select 1 from forge.entities e
            where e.remote_profile_id = p_remote_profile_id and e.entity_id = v_parent
          ) then
            raise exception using errcode = '23503',
              message = 'unresolved parent reference within group';
          end if;
        end if;

        -- Cross-group operation dedupe: same id/different hash is rejected.
        v_op_hash := encode(sha256(convert_to(v_op::text, 'UTF8')), 'hex');
        select * into v_existing_op from forge.operation_receipts
          where remote_profile_id = p_remote_profile_id
            and operation_id = (v_op->>'operation_id')::uuid;
        if found and v_existing_op.request_hash <> v_op_hash then
          raise exception using errcode = '22000',
            message = 'operation id reused with a different request';
        end if;

        v_op_result := forge._apply_operation(
          p_remote_profile_id, p_snapshot_epoch, v_group_id, v_op);
        v_seq_start := coalesce(v_seq_start, (v_op_result->>'server_seq')::bigint);
        v_seq_end := (v_op_result->>'server_seq')::bigint;
        if v_op_result->>'conflict_artifact_id' is not null then
          v_group_artifact := (v_op_result->>'conflict_artifact_id')::uuid;
        end if;
        v_seen := v_seen || (v_op->>'entity_id')::uuid;
      end loop;

      -- A group that produced a durable conflict artifact is still accepted and
      -- acknowledgeable, but reports outcome 'conflict' with the artifact id so
      -- the client links its outbox/journal to the durable artifact (R-SYNC-004).
      if v_group_artifact is not null then
        v_group_result := jsonb_build_object(
          'group_id', v_group_id::text, 'outcome', 'conflict',
          'conflict_artifact_id', v_group_artifact::text);
      else
        v_group_result := jsonb_build_object(
          'group_id', v_group_id::text, 'outcome', 'accepted');
      end if;

      insert into forge.group_receipts(
        remote_profile_id, group_id, request_hash, result,
        server_seq_start, server_seq_end)
      values (
        p_remote_profile_id, v_group_id, v_group_hash, v_group_result,
        v_seq_start, v_seq_end);

      v_results := v_results || v_group_result;
    exception when others then
      -- Group rejected: its subtransaction (including any server_seq the
      -- allocator advanced) rolls back, keeping accepted ordering gap-free.
      v_results := v_results || jsonb_build_object(
        'group_id', v_group_id::text, 'outcome', 'rejected',
        'rejection_reason', sqlerrm);
    end;
  end loop;

  return jsonb_build_object(
    'protocol_version', 2, 'server_epoch', v_server_epoch, 'results', v_results);
end;
$$;

comment on function forge.push(uuid, uuid, bigint, jsonb) is
  'Group-atomic idempotent push; stale epoch rejected before mutation (R-SYNC-003).';

-- ---------------------------------------------------------------------------
-- Ordered pull. Returns one contiguous page of changes by server_seq within
-- the owner's epoch, plus open durable conflict artifacts in range, plus the
-- next cursor and has_more (R-SYNC-003). An epoch mismatch signals bootstrap.
-- ---------------------------------------------------------------------------
create or replace function forge.pull(
  p_remote_profile_id uuid,
  p_snapshot_epoch bigint,
  p_after_server_seq bigint,
  p_limit integer
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_limits jsonb := forge.protocol_limits();
  v_server_epoch bigint;
  v_limit int;
  v_after bigint := greatest(coalesce(p_after_server_seq, 0), 0);
  v_to_seq bigint;
  v_changes jsonb;
  v_conflicts jsonb;
  v_has_more boolean;
begin
  perform forge._require_owner(p_remote_profile_id);

  select snapshot_epoch into v_server_epoch
    from forge.remote_profiles where id = p_remote_profile_id;

  -- Epoch mismatch: the client must pull/bootstrap onto the current epoch
  -- before applying anything (data-model.md §6).
  if p_snapshot_epoch <> v_server_epoch then
    return jsonb_build_object(
      'protocol_version', 2,
      'remote_profile_id', p_remote_profile_id,
      'server_epoch', v_server_epoch,
      'epoch_mismatch', true);
  end if;

  v_limit := least(
    greatest(coalesce(p_limit, (v_limits->>'max_changes_per_pull_page')::int), 1),
    (v_limits->>'max_changes_per_pull_page')::int);

  -- Contiguous page ordered by server_seq.
  with page as (
    select *
      from forge.change_feed
      where remote_profile_id = p_remote_profile_id
        and snapshot_epoch = v_server_epoch
        and server_seq > v_after
      order by server_seq
      limit v_limit
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'change_id', server_seq::text,
      'entity_type', entity_type,
      'entity_id', entity_id,
      'kind', kind,
      'server_seq', server_seq,
      'server_version', server_version,
      'tombstone', tombstone,
      'parent_entity_id', parent_entity_id,
      'payload', payload,
      'field_versions', field_versions
    ) order by server_seq), '[]'::jsonb),
    max(server_seq)
    into v_changes, v_to_seq
    from page;

  v_to_seq := coalesce(v_to_seq, v_after);

  v_has_more := exists (
    select 1 from forge.change_feed
    where remote_profile_id = p_remote_profile_id
      and snapshot_epoch = v_server_epoch
      and server_seq > v_to_seq);

  -- Open, durable conflict artifacts created within this page's range are
  -- returned as ordinary pullable records (task 9.3 consumes them).
  select coalesce(jsonb_agg(jsonb_build_object(
    'artifact_id', artifact_id,
    'entity_type', entity_type,
    'entity_id', entity_id,
    'fields', fields,
    'base_value', base_value,
    'local_value', local_value,
    'remote_value', remote_value,
    'policy', policy,
    'status', status,
    'created_server_seq', created_server_seq
  ) order by created_server_seq), '[]'::jsonb)
  into v_conflicts
  from forge.sync_conflicts
  where remote_profile_id = p_remote_profile_id
    and snapshot_epoch = v_server_epoch
    and status = 'open'
    and created_server_seq > v_after
    and created_server_seq <= v_to_seq;

  return jsonb_build_object(
    'protocol_version', 2,
    'remote_profile_id', p_remote_profile_id,
    'snapshot_epoch', v_server_epoch,
    'from_server_seq', v_after,
    'to_server_seq', v_to_seq,
    'changes', v_changes,
    'conflicts', v_conflicts,
    'has_more', v_has_more,
    'next_cursor', jsonb_build_object(
      'epoch', v_server_epoch, 'server_seq', v_to_seq));
end;
$$;

comment on function forge.pull(uuid, bigint, bigint, integer) is
  'Ordered contiguous pull page by server_seq plus durable open conflicts (R-SYNC-003).';

-- ---------------------------------------------------------------------------
-- Grants: RPC is the only write path. Deny to anon; grant execute to
-- authenticated. Internal helpers are execute-denied to clients.
-- ---------------------------------------------------------------------------
revoke all on function forge.protocol_limits() from public, anon;
revoke all on function forge._require_owner(uuid) from public, anon, authenticated;
revoke all on function forge._field_versions_json(uuid, uuid) from public, anon, authenticated;
revoke all on function forge._apply_operation(uuid, bigint, uuid, jsonb) from public, anon, authenticated;
revoke all on function forge.push(uuid, uuid, bigint, jsonb) from public, anon;
revoke all on function forge.pull(uuid, bigint, bigint, integer) from public, anon;

grant execute on function forge.protocol_limits() to authenticated;
grant execute on function forge.push(uuid, uuid, bigint, jsonb) to authenticated;
grant execute on function forge.pull(uuid, bigint, bigint, integer) to authenticated;

commit;

-- ============================================================
-- 0003_forge_no_object_storage.sql
-- ============================================================

-- Forge protocol-v2 sync backend — explicit non-use of object Storage in V1,
-- and hint-only Realtime.
--
-- Task 9.2 (NFR-SEC-002, R-SYNC-002/§3 exclusion). V1 does NOT synchronize
-- attachments. Attachment metadata, files, and file journals are local-only
-- (data-model.md §3; tool/probes/supabase_conformance/config/
-- remote-attachment-policy.json). This migration ENFORCES that no Forge object
-- Storage bucket or object policy exists, so a mis-provisioned environment
-- fails closed rather than silently gaining a remote file surface.
--
-- Promoting remote attachment storage requires an approved Post-V1 scope-change
-- ADR. Until then, the only remote surfaces are the tables and RPCs in
-- 0001/0002.

begin;

-- Fail closed if any Forge-prefixed Storage bucket exists. The upstream Storage
-- service image may be present as part of the official stack, but Forge V1 must
-- own no bucket or object policy.
do $$
begin
  if to_regclass('storage.buckets') is not null then
    -- The guard is NARROWED, not removed: ADR-0008 sanctions exactly one bucket,
    -- `forge-attachments` (migration 0011). Any OTHER forge-* bucket is still a
    -- mis-provisioned remote file surface and still fails closed.
    --
    -- Without this exemption, re-running this migration on a backend that has
    -- already applied 0011 would abort — and re-running the migration set is a
    -- normal recovery action, so the un-narrowed form turned a correct backend
    -- into an un-repairable one.
    if exists (
      select 1 from storage.buckets
      where (id like 'forge-%' or name like 'forge-%')
        and id <> 'forge-attachments'
        and name <> 'forge-attachments'
    ) then
      raise exception using errcode = '42501',
        message = 'unsanctioned Forge Storage bucket (only forge-attachments is approved; see ADR-0008)';
    end if;
  end if;
end;
$$;

-- Realtime is ONLY a pull hint (data-model.md §6). The authoritative ordered
-- stream is forge.change_feed via the pull RPC; clients must still pull. If the
-- Realtime publication exists, register the change feed as a hint source. RLS
-- still restricts every row to its owner.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and to_regclass('forge.change_feed') is not null
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'forge' and tablename = 'change_feed'
     ) then
    alter publication supabase_realtime add table forge.change_feed;
  end if;
end;
$$;

comment on table forge.change_feed is
  'Authoritative ordered pull stream; Realtime membership is a non-authoritative hint only.';

commit;

-- ============================================================
-- 0004_forge_fitness_replication.sql
-- ============================================================

-- Forge protocol-v2 sync backend — join fitness records to replication.
--
-- Task 12.1 (R-FIT-001, R-FIT-002, R-FIT-003, R-SYNC-002, R-SYNC-003,
-- R-SYNC-004, NFR-REL-003, NFR-SEC-002). The fitness entities (workout
-- templates/exercises, workout sessions/exercise logs/set logs, body
-- measurements, water events) were implemented LOCAL-ONLY in Wave 9. This
-- migration extends the server entity allowlist so they are accepted by the
-- entity-generic push/pull RPCs from 0002.
--
-- The server is intentionally entity-generic: it owns only accepted
-- replication state (sequencing, epochs, row/field versions, tombstones,
-- conflicts, the ordered change feed) and never interprets a feature payload.
-- Joining fitness therefore needs NO new tables, RLS policies, RPCs, or grants
-- — the owner-scoped RLS and RPC-only write path in 0001/0002 already cover
-- every allowlisted entity type uniformly. Adding the entity types to the
-- allowlist is the whole server-side change (data-model.md §6).
--
-- The client replication manifest (kReplicatedV1Entities in
-- forge_replication_manifest.dart) gains the same entity types;
-- tool/sync_server_lint.py asserts the two sets are identical across every
-- migration file. The additive INSERT keeps the schema forward-only.
--
-- Apply as a migration owner, never as a client role.

begin;

-- Append the fitness entity types to the server allowlist. `on conflict do
-- nothing` keeps this migration idempotent if re-applied. The entity_type
-- vocabulary is the singular logical name used by the client manifest, the
-- outbox `entity_type`, and each typed remote applier — NOT the plural Drift
-- table name.
insert into forge.replicated_entity_types(entity_type) values
  ('workout_template'),
  ('template_exercise'),
  ('workout_session'),
  ('exercise_log'),
  ('set_log'),
  ('body_measurement'),
  ('water_event')
on conflict (entity_type) do nothing;

commit;

-- ============================================================
-- 0005_forge_profile_provisioning.sql
-- ============================================================

-- Forge protocol-v2 sync backend — client-facing remote-profile provisioning.
--
-- Task 9.10 (R-SYNC-001, NFR-SEC-002). Migrations 0001/0002 gave the server its
-- schema and the push/pull write path, but there was NO sanctioned way for an
-- authenticated *client* to bring its own remote profile into existence — the
-- `forge.remote_profiles` table has read-only RLS and no write policy, so a
-- direct insert by the `authenticated` role is denied (by design). The
-- conformance script provisions rows as the migration owner, which a real
-- client cannot do.
--
-- This adds ONE reviewed SECURITY DEFINER RPC, `forge.ensure_remote_profile`,
-- that lets the authenticated account create (or idempotently re-read) its own
-- single remote profile. It keeps the whole security model intact:
--
--   * the owner is derived from auth.uid(), never trusted from the client;
--   * a caller may only ever own the profile keyed to its own uid (the
--     `owner_user_id` unique constraint enforces one profile per account);
--   * asking for a profile id already owned by a DIFFERENT account is denied
--     with insufficient_privilege (42501);
--   * table-level writes stay denied — this RPC is the only creation path;
--   * anon has no execute grant.
--
-- The remote profile id adopts the creating device's local profile id
-- (R-SYNC-001 "the remote profile adopts the creating device's local profile
-- id"); entity ids are never rekeyed.
--
-- Apply as a migration owner, never as a client role.

begin;

create or replace function forge.ensure_remote_profile(
  p_remote_profile_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_auth uuid := auth.uid();
  v_owner uuid;
  v_epoch bigint;
  v_id uuid;
begin
  if v_auth is null then
    raise exception using errcode = '42501', message = 'authentication required';
  end if;

  -- If this account already owns a profile, return it unchanged (idempotent).
  select id, owner_user_id, snapshot_epoch
    into v_id, v_owner, v_epoch
    from forge.remote_profiles
    where owner_user_id = v_auth;
  if found then
    return jsonb_build_object(
      'remote_profile_id', v_id,
      'owner_user_id', v_owner,
      'snapshot_epoch', v_epoch,
      'created', false);
  end if;

  -- The requested id must not already belong to a different account.
  select owner_user_id into v_owner
    from forge.remote_profiles where id = p_remote_profile_id;
  if found and v_owner <> v_auth then
    raise exception using errcode = '42501',
      message = 'remote profile id already owned by another account';
  end if;

  insert into forge.remote_profiles(id, owner_user_id)
    values (p_remote_profile_id, v_auth);
  insert into forge.owner_sequences(remote_profile_id)
    values (p_remote_profile_id)
    on conflict (remote_profile_id) do nothing;

  select snapshot_epoch into v_epoch
    from forge.remote_profiles where id = p_remote_profile_id;

  return jsonb_build_object(
    'remote_profile_id', p_remote_profile_id,
    'owner_user_id', v_auth,
    'snapshot_epoch', v_epoch,
    'created', true);
end;
$$;

comment on function forge.ensure_remote_profile(uuid) is
  'Client-facing idempotent creation/read of the caller''s own remote profile; '
  'owner derives from auth.uid() (R-SYNC-001, NFR-SEC-002).';

revoke all on function forge.ensure_remote_profile(uuid) from public, anon;
grant execute on function forge.ensure_remote_profile(uuid) to authenticated;

commit;

-- ============================================================
-- 0006_forge_content_key_envelopes.sql
-- ============================================================

-- Forge protocol-v2 sync backend — wrapped content-key storage for the
-- sealed-content trust model.
--
-- Task 9.10 (R-SYNC-007, NFR-SEC-002). The client can seal content field values
-- before upload, under a random content key (CEK) wrapped twice: once by a
-- passphrase-derived KEK and once by a recovery-code-derived KEK. Until now those
-- wrapped blobs lived only on the device that enabled sealing, which means the
-- "two independent recovery paths" promise held on exactly one machine and a
-- second device could never read the account.
--
-- This adds one owner-scoped table plus three reviewed SECURITY DEFINER RPCs so an
-- authenticated client can store, read back and delete its own envelope set.
--
-- WHAT THE SERVER IS TRUSTED WITH
--
-- One opaque document. Every member of the set is ciphertext under a key derived
-- from a secret this server never receives, and the set deliberately carries no
-- verifier — so there is nothing here an operator can test a passphrase guess
-- against more cheaply than running the full Argon2id derivation the client used.
-- The column is therefore `text`, not parsed JSON: the server has no business
-- interpreting any part of it, and giving it a structure would invite exactly that.
--
-- WHY RLS STILL MATTERS
--
-- The blob is not readable, but an account that could fetch *other* accounts' sets
-- would be handed an unlimited supply of offline attack targets. So the row is
-- strictly owner-scoped, table-level writes stay denied, and these RPCs are the
-- only access path. anon gets no execute grant.
--
-- Apply as a migration owner, never as a client role.

begin;

create table if not exists forge.content_key_envelopes (
  owner_user_id uuid primary key
    references auth.users (id) on delete cascade,

  -- The opaque, client-encoded envelope set. Never parsed server-side.
  envelopes text not null
    constraint content_key_envelopes_not_empty check (length(envelopes) > 0)
    -- A generous ceiling: the set is a handful of base64 blobs and KDF parameters,
    -- so anything approaching this is a client bug or an attempt to use the row as
    -- storage. Bounding it keeps a compromised client from filling the table.
    constraint content_key_envelopes_bounded check (length(envelopes) <= 65536),

  created_at_utc timestamptz not null default now(),
  updated_at_utc timestamptz not null default now()
);

comment on table forge.content_key_envelopes is
  'Opaque wrapped content-key sets for the sealed-content sync trust model '
  '(R-SYNC-007). One row per account. The server cannot read the content key: '
  'each member is ciphertext under a passphrase- or recovery-code-derived KEK '
  'that never reaches this server.';

alter table forge.content_key_envelopes enable row level security;
alter table forge.content_key_envelopes force row level security;

-- Read-only policy for the owner. Writes go through the RPCs below so the owner is
-- always derived from auth.uid() rather than supplied by the client.
drop policy if exists content_key_envelopes_owner_read
  on forge.content_key_envelopes;
create policy content_key_envelopes_owner_read
  on forge.content_key_envelopes
  for select
  to authenticated
  using (owner_user_id = auth.uid());

-- No insert/update/delete policies: table-level writes are denied by design.

revoke all on forge.content_key_envelopes from anon, authenticated;
grant select on forge.content_key_envelopes to authenticated;

-- ---------------------------------------------------------------------------
-- put: store or replace the caller's own envelope set (idempotent).
-- ---------------------------------------------------------------------------
create or replace function forge.put_content_key_envelopes(
  p_envelopes text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_auth uuid := auth.uid();
begin
  if v_auth is null then
    raise exception using errcode = '42501', message = 'authentication required';
  end if;
  if p_envelopes is null or length(p_envelopes) = 0 then
    raise exception using errcode = '22023', message = 'envelopes must not be empty';
  end if;
  if length(p_envelopes) > 65536 then
    raise exception using errcode = '22023', message = 'envelopes exceed the bound';
  end if;

  insert into forge.content_key_envelopes (owner_user_id, envelopes)
  values (v_auth, p_envelopes)
  on conflict (owner_user_id) do update
    set envelopes = excluded.envelopes,
        updated_at_utc = now();

  return jsonb_build_object('stored', true);
end;
$$;

-- ---------------------------------------------------------------------------
-- get: read the caller's own envelope set, or null when sealing was never used.
-- ---------------------------------------------------------------------------
create or replace function forge.get_content_key_envelopes()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_auth uuid := auth.uid();
  v_envelopes text;
begin
  if v_auth is null then
    raise exception using errcode = '42501', message = 'authentication required';
  end if;

  select envelopes into v_envelopes
    from forge.content_key_envelopes
   where owner_user_id = v_auth;

  -- A null result is a legitimate "this account never enabled sealing", not an
  -- error: the client must be able to tell that apart from a failure, or a
  -- transient outage would look like an unsealed account.
  return jsonb_build_object('envelopes', to_jsonb(v_envelopes));
end;
$$;

-- ---------------------------------------------------------------------------
-- delete: forget the caller's own envelope set.
--
-- Irreversible in the only way that matters: with the set gone, no passphrase or
-- recovery code can open rows the server still holds sealed. The client treats
-- this as an explicit user choice, never a side effect of turning sealing off.
-- ---------------------------------------------------------------------------
create or replace function forge.delete_content_key_envelopes()
returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_auth uuid := auth.uid();
begin
  if v_auth is null then
    raise exception using errcode = '42501', message = 'authentication required';
  end if;

  delete from forge.content_key_envelopes where owner_user_id = v_auth;
  return jsonb_build_object('deleted', true);
end;
$$;

revoke all on function forge.put_content_key_envelopes(text) from public, anon;
revoke all on function forge.get_content_key_envelopes() from public, anon;
revoke all on function forge.delete_content_key_envelopes() from public, anon;

grant execute on function forge.put_content_key_envelopes(text) to authenticated;
grant execute on function forge.get_content_key_envelopes() to authenticated;
grant execute on function forge.delete_content_key_envelopes() to authenticated;

commit;

-- ==========================================================
-- 0007_forge_profile_link_preview.sql
-- ==========================================================

-- Forge protocol-v2 sync backend — the count a client needs to show a link
-- preview before it merges into an existing remote profile (R-SYNC-001,
-- `UXR-SCR-008`, NFR-SEC-002).
--
-- The client-side link preview is the safety rail that lets a user choose between
-- creating a remote profile and merging this device into one that already holds
-- data. It has to state how many records are on each side, or the choice is not
-- informed. The local count is a local query; the remote count had no sanctioned
-- source: `forge.entities` has read-only RLS, and while a client *could* select
-- from it, doing so to obtain a count would stream every row of the account's
-- data across the wire purely to length it. That is both wasteful and exactly
-- the pull the preview exists to let the user decline.
--
-- This adds ONE reviewed SECURITY DEFINER RPC, `forge.remote_profile_summary`,
-- returning only aggregate, content-free numbers. It keeps the security model
-- intact:
--
--   * the owner is derived from auth.uid(), never trusted from the client;
--   * a caller can only ever summarise its OWN profile — the profile is looked
--     up BY owner_user_id, so there is no parameter through which another
--     account's profile could be named;
--   * it returns counts only. No entity id, no entity type breakdown, no
--     payload, no timestamp of any individual record. A count cannot be turned
--     back into content;
--   * an account with no remote profile gets `exists: false` and zeros rather
--     than an error, because "you have nothing remote yet" is a normal answer
--     and the natural one for a first device;
--   * table-level writes stay denied; this function writes nothing;
--   * anon has no execute grant.
--
-- Tombstoned entities are excluded. A deleted record is a recoverable tombstone
-- server-side, but for the user's decision "how much is already up there" the
-- honest number is the live one — counting tombstones would tell someone with an
-- emptied account that it still holds hundreds of records.
--
-- Apply as a migration owner, never as a client role.

begin;

create or replace function forge.remote_profile_summary()
returns jsonb
language plpgsql
security definer
stable
set search_path = pg_catalog, forge
as $$
declare
  v_auth uuid := auth.uid();
  v_profile uuid;
  v_epoch bigint;
  v_records bigint;
begin
  if v_auth is null then
    raise exception using errcode = '42501', message = 'authentication required';
  end if;

  -- Keyed by owner, not by a client-supplied id: there is no argument through
  -- which another account's profile could be summarised.
  select id, snapshot_epoch
    into v_profile, v_epoch
    from forge.remote_profiles
    where owner_user_id = v_auth;

  if not found then
    return jsonb_build_object(
      'exists', false,
      'remote_profile_id', null,
      'snapshot_epoch', 0,
      'record_count', 0);
  end if;

  select count(*)
    into v_records
    from forge.entities
    where remote_profile_id = v_profile
      and tombstone = false;

  return jsonb_build_object(
    'exists', true,
    'remote_profile_id', v_profile,
    'snapshot_epoch', v_epoch,
    'record_count', v_records);
end;
$$;

comment on function forge.remote_profile_summary() is
  'Client-facing content-free aggregate of the caller''s own remote profile '
  '(live record count + epoch) for the pre-merge link preview '
  '(R-SYNC-001, UXR-SCR-008, NFR-SEC-002).';

revoke all on function forge.remote_profile_summary() from public, anon;
grant execute on function forge.remote_profile_summary() to authenticated;

commit;

-- ==========================================================
-- 0008_forge_profile_id_collision.sql
-- ==========================================================

-- Forge protocol-v2 sync backend — a second account on an already-linked device
-- must be able to sign in (R-SYNC-001, NFR-SEC-002).
--
-- ## The defect this fixes
--
-- `forge.ensure_remote_profile` (migration 0005) is called with the *creating
-- device's local profile id*, because R-SYNC-001 has the first device's remote
-- profile adopt that id. That is a convenience, not a requirement: the client
-- stores an explicit `(local_profile_id, owner_user_id, remote_profile_id)` link,
-- so the two ids never had to be equal.
--
-- But the local profile id is fixed **per installation**, not per account. So
-- when a second Google account signs in on a device that already linked a first
-- account, the requested id is already owned by someone else and 0005 raised:
--
--     raise exception using errcode = '42501',
--       message = 'remote profile id already owned by another account';
--
-- PostgREST returns that as 403, the client maps 403 to
-- `SyncTransportErrorKind.authentication`, and the sign-in surface reported
-- `sync.transport.authentication` — an "authentication failed" message for a
-- sign-in whose authentication had in fact **succeeded**. The second account
-- could never link, on any device that had already linked one.
--
-- ## The fix
--
-- The requested id becomes a *preference*, not a demand. When it is free the
-- account still adopts it (so the first-device behaviour R-SYNC-001 describes is
-- unchanged). When it is already owned by a different account the server
-- allocates a fresh id for the caller instead of failing.
--
-- The security model is untouched:
--
--   * the owner is still derived from `auth.uid()`, never trusted from the client;
--   * a caller still cannot read, take over, or even detect another account's
--     profile — the collision branch does not reveal that the id exists, it just
--     returns the caller's own new profile;
--   * one profile per account is still enforced by the `owner_user_id` unique
--     constraint, and the early idempotent return still covers a repeat call;
--   * table-level writes stay denied; this RPC remains the only creation path;
--   * anon still has no execute grant.
--
-- The response already carries `remote_profile_id`, so a client that honours it
-- needs no protocol change. Clients MUST use the returned id rather than the one
-- they asked for; a client that ignores it will address a profile it does not own
-- and be refused by RLS.
--
-- Apply as a migration owner, never as a client role.

begin;

create or replace function forge.ensure_remote_profile(
  p_remote_profile_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_auth uuid := auth.uid();
  v_owner uuid;
  v_epoch bigint;
  v_id uuid;
  v_target uuid;
begin
  if v_auth is null then
    raise exception using errcode = '42501', message = 'authentication required';
  end if;

  -- If this account already owns a profile, return it unchanged (idempotent).
  select id, owner_user_id, snapshot_epoch
    into v_id, v_owner, v_epoch
    from forge.remote_profiles
    where owner_user_id = v_auth;
  if found then
    return jsonb_build_object(
      'remote_profile_id', v_id,
      'owner_user_id', v_owner,
      'snapshot_epoch', v_epoch,
      'created', false);
  end if;

  -- Adopt the requested id when it is free; otherwise allocate a fresh one.
  --
  -- Previously a taken id was a hard 42501. It is now simply not available to
  -- this caller, which is an ordinary condition on a device that has linked more
  -- than one account. Nothing about the other account is disclosed.
  v_target := p_remote_profile_id;
  if exists (
    select 1 from forge.remote_profiles where id = p_remote_profile_id
  ) then
    v_target := gen_random_uuid();
  end if;

  insert into forge.remote_profiles(id, owner_user_id)
    values (v_target, v_auth);
  insert into forge.owner_sequences(remote_profile_id)
    values (v_target)
    on conflict (remote_profile_id) do nothing;

  select snapshot_epoch into v_epoch
    from forge.remote_profiles where id = v_target;

  return jsonb_build_object(
    'remote_profile_id', v_target,
    'owner_user_id', v_auth,
    'snapshot_epoch', v_epoch,
    'created', true);
end;
$$;

comment on function forge.ensure_remote_profile(uuid) is
  'Client-facing idempotent creation/read of the caller''s own remote profile; '
  'owner derives from auth.uid(). The requested id is a preference: it is '
  'adopted when free and replaced with a fresh id when already owned, so a '
  'second account can link on an already-linked device. Clients MUST use the '
  'returned remote_profile_id (R-SYNC-001, NFR-SEC-002).';

revoke all on function forge.ensure_remote_profile(uuid) from public, anon;
grant execute on function forge.ensure_remote_profile(uuid) to authenticated;

commit;

-- ==========================================================
-- 0009_forge_focus_session_replication.sql
-- ==========================================================

-- Registers `focus_session` as a replicated entity type (R-FOCUS-001,
-- R-FOCUS-003, R-SYNC-002).
--
-- `forge.entities.entity_type` is a foreign key onto
-- `forge.replicated_entity_types`, so an entity type absent from this table is
-- rejected by the server even when the client manifest allows it.
--
-- `focus_event` was registered in 0001 but the focus SESSION row was not, while
-- the client has always produced one. Every push of a session therefore failed:
-- first on the client's own manifest check, and then — after the type string was
-- restamped `focus_event` to silence that — on the receiving side, where the
-- `focus_event` applier requires a `session_id` the session payload does not
-- carry and so discarded it. Registering the type here is what makes the
-- session's own applier reachable.
--
-- Idempotent: re-running is a no-op, so this is safe to apply to a project that
-- has already been patched by hand.
insert into forge.replicated_entity_types(entity_type)
values ('focus_session')
on conflict (entity_type) do nothing;

-- ==========================================================
-- 0010_forge_explicit_restore.sql
-- ==========================================================

-- Only an explicit valid restore may revive an accepted tombstone
-- (bugfix clause 2.11/2.12, task 3.15; R-SYNC-003, R-SYNC-004, R-SYNC-008,
-- NFR-REL-002, NFR-REL-003).
--
-- ## The defect this replaces
--
-- `forge._apply_operation` as defined in 0002 ended its patch/upsert branch with
-- an unconditional `tombstone = false`. Any ordinary field patch that arrived
-- after an accepted delete therefore revived the row, and the change-feed row it
-- appended carried `tombstone = false`, so every pulling device revived its own
-- copy too — an implicit resurrection with no explicit restore anywhere in the
-- history. The generated replication matrix reported this for all 38 ordinary
-- replicated entities (`operation_conflict`).
--
-- ## The corrected contract
--
--  * an ordinary `patch` (or an `insert` onto an existing row) reconciles fields
--    and bumps versions exactly as before, and leaves `tombstone` untouched: a
--    delete keeps winning the visible state while the update is preserved in the
--    entity payload and in the durable conflict artifact;
--  * the one operation kind that clears a tombstone is the explicit `restore`,
--    which carries no field values at all;
--  * the appended change-feed row reports the entity's tombstone state *after*
--    the operation, so a pulling device can never infer a resurrection from an
--    ordinary patch; and
--  * a `restore` feed row carries the entity's full server payload, so a device
--    that only ever saw the tombstone can rebuild the whole row from it instead
--    of upserting a one-field patch over its own columns.
--
-- `restore` is a client→server operation kind only. The feed keeps the three
-- kinds `insert`/`patch`/`delete` it has always had, so an older client that
-- pulls a restore reads an ordinary `patch` with `tombstone = false` and the full
-- payload and converges correctly. No `forge.change_feed` constraint changes and
-- no client schema changes; nothing in this migration is destructive.
--
-- ## Compatibility and recovery
--
--  * Applying it to a project already running 0002-0009 needs no data migration:
--    it is a single `create or replace function` with the identical signature.
--    Existing rows, feeds, cursors, receipts, and artifacts are untouched.
--  * A row that a previous release resurrected implicitly keeps whatever state
--    that resurrection left; this migration stops new ones. Recovering a
--    specific row is an ordinary user delete or restore afterwards.
--  * Rollback: re-run `0002_forge_sync_rpc.sql`, which redefines the same
--    function with the previous body. A `restore` operation pushed by a newer
--    client is then unknown as a kind, not as an entity, so it falls into the
--    patch/upsert branch and is applied as a zero-field patch that clears the
--    tombstone — the pre-0010 behavior. Rolling back loses the explicit-restore
--    guarantee and corrupts nothing.
--
-- Verified database-free by test/sync/server_tombstone_authority_test.dart and
-- tool/sync_server_lint.py. Live hosted verification is BLOCKED on this host:
-- no isolated backend or credentials are available (tasks 3.17/3.18).
create or replace function forge._apply_operation(
  p_remote_profile_id uuid,
  p_epoch bigint,
  p_group_id uuid,
  p_op jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_operation_id uuid := (p_op->>'operation_id')::uuid;
  v_entity_type text := p_op->>'entity_type';
  v_entity_id uuid := (p_op->>'entity_id')::uuid;
  v_kind text := p_op->>'kind';
  v_parent uuid := nullif(p_op->>'parent_entity_id', '')::uuid;
  v_payload jsonb := coalesce(p_op->'payload', '{}'::jsonb);
  v_changed jsonb := coalesce(p_op->'changed_fields', '[]'::jsonb);
  v_base_fv jsonb := coalesce(p_op->'base_field_versions', '{}'::jsonb);
  v_limits jsonb := forge.protocol_limits();
  v_seq bigint;
  v_exists boolean;
  v_tombstone boolean;
  v_server_version bigint;
  v_field text;
  v_new_value jsonb;
  v_cur_ver bigint;
  v_base_ver bigint;
  v_prior_value jsonb;
  v_conflict_fields jsonb := '[]'::jsonb;
  v_conflict_base jsonb := '{}'::jsonb;
  v_conflict_local jsonb := '{}'::jsonb;
  v_conflict_remote jsonb := '{}'::jsonb;
  v_feed_payload jsonb := '{}'::jsonb;
  v_feed_kind text;
  v_feed_tombstone boolean := false;
  v_artifact_id uuid;
  -- The one intent allowed to revive an accepted tombstone. It carries no field
  -- values, so it cannot smuggle an ordinary edit past the tombstone rule.
  v_restore boolean := (p_op->>'kind') = 'restore';
begin
  -- Payload byte bound before any mutation.
  if octet_length(v_payload::text) > (v_limits->>'max_operation_payload_bytes')::int then
    raise exception using errcode = '22023',
      message = 'operation payload exceeds limit';
  end if;

  -- Entity type must be allowlisted (mirrors client manifest).
  perform 1 from forge.replicated_entity_types where entity_type = v_entity_type;
  if not found then
    raise exception using errcode = '22023',
      message = format('entity type %s is not replicated', v_entity_type);
  end if;

  -- Allocate one gap-free server_seq for this operation. The allocator row is
  -- locked FOR UPDATE; a rejected group rolls the increment back.
  update forge.owner_sequences
    set next_server_seq = next_server_seq + 1
    where remote_profile_id = p_remote_profile_id
    returning next_server_seq - 1 into v_seq;
  if v_seq is null then
    raise exception using errcode = 'P0001', message = 'sequence allocator missing';
  end if;

  select true, e.tombstone, e.server_version
    into v_exists, v_tombstone, v_server_version
    from forge.entities e
    where e.remote_profile_id = p_remote_profile_id and e.entity_id = v_entity_id;
  v_exists := coalesce(v_exists, false);

  if v_kind = 'delete' then
    if not v_exists then
      raise exception using errcode = '23503',
        message = 'delete references unknown entity';
    end if;
    update forge.entities
      set tombstone = true,
          server_version = server_version + 1,
          snapshot_epoch = p_epoch,
          last_server_seq = v_seq,
          updated_at = statement_timestamp()
      where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id
      returning server_version into v_server_version;
    v_feed_kind := 'delete';
    v_feed_tombstone := true;
    v_feed_payload := '{}'::jsonb;

  elsif v_kind = 'insert' and not v_exists then
    insert into forge.entities(
      remote_profile_id, entity_id, entity_type, server_version, tombstone,
      parent_entity_id, payload, snapshot_epoch, last_server_seq)
    values (
      p_remote_profile_id, v_entity_id, v_entity_type, 1, false,
      v_parent, v_payload, p_epoch, v_seq);
    for v_field, v_new_value in select key, value from jsonb_each(v_payload) loop
      insert into forge.entity_field_versions(
        remote_profile_id, entity_id, field, version, last_operation_id)
      values (p_remote_profile_id, v_entity_id, v_field, 1, v_operation_id);
    end loop;
    v_feed_kind := 'insert';
    v_feed_payload := v_payload;
    v_server_version := 1;

  else
    -- patch, restore, or an insert whose entity already exists (treated as an
    -- upsert merge). Determine the set of fields to reconcile.
    if v_kind in ('patch', 'restore') and not v_exists then
      raise exception using errcode = '23503',
        message = format('%s references unknown entity', v_kind);
    end if;

    -- Reconcile each changed field with per-field version arithmetic. A restore
    -- reconciles nothing: it changes the tombstone, never a field.
    for v_field in
      select value::text from jsonb_array_elements_text(
        case when v_restore then '[]'::jsonb
             when jsonb_array_length(v_changed) > 0
             then v_changed
             else (select coalesce(jsonb_agg(key), '[]'::jsonb) from jsonb_each(v_payload))
        end)
    loop
      v_new_value := v_payload -> v_field;
      select fv.version into v_cur_ver
        from forge.entity_field_versions fv
        where fv.remote_profile_id = p_remote_profile_id
          and fv.entity_id = v_entity_id and fv.field = v_field;
      v_cur_ver := coalesce(v_cur_ver, 0);
      v_base_ver := coalesce((v_base_fv->>v_field)::bigint, 0);

      if v_cur_ver > v_base_ver then
        -- Same-field contention: later server acceptance (this push) wins; the
        -- prior server value is preserved as the losing value (R-SYNC-004).
        select e.payload -> v_field into v_prior_value
          from forge.entities e
          where e.remote_profile_id = p_remote_profile_id
            and e.entity_id = v_entity_id;
        v_conflict_fields := v_conflict_fields || to_jsonb(v_field);
        v_conflict_base := v_conflict_base || jsonb_build_object(v_field, null);
        v_conflict_local := v_conflict_local || jsonb_build_object(v_field, v_new_value);
        v_conflict_remote := v_conflict_remote || jsonb_build_object(v_field, v_prior_value);
      end if;

      -- Apply the incoming value and bump the field version regardless (clean
      -- apply, disjoint merge, or conflict winner all advance the field).
      update forge.entities
        set payload = jsonb_set(payload, array[v_field], coalesce(v_new_value, 'null'::jsonb), true),
            snapshot_epoch = p_epoch,
            last_server_seq = v_seq,
            updated_at = statement_timestamp()
        where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id;

      insert into forge.entity_field_versions(
        remote_profile_id, entity_id, field, version, last_operation_id)
      values (p_remote_profile_id, v_entity_id, v_field, v_cur_ver + 1, v_operation_id)
      on conflict (remote_profile_id, entity_id, field) do update
        set version = excluded.version, last_operation_id = excluded.last_operation_id;
    end loop;

    -- The tombstone rule (R-SYNC-004 rule 8, bugfix clause 2.12): an ordinary
    -- patch leaves it exactly as it was, and only the explicit restore clears
    -- it. `returning` reads the resulting state back so the feed row below
    -- reports the truth rather than an assumption.
    update forge.entities
      set server_version = server_version + 1,
          tombstone = case when v_restore then false else tombstone end,
          snapshot_epoch = p_epoch,
          last_server_seq = v_seq,
          updated_at = statement_timestamp()
      where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id
      returning server_version, tombstone, payload
      into v_server_version, v_tombstone, v_feed_payload;

    -- The feed keeps the three inbound kinds it has always had, so an older
    -- client applies a restore as an ordinary payload patch and converges.
    v_feed_kind := case when v_kind = 'insert' then 'insert' else 'patch' end;
    v_feed_tombstone := v_tombstone;
    -- A restore ships the entity's full server payload (read back above) so a
    -- device that only ever saw the tombstone can rebuild the row; an ordinary
    -- patch ships exactly the fields it changed.
    if not v_restore then
      v_feed_payload := v_payload;
    end if;

    -- Persist a durable conflict artifact when a same-field contention was
    -- detected. It is pullable and durable until resolved plus retention.
    if jsonb_array_length(v_conflict_fields) > 0 then
      v_artifact_id := gen_random_uuid();
      insert into forge.sync_conflicts(
        remote_profile_id, artifact_id, entity_type, entity_id, fields,
        base_value, local_value, remote_value, policy, status,
        created_server_seq, snapshot_epoch)
      values (
        p_remote_profile_id, v_artifact_id, v_entity_type, v_entity_id,
        v_conflict_fields, v_conflict_base, v_conflict_local, v_conflict_remote,
        'later_server_acceptance', 'open', v_seq, p_epoch);
    end if;
  end if;

  -- Append the ordered change-feed row for this accepted operation.
  insert into forge.change_feed(
    remote_profile_id, server_seq, snapshot_epoch, entity_type, entity_id,
    kind, server_version, tombstone, parent_entity_id, payload, field_versions,
    group_id)
  values (
    p_remote_profile_id, v_seq, p_epoch, v_entity_type, v_entity_id,
    v_feed_kind, v_server_version, v_feed_tombstone, v_parent, v_feed_payload,
    forge._field_versions_json(p_remote_profile_id, v_entity_id), p_group_id);

  -- Record per-operation dedupe (same id/different hash rejected by caller).
  insert into forge.operation_receipts(
    remote_profile_id, operation_id, group_id, request_hash)
  values (p_remote_profile_id, v_operation_id, p_group_id,
    encode(sha256(convert_to(p_op::text, 'UTF8')), 'hex'));

  return jsonb_build_object('server_seq', v_seq, 'conflict_artifact_id', v_artifact_id);
end;
$$;

comment on function forge._apply_operation(uuid, bigint, uuid, jsonb) is
  'Applies one validated operation. Only an explicit restore clears a tombstone; '
  'the change-feed row reports the resulting tombstone state (R-SYNC-004).';

-- The helper stays RPC-internal: clients may execute only forge.push/forge.pull.
revoke all on function forge._apply_operation(uuid, bigint, uuid, jsonb)
  from authenticated, anon;

-- ==========================================================
-- 0011_forge_attachment_storage.sql
-- ==========================================================

-- Forge post-V1 scope change: encrypted attachment sync over Supabase Storage.
--
-- Authority: docs/adr/0008-attachment-storage-sync.md. This is the "approved
-- Post-V1 scope-change ADR" that migration 0003 requires before any forge-*
-- bucket may exist.
--
-- What crosses the wire here is ALREADY ciphertext. Each file is sealed on the
-- device with a per-file DEK (`attachments.wrapped_dek`), so this bucket stores
-- opaque bytes and plaintext never leaves the device (R-SYNC-007 sealed-content
-- model, R-SEC-002). The operator can still see object sizes, counts, timestamps
-- and the owning remote profile — structural metadata this model explicitly
-- discloses rather than hides.
--
-- The DEK itself is re-wrapped client-side under the account content key, whose
-- escrow already exists in `forge.content_key_envelopes` (migration 0006). No
-- key material is stored in this bucket.

begin;

-- ---------------------------------------------------------------------------
-- 1. The single sanctioned bucket.
--
-- Private (`public = false`): every read goes through RLS below, so there is no
-- anonymous or guessable-URL path to an object. 50 MiB per object bounds one
-- upload; total consumption is a metered resource the client must degrade
-- against rather than fail on.
--
-- `allowed_mime_types` is octet-stream only, because the client uploads sealed
-- bytes — never the file's real media type. Advertising the true MIME would leak
-- what each attachment is.
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'forge-attachments',
  'forge-attachments',
  false,
  52428800,
  array['application/octet-stream']
)
on conflict (id) do update
  set public = false,
      file_size_limit = 52428800,
      allowed_mime_types = array['application/octet-stream'];

-- NOTE: no `comment on table storage.buckets` here. That table is owned by
-- `supabase_storage_admin`, so a COMMENT fails with "must be owner of table
-- buckets" as the `postgres` role — on a hosted project as well as locally.
-- The bucket's contract is documented in ADR-0008 instead.

-- ---------------------------------------------------------------------------
-- 2. Owner-scoped RLS on the objects themselves.
--
-- Object layout is `<remote_profile_id>/<path_token>`, so the first path segment
-- names the owner. A caller may touch an object only when that segment is a
-- remote profile whose `owner_user_id` is the authenticated user — the same
-- ownership derivation the push/pull RPCs use, so a forged path cannot reach
-- another tenant's files.
--
-- `auth.uid()` is the only source of identity here; nothing is taken from the
-- request body.
-- ---------------------------------------------------------------------------
create or replace function forge.owns_storage_path(p_name text)
returns boolean
language sql
stable
security definer
set search_path = pg_catalog, forge, storage
as $$
  select exists (
    select 1
    from forge.remote_profiles rp
    where rp.owner_user_id = auth.uid()
      and rp.id::text = (storage.foldername(p_name))[1]
  );
$$;

comment on function forge.owns_storage_path(text) is
  'True when the first path segment of a storage object names a remote profile '
  'owned by auth.uid(). Ownership is server-derived, never client-supplied.';

revoke all on function forge.owns_storage_path(text) from anon;
grant execute on function forge.owns_storage_path(text) to authenticated;

drop policy if exists forge_attachments_select on storage.objects;
create policy forge_attachments_select on storage.objects
  for select to authenticated
  using (
    bucket_id = 'forge-attachments'
    and forge.owns_storage_path(name)
  );

drop policy if exists forge_attachments_insert on storage.objects;
create policy forge_attachments_insert on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'forge-attachments'
    and forge.owns_storage_path(name)
  );

-- An update must satisfy ownership BOTH before and after, so a row cannot be
-- re-pathed into another owner's folder.
drop policy if exists forge_attachments_update on storage.objects;
create policy forge_attachments_update on storage.objects
  for update to authenticated
  using (
    bucket_id = 'forge-attachments'
    and forge.owns_storage_path(name)
  )
  with check (
    bucket_id = 'forge-attachments'
    and forge.owns_storage_path(name)
  );

drop policy if exists forge_attachments_delete on storage.objects;
create policy forge_attachments_delete on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'forge-attachments'
    and forge.owns_storage_path(name)
  );

commit;

-- ==========================================================
-- 0012_forge_account_quotas.sql
-- ==========================================================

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

-- ==========================================================
-- 0013_forge_edit_time_conflicts.sql
-- ==========================================================

-- Forge backend — same-field conflicts resolve by LATER EDIT, not later arrival
-- (ADR-0010, R-SYNC-004).
--
-- ## The defect
--
-- `forge._apply_operation` resolved a same-field contention by acceptance order:
-- whichever push reached the server last won. Normally that agrees with what the
-- user did. It diverges precisely when a device was offline: a phone that edits a
-- task on Monday, stays offline until Friday, and syncs after the laptop would
-- overwrite Wednesday's edit with Monday's. The user reads that as data loss, and
-- correctly — arrival order is a property of the network, not of their intent.
--
-- ## The rule
--
-- Each changed field may carry the client's own edit instant, in
-- `p_op->'field_edited_at'` as `{field: micros_utc}`. On contention:
--
--   1. If BOTH sides have an edit instant, the later edit wins.
--   2. Equal instants, or either side missing one, fall back to arrival order —
--      which is what this function has always done, so an older client that sends
--      no timestamps behaves exactly as before. That backward compatibility is
--      required: builds are already in the wild.
--   3. A client instant is CLAMPED to the server's clock. A device running fast
--      would otherwise claim the future and win every contention forever, which is
--      strictly worse than the rule being replaced.
--
-- ## Two consequences that are easy to get wrong
--
-- * **The field version advances even when the incoming value loses.** The losing
--   device has to learn its base is stale, or it retries the same push forever.
-- * **The change-feed row must ship the WINNER.** For a patch the feed carries the
--   operation's own values; if the stored value won, those fields are overridden
--   with the server's value before the row is appended. Otherwise the losing value
--   is broadcast to every other device and they diverge from the server that just
--   rejected it.
--
-- Nothing is discarded either way: the durable conflict artifact records the
-- arriving value as `local_value` and the held value as `remote_value`, and its
-- `policy` now names which rule decided.

begin;

-- The client's edit instant per field, in microseconds UTC. Nullable, because a
-- row written by an older client legitimately has none and must keep working.
alter table forge.entity_field_versions
  add column if not exists edited_at_utc bigint;

comment on column forge.entity_field_versions.edited_at_utc is
  'Client edit instant (micros UTC), server-clamped. Null = decide by arrival order.';

create or replace function forge._apply_operation(
  p_remote_profile_id uuid,
  p_epoch bigint,
  p_group_id uuid,
  p_op jsonb
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, forge
as $$
declare
  v_operation_id uuid := (p_op->>'operation_id')::uuid;
  v_entity_type text := p_op->>'entity_type';
  v_entity_id uuid := (p_op->>'entity_id')::uuid;
  v_kind text := p_op->>'kind';
  v_parent uuid := nullif(p_op->>'parent_entity_id', '')::uuid;
  v_payload jsonb := coalesce(p_op->'payload', '{}'::jsonb);
  v_changed jsonb := coalesce(p_op->'changed_fields', '[]'::jsonb);
  v_base_fv jsonb := coalesce(p_op->'base_field_versions', '{}'::jsonb);
  v_limits jsonb := forge.protocol_limits();
  v_seq bigint;
  v_exists boolean;
  v_tombstone boolean;
  v_server_version bigint;
  v_field text;
  v_new_value jsonb;
  v_cur_ver bigint;
  v_base_ver bigint;
  v_prior_value jsonb;
  v_conflict_fields jsonb := '[]'::jsonb;
  v_conflict_base jsonb := '{}'::jsonb;
  v_conflict_local jsonb := '{}'::jsonb;
  v_conflict_remote jsonb := '{}'::jsonb;
  v_feed_payload jsonb := '{}'::jsonb;
  v_feed_kind text;
  v_feed_tombstone boolean := false;
  v_artifact_id uuid;
  -- Edit-time ordering (ADR-0010). `v_now_micros` is the server's own clock,
  -- used to clamp a client timestamp: a device with a fast clock must not be
  -- able to claim the future and win every future conflict.
  v_now_micros bigint := (extract(epoch from statement_timestamp()) * 1000000)::bigint;
  v_edited_map jsonb := coalesce(p_op->'field_edited_at', '{}'::jsonb);
  v_in_edited bigint;
  v_cur_edited bigint;
  v_incoming_wins boolean;
  v_lost_fields jsonb := '[]'::jsonb;
  v_entity_payload jsonb;
  v_policy text := 'later_server_acceptance';
  -- The one intent allowed to revive an accepted tombstone. It carries no field
  -- values, so it cannot smuggle an ordinary edit past the tombstone rule.
  v_restore boolean := (p_op->>'kind') = 'restore';
begin
  -- Payload byte bound before any mutation.
  if octet_length(v_payload::text) > (v_limits->>'max_operation_payload_bytes')::int then
    raise exception using errcode = '22023',
      message = 'operation payload exceeds limit';
  end if;

  -- Entity type must be allowlisted (mirrors client manifest).
  perform 1 from forge.replicated_entity_types where entity_type = v_entity_type;
  if not found then
    raise exception using errcode = '22023',
      message = format('entity type %s is not replicated', v_entity_type);
  end if;

  -- Allocate one gap-free server_seq for this operation. The allocator row is
  -- locked FOR UPDATE; a rejected group rolls the increment back.
  update forge.owner_sequences
    set next_server_seq = next_server_seq + 1
    where remote_profile_id = p_remote_profile_id
    returning next_server_seq - 1 into v_seq;
  if v_seq is null then
    raise exception using errcode = 'P0001', message = 'sequence allocator missing';
  end if;

  select true, e.tombstone, e.server_version
    into v_exists, v_tombstone, v_server_version
    from forge.entities e
    where e.remote_profile_id = p_remote_profile_id and e.entity_id = v_entity_id;
  v_exists := coalesce(v_exists, false);

  if v_kind = 'delete' then
    if not v_exists then
      raise exception using errcode = '23503',
        message = 'delete references unknown entity';
    end if;
    update forge.entities
      set tombstone = true,
          server_version = server_version + 1,
          snapshot_epoch = p_epoch,
          last_server_seq = v_seq,
          updated_at = statement_timestamp()
      where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id
      returning server_version into v_server_version;
    v_feed_kind := 'delete';
    v_feed_tombstone := true;
    v_feed_payload := '{}'::jsonb;

  elsif v_kind = 'insert' and not v_exists then
    insert into forge.entities(
      remote_profile_id, entity_id, entity_type, server_version, tombstone,
      parent_entity_id, payload, snapshot_epoch, last_server_seq)
    values (
      p_remote_profile_id, v_entity_id, v_entity_type, 1, false,
      v_parent, v_payload, p_epoch, v_seq);
    for v_field, v_new_value in select key, value from jsonb_each(v_payload) loop
      insert into forge.entity_field_versions(
        remote_profile_id, entity_id, field, version, last_operation_id)
      values (p_remote_profile_id, v_entity_id, v_field, 1, v_operation_id);
    end loop;
    v_feed_kind := 'insert';
    v_feed_payload := v_payload;
    v_server_version := 1;

  else
    -- patch, restore, or an insert whose entity already exists (treated as an
    -- upsert merge). Determine the set of fields to reconcile.
    if v_kind in ('patch', 'restore') and not v_exists then
      raise exception using errcode = '23503',
        message = format('%s references unknown entity', v_kind);
    end if;

    -- Reconcile each changed field with per-field version arithmetic. A restore
    -- reconciles nothing: it changes the tombstone, never a field.
    for v_field in
      select value::text from jsonb_array_elements_text(
        case when v_restore then '[]'::jsonb
             when jsonb_array_length(v_changed) > 0
             then v_changed
             else (select coalesce(jsonb_agg(key), '[]'::jsonb) from jsonb_each(v_payload))
        end)
    loop
      v_new_value := v_payload -> v_field;
      select fv.version, fv.edited_at_utc into v_cur_ver, v_cur_edited
        from forge.entity_field_versions fv
        where fv.remote_profile_id = p_remote_profile_id
          and fv.entity_id = v_entity_id and fv.field = v_field;
      v_cur_ver := coalesce(v_cur_ver, 0);
      v_base_ver := coalesce((v_base_fv->>v_field)::bigint, 0);

      -- The client's own edit instant for this field, clamped to server now. A
      -- clock running ahead is the failure mode that matters: unclamped, such a
      -- device would win every same-field contention forever, which is worse
      -- than the arrival-order rule this replaces. Clamping costs a fast device
      -- nothing it deserved and removes the possibility entirely.
      v_in_edited := nullif(v_edited_map->>v_field, '')::bigint;
      if v_in_edited is not null and v_in_edited > v_now_micros then
        v_in_edited := v_now_micros;
      end if;

      -- Default: the incoming push wins, which is the pre-0013 rule and the only
      -- possible answer when either side has no edit time (an older client, or a
      -- field never written since this migration).
      v_incoming_wins := true;

      if v_cur_ver > v_base_ver then
        -- Same-field contention. Prefer the LATER EDIT over the later arrival:
        -- a device that was offline for two days and syncs last would otherwise
        -- overwrite an edit made minutes ago, which is what a user reads as data
        -- loss (ADR-0010, R-SYNC-004).
        if v_in_edited is not null and v_cur_edited is not null then
          if v_in_edited < v_cur_edited then
            v_incoming_wins := false;
          end if;
          -- Equal instants fall through to arrival order, which is a total order
          -- and therefore always decides.
          v_policy := 'later_edit_time';
        end if;

        select e.payload -> v_field into v_prior_value
          from forge.entities e
          where e.remote_profile_id = p_remote_profile_id
            and e.entity_id = v_entity_id;
        v_conflict_fields := v_conflict_fields || to_jsonb(v_field);
        v_conflict_base := v_conflict_base || jsonb_build_object(v_field, null);
        -- `local_value` is always the value that ARRIVED and `remote_value` the
        -- one already held, regardless of which won. The artifact records both,
        -- so nothing is lost either way (R-SYNC-004).
        v_conflict_local := v_conflict_local || jsonb_build_object(v_field, v_new_value);
        v_conflict_remote := v_conflict_remote || jsonb_build_object(v_field, v_prior_value);

        if not v_incoming_wins then
          -- The stored value stands. Recorded so the change-feed row below ships
          -- the SERVER's value for this field rather than the incoming one —
          -- otherwise every other device would apply the value that just lost
          -- and diverge from the server.
          v_lost_fields := v_lost_fields || to_jsonb(v_field);
        end if;
      end if;

      -- Apply the winning value, and bump the field version regardless: a clean
      -- apply, a disjoint merge, a conflict winner AND a conflict loser all
      -- advance the field, because the loser's device must learn its base is
      -- stale rather than retry forever.
      if v_incoming_wins then
        update forge.entities
          set payload = jsonb_set(payload, array[v_field], coalesce(v_new_value, 'null'::jsonb), true),
              snapshot_epoch = p_epoch,
              last_server_seq = v_seq,
              updated_at = statement_timestamp()
          where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id;
      end if;

      insert into forge.entity_field_versions(
        remote_profile_id, entity_id, field, version, last_operation_id, edited_at_utc)
      values (p_remote_profile_id, v_entity_id, v_field, v_cur_ver + 1, v_operation_id,
              case when v_incoming_wins then v_in_edited else v_cur_edited end)
      on conflict (remote_profile_id, entity_id, field) do update
        set version = excluded.version,
            last_operation_id = excluded.last_operation_id,
            -- Never regress the recorded edit instant: the row now holds the
            -- winning value, so it must hold the winning value's timestamp.
            edited_at_utc = excluded.edited_at_utc;
    end loop;

    -- The tombstone rule (R-SYNC-004 rule 8, bugfix clause 2.12): an ordinary
    -- patch leaves it exactly as it was, and only the explicit restore clears
    -- it. `returning` reads the resulting state back so the feed row below
    -- reports the truth rather than an assumption.
    update forge.entities
      set server_version = server_version + 1,
          tombstone = case when v_restore then false else tombstone end,
          snapshot_epoch = p_epoch,
          last_server_seq = v_seq,
          updated_at = statement_timestamp()
      where remote_profile_id = p_remote_profile_id and entity_id = v_entity_id
      returning server_version, tombstone, payload
      into v_server_version, v_tombstone, v_feed_payload;

    -- The feed keeps the three inbound kinds it has always had, so an older
    -- client applies a restore as an ordinary payload patch and converges.
    v_feed_kind := case when v_kind = 'insert' then 'insert' else 'patch' end;
    v_feed_tombstone := v_tombstone;
    -- A restore ships the entity's full server payload (read back above) so a
    -- device that only ever saw the tombstone can rebuild the row; an ordinary
    -- patch ships exactly the fields it changed.
    if not v_restore then
      v_feed_payload := v_payload;
      -- Override every field whose incoming value LOST, so the feed broadcasts
      -- the server's value. Without this the losing value would be replicated to
      -- every other device and they would diverge from the server that rejected
      -- it — the one way edit-time ordering could be worse than arrival order.
      if jsonb_array_length(v_lost_fields) > 0 then
        select e.payload into v_entity_payload
          from forge.entities e
          where e.remote_profile_id = p_remote_profile_id
            and e.entity_id = v_entity_id;
        for v_field in select value::text from jsonb_array_elements_text(v_lost_fields) loop
          v_feed_payload := jsonb_set(
            v_feed_payload, array[v_field],
            coalesce(v_entity_payload -> v_field, 'null'::jsonb), true);
        end loop;
      end if;
    end if;

    -- Persist a durable conflict artifact when a same-field contention was
    -- detected. It is pullable and durable until resolved plus retention.
    if jsonb_array_length(v_conflict_fields) > 0 then
      v_artifact_id := gen_random_uuid();
      insert into forge.sync_conflicts(
        remote_profile_id, artifact_id, entity_type, entity_id, fields,
        base_value, local_value, remote_value, policy, status,
        created_server_seq, snapshot_epoch)
      values (
        p_remote_profile_id, v_artifact_id, v_entity_type, v_entity_id,
        v_conflict_fields, v_conflict_base, v_conflict_local, v_conflict_remote,
        v_policy, 'open', v_seq, p_epoch);
    end if;
  end if;

  -- Append the ordered change-feed row for this accepted operation.
  insert into forge.change_feed(
    remote_profile_id, server_seq, snapshot_epoch, entity_type, entity_id,
    kind, server_version, tombstone, parent_entity_id, payload, field_versions,
    group_id)
  values (
    p_remote_profile_id, v_seq, p_epoch, v_entity_type, v_entity_id,
    v_feed_kind, v_server_version, v_feed_tombstone, v_parent, v_feed_payload,
    forge._field_versions_json(p_remote_profile_id, v_entity_id), p_group_id);

  -- Record per-operation dedupe (same id/different hash rejected by caller).
  insert into forge.operation_receipts(
    remote_profile_id, operation_id, group_id, request_hash)
  values (p_remote_profile_id, v_operation_id, p_group_id,
    encode(sha256(convert_to(p_op::text, 'UTF8')), 'hex'));

  return jsonb_build_object('server_seq', v_seq, 'conflict_artifact_id', v_artifact_id);
end;
$$;

commit;


-- ==========================================================
-- 0014_forge_attachment_entity_type.sql
-- ==========================================================

-- Forge backend — `attachment` becomes a replicated entity type (ADR-0008 as
-- amended, R-NOTE-006, R-SYNC-002).
--
-- ## What this enables, and what it gives up
--
-- Attachment FILE bytes go to the `forge-attachments` Storage bucket created by
-- migration 0011. This migration is about the METADATA row: without `attachment`
-- in the allowlist, `forge._apply_operation` refuses the operation with
-- "entity type attachment is not replicated", so no device can ever learn that a
-- file exists.
--
-- The metadata payload carries the file's data-encryption key. That is a
-- deliberate, user-accepted trade and it must not be discovered by surprise:
--
--   * On disk each file is encrypted under its own DEK, and that DEK is wrapped
--     under the **device** key held in the OS keystore. A second device does not
--     have that key, so replicating `wrapped_dek` verbatim would hand the other
--     device bytes it can never open.
--   * The alternative — re-wrapping the DEK under a passphrase-derived content
--     key — is genuinely end-to-end, and requires every user to set a passphrase
--     plus keep a recovery code. A feature that is inert unless the user does
--     that is a feature almost nobody gets.
--   * So the DEK travels in the replicated payload, and the receiving device
--     re-wraps it under its own device key. The blob itself uploads as ciphertext
--     and is never decrypted server-side, but the operator holds both halves and
--     is therefore *able* to decrypt an attachment.
--
-- That is precisely the position already true of every task title and note body
-- this backend stores (see `PRIVACY.md`). What changes is that attachments are no
-- longer the exception, so the "attachments are end-to-end encrypted" claim must
-- be removed from the published docs in the same change.

begin;

insert into forge.replicated_entity_types(entity_type)
values ('attachment')
on conflict (entity_type) do nothing;

commit;
