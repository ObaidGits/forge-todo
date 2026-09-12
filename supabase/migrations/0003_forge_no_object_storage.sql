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
