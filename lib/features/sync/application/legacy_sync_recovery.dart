/// Idempotent detection and recovery for legacy sync bookkeeping.
///
/// This service compares local cursor/outbox/dedupe facts with a complete,
/// owner-bound remote checkpoint proof before any push. It rewinds only when
/// the proof identifies an exact first-unapplied sequence; every other unsafe
/// state enters the existing verified bootstrap path (R-SYNC-003,
/// R-SYNC-006, R-SYNC-008; NFR-REL-002).
library;

// Public named constructor parameters intentionally initialize private fields.
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';

import 'package:forge/core/domain/clock.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

/// Stable local reason codes for legacy recovery evidence.
enum LegacySyncRecoveryReason {
  cursorBeyondUnapplied,
  staleQueuedEpoch,
  interruptedInFlight,
  obsoleteDedupe,
  retentionExpired,
  incompatibleWireVersion,
  incompatibleSchemaVersion,

  /// A pull delivered an eligible page this device could not apply, so the
  /// cursor is holding short of remote head (bugfix clauses 1.7, 2.7, 2.8).
  ///
  /// The pull path owns this record, not [LegacySyncRecoveryCoordinator]: it is
  /// written when a page returns a typed retry/bootstrap outcome and cleared
  /// when a pull reaches head. Without it a device whose *pull* is failing
  /// leaves no durable trace, and the next fresh convergence read proves a
  /// convergence that never happened.
  deliveredPageUnapplied,
}

/// Durable recovery lifecycle stored locally with the cursor.
enum SyncPullRecoveryState {
  retryableGap,
  bootstrapRequired,
  recovering,
  cleared,
}

/// Minimal local-only recovery record permitted by the sync design.
///
/// Forge stores this versioned JSON in the existing nullable
/// `sync_cursors.bootstrap_state` column and its proof fingerprint in
/// `bootstrap_generation`. No replicated schema or second version ledger is
/// introduced. Rollback is safe: older clients ignore both nullable columns;
/// successful convergence clears both.
final class SyncPullRecovery {
  const SyncPullRecovery({
    required this.profileId,
    required this.backend,
    required this.epoch,
    required this.lastSafeServerSeq,
    required this.firstUnappliedServerSeq,
    required this.reason,
    required this.redactedEntityType,
    required this.redactedChangeFingerprint,
    required this.attemptCount,
    required this.state,
    required this.wireVersion,
    required this.schemaVersion,
    required this.proofFingerprint,
    required this.updatedAtUtcMicros,
  });

  static const int recordVersion = 1;

  final String profileId;
  final String backend;
  final int epoch;
  final int lastSafeServerSeq;
  final int? firstUnappliedServerSeq;
  final LegacySyncRecoveryReason reason;
  final String redactedEntityType;
  final String redactedChangeFingerprint;
  final int attemptCount;
  final SyncPullRecoveryState state;
  final int wireVersion;
  final int schemaVersion;
  final String proofFingerprint;
  final int updatedAtUtcMicros;

  String encode() => jsonEncode(<String, Object?>{
    'recordVersion': recordVersion,
    'profileId': profileId,
    'backend': backend,
    'epoch': epoch,
    'lastSafeServerSeq': lastSafeServerSeq,
    'firstUnappliedServerSeq': firstUnappliedServerSeq,
    'reasonCode': reason.name,
    'redactedEntityType': redactedEntityType,
    'redactedChangeFingerprint': redactedChangeFingerprint,
    'attemptCount': attemptCount,
    'state': state.name,
    'wireVersion': wireVersion,
    'schemaVersion': schemaVersion,
    'proofFingerprint': proofFingerprint,
    'updatedAtUtcMicros': updatedAtUtcMicros,
  });

  static SyncPullRecovery? tryDecode(String encoded) {
    try {
      final Object? decoded = jsonDecode(encoded);
      if (decoded is! Map<String, Object?> ||
          decoded['recordVersion'] != recordVersion) {
        return null;
      }
      return SyncPullRecovery(
        profileId: decoded['profileId']! as String,
        backend: decoded['backend']! as String,
        epoch: decoded['epoch']! as int,
        lastSafeServerSeq: decoded['lastSafeServerSeq']! as int,
        firstUnappliedServerSeq: decoded['firstUnappliedServerSeq'] as int?,
        reason: LegacySyncRecoveryReason.values.byName(
          decoded['reasonCode']! as String,
        ),
        redactedEntityType: decoded['redactedEntityType']! as String,
        redactedChangeFingerprint:
            decoded['redactedChangeFingerprint']! as String,
        attemptCount: decoded['attemptCount']! as int,
        state: SyncPullRecoveryState.values.byName(decoded['state']! as String),
        wireVersion: decoded['wireVersion']! as int,
        schemaVersion: decoded['schemaVersion']! as int,
        proofFingerprint: decoded['proofFingerprint']! as String,
        updatedAtUtcMicros: decoded['updatedAtUtcMicros']! as int,
      );
    } on FormatException {
      return null;
    } on ArgumentError {
      return null;
    } on TypeError {
      return null;
    }
  }
}

/// One durable inbound dedupe fact.
final class LegacyAppliedOperationFact {
  const LegacyAppliedOperationFact({
    required this.operationId,
    required this.epoch,
  });

  final String operationId;
  final int epoch;
}

/// Complete bounded local facts used by one recovery decision.
final class LegacyLocalRecoveryFacts {
  LegacyLocalRecoveryFacts({
    required this.cursor,
    required Iterable<LegacyAppliedOperationFact> appliedOperations,
    required Iterable<int> queuedEpochs,
    required this.outboxInFlightCount,
    required this.journalInFlightCount,
    required this.schemaVersion,
    required this.factsTruncated,
    required this.recoveryRecordUnreadable,
    this.recovery,
  }) : appliedOperations = List<LegacyAppliedOperationFact>.unmodifiable(
         appliedOperations,
       ),
       queuedEpochs = Set<int>.unmodifiable(queuedEpochs);

  final SyncCursor cursor;
  final List<LegacyAppliedOperationFact> appliedOperations;
  final Set<int> queuedEpochs;
  final int outboxInFlightCount;
  final int journalInFlightCount;
  final int schemaVersion;
  final bool factsTruncated;
  final bool recoveryRecordUnreadable;
  final SyncPullRecovery? recovery;

  bool get hasInterruptedWork =>
      outboxInFlightCount > 0 || journalInFlightCount > 0;
}

/// Redaction-safe identity and order proof for one remote change.
final class LegacyRemoteChangeProof {
  const LegacyRemoteChangeProof({
    required this.operationId,
    required this.serverSeq,
    required this.entityType,
  });

  final String operationId;
  final int serverSeq;
  final String entityType;
}

/// Owner-bound remote checkpoint/inventory proof.
final class LegacyRemoteCheckpointProof {
  LegacyRemoteCheckpointProof({
    required this.epoch,
    required this.headServerSeq,
    required this.protocolVersion,
    required this.minimumSchemaVersion,
    required this.completeFromGenesis,
    required this.inventoryFingerprint,
    required Iterable<LegacyRemoteChangeProof> changes,
  }) : changes = List<LegacyRemoteChangeProof>.unmodifiable(
         changes.toList()..sort(
           (LegacyRemoteChangeProof a, LegacyRemoteChangeProof b) =>
               a.serverSeq.compareTo(b.serverSeq),
         ),
       );

  final int epoch;
  final int headServerSeq;
  final int protocolVersion;
  final int minimumSchemaVersion;
  final bool completeFromGenesis;
  final String inventoryFingerprint;
  final List<LegacyRemoteChangeProof> changes;

  /// Rewind proof requires every sequence from one through the checkpoint head.
  bool get provesContiguousInventory {
    if (!completeFromGenesis) {
      return false;
    }
    if (headServerSeq == 0) {
      return changes.isEmpty;
    }
    if (changes.length != headServerSeq) {
      return false;
    }
    for (int index = 0; index < changes.length; index += 1) {
      if (changes[index].serverSeq != index + 1) {
        return false;
      }
    }
    return true;
  }
}

/// Atomic local mutation selected from one proof/fact comparison.
final class LegacyRecoveryMutation {
  LegacyRecoveryMutation({
    required this.record,
    Iterable<String> appliedOperationIdsToDelete = const <String>[],
    this.rewindCursor,
    this.resetInterrupted = false,
  }) : appliedOperationIdsToDelete = Set<String>.unmodifiable(
         appliedOperationIdsToDelete,
       );

  final SyncPullRecovery record;
  final Set<String> appliedOperationIdsToDelete;
  final SyncCursor? rewindCursor;
  final bool resetInterrupted;
}

/// Durable local operations required by the pure recovery coordinator.
abstract interface class LegacySyncRecoveryStore {
  Future<LegacyLocalRecoveryFacts> readFacts();

  Future<void> apply(LegacyRecoveryMutation mutation);

  Future<void> clearRecovery();
}

typedef LegacyRecoveryProofLoader =
    Future<LegacyRemoteCheckpointProof> Function();
typedef LegacyRecoveryBootstrap = Future<void> Function();
typedef LegacyRecoveryPull = Future<void> Function();

/// Result of one bounded pre-exchange recovery pass.
final class LegacySyncRecoveryReport {
  LegacySyncRecoveryReport({
    required Iterable<LegacySyncRecoveryReason> reasons,
    required this.rewindCount,
    required this.bootstrapCount,
    required this.interruptedResetCount,
    required this.cleared,
  }) : reasons = Set<LegacySyncRecoveryReason>.unmodifiable(reasons);

  final Set<LegacySyncRecoveryReason> reasons;
  final int rewindCount;
  final int bootstrapCount;
  final int interruptedResetCount;
  final bool cleared;

  bool get recovered =>
      rewindCount > 0 ||
      bootstrapCount > 0 ||
      interruptedResetCount > 0 ||
      reasons.contains(LegacySyncRecoveryReason.obsoleteDedupe);
}

/// Redaction-safe fail-closed recovery error.
final class LegacySyncRecoveryException implements Exception {
  const LegacySyncRecoveryException(this.code);

  final String code;

  @override
  String toString() => 'LegacySyncRecoveryException($code)';
}

enum _RecoveryStep { complete, reevaluate, pull, bootstrap }

final class _RecoveryPlan {
  const _RecoveryPlan({required this.step, this.reason, this.mutation})
    : preserveRecord = false;

  const _RecoveryPlan.complete()
    : step = _RecoveryStep.complete,
      reason = null,
      mutation = null,
      preserveRecord = false;

  /// Nothing left for this coordinator to repair, but the stored record belongs
  /// to another owner and must survive.
  const _RecoveryPlan.completePreservingRecord()
    : step = _RecoveryStep.complete,
      reason = null,
      mutation = null,
      preserveRecord = true;

  final _RecoveryStep step;
  final LegacySyncRecoveryReason? reason;
  final LegacyRecoveryMutation? mutation;

  /// Whether the stored recovery record must be left exactly as it is.
  final bool preserveRecord;
}

/// Runs a bounded, restart-safe recovery before any engine push.
final class LegacySyncRecoveryCoordinator {
  LegacySyncRecoveryCoordinator({
    required LegacySyncRecoveryStore store,
    required LegacyRecoveryProofLoader loadProof,
    required LegacyRecoveryBootstrap bootstrap,
    required Clock clock,
    required String profileId,
    required String backend,
    this.localWireVersion = kSyncProtocolVersion,
    this.maxPasses = 5,
  }) : _store = store,
       _loadProof = loadProof,
       _bootstrap = bootstrap,
       _clock = clock,
       _profileId = profileId,
       _backend = backend {
    if (maxPasses < 2) {
      throw ArgumentError.value(maxPasses, 'maxPasses', 'Must be at least 2.');
    }
  }

  final LegacySyncRecoveryStore _store;
  final LegacyRecoveryProofLoader _loadProof;
  final LegacyRecoveryBootstrap _bootstrap;
  final Clock _clock;
  final String _profileId;
  final String _backend;
  final int localWireVersion;
  final int maxPasses;

  /// Detects, repairs, proves, and clears recovery state before exchange.
  ///
  /// A safe rewind is followed by an ordered pull. Any unproved state invokes
  /// verified bootstrap. Recovery metadata is written before either operation,
  /// so a crash causes the next restart to resume the same decision.
  Future<LegacySyncRecoveryReport> recoverBeforeExchange({
    required LegacyRecoveryPull pull,
  }) async {
    final Set<LegacySyncRecoveryReason> reasons = <LegacySyncRecoveryReason>{};
    final Set<String> bootstrappedProofs = <String>{};
    int rewindCount = 0;
    int bootstrapCount = 0;
    int interruptedResetCount = 0;

    for (int pass = 0; pass < maxPasses; pass += 1) {
      final LegacyLocalRecoveryFacts local = await _store.readFacts();
      final LegacyRemoteCheckpointProof proof = await _loadProof();
      final _RecoveryPlan plan = _plan(local, proof);
      final LegacySyncRecoveryReason? reason = plan.reason;
      if (reason != null) {
        reasons.add(reason);
      }

      if (plan.step == _RecoveryStep.complete) {
        final bool hadRecord =
            local.recovery != null || local.recoveryRecordUnreadable;
        final bool clearable = hadRecord && !plan.preserveRecord;
        if (clearable) {
          await _store.clearRecovery();
        }
        return LegacySyncRecoveryReport(
          reasons: reasons,
          rewindCount: rewindCount,
          bootstrapCount: bootstrapCount,
          interruptedResetCount: interruptedResetCount,
          cleared: clearable,
        );
      }

      final LegacyRecoveryMutation? mutation = plan.mutation;
      if (mutation != null) {
        if (mutation.rewindCursor != null) {
          rewindCount += 1;
        }
        if (mutation.resetInterrupted) {
          interruptedResetCount += 1;
        }
        await _store.apply(mutation);
      }

      switch (plan.step) {
        case _RecoveryStep.complete:
          throw StateError('Complete recovery was handled above.');
        case _RecoveryStep.reevaluate:
          continue;
        case _RecoveryStep.pull:
          await pull();
          continue;
        case _RecoveryStep.bootstrap:
          final String key = '${proof.inventoryFingerprint}:${reason?.name}';
          if (!bootstrappedProofs.add(key)) {
            throw const LegacySyncRecoveryException(
              'sync.recovery.bootstrap_unresolved',
            );
          }
          bootstrapCount += 1;
          await _bootstrap();
          continue;
      }
    }

    throw const LegacySyncRecoveryException(
      'sync.recovery.pass_budget_exhausted',
    );
  }

  _RecoveryPlan _plan(
    LegacyLocalRecoveryFacts local,
    LegacyRemoteCheckpointProof proof,
  ) {
    final bool resetInterrupted = local.hasInterruptedWork;
    final SyncPullRecovery? prior = local.recovery;

    if (local.recoveryRecordUnreadable) {
      return _bootstrapPlan(
        local,
        proof,
        LegacySyncRecoveryReason.incompatibleSchemaVersion,
        resetInterrupted: resetInterrupted,
      );
    }
    if (prior != null && prior.wireVersion != localWireVersion) {
      return _bootstrapPlan(
        local,
        proof,
        LegacySyncRecoveryReason.incompatibleWireVersion,
        resetInterrupted: resetInterrupted,
      );
    }
    if (proof.protocolVersion != localWireVersion) {
      return _bootstrapPlan(
        local,
        proof,
        LegacySyncRecoveryReason.incompatibleWireVersion,
        resetInterrupted: resetInterrupted,
      );
    }
    if (local.schemaVersion < proof.minimumSchemaVersion) {
      return _bootstrapPlan(
        local,
        proof,
        LegacySyncRecoveryReason.incompatibleSchemaVersion,
        resetInterrupted: resetInterrupted,
      );
    }
    if (local.factsTruncated || !proof.provesContiguousInventory) {
      return _bootstrapPlan(
        local,
        proof,
        LegacySyncRecoveryReason.retentionExpired,
        resetInterrupted: resetInterrupted,
      );
    }
    if (local.cursor.epoch.value != proof.epoch ||
        local.cursor.serverSeq.value > proof.headServerSeq) {
      return _bootstrapPlan(
        local,
        proof,
        LegacySyncRecoveryReason.retentionExpired,
        resetInterrupted: resetInterrupted,
      );
    }
    if (local.queuedEpochs.any((int epoch) => epoch != proof.epoch)) {
      return _bootstrapPlan(
        local,
        proof,
        LegacySyncRecoveryReason.staleQueuedEpoch,
        resetInterrupted: resetInterrupted,
      );
    }

    final Map<String, LegacyAppliedOperationFact> markers =
        <String, LegacyAppliedOperationFact>{
          for (final LegacyAppliedOperationFact marker
              in local.appliedOperations)
            marker.operationId: marker,
        };
    final Set<String> proofIds = proof.changes
        .map((LegacyRemoteChangeProof change) => change.operationId)
        .toSet();
    final Set<String> obsolete = <String>{
      for (final LegacyAppliedOperationFact marker in local.appliedOperations)
        if (marker.epoch != proof.epoch ||
            !proofIds.contains(marker.operationId))
          marker.operationId,
    };

    LegacyRemoteChangeProof? firstUnapplied;
    for (final LegacyRemoteChangeProof change in proof.changes) {
      if (change.serverSeq > local.cursor.serverSeq.value) {
        break;
      }
      final LegacyAppliedOperationFact? marker = markers[change.operationId];
      if (marker == null || marker.epoch != proof.epoch) {
        firstUnapplied = change;
        break;
      }
    }

    if (firstUnapplied != null) {
      final int safeSeq = firstUnapplied.serverSeq - 1;
      final Set<String> clearIds = <String>{
        ...obsolete,
        for (final LegacyRemoteChangeProof change in proof.changes)
          if (change.serverSeq > safeSeq) change.operationId,
      };
      final SyncPullRecovery record = _record(
        local: local,
        proof: proof,
        reason: LegacySyncRecoveryReason.cursorBeyondUnapplied,
        state: SyncPullRecoveryState.recovering,
        lastSafeServerSeq: safeSeq,
        firstUnapplied: firstUnapplied,
      );
      return _RecoveryPlan(
        step: _RecoveryStep.reevaluate,
        reason: LegacySyncRecoveryReason.cursorBeyondUnapplied,
        mutation: LegacyRecoveryMutation(
          record: record,
          rewindCursor: SyncCursor(
            epoch: SnapshotEpoch(proof.epoch),
            serverSeq: ServerSeq(safeSeq),
          ),
          appliedOperationIdsToDelete: clearIds,
          resetInterrupted: resetInterrupted,
        ),
      );
    }

    if (obsolete.isNotEmpty) {
      return _RecoveryPlan(
        step: _RecoveryStep.reevaluate,
        reason: LegacySyncRecoveryReason.obsoleteDedupe,
        mutation: LegacyRecoveryMutation(
          record: _record(
            local: local,
            proof: proof,
            reason: LegacySyncRecoveryReason.obsoleteDedupe,
            state: SyncPullRecoveryState.recovering,
            lastSafeServerSeq: local.cursor.serverSeq.value,
          ),
          appliedOperationIdsToDelete: obsolete,
          resetInterrupted: resetInterrupted,
        ),
      );
    }

    if (resetInterrupted) {
      return _RecoveryPlan(
        step: _RecoveryStep.reevaluate,
        reason: LegacySyncRecoveryReason.interruptedInFlight,
        mutation: LegacyRecoveryMutation(
          record: _record(
            local: local,
            proof: proof,
            reason: LegacySyncRecoveryReason.interruptedInFlight,
            state: SyncPullRecoveryState.recovering,
            lastSafeServerSeq: local.cursor.serverSeq.value,
          ),
          resetInterrupted: true,
        ),
      );
    }

    if (prior != null &&
        prior.reason == LegacySyncRecoveryReason.cursorBeyondUnapplied &&
        local.cursor.serverSeq.value < proof.headServerSeq) {
      return _RecoveryPlan(
        step: _RecoveryStep.pull,
        reason: prior.reason,
        mutation: LegacyRecoveryMutation(
          record: _record(
            local: local,
            proof: proof,
            reason: prior.reason,
            state: SyncPullRecoveryState.recovering,
            lastSafeServerSeq: local.cursor.serverSeq.value,
            firstUnappliedServerSeq: prior.firstUnappliedServerSeq,
            redactedEntityType: prior.redactedEntityType,
            redactedChangeFingerprint: prior.redactedChangeFingerprint,
          ),
        ),
      );
    }

    if (prior?.reason == LegacySyncRecoveryReason.deliveredPageUnapplied) {
      // The pull path owns that record and clears it itself once a pull reaches
      // head. Clearing it here would erase the one durable fact that stops a
      // device with an unapplied delivered page from proving convergence.
      return const _RecoveryPlan.completePreservingRecord();
    }
    return const _RecoveryPlan.complete();
  }

  _RecoveryPlan _bootstrapPlan(
    LegacyLocalRecoveryFacts local,
    LegacyRemoteCheckpointProof proof,
    LegacySyncRecoveryReason reason, {
    required bool resetInterrupted,
  }) => _RecoveryPlan(
    step: _RecoveryStep.bootstrap,
    reason: reason,
    mutation: LegacyRecoveryMutation(
      record: _record(
        local: local,
        proof: proof,
        reason: reason,
        state: SyncPullRecoveryState.bootstrapRequired,
        lastSafeServerSeq: local.cursor.serverSeq.value <= proof.headServerSeq
            ? local.cursor.serverSeq.value
            : proof.headServerSeq,
      ),
      resetInterrupted: resetInterrupted,
    ),
  );

  SyncPullRecovery _record({
    required LegacyLocalRecoveryFacts local,
    required LegacyRemoteCheckpointProof proof,
    required LegacySyncRecoveryReason reason,
    required SyncPullRecoveryState state,
    required int lastSafeServerSeq,
    LegacyRemoteChangeProof? firstUnapplied,
    int? firstUnappliedServerSeq,
    String? redactedEntityType,
    String? redactedChangeFingerprint,
  }) {
    final SyncPullRecovery? prior = local.recovery;
    return SyncPullRecovery(
      profileId: _profileId,
      backend: _backend,
      epoch: proof.epoch,
      lastSafeServerSeq: lastSafeServerSeq,
      firstUnappliedServerSeq:
          firstUnapplied?.serverSeq ?? firstUnappliedServerSeq,
      reason: reason,
      redactedEntityType:
          firstUnapplied?.entityType ?? redactedEntityType ?? 'unknown',
      redactedChangeFingerprint: firstUnapplied == null
          ? redactedChangeFingerprint ?? 'unavailable'
          : _fingerprint(firstUnapplied.operationId),
      attemptCount: (prior?.attemptCount ?? 0) + 1,
      state: state,
      wireVersion: localWireVersion,
      schemaVersion: local.schemaVersion,
      proofFingerprint: proof.inventoryFingerprint,
      updatedAtUtcMicros: _clock.utcNow().microsecondsSinceEpoch,
    );
  }

  static String _fingerprint(String value) {
    const int offsetBasis = 0xcbf29ce484222325;
    const int prime = 0x100000001b3;
    int hash = offsetBasis;
    for (final int unit in utf8.encode(value)) {
      hash ^= unit;
      hash = (hash * prime) & 0xFFFFFFFFFFFFFFFF;
    }
    return 'fnv1a64:${hash.toRadixString(16).padLeft(16, '0')}';
  }
}
