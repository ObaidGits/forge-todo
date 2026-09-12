/// Two-device convergence support: replays one device's outbox onto a second
/// device through the real typed appliers.
///
/// Every other applier test hand-writes the wire payload it feeds the applier.
/// That proves the applier reads what the TEST wrote — not what the PRODUCER
/// writes. The two are separate pieces of code with separate field-name
/// vocabularies, and when they disagree the applier silently falls back to its
/// defaults: the row lands, the page succeeds, no error is logged, and the
/// receiving device holds quietly wrong data.
///
/// This harness closes that gap by taking device A's real `outbox_mutations`
/// rows — the actual bytes push would send — and applying them to device B.
library;

import 'dart:convert';

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

/// One replicated operation read back out of a device's outbox.
final class OutboxWireOperation {
  const OutboxWireOperation({
    required this.operationId,
    required this.entityType,
    required this.entityId,
    required this.opKind,
    required this.payload,
  });

  final String operationId;
  final String entityType;
  final String entityId;
  final String opKind;
  final Map<String, Object?> payload;
}

/// Reads every enqueued operation from [db]'s outbox in enqueue order.
///
/// Ordered by `(created_at_utc, group_id, group_index)` — the same order push
/// sends them, which is what makes parent-before-child hold on the receiver.
Future<List<OutboxWireOperation>> readOutboxWire(
  ForgeSchemaDatabase db,
  String profileId,
) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT operation_id, entity_type, entity_id, op_kind, payload '
        'FROM outbox_mutations WHERE profile_id = ? '
        'ORDER BY created_at_utc, group_id, group_index',
        variables: <Variable<Object>>[Variable<String>(profileId)],
      )
      .get();
  return rows
      .map((QueryRow r) {
        final String? raw = r.data['payload'] as String?;
        return OutboxWireOperation(
          operationId: r.data['operation_id'] as String,
          entityType: r.data['entity_type'] as String,
          entityId: r.data['entity_id'] as String,
          opKind: r.data['op_kind'] as String,
          payload: raw == null || raw.isEmpty
              ? const <String, Object?>{}
              : (jsonDecode(raw) as Map<String, Object?>),
        );
      })
      .toList(growable: false);
}

/// Translates outbox operations into the inbound [RemoteChange] shape a pull
/// page delivers, preserving order and assigning monotonic server sequences.
List<RemoteChange> asRemoteChanges(List<OutboxWireOperation> operations) {
  int seq = 0;
  return operations
      .map((OutboxWireOperation op) {
        seq += 1;
        final bool delete = op.opKind == 'delete';
        return RemoteChange(
          changeId: 'chg-${op.operationId}',
          entityType: op.entityType,
          entityId: op.entityId,
          kind: delete ? SyncOperationKind.delete : SyncOperationKind.insert,
          serverSeq: ServerSeq(seq),
          serverVersion: seq,
          tombstone: delete,
          payload: op.payload,
        );
      })
      .toList(growable: false);
}

/// Reads a whole table as a list of column maps, ordered by `id`, with the
/// columns in [ignore] removed.
///
/// `created_at_utc`/`updated_at_utc` are excluded by default: they are local
/// bookkeeping stamped by the receiving device's own clock (the applier uses
/// the server sequence), so comparing them would fail on every entity while
/// telling us nothing about replicated content.
Future<List<Map<String, Object?>>> tableSnapshot(
  ForgeSchemaDatabase db,
  String table, {
  required String profileId,
  Set<String> ignore = const <String>{'created_at_utc', 'updated_at_utc'},
  String orderBy = 'id',
}) async {
  final List<QueryRow> rows = await db
      .customSelect(
        'SELECT * FROM $table WHERE profile_id = ? ORDER BY $orderBy',
        variables: <Variable<Object>>[Variable<String>(profileId)],
      )
      .get();
  return rows
      .map((QueryRow r) {
        final Map<String, Object?> copy = Map<String, Object?>.of(r.data);
        copy.removeWhere((String k, Object? v) => ignore.contains(k));
        return copy;
      })
      .toList(growable: false);
}

/// The per-table difference between two device snapshots, as a readable report.
///
/// Returns an empty string when the two agree. A non-empty result names the
/// table, the row, and the column that diverged, so a failure says what is
/// wrong rather than dumping two large maps.
String describeDivergence(
  String table,
  List<Map<String, Object?>> a,
  List<Map<String, Object?>> b,
) {
  if (a.length != b.length) {
    return '$table: device A has ${a.length} row(s), device B has '
        '${b.length}. A ids=${_ids(a)} B ids=${_ids(b)}';
  }
  final List<String> problems = <String>[];
  for (int i = 0; i < a.length; i++) {
    final Map<String, Object?> left = a[i];
    final Map<String, Object?> right = b[i];
    for (final String column in left.keys) {
      if (left[column] != right[column]) {
        problems.add(
          '$table[${left['id']}].$column: A=${left[column]} '
          'B=${right[column]}',
        );
      }
    }
  }
  return problems.join('\n');
}

List<Object?> _ids(List<Map<String, Object?>> rows) =>
    rows.map((Map<String, Object?> r) => r['id']).toList(growable: false);
