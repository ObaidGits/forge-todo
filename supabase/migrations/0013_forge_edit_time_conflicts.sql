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
