import 'dart:convert';

import 'package:forge/app/infrastructure/database/repositories/cross_cutting_repositories.dart';
import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/domain/conflict/conflict_artifact.dart';
import 'package:forge/features/sync/domain/conflict/entity_conflict_policy.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_restore_intent.dart';
import 'package:forge/features/sync/infrastructure/local_store_error.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// A projection-dirty marker a pull page must record for [PullApplyCoordinator].
final class DirtyProjectionMarker {
  const DirtyProjectionMarker({
    required this.projection,
    required this.projectionKey,
  });

  final String projection;
  final String projectionKey;
}

/// The full unit of work one pull page applies: the translated, cursor-decided
/// page, the durable conflict artifacts it delivers, and the projection-dirty
/// markers its effects invalidate. Every element commits together with the
/// cursor advance, or none do (Properties 5 and 9).
final class PullApplyRequest {
  const PullApplyRequest({
    required this.page,
    this.backend = 'supabase',
    this.conflicts = const <ConflictArtifact>[],
    this.dirtyProjections = const <DirtyProjectionMarker>[],
  });

  final TranslatedPullPage page;
  final String backend;
  final List<ConflictArtifact> conflicts;
  final List<DirtyProjectionMarker> dirtyProjections;
}

/// The outcome of attempting to apply one pull page.
enum PullApplyOutcome {
  /// The page was contiguous and applied; the cursor advanced.
  applied,

  /// The page was already applied (a duplicate); nothing changed.
  duplicate,

  /// At least one eligible member could not apply. The full page rolled back
  /// and may be retried after its parent/data/local constraint is repaired.
  retryableGap,

  /// A gap, expired cursor, epoch mismatch, or unsupported required shape: apply
  /// was refused and verified bootstrap is required. Nothing changed.
  bootstrapRequired,
}

/// Evidence-backed recovery states authorized by current pull failure facts.
///
/// Task 1 reproduced rollback failures, but did not reproduce the screenshot's
/// exact entity, invariant, producer, or snapshot-epoch cause. Targeted repair
/// and group rejection therefore are intentionally absent.
enum PullFailureRecoveryState {
  retry('retry'),
  verifiedBootstrap('verified_bootstrap');

  const PullFailureRecoveryState(this.wireName);

  final String wireName;
}

/// Immutable, serializable, payload-free evidence for one failed pull page.
///
/// Construction accepts the raw change ID only long enough to hash it. Exported
/// fields and [toString] contain a fixed safe shape: no raw ID, payload, token,
/// URL, path, SQL, bound value, exception text, or other metadata.
final class PullFailureEvidence {
  factory PullFailureEvidence({
    required String backend,
    required int epoch,
    required int firstFailedServerSequence,
    required String? entityType,
    required String? changeId,
    required String errorClass,
    required int attemptCount,
    required PullFailureRecoveryState recoveryState,
  }) {
    if (attemptCount < 1) {
      throw ArgumentError.value(
        attemptCount,
        'attemptCount',
        'Must be positive.',
      );
    }
    return PullFailureEvidence._(
      backend: _safeBackend(backend),
      epoch: epoch,
      firstFailedServerSequence: firstFailedServerSequence,
      entityType: _safeEntityType(entityType),
      changeIdFingerprint: changeId == null
          ? 'unavailable'
          : fingerprintChangeId(changeId),
      errorClass: _safeErrorClass(errorClass),
      attemptCount: attemptCount > _maxAttemptCount
          ? _maxAttemptCount
          : attemptCount,
      recoveryState: recoveryState,
    );
  }

  const PullFailureEvidence._({
    required this.backend,
    required this.epoch,
    required this.firstFailedServerSequence,
    required this.entityType,
    required this.changeIdFingerprint,
    required this.errorClass,
    required this.attemptCount,
    required this.recoveryState,
  });

  static const int _maxAttemptCount = 0x7fffffff;
  static final RegExp _safeEntityPattern = RegExp(r'^[a-z][a-z0-9_]{0,63}$');
  static final RegExp _safeErrorPattern = RegExp(r'^[a-z][a-z0-9._-]{0,127}$');

  final String backend;
  final int epoch;
  final int firstFailedServerSequence;
  final String entityType;
  final String changeIdFingerprint;
  final String errorClass;
  final int attemptCount;
  final PullFailureRecoveryState recoveryState;

  /// Stable FNV-1a fingerprint over the change ID alone.
  ///
  /// No payload, entity value, epoch, token, or exception text participates.
  static String fingerprintChangeId(String changeId) =>
      'fnv1a64:${_fnv1a(changeId)}';

  PullFailureEvidence _withAttemptCount(int nextAttemptCount) =>
      PullFailureEvidence._(
        backend: backend,
        epoch: epoch,
        firstFailedServerSequence: firstFailedServerSequence,
        entityType: entityType,
        changeIdFingerprint: changeIdFingerprint,
        errorClass: errorClass,
        attemptCount: nextAttemptCount,
        recoveryState: recoveryState,
      );

  Map<String, Object> toJson() =>
      Map<String, Object>.unmodifiable(<String, Object>{
        'backend': backend,
        'epoch': epoch,
        'firstFailedServerSequence': firstFailedServerSequence,
        'entityType': entityType,
        'changeIdFingerprint': changeIdFingerprint,
        'errorClass': errorClass,
        'attemptCount': attemptCount,
        'recoveryState': recoveryState.wireName,
      });

  @override
  String toString() => jsonEncode(toJson());

  static String _safeBackend(String value) {
    switch (value.trim().toLowerCase()) {
      case 'supabase':
        return 'supabase';
      case 'local':
        return 'local';
      case 'fake':
        return 'fake';
      default:
        return 'compatible';
    }
  }

  static String _safeEntityType(String? value) {
    final String normalized = value?.trim().toLowerCase() ?? '';
    return _safeEntityPattern.hasMatch(normalized) ? normalized : 'unknown';
  }

  static String _safeErrorClass(String value) {
    final String normalized = value.trim().toLowerCase();
    return _safeErrorPattern.hasMatch(normalized)
        ? normalized
        : 'sync.pull.unclassified';
  }
}

/// The result of [PullApplyCoordinator.applyPage].
final class PullApplyResult {
  const PullApplyResult({
    required this.outcome,
    required this.appliedChangeCount,
    required this.cursor,
    this.deferredChangeCount = 0,
    this.failureEvidence,
  });

  final PullApplyOutcome outcome;
  final int appliedChangeCount;

  /// Eligible page changes left uncommitted because the page rolled back.
  ///
  /// This is the whole page count, not a committed partial suffix/prefix. The
  /// current wire has no semantic-group identity from which a safe partial
  /// boundary could be proved.
  final int deferredChangeCount;

  /// Exact cursor after this attempt: page-end only for [PullApplyOutcome.applied],
  /// otherwise the exact pre-page cursor including its opaque token.
  final SyncCursor cursor;

  /// Redacted evidence for retry/bootstrap outcomes; null for valid/duplicate
  /// pages so a healthy run cannot carry stale failure status.
  final PullFailureEvidence? failureEvidence;
}

/// The named phase boundaries of a pull-apply transaction, used only to inject
/// faults in tests. Production code never passes a fault hook.
enum PullApplyPhase {
  /// Before the transaction is opened.
  beforeTransaction,

  /// After every feature applier has run, before applied-operation records.
  afterAppliers,

  /// After applied-operation records, before durable conflicts.
  afterAppliedOperations,

  /// After durable conflicts, before projection-dirty markers.
  afterConflicts,

  /// After projection-dirty markers, before the cursor advance.
  afterDirtyMarkers,

  /// After the cursor advance, before the transaction commits.
  afterCursorAdvance,

  /// After the transaction has committed. A fault here exposes the complete new
  /// state; replay must be a duplicate no-op.
  afterTransactionCommit,
}

/// A test-only hook invoked at each [PullApplyPhase]; throwing simulates a crash
/// at that phase.
typedef PullApplyFault = Future<void> Function(PullApplyPhase phase);

/// Internal control flow that forces transaction rollback before a typed result
/// is returned to the engine.
final class _PullPageAbort implements Exception {
  const _PullPageAbort({
    required this.outcome,
    required this.uncommittedCount,
    required this.errorClass,
    this.failedChange,
  });

  final PullApplyOutcome outcome;
  final int uncommittedCount;
  final String errorClass;
  final RemoteChange? failedChange;
}

/// Applies one ordered, translated pull page atomically (data-model.md §6
/// "Pull", design.md "Contiguous Cursor Safety", R-SYNC-003/R-SYNC-004/
/// NFR-REL-002).
///
/// Within one local transaction (`WriteOrigin.remoteApply`) the coordinator:
///
/// 1. routes each change to its owning typed applier, retrying strict children
///    only after later parent rows have applied;
/// 2. rejects the entire page if any member remains deferred or an applier or
///    local write fails;
/// 3. records every applied-operation marker;
/// 4. writes every delivered durable conflict artifact;
/// 5. writes every projection-dirty marker; and
/// 6. advances the cursor to the fully applied page end.
///
/// The wire exposes no semantic-group identity, so no partial prefix can be
/// proved safe. All six classes commit together, or all roll back. Duplicate
/// pages are no-ops and every non-committed result retains the exact prior
/// cursor.
final class PullApplyCoordinator {
  PullApplyCoordinator({
    required this.unitOfWork,
    required this.appliers,
    required this.clock,
    this.fault,
  });

  static const String _missingParentError = 'sync.pull.missing_parent';

  /// The wire field naming a row rather than a value it changed.
  static const String _identityField = 'id';

  /// The field an unreadable stored intent is preserved under.
  static const String _unreadableIntentField = 'pending_intent';

  /// Retention for a locally created preserved-collision artifact. Matches the
  /// acknowledgement service's window so both settle-paths retain equally.
  static const int _conflictRetentionMicros = 180 * 24 * 60 * 60 * 1000 * 1000;
  static const String _unsupportedShapeError =
      'sync.pull.unsupported_required_shape';
  static const String _applierFailureError = 'sync.pull.applier_failure';
  static const int _maxFailureAttemptCount = 0x7fffffff;

  final UnitOfWork unitOfWork;
  final RemoteApplierRegistry appliers;
  final Clock clock;

  /// Test-only fault hook. Null in production.
  final PullApplyFault? fault;

  String? _lastFailedPageKey;
  int _lastFailureAttemptCount = 0;

  Future<void> _fireFault(PullApplyPhase phase) async {
    final PullApplyFault? hook = fault;
    if (hook != null) {
      await hook(phase);
    }
  }

  PullApplyResult _blockedResult({
    required TranslatedPullPage page,
    required PullApplyOutcome outcome,
    required int uncommittedCount,
  }) => PullApplyResult(
    outcome: outcome,
    appliedChangeCount: 0,
    cursor: page.cursorBeforePage,
    deferredChangeCount: uncommittedCount,
  );

  PullApplyResult _failureResult({
    required TranslatedPullPage page,
    required String backend,
    required PullApplyOutcome outcome,
    required int uncommittedCount,
    required String errorClass,
    RemoteChange? failedChange,
  }) {
    final RemoteChange? evidenceChange =
        failedChange ?? (page.changes.isEmpty ? null : page.changes.first);
    final PullFailureRecoveryState recoveryState = switch (outcome) {
      PullApplyOutcome.retryableGap => PullFailureRecoveryState.retry,
      PullApplyOutcome.bootstrapRequired =>
        PullFailureRecoveryState.verifiedBootstrap,
      PullApplyOutcome.applied || PullApplyOutcome.duplicate =>
        throw StateError('A successful pull outcome cannot carry failure.'),
    };
    final PullFailureEvidence seed = PullFailureEvidence(
      backend: backend,
      epoch: page.page.epoch.value,
      firstFailedServerSequence:
          evidenceChange?.serverSeq.value ?? page.page.fromSeq.value + 1,
      entityType: evidenceChange?.entityType,
      changeId: evidenceChange?.changeId,
      errorClass: errorClass,
      attemptCount: 1,
      recoveryState: recoveryState,
    );
    final int attemptCount = _recordFailureAttempt(
      _pageFailureKey(page, seed.backend),
    );
    return PullApplyResult(
      outcome: outcome,
      appliedChangeCount: 0,
      cursor: page.cursorBeforePage,
      deferredChangeCount: uncommittedCount,
      failureEvidence: seed._withAttemptCount(attemptCount),
    );
  }

  String _pageFailureKey(TranslatedPullPage page, String safeBackend) {
    final String firstPageFingerprint = page.changes.isEmpty
        ? 'unavailable'
        : PullFailureEvidence.fingerprintChangeId(page.changes.first.changeId);
    return '$safeBackend|${page.page.epoch.value}|'
        '${page.page.fromSeq.value}|${page.page.toSeq.value}|'
        '$firstPageFingerprint';
  }

  int _recordFailureAttempt(String pageKey) {
    if (_lastFailedPageKey != pageKey) {
      _lastFailedPageKey = pageKey;
      _lastFailureAttemptCount = 1;
      return _lastFailureAttemptCount;
    }
    if (_lastFailureAttemptCount < _maxFailureAttemptCount) {
      _lastFailureAttemptCount += 1;
    }
    return _lastFailureAttemptCount;
  }

  void _resetFailureAttempts() {
    _lastFailedPageKey = null;
    _lastFailureAttemptCount = 0;
  }

  RemoteChange? _firstUnsupportedChange(List<RemoteChange> changes) {
    for (final RemoteChange change in changes) {
      if (!appliers.supports(change.entityType)) {
        return change;
      }
    }
    return changes.isEmpty ? null : changes.first;
  }

  static String _transactionErrorClass(
    String phase, [
    String errorClass = 'failure',
  ]) => 'sync.pull.transaction.$phase.$errorClass';

  /// Applies [request]. Expected parent/constraint gaps return a typed result;
  /// injected crash hooks still throw. Every failed transaction keeps the exact
  /// pre-page cursor and leaves no partial domain, marker, conflict, or dirty
  /// writes.
  Future<PullApplyResult> applyPage(PullApplyRequest request) async {
    final TranslatedPullPage page = request.page;
    final SyncCursor nextCursor = page.page.nextCursor;

    switch (page.decision) {
      case CursorAdvanceDecision.duplicate:
        return _blockedResult(
          page: page,
          outcome: PullApplyOutcome.duplicate,
          uncommittedCount: 0,
        );
      case CursorAdvanceDecision.bootstrap:
        return _failureResult(
          page: page,
          backend: request.backend,
          outcome: PullApplyOutcome.bootstrapRequired,
          uncommittedCount: 0,
          errorClass: 'sync.pull.cursor_or_epoch_incompatible',
        );
      case CursorAdvanceDecision.apply:
        break;
    }

    final String profileId = page.localProfileId.value;
    final String backend = request.backend;
    final int now = clock.utcNow().microsecondsSinceEpoch;
    final int epoch = page.page.epoch.value;
    final int pageChangeCount = page.changes.length;
    String transactionPhase = 'transaction_open';

    await _fireFault(PullApplyPhase.beforeTransaction);

    try {
      await unitOfWork.transaction<void>((TransactionSession session) async {
        // Phase 1 — typed applier effects. The registry retries deferred strict
        // children after later parent rows, but any unresolved member makes the
        // entire page fatal because no wire semantic-group boundary is present.
        transactionPhase = 'appliers';
        final List<RemoteChange> deferred;
        try {
          deferred = await appliers.applyAll(session, page.changes);
        } on RemoteChangeApplyException catch (error) {
          final Object cause = error.cause;
          if (cause is RemoteApplierException || cause is UnsupportedError) {
            throw _PullPageAbort(
              outcome: PullApplyOutcome.bootstrapRequired,
              uncommittedCount: pageChangeCount,
              failedChange: error.change,
              errorClass: _unsupportedShapeError,
            );
          }
          if (cause is sqlite.SqliteException) {
            throw _PullPageAbort(
              outcome: PullApplyOutcome.retryableGap,
              uncommittedCount: pageChangeCount,
              failedChange: error.change,
              errorClass: classifyLocalStoreError(cause),
            );
          }
          throw _PullPageAbort(
            outcome: PullApplyOutcome.retryableGap,
            uncommittedCount: pageChangeCount,
            failedChange: error.change,
            errorClass: _applierFailureError,
          );
        } on RemoteApplierException {
          throw _PullPageAbort(
            outcome: PullApplyOutcome.bootstrapRequired,
            uncommittedCount: pageChangeCount,
            failedChange: _firstUnsupportedChange(page.changes),
            errorClass: _unsupportedShapeError,
          );
        } on UnsupportedError {
          throw _PullPageAbort(
            outcome: PullApplyOutcome.bootstrapRequired,
            uncommittedCount: pageChangeCount,
            failedChange: page.changes.isEmpty ? null : page.changes.first,
            errorClass: _unsupportedShapeError,
          );
        } on sqlite.SqliteException catch (error) {
          throw _PullPageAbort(
            outcome: PullApplyOutcome.retryableGap,
            uncommittedCount: pageChangeCount,
            failedChange: page.changes.isEmpty ? null : page.changes.first,
            errorClass: classifyLocalStoreError(error),
          );
        } on Object {
          throw _PullPageAbort(
            outcome: PullApplyOutcome.retryableGap,
            uncommittedCount: pageChangeCount,
            failedChange: page.changes.isEmpty ? null : page.changes.first,
            errorClass: _applierFailureError,
          );
        }
        if (deferred.isNotEmpty) {
          throw _PullPageAbort(
            outcome: PullApplyOutcome.retryableGap,
            uncommittedCount: pageChangeCount,
            failedChange: deferred.first,
            errorClass: _missingParentError,
          );
        }
        await _fireFault(PullApplyPhase.afterAppliers);

        // Phase 2 — idempotent applied-operation records for every page member.
        transactionPhase = 'applied_operations';
        final AppliedOperationRepository appliedRepo = session.repositories
            .resolve<AppliedOperationRepository>();
        for (final RemoteChange change in page.changes) {
          await appliedRepo.record(
            profileId: profileId,
            backend: backend,
            operationId: change.changeId,
            changeId: change.changeId,
            checksum: _checksum(change),
            appliedAtUtc: now,
            epoch: epoch,
          );
        }
        await _fireFault(PullApplyPhase.afterAppliedOperations);

        // Phase 3 — every delivered durable conflict artifact, plus every
        // artifact this page's tombstones create locally so a delete can
        // dominate a concurrent local update without losing it.
        transactionPhase = 'conflicts';
        final SyncConflictRepository conflictRepo = session.repositories
            .resolve<SyncConflictRepository>();
        for (final ConflictArtifact artifact in request.conflicts) {
          // Settled on arrival, not queued for the user. The server already
          // decided the visible value by acceptance order, so an `open` artifact
          // asked a question whose answer was fixed — and blocked the account
          // from ever reporting convergence while it waited. The losing value
          // rides along on the artifact, so nothing is discarded and it stays
          // recoverable for its whole retention window.
          await conflictRepo.upsertArtifact(
            profileId: profileId,
            id: artifact.remoteArtifactId,
            artifact: artifact.autoResolved(now),
          );
        }
        await _preserveTombstoneCollisions(
          session: session,
          profileId: profileId,
          changes: page.changes,
          nowUtc: now,
        );
        await _fireFault(PullApplyPhase.afterConflicts);

        // Phase 4 — every projection-dirty marker.
        transactionPhase = 'dirty_markers';
        final ProjectionDirtyRepository dirtyRepo = session.repositories
            .resolve<ProjectionDirtyRepository>();
        for (final DirtyProjectionMarker marker in request.dirtyProjections) {
          await dirtyRepo.mark(
            profileId: profileId,
            projection: marker.projection,
            projectionKey: marker.projectionKey,
            sourceCommitSeq: session.commitSeq,
            updatedAtUtc: now,
          );
        }
        await _fireFault(PullApplyPhase.afterDirtyMarkers);

        // Phase 5 — only a wholly applied page may advance ordered progress.
        transactionPhase = 'cursor';
        final SyncCursorRepository cursorRepo = session.repositories
            .resolve<SyncCursorRepository>();
        await cursorRepo.save(
          profileId: profileId,
          backend: backend,
          cursor: nextCursor,
          updatedAtUtc: now,
        );
        await _fireFault(PullApplyPhase.afterCursorAdvance);
        transactionPhase = 'commit';
      }, origin: WriteOrigin.remoteApply);
    } on _PullPageAbort catch (abort) {
      return _failureResult(
        page: page,
        backend: backend,
        outcome: abort.outcome,
        uncommittedCount: abort.uncommittedCount,
        failedChange: abort.failedChange,
        errorClass: abort.errorClass,
      );
    } on sqlite.SqliteException catch (error) {
      return _failureResult(
        page: page,
        backend: backend,
        outcome: PullApplyOutcome.retryableGap,
        uncommittedCount: pageChangeCount,
        errorClass: _transactionErrorClass(
          transactionPhase,
          classifyLocalStoreError(error),
        ),
      );
    } on Exception {
      return _failureResult(
        page: page,
        backend: backend,
        outcome: PullApplyOutcome.retryableGap,
        uncommittedCount: pageChangeCount,
        errorClass: _transactionErrorClass(transactionPhase),
      );
    }

    _resetFailureAttempts();
    await _fireFault(PullApplyPhase.afterTransactionCommit);

    return PullApplyResult(
      outcome: PullApplyOutcome.applied,
      appliedChangeCount: pageChangeCount,
      cursor: nextCursor,
    );
  }

  /// Preserves every unsettled local update that a pulled tombstone dominates.
  ///
  /// Data-model §6 rule 8: a delete wins the visible state against a concurrent
  /// update, and the update survives rather than being silently lost — and
  /// rather than being replayed later as an implicit resurrection of an accepted
  /// tombstone. For each tombstone in the page, every unsettled outbox group
  /// still addressing that entity with a non-delete intent is
  ///
  ///  1. captured value-by-value in a durable [ConflictArtifact] built by the
  ///     production [EntityConflictPolicy], and
  ///  2. moved to `terminal_conflict` in the outbox and the journal together.
  ///
  /// An explicit restore is exempt: clearing `deleted_at_utc` is the one intent
  /// that is *allowed* to revive a tombstone, so it stays queued.
  ///
  /// Every write happens inside the caller's pull transaction, so the artifacts,
  /// the settled outbox/journal rows, and the cursor commit together or not at
  /// all.
  Future<void> _preserveTombstoneCollisions({
    required TransactionSession session,
    required String profileId,
    required List<RemoteChange> changes,
    required int nowUtc,
  }) async {
    final List<RemoteChange> tombstones = changes
        .where(
          (RemoteChange change) =>
              change.tombstone || change.kind == SyncOperationKind.delete,
        )
        .toList(growable: false);
    if (tombstones.isEmpty) {
      return;
    }
    final OutboxRepository outbox = session.repositories
        .resolve<OutboxRepository>();
    final Set<String> settledGroups = <String>{};
    for (final RemoteChange change in tombstones) {
      final List<OutboxPendingIntent> intents = await outbox
          .pendingIntentsForEntity(
            profileId: profileId,
            entityType: change.entityType,
            entityId: change.entityId,
          );
      for (final OutboxPendingIntent intent in intents) {
        if (intent.opKind == SyncOperationKind.delete.wire) {
          // Delete versus delete: the tombstone wins and there is no meaningful
          // losing value to preserve.
          continue;
        }
        if (_isExplicitRestore(intent)) {
          continue;
        }
        if (!settledGroups.add(intent.groupId)) {
          continue;
        }
        await _preserveCollidedGroup(
          session: session,
          profileId: profileId,
          groupId: intent.groupId,
          nowUtc: nowUtc,
        );
      }
    }
  }

  /// Captures every operation of one collided group in a durable artifact and
  /// settles the group as a preserved collision.
  ///
  /// The whole group is captured, not only the operation that touched the
  /// tombstoned entity: a semantic group is one command applied as a unit, so
  /// settling it without recording its other values would lose them.
  Future<void> _preserveCollidedGroup({
    required TransactionSession session,
    required String profileId,
    required String groupId,
    required int nowUtc,
  }) async {
    final OutboxRepository outbox = session.repositories
        .resolve<OutboxRepository>();
    final SyncConflictRepository conflictRepo = session.repositories
        .resolve<SyncConflictRepository>();
    final List<OutboxPushOperation> operations = await outbox
        .groupPushOperations(profileId, groupId);
    final int retainedUntil = nowUtc + _conflictRetentionMicros;
    for (final OutboxPushOperation operation in operations) {
      final ConflictArtifact? artifact = _tombstoneArtifact(
        operation: operation,
        createdAtUtc: nowUtc,
        retainedUntilUtc: retainedUntil,
      );
      if (artifact == null) {
        continue;
      }
      // Settled: rule 8 already fixed the visible state (the tombstone wins) and
      // the concurrent update is preserved here. There is no choice to offer.
      await conflictRepo.upsertArtifact(
        profileId: profileId,
        id: artifact.remoteArtifactId,
        artifact: artifact.autoResolved(nowUtc),
      );
    }
    await outbox.advanceGroup(
      profileId: profileId,
      groupId: groupId,
      state: SyncWriteState.terminalConflict,
      nowUtc: nowUtc,
    );
    await session.repositories
        .resolve<PendingCommandJournalRepository>()
        .markTerminalConflict(
          profileId: profileId,
          syncGroupId: groupId,
          retainedUntilUtc: retainedUntil,
        );
  }

  /// Builds the rule-8 artifact for one preserved operation, or null when the
  /// operation carries no readable value at all.
  ///
  /// The artifact id is derived from the operation id, so replaying the same page
  /// upserts the same row instead of forking a second copy of the same loser.
  static ConflictArtifact? _tombstoneArtifact({
    required OutboxPushOperation operation,
    required int createdAtUtc,
    required int retainedUntilUtc,
  }) {
    final Map<String, Object?> values = _decodeIntentPayload(operation.payload);
    final List<String> fields = _intentFields(
      changedFields: operation.changedFields,
      payload: values,
    );
    if (fields.isEmpty) {
      return null;
    }
    return const EntityConflictPolicy()
        .resolveDeleteVersusUpdate(
          entityType: operation.entityType,
          entityId: operation.entityId,
          survivingUpdate: EntityEdit(
            changedFields: fields,
            values: <String, Object?>{
              for (final String field in fields) field: values[field],
            },
          ),
          baseValues: const <String, Object?>{},
          createdAtUtc: createdAtUtc,
          retainedUntilUtc: retainedUntilUtc,
          artifactId: 'tombstone-conflict-${operation.operationId}',
        )
        .artifact;
  }

  /// True when the intent is the one operation allowed to revive a tombstone: an
  /// explicit restore clearing `deleted_at_utc`.
  static bool _isExplicitRestore(OutboxPendingIntent intent) {
    final Map<String, Object?> payload = _decodeIntentPayload(intent.payload);
    // One predicate, shared with the push serializer that promotes this exact
    // shape to the explicit `restore` wire operation, so the two ends cannot
    // disagree about what may revive a tombstone (bugfix clause 2.12).
    return SyncRestoreIntent.isExplicitRestore(
      opKind: intent.opKind,
      changedFields: _intentFields(
        changedFields: intent.changedFields,
        payload: payload,
      ),
      payload: payload,
    );
  }

  static Map<String, Object?> _decodeIntentPayload(String payload) {
    if (payload.isEmpty) {
      return const <String, Object?>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(payload);
    } on FormatException {
      // An unreadable stored payload is still a losing value: it is preserved
      // under a single opaque field rather than dropped.
      return <String, Object?>{_unreadableIntentField: payload};
    }
    if (decoded is Map) {
      return decoded.map(
        (Object? key, Object? value) =>
            MapEntry<String, Object?>(key.toString(), value),
      );
    }
    return <String, Object?>{_unreadableIntentField: payload};
  }

  /// The fields one stored intent changed. Mirrors the producers' stored
  /// `changed_fields` shapes (comma-separated, or a JSON array), and falls back
  /// to the payload's own keys for a whole-row intent that declared none.
  static List<String> _intentFields({
    required String? changedFields,
    required Map<String, Object?> payload,
  }) {
    final String raw = changedFields?.trim() ?? '';
    if (raw.isNotEmpty) {
      if (raw.startsWith('[')) {
        try {
          final Object? decoded = jsonDecode(raw);
          if (decoded is List) {
            final List<String> parsed = decoded
                .map((Object? field) => field.toString().trim())
                .where((String field) => field.isNotEmpty)
                .toList();
            if (parsed.isNotEmpty) {
              return parsed;
            }
          }
        } on FormatException {
          // Fall through to the ordinary comma-separated form.
        }
      }
      final List<String> parsed = raw
          .split(',')
          .map((String field) => field.trim())
          .where((String field) => field.isNotEmpty)
          .toList();
      if (parsed.isNotEmpty) {
        return parsed;
      }
    }
    return payload.keys
        .where((String field) => field != _identityField)
        .toList(growable: false);
  }

  /// A deterministic content checksum for the applied-operation record. Uses a
  /// stable FNV-1a hash over the change's canonical shape so the same change
  /// always hashes identically across runs and devices (no random/clock input).
  static String _checksum(RemoteChange change) {
    final String canonical = jsonEncode(<String, Object?>{
      'entityType': change.entityType,
      'entityId': change.entityId,
      'kind': change.kind.wire,
      'serverVersion': change.serverVersion,
      'tombstone': change.tombstone,
      'payload': change.payload,
    });
    return _fnv1a(canonical);
  }
}

String _fnv1a(String input) {
  const int offsetBasis = 0xcbf29ce484222325;
  const int prime = 0x100000001b3;
  int hash = offsetBasis;
  for (final int unit in utf8.encode(input)) {
    hash ^= unit;
    hash = (hash * prime) & 0xFFFFFFFFFFFFFFFF;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}
