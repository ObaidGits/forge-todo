/// Drift-backed inventory and convergence-fact reader.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

/// Reads local totals plus outbound, inbound, recovery, and conflict blockers.
///
/// [readConvergenceSnapshot] wraps every query in one read transaction so a
/// group cannot move from pending to acknowledged between count queries and
/// create a convergence state that never existed durably.
final class DriftSyncInventoryReader implements SyncInventoryReader {
  DriftSyncInventoryReader(this._db);

  final ForgeSchemaDatabase _db;
  final Map<String, _TableShape> _shapes = <String, _TableShape>{};

  @override
  Future<SyncInventory> readInventory(ProfileId profileId) =>
      _readInventory(profileId);

  @override
  Future<SyncConvergenceSnapshot> readConvergenceSnapshot(
    ProfileId profileId, {
    required String backend,
  }) => _db.transaction<SyncConvergenceSnapshot>(() async {
    final SyncInventory inventory = await _readInventory(profileId);
    final SyncDurableConvergenceFacts facts = await _readFacts(
      profileId,
      backend,
    );
    return SyncConvergenceSnapshot(inventory: inventory, facts: facts);
  });

  Future<SyncInventory> _readInventory(ProfileId profileId) async {
    final Map<String, int> pendingByType = await _pendingByEntityType(
      profileId,
    );
    final List<SyncInventoryEntry> entries = <SyncInventoryEntry>[];
    for (final SyncCategory category in kSyncCategories) {
      int total = 0;
      for (final String table in category.tables) {
        total += await _countLiveIn(table, profileId);
      }
      int pending = 0;
      for (final String entityType in category.entityTypes) {
        pending += pendingByType[entityType] ?? 0;
      }
      entries.add(
        SyncInventoryEntry(
          categoryId: category.id,
          label: category.label,
          totalCount: total,
          pendingCount: pending,
        ),
      );
    }
    return SyncInventory(
      entries: List<SyncInventoryEntry>.unmodifiable(entries),
    );
  }

  Future<SyncDurableConvergenceFacts> _readFacts(
    ProfileId profileId,
    String backend,
  ) async {
    final List<QueryRow> outboxRows = await _db
        .customSelect(
          'SELECT '
          "COUNT(DISTINCT CASE WHEN state = 'pending' THEN group_id END) "
          'AS pending_groups, '
          "COUNT(DISTINCT CASE WHEN state = 'in_flight' THEN group_id END) "
          'AS in_flight_groups '
          'FROM outbox_mutations WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(profileId.value)],
        )
        .get();
    final QueryRow outbox = outboxRows.single;

    final int failedAcknowledgements =
        await _mismatchedOutboxJournalGroups(profileId) +
        await _orphanActiveJournalGroups(profileId);
    final _RecoveryFacts recovery = await _readRecovery(profileId, backend);
    final List<QueryRow> conflictRows = await _db
        .customSelect(
          "SELECT COUNT(*) AS n FROM sync_conflicts "
          "WHERE profile_id = ? AND status = 'open'",
          variables: <Variable<Object>>[Variable<String>(profileId.value)],
        )
        .get();

    return SyncDurableConvergenceFacts(
      isFresh: true,
      pendingGroupCount: outbox.read<int>('pending_groups'),
      inFlightGroupCount: outbox.read<int>('in_flight_groups'),
      failedAcknowledgementCount: failedAcknowledgements,
      firstUnappliedServerSeq: recovery.firstUnappliedServerSeq,
      recoveryState: recovery.state,
      openUserResolvableConflictCount: conflictRows.single.read<int>('n'),
    );
  }

  /// Counts groups whose outbox members disagree with each other, have no one
  /// journal row, or disagree with that journal's atomic lifecycle state.
  Future<int> _mismatchedOutboxJournalGroups(ProfileId profileId) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT COUNT(*) AS n FROM ('
          'SELECT o.group_id, '
          'COUNT(DISTINCT o.state) AS outbox_state_count, '
          'MIN(o.state) AS outbox_state, '
          'COUNT(DISTINCT j.command_id) AS journal_count, '
          'MIN(j.state) AS journal_state '
          'FROM outbox_mutations o '
          'LEFT JOIN pending_command_journal j '
          'ON j.profile_id = o.profile_id AND j.sync_group_id = o.group_id '
          'WHERE o.profile_id = ? GROUP BY o.group_id'
          ') grouped WHERE outbox_state_count != 1 OR journal_count != 1 '
          'OR outbox_state != journal_state',
          variables: <Variable<Object>>[Variable<String>(profileId.value)],
        )
        .get();
    return rows.single.read<int>('n');
  }

  /// An active journal with no outbox group is eligible intent that cannot be
  /// acknowledged. Terminal retained journals may outlive pruned outbox rows
  /// and are intentionally excluded.
  Future<int> _orphanActiveJournalGroups(ProfileId profileId) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT COUNT(*) AS n FROM pending_command_journal j '
          'WHERE j.profile_id = ? AND j.sync_group_id IS NOT NULL '
          "AND j.state IN ('pending', 'in_flight') "
          'AND NOT EXISTS ('
          'SELECT 1 FROM outbox_mutations o WHERE o.profile_id = j.profile_id '
          'AND o.group_id = j.sync_group_id)',
          variables: <Variable<Object>>[Variable<String>(profileId.value)],
        )
        .get();
    return rows.single.read<int>('n');
  }

  Future<_RecoveryFacts> _readRecovery(
    ProfileId profileId,
    String backend,
  ) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT bootstrap_state FROM sync_cursors '
          'WHERE profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId.value),
            Variable<String>(backend),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return const _RecoveryFacts.clear();
    }
    final String? encoded = rows.single.readNullable<String>('bootstrap_state');
    if (encoded == null) {
      return const _RecoveryFacts.clear();
    }
    final SyncPullRecovery? recovery = SyncPullRecovery.tryDecode(encoded);
    if (recovery == null ||
        recovery.profileId != profileId.value ||
        recovery.backend != backend) {
      return const _RecoveryFacts(
        state: SyncRecoveryState.unreadable,
        firstUnappliedServerSeq: null,
      );
    }
    return _RecoveryFacts(
      state: switch (recovery.state) {
        SyncPullRecoveryState.retryableGap => SyncRecoveryState.retryableGap,
        SyncPullRecoveryState.bootstrapRequired =>
          SyncRecoveryState.bootstrapRequired,
        SyncPullRecoveryState.recovering => SyncRecoveryState.recovering,
        SyncPullRecoveryState.cleared => SyncRecoveryState.none,
      },
      firstUnappliedServerSeq: recovery.firstUnappliedServerSeq,
    );
  }

  /// Distinct entities per type with at least one operation not acknowledged.
  Future<Map<String, int>> _pendingByEntityType(ProfileId profileId) async {
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT entity_type, COUNT(DISTINCT entity_id) AS c '
          'FROM outbox_mutations '
          "WHERE profile_id = ? AND state IN ('pending', 'in_flight') "
          'GROUP BY entity_type',
          variables: <Variable<Object>>[Variable<String>(profileId.value)],
        )
        .get();
    return <String, int>{
      for (final QueryRow row in rows)
        row.read<String>('entity_type'): row.read<int>('c'),
    };
  }

  Future<int> _countLiveIn(String table, ProfileId profileId) async {
    final _TableShape shape = await _shapeOf(table);
    if (!shape.exists || !shape.hasProfileId) {
      return 0;
    }
    final String where = shape.hasDeletedAt
        ? 'WHERE profile_id = ? AND deleted_at_utc IS NULL'
        : 'WHERE profile_id = ?';
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT count(*) AS c FROM $table $where',
          variables: <Variable<Object>>[Variable<String>(profileId.value)],
        )
        .get();
    return rows.isEmpty ? 0 : rows.first.read<int>('c');
  }

  Future<_TableShape> _shapeOf(String table) async {
    final _TableShape? cached = _shapes[table];
    if (cached != null) {
      return cached;
    }
    final List<QueryRow> rows = await _db
        .customSelect(
          'SELECT name FROM pragma_table_info(?)',
          variables: <Variable<Object>>[Variable<String>(table)],
        )
        .get();
    final Set<String> columns = <String>{
      for (final QueryRow row in rows) row.read<String>('name'),
    };
    final _TableShape shape = _TableShape(
      exists: columns.isNotEmpty,
      hasProfileId: columns.contains('profile_id'),
      hasDeletedAt: columns.contains('deleted_at_utc'),
    );
    _shapes[table] = shape;
    return shape;
  }
}

final class _RecoveryFacts {
  const _RecoveryFacts({
    required this.state,
    required this.firstUnappliedServerSeq,
  });

  const _RecoveryFacts.clear()
    : state = SyncRecoveryState.none,
      firstUnappliedServerSeq = null;

  final SyncRecoveryState state;
  final int? firstUnappliedServerSeq;
}

final class _TableShape {
  const _TableShape({
    required this.exists,
    required this.hasProfileId,
    required this.hasDeletedAt,
  });

  final bool exists;
  final bool hasProfileId;
  final bool hasDeletedAt;
}
