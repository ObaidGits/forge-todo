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
