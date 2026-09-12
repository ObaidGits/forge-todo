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
