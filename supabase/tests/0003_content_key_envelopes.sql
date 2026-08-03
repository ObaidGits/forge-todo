-- Forge sync backend — wrapped content-key store conformance (LIVE DATABASE REQUIRED).
--
-- Task 9.10 (R-SYNC-007, NFR-SEC-002). Migration 0006 lets a client store the two
-- wrapped copies of its content key so a SECOND device can recover the account.
--
-- The blobs are ciphertext under a KEK this server never receives, so the operator
-- cannot read the content key. That is not a reason to relax the boundary: an
-- account able to fetch OTHER accounts' sets would be handed an unlimited supply of
-- offline Argon2id targets, which is strictly worse than any single stolen blob.
-- Owner isolation is therefore the property under test here, negative-first.
--
-- Coverage (each prints a *_OK marker; any failure aborts under ON_ERROR_STOP):
--   * anon denied on the table and on all three RPCs;
--   * an authenticated caller sees ONLY its own row;
--   * put is idempotent and always writes the CALLER's row, never a supplied id;
--   * direct INSERT / UPDATE / DELETE denied at table level (RPC-only write path);
--   * get returns null for an account that never enabled sealing (a legitimate
--     answer the client must be able to tell apart from a failure);
--   * the length bound rejects an oversized document;
--   * delete removes only the caller's row;
--   * account deletion cascades the row away.
--
-- CI/manual only. The database-free in-repo evidence is
-- `check_content_key_envelopes` in tool/sync_server_lint.py, which runs in
-- tool/quality.sh; this file proves the same boundary against a real Postgres.
--
-- Run as a migration owner against a database with migrations 0001..0006 applied:
--   psql "$FORGE_SUPABASE_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0003_content_key_envelopes.sql

\set ON_ERROR_STOP on

begin;

-- Two synthetic accounts. Never real user ids.
insert into auth.users (id) values
  ('00000000-0000-0000-0000-0000000000a1'),
  ('00000000-0000-0000-0000-0000000000a2')
on conflict (id) do nothing;

create or replace function pg_temp.as_user(p_user uuid) returns void
language plpgsql as $$
begin
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', p_user::text, true);
  perform set_config(
    'request.jwt.claims',
    json_build_object('sub', p_user::text, 'role', 'authenticated')::text,
    true
  );
end;
$$;

create or replace function pg_temp.as_anon() returns void
language plpgsql as $$
begin
  perform set_config('role', 'anon', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', json_build_object('role','anon')::text, true);
end;
$$;

create or replace function pg_temp.expect_denied(p_sql text, p_label text)
returns void language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    raise notice '% DENIED_OK (%)', p_label, sqlstate;
    return;
  end;
  raise exception '% WAS ALLOWED but must be denied', p_label;
end;
$$;

-- ---------------------------------------------------------------------------
-- 1. anon has no access at all.
-- ---------------------------------------------------------------------------
select pg_temp.as_anon();
select pg_temp.expect_denied(
  'select count(*) from forge.content_key_envelopes', 'ANON_SELECT');
select pg_temp.expect_denied(
  'select forge.put_content_key_envelopes(''{}'')', 'ANON_PUT');
select pg_temp.expect_denied(
  'select forge.get_content_key_envelopes()', 'ANON_GET');
select pg_temp.expect_denied(
  'select forge.delete_content_key_envelopes()', 'ANON_DELETE');
reset role;
select 'ANON_NO_ACCESS_OK' as marker;

-- ---------------------------------------------------------------------------
-- 2. get returns null before anything is stored. This must be distinguishable
--    from an error, or a transient outage would look like "sealing never enabled"
--    and the client would downgrade to pushing cleartext.
-- ---------------------------------------------------------------------------
select pg_temp.as_user('00000000-0000-0000-0000-0000000000a1');
do $$
declare v jsonb;
begin
  v := forge.get_content_key_envelopes();
  if v->'envelopes' is distinct from 'null'::jsonb then
    raise exception 'expected a null envelopes member, got %', v;
  end if;
end;
$$;
select 'GET_EMPTY_IS_NULL_OK' as marker;

-- ---------------------------------------------------------------------------
-- 3. put stores under the CALLER's id, and is idempotent.
-- ---------------------------------------------------------------------------
select forge.put_content_key_envelopes('{"version":1,"kid":"a1","wraps":[]}');
select forge.put_content_key_envelopes('{"version":1,"kid":"a1-second","wraps":[]}');
do $$
declare v_count int; v_doc text;
begin
  select count(*), max(envelopes) into v_count, v_doc
    from forge.content_key_envelopes
   where owner_user_id = '00000000-0000-0000-0000-0000000000a1';
  if v_count <> 1 then
    raise exception 'put must be idempotent; found % rows', v_count;
  end if;
  if v_doc not like '%a1-second%' then
    raise exception 'put must replace the document, found %', v_doc;
  end if;
end;
$$;
select 'PUT_IDEMPOTENT_OWNER_SCOPED_OK' as marker;

-- ---------------------------------------------------------------------------
-- 4. Table-level writes are denied; the RPCs are the only path.
-- ---------------------------------------------------------------------------
select pg_temp.expect_denied(
  'insert into forge.content_key_envelopes (owner_user_id, envelopes) '
  'values (''00000000-0000-0000-0000-0000000000a1'', ''x'')',
  'DIRECT_INSERT');
select pg_temp.expect_denied(
  'update forge.content_key_envelopes set envelopes = ''x''', 'DIRECT_UPDATE');
select pg_temp.expect_denied(
  'delete from forge.content_key_envelopes', 'DIRECT_DELETE');
select 'TABLE_WRITES_DENIED_OK' as marker;

-- ---------------------------------------------------------------------------
-- 5. The length bound rejects an oversized document.
-- ---------------------------------------------------------------------------
select pg_temp.expect_denied(
  'select forge.put_content_key_envelopes(repeat(''x'', 70000))',
  'OVERSIZED_PUT');
select 'LENGTH_BOUND_OK' as marker;

-- ---------------------------------------------------------------------------
-- 6. Owner isolation: the second account sees only its own row.
-- ---------------------------------------------------------------------------
select pg_temp.as_user('00000000-0000-0000-0000-0000000000a2');
select forge.put_content_key_envelopes('{"version":1,"kid":"a2","wraps":[]}');
do $$
declare v_visible int; v_doc jsonb;
begin
  select count(*) into v_visible from forge.content_key_envelopes;
  if v_visible <> 1 then
    raise exception 'RLS leak: account a2 sees % rows, expected 1', v_visible;
  end if;
  v_doc := forge.get_content_key_envelopes();
  if (v_doc->>'envelopes') not like '%a2%' then
    raise exception 'get returned another account''s document: %', v_doc;
  end if;
end;
$$;
select 'OWNER_ISOLATION_OK' as marker;

-- ---------------------------------------------------------------------------
-- 7. delete removes only the caller's row.
-- ---------------------------------------------------------------------------
select forge.delete_content_key_envelopes();
reset role;
do $$
declare v_a1 int; v_a2 int;
begin
  select count(*) into v_a1 from forge.content_key_envelopes
   where owner_user_id = '00000000-0000-0000-0000-0000000000a1';
  select count(*) into v_a2 from forge.content_key_envelopes
   where owner_user_id = '00000000-0000-0000-0000-0000000000a2';
  if v_a1 <> 1 or v_a2 <> 0 then
    raise exception 'delete must remove only the caller row (a1=%, a2=%)', v_a1, v_a2;
  end if;
end;
$$;
select 'DELETE_SCOPED_OK' as marker;

-- ---------------------------------------------------------------------------
-- 8. Account deletion cascades the row away, so a deleted account leaves no
--    offline-attackable blob behind.
-- ---------------------------------------------------------------------------
delete from auth.users where id = '00000000-0000-0000-0000-0000000000a1';
do $$
declare v int;
begin
  select count(*) into v from forge.content_key_envelopes
   where owner_user_id = '00000000-0000-0000-0000-0000000000a1';
  if v <> 0 then
    raise exception 'account deletion must cascade the envelope row away';
  end if;
end;
$$;
select 'CASCADE_ON_ACCOUNT_DELETE_OK' as marker;

rollback;
