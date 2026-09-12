/// The remote applier for the shared polymorphic `entity_links` table
/// (R-SYNC-002, R-SYNC-003, R-NOTE-002, R-GOAL-004).
///
/// It lives in app infrastructure, beside the other shared pull machinery, for the
/// same reason [EntityLinkWriteRepository] does: `entity_links` belongs to no
/// single feature. Notes reference tasks/goals/roadmaps through it and roadmap
/// topics reference their targets through it, so making one feature own the
/// applier would force the other to depend on it.
///
/// ## Identity is the tuple, not the row id
///
/// Every operation resolves the row from
/// `(from_type, from_id, relation, to_type, to_id)`. Two devices linking the same
/// pair independently mint different `id` values for the same fact, and the
/// producer's *delete* operation does not even carry a row id — its `entity_id` is
/// a synthetic `from:toType:toId` string. So the payload's tuple is the only thing
/// both sides agree on.
///
/// ## A link whose target has not arrived
///
/// `entity_links` has no foreign key to its target (SQLite cannot key across
/// entity types), so a link can be applied before the row it points at exists.
/// That is deliberate and safe: readers join through the target table and simply
/// see nothing until it lands, and the ordered feed delivers the target shortly
/// after. Refusing the link instead would abort the page.
library;

import 'package:forge/app/infrastructure/database/repositories/entity_link_write_repository.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/remote_applier.dart';

/// Decoded `entity_link` wire fields, matching what the producers emit
/// (`roadmap_command_service_drift.dart` `_linkPayload`).
final class EntityLinkReplicationRow {
  const EntityLinkReplicationRow({
    required this.id,
    required this.fromType,
    required this.fromId,
    required this.relation,
    required this.toType,
    required this.toId,
    required this.rank,
  });

  final String id;
  final String fromType;
  final String fromId;
  final String relation;
  final String toType;
  final String toId;
  final String rank;

  /// Whether the tuple is complete enough to address a row. An incomplete tuple
  /// cannot identify anything, so it is skipped rather than guessed at.
  bool get isAddressable =>
      fromType.isNotEmpty &&
      fromId.isNotEmpty &&
      relation.isNotEmpty &&
      toType.isNotEmpty &&
      toId.isNotEmpty;
}

/// Reads replicated `entity_link` payloads.
abstract final class EntityLinkReplicationPayload {
  static EntityLinkReplicationRow from(
    Map<String, Object?> payload, {
    required String fallbackId,
  }) => EntityLinkReplicationRow(
    id: _str(payload['id']) ?? fallbackId,
    fromType: _str(payload['from_type']) ?? '',
    fromId: _str(payload['from_id']) ?? '',
    relation: _str(payload['relation']) ?? '',
    toType: _str(payload['to_type']) ?? '',
    toId: _str(payload['to_id']) ?? '',
    // A link's rank only orders it within its owner; an absent one sorts last
    // rather than failing the row.
    rank: _str(payload['rank']) ?? 'zz',
  );

  static String? _str(Object? value) =>
      value is String && value.isNotEmpty ? value : null;
}

/// Applies replicated `entity_link` changes.
final class EntityLinkApplier implements RemoteApplier {
  const EntityLinkApplier(this.profileId);

  final ProfileId profileId;

  @override
  String get entityType => 'entity_link';

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    final EntityLinkReplicationRow row = EntityLinkReplicationPayload.from(
      change.payload,
      fallbackId: change.entityId,
    );
    if (!row.isAddressable) {
      // Nothing to address. Skipped rather than thrown: a malformed link from
      // another app version must not abort a page carrying unrelated entities.
      return;
    }

    final EntityLinkWriteRepository repo = tx.repositories
        .resolve<EntityLinkWriteRepository>();

    if (change.tombstone || change.kind == SyncOperationKind.delete) {
      await repo.deleteReplicated(
        profileId: profileId.value,
        fromType: row.fromType,
        fromId: row.fromId,
        relation: row.relation,
        toType: row.toType,
        toId: row.toId,
      );
      return;
    }

    await repo.upsertReplicated(
      id: row.id,
      profileId: profileId.value,
      fromType: row.fromType,
      fromId: row.fromId,
      relation: row.relation,
      toType: row.toType,
      toId: row.toId,
      rank: row.rank,
      // The server sequence, so two devices compute identical rows and a replay
      // changes nothing.
      nowUtc: change.serverSeq.value,
    );
  }
}
