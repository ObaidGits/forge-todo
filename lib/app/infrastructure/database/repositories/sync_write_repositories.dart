import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

/// Journal / outbox state values shared across the sync write set.
///
/// Mirrors the CHECK constraints on `pending_command_journal.state` and
/// `outbox_mutations.state` (data-model §3).
abstract final class SyncWriteState {
  static const String pending = 'pending';
  static const String inFlight = 'in_flight';
  static const String acknowledged = 'acknowledged';
  static const String terminalConflict = 'terminal_conflict';
}

/// Base for a transaction-scoped sync-write repository.
abstract base class SyncWriteRepository {
  SyncWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;
}

/// A pending-command journal row (data-model §3).
final class JournalEntry {
  const JournalEntry({
    required this.commandId,
    required this.state,
    required this.commitSeq,
    this.syncGroupId,
    this.retainedUntilUtc,
    this.acknowledgedAtUtc,
  });

  final String commandId;
  final String state;
  final int commitSeq;
  final String? syncGroupId;
  final int? retainedUntilUtc;
  final int? acknowledgedAtUtc;
}

/// Writes the immutable pending-command journal and advances its lifecycle.
final class PendingCommandJournalRepository extends SyncWriteRepository {
  PendingCommandJournalRepository(super.db, super.scope);

  /// Inserts the immutable journal entry created atomically with the semantic
  /// write (design.md §5). The canonical payload, base versions, and original
  /// result are never rewritten afterwards.
  Future<void> insert({
    required String profileId,
    required String commandId,
    required String commandType,
    required int schemaVersion,
    required String canonicalPayload,
    required String originalResultCode,
    required int originalPayloadVersion,
    required int commitSeq,
    required int createdAtUtc,
    String? baseVersions,
    String? syncGroupId,
  }) async {
    scope.ensureActive();
    await db
        .into(db.pendingCommandJournal)
        .insert(
          PendingCommandJournalCompanion.insert(
            profileId: profileId,
            commandId: commandId,
            commandType: commandType,
            schemaVersion: schemaVersion,
            canonicalPayload: canonicalPayload,
            originalResultCode: originalResultCode,
            originalPayloadVersion: originalPayloadVersion,
            baseVersions: Value<String?>(baseVersions),
            commitSeq: commitSeq,
            syncGroupId: Value<String?>(syncGroupId),
            state: SyncWriteState.pending,
            createdAtUtc: createdAtUtc,
          ),
        );
  }

  Future<JournalEntry?> findByCommand(
    String profileId,
    String commandId,
  ) async {
    scope.ensureActive();
    final PendingCommandRow? row =
        await (db.select(db.pendingCommandJournal)..where(
              (PendingCommandJournal t) =>
                  t.profileId.equals(profileId) & t.commandId.equals(commandId),
            ))
            .getSingleOrNull();
    return row == null ? null : _map(row);
  }

  Future<JournalEntry?> findByGroup(
    String profileId,
    String syncGroupId,
  ) async {
    scope.ensureActive();
    final PendingCommandRow? row =
        await (db.select(db.pendingCommandJournal)..where(
              (PendingCommandJournal t) =>
                  t.profileId.equals(profileId) &
                  t.syncGroupId.equals(syncGroupId),
            ))
            .getSingleOrNull();
    return row == null ? null : _map(row);
  }

  /// Advances the journal entry for [syncGroupId] to `in_flight` when sending
  /// begins. Retry-safe: only `pending` rows move.
  Future<void> markInFlight(String profileId, String syncGroupId) async {
    scope.ensureActive();
    await (db.update(db.pendingCommandJournal)..where(
          (PendingCommandJournal t) =>
              t.profileId.equals(profileId) &
              t.syncGroupId.equals(syncGroupId) &
              t.state.equals(SyncWriteState.pending),
        ))
        .write(
          const PendingCommandJournalCompanion(
            state: Value<String>(SyncWriteState.inFlight),
          ),
        );
  }

  /// Advances the journal entry for an accepted group to `acknowledged`.
  Future<void> markAcknowledged({
    required String profileId,
    required String syncGroupId,
    required int acknowledgedAtUtc,
    required int retainedUntilUtc,
  }) async {
    scope.ensureActive();
    await (db.update(db.pendingCommandJournal)..where(
          (PendingCommandJournal t) =>
              t.profileId.equals(profileId) & t.syncGroupId.equals(syncGroupId),
        ))
        .write(
          PendingCommandJournalCompanion(
            state: const Value<String>(SyncWriteState.acknowledged),
            acknowledgedAtUtc: Value<int>(acknowledgedAtUtc),
            retainedUntilUtc: Value<int>(retainedUntilUtc),
          ),
        );
  }

  /// Marks a preserved collision as terminal conflict.
  Future<void> markTerminalConflict({
    required String profileId,
    required String syncGroupId,
    required int retainedUntilUtc,
  }) async {
    scope.ensureActive();
    await (db.update(db.pendingCommandJournal)..where(
          (PendingCommandJournal t) =>
              t.profileId.equals(profileId) & t.syncGroupId.equals(syncGroupId),
        ))
        .write(
          PendingCommandJournalCompanion(
            state: const Value<String>(SyncWriteState.terminalConflict),
            retainedUntilUtc: Value<int>(retainedUntilUtc),
          ),
        );
  }

  /// Returns the entry for [syncGroupId] to `pending` when a send completed but
  /// could not be acknowledged, because the server reported a preserved
  /// collision without proving a durable conflict artifact exists.
  ///
  /// Only an `in_flight` row moves, so an already-settled group is untouched and
  /// a duplicate response is a no-op. Returning to `pending` (rather than
  /// `terminal_conflict`) is what keeps the losing value recoverable: the group
  /// is retried and the push stays idempotent by group id.
  Future<int> markPendingAgain(String profileId, String syncGroupId) async {
    scope.ensureActive();
    return (db.update(db.pendingCommandJournal)..where(
          (PendingCommandJournal t) =>
              t.profileId.equals(profileId) &
              t.syncGroupId.equals(syncGroupId) &
              t.state.equals(SyncWriteState.inFlight),
        ))
        .write(
          const PendingCommandJournalCompanion(
            state: Value<String>(SyncWriteState.pending),
          ),
        );
  }

  /// Restart recovery: returns interrupted `in_flight` entries to `pending`
  /// so their idempotent group is retried (data-model §3).
  Future<int> resetInterrupted(String profileId) async {
    scope.ensureActive();
    return (db.update(db.pendingCommandJournal)..where(
          (PendingCommandJournal t) =>
              t.profileId.equals(profileId) &
              t.state.equals(SyncWriteState.inFlight),
        ))
        .write(
          const PendingCommandJournalCompanion(
            state: Value<String>(SyncWriteState.pending),
          ),
        );
  }

  /// Counts interrupted journal rows without mutating them.
  Future<int> inFlightCount(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM pending_command_journal '
          'WHERE profile_id = ? AND state = ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            const Variable<String>(SyncWriteState.inFlight),
          ],
        )
        .get();
    return rows.single.read<int>('n');
  }

  /// Returns journal entries eligible for pruning consideration in [state]
  /// whose retention has elapsed at [nowUtc] (data-model §3).
  Future<List<JournalEntry>> retentionElapsed({
    required String profileId,
    required String state,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final List<PendingCommandRow> rows =
        await (db.select(db.pendingCommandJournal)..where(
              (PendingCommandJournal t) =>
                  t.profileId.equals(profileId) &
                  t.state.equals(state) &
                  t.retainedUntilUtc.isNotNull() &
                  t.retainedUntilUtc.isSmallerOrEqualValue(nowUtc),
            ))
            .get();
    return rows.map(_map).toList(growable: false);
  }

  Future<void> delete(String profileId, String commandId) async {
    scope.ensureActive();
    await (db.delete(db.pendingCommandJournal)..where(
          (PendingCommandJournal t) =>
              t.profileId.equals(profileId) & t.commandId.equals(commandId),
        ))
        .go();
  }

  JournalEntry _map(PendingCommandRow row) => JournalEntry(
    commandId: row.commandId,
    state: row.state,
    commitSeq: row.commitSeq,
    syncGroupId: row.syncGroupId,
    retainedUntilUtc: row.retainedUntilUtc,
    acknowledgedAtUtc: row.acknowledgedAtUtc,
  );
}

/// A ready-to-send outbox operation.
final class OutboxOperation {
  const OutboxOperation({
    required this.operationId,
    required this.groupId,
    required this.entityType,
    required this.entityId,
    required this.opKind,
    required this.state,
  });

  final String operationId;
  final String groupId;
  final String entityType;
  final String entityId;
  final String opKind;
  final String state;
}

/// One unsettled local intent addressing a single entity, with the durable
/// facts needed to classify it against a pulled tombstone and to preserve its
/// values in a durable artifact.
final class OutboxPendingIntent {
  const OutboxPendingIntent({
    required this.groupId,
    required this.operationId,
    required this.entityType,
    required this.entityId,
    required this.opKind,
    required this.payload,
    this.changedFields,
  });

  final String groupId;
  final String operationId;
  final String entityType;
  final String entityId;
  final String opKind;
  final String payload;
  final String? changedFields;
}

/// Bounded queued-epoch and interrupted-send facts for legacy recovery.
final class OutboxRecoveryFacts {
  OutboxRecoveryFacts({
    required Iterable<int> queuedEpochs,
    required this.inFlightCount,
  }) : queuedEpochs = Set<int>.unmodifiable(queuedEpochs);

  final Set<int> queuedEpochs;
  final int inFlightCount;
}

/// Writes and advances the transactional outbox.
final class OutboxRepository extends SyncWriteRepository {
  OutboxRepository(super.db, super.scope);

  /// Enqueues one ordered semantic group atomically. Every operation shares
  /// [groupId], carries its 0-based [OutboxOperationCompanion] index, and starts
  /// `pending` (R-SYNC-002).
  Future<void> enqueueGroup({
    required String profileId,
    required String groupId,
    required List<OutboxInsert> operations,
    required int snapshotEpoch,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    final int count = operations.length;
    for (int index = 0; index < count; index += 1) {
      final OutboxInsert op = operations[index];
      await db
          .into(db.outboxMutations)
          .insert(
            OutboxMutationsCompanion.insert(
              operationId: op.operationId,
              profileId: profileId,
              groupId: groupId,
              groupIndex: index,
              groupCount: count,
              entityType: op.entityType,
              entityId: op.entityId,
              opKind: op.opKind,
              changedFields: Value<String?>(op.changedFields),
              baseRowVersion: Value<int?>(op.baseRowVersion),
              baseFieldVersions: Value<String?>(op.baseFieldVersions),
              snapshotEpoch: snapshotEpoch,
              payload: op.payload,
              nextAttemptUtc: nowUtc,
              state: SyncWriteState.pending,
              createdAtUtc: nowUtc,
              updatedAtUtc: nowUtc,
            ),
          );
    }
  }

  Future<List<OutboxOperation>> groupOperations(
    String profileId,
    String groupId,
  ) async {
    scope.ensureActive();
    final List<OutboxMutationRow> rows =
        await (db.select(db.outboxMutations)
              ..where(
                (OutboxMutations t) =>
                    t.profileId.equals(profileId) & t.groupId.equals(groupId),
              )
              ..orderBy(<OrderClauseGenerator<OutboxMutations>>[
                (OutboxMutations t) => OrderingTerm.asc(t.groupIndex),
              ]))
            .get();
    return rows.map(_map).toList(growable: false);
  }

  /// Reads the full ordered operations of [groupId] with the payload/base
  /// metadata needed to rebuild a wire semantic group for push. Ordered by the
  /// 0-based group index so the reconstructed group preserves the enqueue order
  /// (parent-before-child).
  Future<List<OutboxPushOperation>> groupPushOperations(
    String profileId,
    String groupId,
  ) async {
    scope.ensureActive();
    final List<OutboxMutationRow> rows =
        await (db.select(db.outboxMutations)
              ..where(
                (OutboxMutations t) =>
                    t.profileId.equals(profileId) & t.groupId.equals(groupId),
              )
              ..orderBy(<OrderClauseGenerator<OutboxMutations>>[
                (OutboxMutations t) => OrderingTerm.asc(t.groupIndex),
              ]))
            .get();
    return rows
        .map(
          (OutboxMutationRow row) => OutboxPushOperation(
            operationId: row.operationId,
            groupIndex: row.groupIndex,
            entityType: row.entityType,
            entityId: row.entityId,
            opKind: row.opKind,
            payload: row.payload,
            changedFields: row.changedFields,
            baseRowVersion: row.baseRowVersion,
            baseFieldVersions: row.baseFieldVersions,
            snapshotEpoch: row.snapshotEpoch,
            createdAtUtc: row.createdAtUtc,
          ),
        )
        .toList(growable: false);
  }

  /// Advances all operations in [groupId] to [state].
  Future<int> advanceGroup({
    required String profileId,
    required String groupId,
    required String state,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    return (db.update(db.outboxMutations)..where(
          (OutboxMutations t) =>
              t.profileId.equals(profileId) & t.groupId.equals(groupId),
        ))
        .write(
          OutboxMutationsCompanion(
            state: Value<String>(state),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  /// Returns the `in_flight` operations of [groupId] to `pending` with a fresh
  /// attempt time, without touching an already-settled group.
  ///
  /// Used when a response arrived but may not be acknowledged — a preserved
  /// collision whose durable conflict artifact the server did not name. The
  /// group is retried instead of being marked terminal, so no losing value is
  /// discarded on an unproven acknowledgement.
  Future<int> returnGroupToPending({
    required String profileId,
    required String groupId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    return (db.update(db.outboxMutations)..where(
          (OutboxMutations t) =>
              t.profileId.equals(profileId) &
              t.groupId.equals(groupId) &
              t.state.equals(SyncWriteState.inFlight),
        ))
        .write(
          OutboxMutationsCompanion(
            state: const Value<String>(SyncWriteState.pending),
            nextAttemptUtc: Value<int>(nowUtc),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  /// Reads every unsettled (`pending`/`in_flight`) local intent addressing
  /// `(entityType, entityId)`, in deterministic queue order.
  ///
  /// A pulled tombstone consults this so a delete can dominate the visible state
  /// while the concurrent local update is preserved rather than replayed as an
  /// implicit resurrection (R-SYNC-004, data-model §6 rule 8).
  Future<List<OutboxPendingIntent>> pendingIntentsForEntity({
    required String profileId,
    required String entityType,
    required String entityId,
  }) async {
    scope.ensureActive();
    final List<OutboxMutationRow> rows =
        await (db.select(db.outboxMutations)
              ..where(
                (OutboxMutations t) =>
                    t.profileId.equals(profileId) &
                    t.entityType.equals(entityType) &
                    t.entityId.equals(entityId) &
                    t.state.isIn(<String>[
                      SyncWriteState.pending,
                      SyncWriteState.inFlight,
                    ]),
              )
              ..orderBy(<OrderClauseGenerator<OutboxMutations>>[
                (OutboxMutations t) => OrderingTerm.asc(t.createdAtUtc),
                (OutboxMutations t) => OrderingTerm.asc(t.groupId),
                (OutboxMutations t) => OrderingTerm.asc(t.groupIndex),
              ]))
            .get();
    return rows
        .map(
          (OutboxMutationRow row) => OutboxPendingIntent(
            groupId: row.groupId,
            operationId: row.operationId,
            entityType: row.entityType,
            entityId: row.entityId,
            opKind: row.opKind,
            payload: row.payload,
            changedFields: row.changedFields,
          ),
        )
        .toList(growable: false);
  }

  /// Restart recovery: returns interrupted `in_flight` operations to `pending`
  /// with a fresh attempt time so the idempotent group is retried.
  Future<int> resetInterrupted(String profileId, int nowUtc) async {
    scope.ensureActive();
    return (db.update(db.outboxMutations)..where(
          (OutboxMutations t) =>
              t.profileId.equals(profileId) &
              t.state.equals(SyncWriteState.inFlight),
        ))
        .write(
          OutboxMutationsCompanion(
            state: const Value<String>(SyncWriteState.pending),
            nextAttemptUtc: Value<int>(nowUtc),
            updatedAtUtc: Value<int>(nowUtc),
          ),
        );
  }

  /// Reads only queue states that can still be pushed or were interrupted.
  Future<OutboxRecoveryFacts> recoveryFacts(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT snapshot_epoch, state, COUNT(*) AS n '
          'FROM outbox_mutations WHERE profile_id = ? '
          'AND state IN (?, ?) GROUP BY snapshot_epoch, state',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            const Variable<String>(SyncWriteState.pending),
            const Variable<String>(SyncWriteState.inFlight),
          ],
        )
        .get();
    final Set<int> epochs = <int>{};
    int inFlight = 0;
    for (final QueryRow row in rows) {
      epochs.add(row.read<int>('snapshot_epoch'));
      if (row.read<String>('state') == SyncWriteState.inFlight) {
        inFlight += row.read<int>('n');
      }
    }
    return OutboxRecoveryFacts(queuedEpochs: epochs, inFlightCount: inFlight);
  }

  /// True when every operation in [groupId] has reached [state].
  Future<bool> groupAllInState({
    required String profileId,
    required String groupId,
    required String state,
  }) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COUNT(*) AS total, '
          'SUM(CASE WHEN state = ? THEN 1 ELSE 0 END) AS matched '
          'FROM outbox_mutations WHERE profile_id = ? AND group_id = ?',
          variables: <Variable<Object>>[
            Variable<String>(state),
            Variable<String>(profileId),
            Variable<String>(groupId),
          ],
        )
        .get();
    final int total = rows.single.data['total'] as int;
    final int matched = (rows.single.data['matched'] as int?) ?? 0;
    return total > 0 && total == matched;
  }

  /// Removes every operation for [groupId]; used by journaled pruning once the
  /// group is durably accepted and retention has elapsed.
  Future<int> deleteGroup(String profileId, String groupId) async {
    scope.ensureActive();
    return (db.delete(db.outboxMutations)..where(
          (OutboxMutations t) =>
              t.profileId.equals(profileId) & t.groupId.equals(groupId),
        ))
        .go();
  }

  /// Returns at most [limit] distinct pending group ids ready to send, oldest
  /// first. The SQL limit is mandatory in production behavior: callers never
  /// materialize an unbounded durable queue merely to enforce a later run cap.
  Future<List<String>> readyGroups(
    String profileId,
    int nowUtc, {
    int limit = 100,
  }) async {
    scope.ensureActive();
    if (limit <= 0) {
      throw ArgumentError.value(limit, 'limit', 'Must be positive.');
    }
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT group_id, MIN(next_attempt_utc) AS na FROM outbox_mutations '
          'WHERE profile_id = ? AND state = ? AND next_attempt_utc <= ? '
          'GROUP BY group_id ORDER BY na, group_id LIMIT ?',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            const Variable<String>(SyncWriteState.pending),
            Variable<int>(nowUtc),
            Variable<int>(limit),
          ],
        )
        .get();
    return rows
        .map((QueryRow r) => r.data['group_id'] as String)
        .toList(growable: false);
  }

  OutboxOperation _map(OutboxMutationRow row) => OutboxOperation(
    operationId: row.operationId,
    groupId: row.groupId,
    entityType: row.entityType,
    entityId: row.entityId,
    opKind: row.opKind,
    state: row.state,
  );
}

/// Persists and reads durable, pullable conflict artifacts (task 9.3;
/// R-SYNC-004, R-NOTE-007, data-model.md §6).
///
/// An artifact is uniquely keyed by `(profile_id, remote_artifact_id)`, so
/// re-pulling or re-recording the same artifact never duplicates it — writes
/// are idempotent. A losing value can always be recovered from a stored
/// artifact until it is resolved plus its retention window expires; retention
/// never removes an unresolved artifact.
final class SyncConflictRepository extends SyncWriteRepository {
  SyncConflictRepository(super.db, super.scope);

  Future<int> openCount(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          "SELECT COUNT(*) AS n FROM sync_conflicts "
          "WHERE profile_id = ? AND status = 'open'",
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows.single.data['n'] as int;
  }

  /// Durably records [artifact] for [profileId]. Idempotent: a second insert of
  /// the same `(profile_id, remote_artifact_id)` is ignored, so a duplicate
  /// pull or replay cannot create a second row. [id] is the local primary key
  /// used only for the first insert.
  Future<void> upsertArtifact({
    required String profileId,
    required String id,
    required ConflictArtifact artifact,
  }) async {
    scope.ensureActive();
    await db
        .into(db.syncConflicts)
        .insert(
          SyncConflictsCompanion.insert(
            id: id,
            profileId: profileId,
            remoteArtifactId: artifact.remoteArtifactId,
            entityType: artifact.entityType,
            entityId: artifact.entityId,
            fields: jsonEncode(artifact.fields),
            baseSnapshot: Value<String?>(
              _encodeSnapshot(artifact.baseSnapshot),
            ),
            localSnapshot: Value<String?>(
              _encodeSnapshot(artifact.localSnapshot),
            ),
            remoteSnapshot: Value<String?>(
              _encodeSnapshot(artifact.remoteSnapshot),
            ),
            policy: artifact.policy.wire,
            status: artifact.status.wire,
            resolution: Value<String?>(artifact.resolution),
            retainedUntilUtc: Value<int?>(artifact.retainedUntilUtc),
            createdAtUtc: artifact.createdAtUtc,
            resolvedAtUtc: Value<int?>(artifact.resolvedAtUtc),
          ),
          onConflict: DoNothing(
            target: <Column<Object>>[
              db.syncConflicts.profileId,
              db.syncConflicts.remoteArtifactId,
            ],
          ),
        );
  }

  /// Reads one artifact by its durable id, or null when absent.
  Future<ConflictArtifact?> findByArtifactId(
    String profileId,
    String remoteArtifactId,
  ) async {
    scope.ensureActive();
    final SyncConflictRow? row =
        await (db.select(db.syncConflicts)..where(
              (SyncConflicts t) =>
                  t.profileId.equals(profileId) &
                  t.remoteArtifactId.equals(remoteArtifactId),
            ))
            .getSingleOrNull();
    return row == null ? null : _mapArtifact(row);
  }

  /// Lists every open (unresolved) artifact for [profileId], oldest first, so
  /// the UI can surface recoverable losing values.
  Future<List<ConflictArtifact>> listOpen(String profileId) async {
    scope.ensureActive();
    final List<SyncConflictRow> rows =
        await (db.select(db.syncConflicts)
              ..where(
                (SyncConflicts t) =>
                    t.profileId.equals(profileId) & t.status.equals('open'),
              )
              ..orderBy(<OrderClauseGenerator<SyncConflicts>>[
                (SyncConflicts t) => OrderingTerm.asc(t.createdAtUtc),
                (SyncConflicts t) => OrderingTerm.asc(t.remoteArtifactId),
              ]))
            .get();
    return rows.map(_mapArtifact).toList(growable: false);
  }

  /// Resolves an artifact idempotently: only an `open` row transitions, so
  /// applying the same resolution twice has no additional effect. Returns the
  /// number of rows changed (0 on a replay).
  Future<int> resolve({
    required String profileId,
    required String remoteArtifactId,
    required String resolution,
    required int resolvedAtUtc,
  }) async {
    scope.ensureActive();
    return (db.update(db.syncConflicts)..where(
          (SyncConflicts t) =>
              t.profileId.equals(profileId) &
              t.remoteArtifactId.equals(remoteArtifactId) &
              t.status.equals('open'),
        ))
        .write(
          SyncConflictsCompanion(
            status: const Value<String>('resolved'),
            resolution: Value<String?>(resolution),
            resolvedAtUtc: Value<int?>(resolvedAtUtc),
          ),
        );
  }

  static String? _encodeSnapshot(Map<String, Object?>? snapshot) =>
      snapshot == null ? null : jsonEncode(snapshot);

  static Map<String, Object?>? _decodeSnapshot(String? encoded) {
    if (encoded == null) {
      return null;
    }
    return (jsonDecode(encoded) as Map<String, Object?>);
  }

  ConflictArtifact _mapArtifact(SyncConflictRow row) => ConflictArtifact(
    remoteArtifactId: row.remoteArtifactId,
    entityType: row.entityType,
    entityId: row.entityId,
    policy: ConflictPolicyKind.fromWire(row.policy),
    fields: (jsonDecode(row.fields) as List<Object?>).cast<String>(),
    createdAtUtc: row.createdAtUtc,
    baseSnapshot: _decodeSnapshot(row.baseSnapshot),
    localSnapshot: _decodeSnapshot(row.localSnapshot),
    remoteSnapshot: _decodeSnapshot(row.remoteSnapshot),
    status: ConflictStatus.fromWire(row.status),
    resolution: row.resolution,
    retainedUntilUtc: row.retainedUntilUtc,
    resolvedAtUtc: row.resolvedAtUtc,
  );
}

/// A full outbox operation ready to be reconstructed into a wire semantic
/// group for push (carries the serialized payload and base version metadata).
final class OutboxPushOperation {
  const OutboxPushOperation({
    required this.operationId,
    required this.groupIndex,
    required this.entityType,
    required this.entityId,
    required this.opKind,
    required this.payload,
    required this.snapshotEpoch,
    this.changedFields,
    this.baseRowVersion,
    this.baseFieldVersions,
    this.createdAtUtc,
  });

  final String operationId;
  final int groupIndex;
  final String entityType;
  final String entityId;
  final String opKind;
  final String payload;
  final int snapshotEpoch;
  final String? changedFields;
  final int? baseRowVersion;
  final String? baseFieldVersions;

  /// When this operation was enqueued, which IS when the user made the edit: the
  /// outbox row commits in the same transaction as the domain write it describes.
  /// Sent to the server so a same-field conflict resolves by later edit rather
  /// than later arrival (ADR-0010).
  final int? createdAtUtc;
}

/// Insert descriptor for one outbox operation.
final class OutboxInsert {
  const OutboxInsert({
    required this.operationId,
    required this.entityType,
    required this.entityId,
    required this.opKind,
    required this.payload,
    this.changedFields,
    this.baseRowVersion,
    this.baseFieldVersions,
  });

  final String operationId;
  final String entityType;
  final String entityId;
  final String opKind;
  final String payload;
  final String? changedFields;
  final int? baseRowVersion;
  final String? baseFieldVersions;
}

/// Raw local-only recovery metadata carried by existing cursor columns.
final class SyncCursorRecoveryMetadata {
  const SyncCursorRecoveryMetadata({
    required this.proofFingerprint,
    required this.encodedRecord,
  });

  final String? proofFingerprint;
  final String? encodedRecord;
}

/// Reads and advances the per-backend ordered pull cursor (`sync_cursors`,
/// data-model.md §6, R-SYNC-003).
///
/// The cursor is the single durable record of "how far pull has progressed"
/// for a `(profile_id, backend)`. It advances only inside the one pull
/// transaction that also applies the page's effects, records applied
/// operations, and writes durable conflicts/dirty markers — so a failure at any
/// point rolls the cursor back with everything else (Property 4).
final class SyncCursorRepository extends SyncWriteRepository {
  SyncCursorRepository(super.db, super.scope);

  int get currentSchemaVersion => db.schemaVersion;

  /// Reads the stored cursor for `(profileId, backend)`, or `null` when pull
  /// has never advanced for that backend. A `null` result is equivalent to
  /// [SyncCursor.initial] for decision purposes.
  Future<SyncCursor?> read(String profileId, String backend) async {
    scope.ensureActive();
    final SyncCursorRow? row =
        await (db.select(db.syncCursors)..where(
              (SyncCursors t) =>
                  t.profileId.equals(profileId) & t.backend.equals(backend),
            ))
            .getSingleOrNull();
    if (row == null) {
      return null;
    }
    return SyncCursor(
      epoch: SnapshotEpoch(row.epoch),
      serverSeq: ServerSeq(row.serverSeq ?? 0),
      opaqueToken: row.cursor,
    );
  }

  /// Reads the local-only legacy recovery payload, when present.
  Future<SyncCursorRecoveryMetadata?> readRecoveryMetadata({
    required String profileId,
    required String backend,
  }) async {
    scope.ensureActive();
    final SyncCursorRow? row =
        await (db.select(db.syncCursors)..where(
              (SyncCursors t) =>
                  t.profileId.equals(profileId) & t.backend.equals(backend),
            ))
            .getSingleOrNull();
    if (row == null ||
        (row.bootstrapGeneration == null && row.bootstrapState == null)) {
      return null;
    }
    return SyncCursorRecoveryMetadata(
      proofFingerprint: row.bootstrapGeneration,
      encodedRecord: row.bootstrapState,
    );
  }

  /// Persists cursor position and recovery evidence in one transaction.
  Future<void> saveRecoveryMetadata({
    required String profileId,
    required String backend,
    required SyncCursor cursor,
    required String proofFingerprint,
    required String encodedRecord,
    required int updatedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT INTO sync_cursors '
      '(profile_id, backend, epoch, cursor, server_seq, '
      'bootstrap_generation, bootstrap_state, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(profile_id, backend) DO UPDATE SET '
      'epoch = excluded.epoch, cursor = excluded.cursor, '
      'server_seq = excluded.server_seq, '
      'bootstrap_generation = excluded.bootstrap_generation, '
      'bootstrap_state = excluded.bootstrap_state, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        profileId,
        backend,
        cursor.epoch.value,
        cursor.opaqueToken,
        cursor.serverSeq.value,
        proofFingerprint,
        encodedRecord,
        updatedAtUtc,
      ],
    );
  }

  /// Clears only recovery metadata after convergence; cursor progress remains.
  Future<void> clearRecoveryMetadata({
    required String profileId,
    required String backend,
    required int updatedAtUtc,
  }) async {
    scope.ensureActive();
    await (db.update(db.syncCursors)..where(
          (SyncCursors t) =>
              t.profileId.equals(profileId) & t.backend.equals(backend),
        ))
        .write(
          SyncCursorsCompanion(
            bootstrapGeneration: const Value<String?>(null),
            bootstrapState: const Value<String?>(null),
            updatedAtUtc: Value<int>(updatedAtUtc),
          ),
        );
  }

  /// Forgets the cursor for `(profileId, backend)`, returning pull to
  /// [SyncCursor.initial].
  ///
  /// Used when the device stops being linked to an account. The cursor is a
  /// position in *that account's* change feed and means nothing in another's, so
  /// carrying it across a sign-out would ask the next account's feed to resume
  /// from a sequence it never issued.
  Future<void> clear({
    required String profileId,
    required String backend,
  }) async {
    scope.ensureActive();
    await (db.delete(db.syncCursors)..where(
          (SyncCursors t) =>
              t.profileId.equals(profileId) & t.backend.equals(backend),
        ))
        .go();
  }

  /// Persists [cursor] for `(profileId, backend)`. Upsert on the primary key so
  /// advancing an existing cursor updates it in place; the first advance
  /// inserts it. Called only from within the pull transaction.
  Future<void> save({
    required String profileId,
    required String backend,
    required SyncCursor cursor,
    required int updatedAtUtc,
    String? deviceId,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT INTO sync_cursors '
      '(profile_id, backend, device_id, epoch, cursor, server_seq, '
      'updated_at_utc) VALUES (?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(profile_id, backend) DO UPDATE SET '
      'device_id = excluded.device_id, epoch = excluded.epoch, '
      'cursor = excluded.cursor, server_seq = excluded.server_seq, '
      'updated_at_utc = excluded.updated_at_utc',
      <Object?>[
        profileId,
        backend,
        deviceId,
        cursor.epoch.value,
        cursor.opaqueToken,
        cursor.serverSeq.value,
        updatedAtUtc,
      ],
    );
  }
}

/// Bounded inbound dedupe fact used by legacy recovery.
final class AppliedOperationFact {
  const AppliedOperationFact({required this.operationId, required this.epoch});

  final String operationId;
  final int epoch;
}

/// Records durable, idempotent applied-operation markers (`applied_operations`,
/// data-model.md §6, R-SYNC-003).
///
/// Each inbound change records `(profile_id, backend, operation_id)` exactly
/// once. Re-recording the same operation is ignored, so re-pulling or replaying
/// a page never creates a duplicate marker — the record backs idempotent pull
/// apply together with idempotent feature appliers.
final class AppliedOperationRepository extends SyncWriteRepository {
  AppliedOperationRepository(super.db, super.scope);

  /// True when the operation has already been recorded as applied.
  Future<bool> isApplied({
    required String profileId,
    required String backend,
    required String operationId,
  }) async {
    scope.ensureActive();
    final AppliedOperationRow? row =
        await (db.select(db.appliedOperations)..where(
              (AppliedOperations t) =>
                  t.profileId.equals(profileId) &
                  t.backend.equals(backend) &
                  t.operationId.equals(operationId),
            ))
            .getSingleOrNull();
    return row != null;
  }

  /// Forgets every applied-operation marker for `(profileId, backend)`.
  ///
  /// The markers are the inbound dedupe set, and they are **not** scoped to an
  /// account. Carrying them across a relink means an operation id that happens to
  /// appear in the next account's change feed is skipped as "already applied",
  /// dropping a real change. Clearing them is safe in the other direction: the
  /// typed appliers are idempotent, so at worst a change is applied twice to the
  /// same result.
  Future<int> clearForBackend({
    required String profileId,
    required String backend,
  }) async {
    scope.ensureActive();
    return (db.delete(db.appliedOperations)..where(
          (AppliedOperations t) =>
              t.profileId.equals(profileId) & t.backend.equals(backend),
        ))
        .go();
  }

  /// Lists at most [limit] markers for one backend in deterministic order.
  Future<List<AppliedOperationFact>> listForBackend({
    required String profileId,
    required String backend,
    required int limit,
  }) async {
    scope.ensureActive();
    if (limit <= 0) {
      throw ArgumentError.value(limit, 'limit', 'Must be positive.');
    }
    final List<AppliedOperationRow> rows =
        await (db.select(db.appliedOperations)
              ..where(
                (AppliedOperations t) =>
                    t.profileId.equals(profileId) & t.backend.equals(backend),
              )
              ..orderBy(<OrderClauseGenerator<AppliedOperations>>[
                (AppliedOperations t) => OrderingTerm.asc(t.appliedAtUtc),
                (AppliedOperations t) => OrderingTerm.asc(t.operationId),
              ])
              ..limit(limit))
            .get();
    return rows
        .map(
          (AppliedOperationRow row) => AppliedOperationFact(
            operationId: row.operationId,
            epoch: row.epoch,
          ),
        )
        .toList(growable: false);
  }

  /// Deletes only markers proved obsolete or beyond a safe rewind checkpoint.
  Future<int> deleteOperations({
    required String profileId,
    required String backend,
    required Iterable<String> operationIds,
  }) async {
    scope.ensureActive();
    final List<String> ids = operationIds.toSet().toList(growable: false);
    int deleted = 0;
    const int chunkSize = 500;
    for (int start = 0; start < ids.length; start += chunkSize) {
      final int end = start + chunkSize < ids.length
          ? start + chunkSize
          : ids.length;
      final List<String> chunk = ids.sublist(start, end);
      deleted +=
          await (db.delete(db.appliedOperations)..where(
                (AppliedOperations t) =>
                    t.profileId.equals(profileId) &
                    t.backend.equals(backend) &
                    t.operationId.isIn(chunk),
              ))
              .go();
    }
    return deleted;
  }

  /// Records [operationId] as applied. Idempotent: a second record of the same
  /// `(profile_id, backend, operation_id)` is ignored.
  Future<void> record({
    required String profileId,
    required String backend,
    required String operationId,
    required String changeId,
    required String checksum,
    required int appliedAtUtc,
    required int epoch,
  }) async {
    scope.ensureActive();
    await db
        .into(db.appliedOperations)
        .insert(
          AppliedOperationsCompanion.insert(
            profileId: profileId,
            backend: backend,
            operationId: operationId,
            changeId: changeId,
            checksum: checksum,
            appliedAtUtc: appliedAtUtc,
            epoch: epoch,
          ),
          onConflict: DoNothing(
            target: <Column<Object>>[
              db.appliedOperations.profileId,
              db.appliedOperations.backend,
              db.appliedOperations.operationId,
            ],
          ),
        );
  }

  Future<int> count(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COUNT(*) AS n FROM applied_operations WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows.single.data['n'] as int;
  }
}
