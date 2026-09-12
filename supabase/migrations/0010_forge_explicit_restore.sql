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
