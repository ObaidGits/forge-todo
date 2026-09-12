/// Drift-backed [LocalRecordCounter] over the replicated local tables.
library;

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';

/// Sums live replicated rows across [kReplicatedLocalTables] for one profile.
///
/// Read-only by construction: it issues `SELECT count(*)` and owns no write path,
/// so it cannot bypass the writer lock / command bus.
///
/// The per-table shape is discovered at runtime with `pragma_table_info` rather
/// than hard-coded, because the replicated tables are not uniform — some carry a
/// `deleted_at_utc` tombstone column and some do not. Hard-coding either
/// assumption would make the count silently wrong for the other half: a missing
/// column raises and aborts the whole count, while ignoring the column would
/// count tombstones as live records.
final class DriftLocalRecordCounter implements LocalRecordCounter {
  DriftLocalRecordCounter(this._db);

  final ForgeSchemaDatabase _db;

  /// Per-table column facts, resolved once per database instance. The schema
  /// cannot change under a live runtime — a migration produces a new generation
  /// — so caching is safe and keeps a preview from issuing 39 extra pragmas.
  final Map<String, _TableShape> _shapes = <String, _TableShape>{};

  @override
  Future<int> countLiveRecords(ProfileId profileId) async {
    int total = 0;
    for (final String table in kReplicatedLocalTables) {
      final _TableShape shape = await _shapeOf(table);
      if (!shape.exists || !shape.hasProfileId) {
        // A table that is absent or not profile-scoped cannot contribute a
        // profile-scoped count. Skipped rather than guessed at;
        // `local_record_counter_test.dart` asserts every listed table is both
        // present and profile-scoped, so this branch means a real schema drift
        // rather than a condition to paper over at runtime.
        continue;
      }
      total += await _countIn(table, shape, profileId);
    }
    return total;
  }

  Future<int> _countIn(
    String table,
    _TableShape shape,
    ProfileId profileId,
  ) async {
    // The table name comes from the checked-in `kReplicatedLocalTables` const,
    // never from user input, so interpolating it cannot inject. The profile id
    // — the one caller-supplied value — is bound as a variable.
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
