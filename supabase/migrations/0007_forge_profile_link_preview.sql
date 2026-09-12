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
