/// Transaction-scoped write access to the shared polymorphic `entity_links`
/// table for replicated changes (R-SYNC-003, R-NOTE-002, R-GOAL-004).
///
/// Lives in app infrastructure rather than a feature because `entity_links` is
/// not owned by one: notes link to tasks/goals/roadmaps, roadmap topics link to
/// their own targets, and later features will join. The feature repositories keep
/// their own validated *local* write paths; this one exists only for applying a
/// change the server already accepted.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';

/// Applies replicated `entity_links` rows.
final class EntityLinkWriteRepository {
  EntityLinkWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  /// Inserts or updates a link, keyed on the link TUPLE rather than on `id`.
  ///
  /// The tuple is the identity here: two offline devices that create the same
  /// link generate different `id` values for what is unambiguously the same fact
  /// ("this note references that task"). `ux_entity_links_tuple` says so, and it
  /// is deliberately kept as a constraint — unlike the display-name indexes
  /// relaxed at schema v16 — because a duplicate tuple is not new information.
  ///
  /// So the conflict target is the tuple: the first id to arrive keeps the row and
  /// a later change updates only what can legitimately differ, the rank. Keying on
  /// `id` instead would try to insert a second row for the same tuple and violate
  /// the index, aborting the whole pull page.
  Future<void> upsertReplicated({
    required String id,
    required String profileId,
    required String fromType,
    required String fromId,
    required String relation,
    required String toType,
    required String toId,
    required String rank,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customUpdate(
      'INSERT INTO entity_links '
      '(id, profile_id, from_type, from_id, relation, to_type, to_id, rank, '
      'created_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(profile_id, from_type, from_id, relation, to_type, to_id) '
      'DO UPDATE SET rank = excluded.rank',
      variables: <Variable<Object>>[
        Variable<String>(id),
        Variable<String>(profileId),
        Variable<String>(fromType),
        Variable<String>(fromId),
        Variable<String>(relation),
        Variable<String>(toType),
        Variable<String>(toId),
        Variable<String>(rank),
        Variable<int>(nowUtc),
      ],
      updates: <TableInfo<Table, Object?>>{db.entityLinks},
    );
  }

  /// Removes a link by TUPLE.
  ///
  /// A link has no tombstone column — unlinking is a hard delete, and the row
  /// carries no user content of its own, only a reference. Deleting by tuple
  /// rather than by `id` is required, not a convenience: the producer's delete
  /// operation identifies the link by its tuple (its `entity_id` is a synthetic
  /// `from:toType:toId` string, not a row id), and the other device's row will
  /// have a different `id` anyway.
  ///
  /// Idempotent: deleting an absent tuple affects no rows.
  Future<int> deleteReplicated({
    required String profileId,
    required String fromType,
    required String fromId,
    required String relation,
    required String toType,
    required String toId,
  }) async {
    scope.ensureActive();
    return db.customUpdate(
      'DELETE FROM entity_links WHERE profile_id = ? AND from_type = ? '
      'AND from_id = ? AND relation = ? AND to_type = ? AND to_id = ?',
      variables: <Variable<Object>>[
        Variable<String>(profileId),
        Variable<String>(fromType),
        Variable<String>(fromId),
        Variable<String>(relation),
        Variable<String>(toType),
        Variable<String>(toId),
      ],
      updates: <TableInfo<Table, Object?>>{db.entityLinks},
      updateKind: UpdateKind.delete,
    );
  }
}
