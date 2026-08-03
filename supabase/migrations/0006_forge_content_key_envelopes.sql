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
