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
