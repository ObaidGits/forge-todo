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
