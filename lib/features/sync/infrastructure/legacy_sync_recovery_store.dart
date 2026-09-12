/// Transactional local fact store for legacy sync recovery.
library;

// Public named constructor parameters intentionally initialize private fields.
// ignore_for_file: prefer_initializing_formals

import 'package:forge/app/infrastructure/database/repositories/sync_write_repositories.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/sync_server_contract.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';

/// Reuses existing cursor, outbox, journal, and applied-operation tables.
///
/// Every repair is one shared unit-of-work transaction. Domain rows, receipts,
/// tombstones, conflicts, journal payloads, and stable command results are read
/// only and cannot be partially changed by recovery.
final class TransactionalLegacySyncRecoveryStore
    implements LegacySyncRecoveryStore {
  TransactionalLegacySyncRecoveryStore({
    required UnitOfWork unitOfWork,
    required Clock clock,
    required String profileId,
    required String backend,
    int maxAppliedOperationFacts =
        SyncProtocolLimits.maxChangesPerPullPage * 64,
  }) : _unitOfWork = unitOfWork,
       _clock = clock,
       _profileId = profileId,
       _backend = backend,
       _maxAppliedOperationFacts = maxAppliedOperationFacts {
    if (maxAppliedOperationFacts <= 0) {
      throw ArgumentError.value(
        maxAppliedOperationFacts,
        'maxAppliedOperationFacts',
        'Must be positive.',
      );
    }
  }

  final UnitOfWork _unitOfWork;
  final Clock _clock;
  final String _profileId;
  final String _backend;
  final int _maxAppliedOperationFacts;

  @override
  Future<LegacyLocalRecoveryFacts> readFacts() {
    return _unitOfWork.transaction<LegacyLocalRecoveryFacts>((
      TransactionSession session,
    ) async {
      final SyncCursorRepository cursorRepository = session.repositories
          .resolve<SyncCursorRepository>();
      final SyncCursor cursor =
          await cursorRepository.read(_profileId, _backend) ??
          SyncCursor.initial();
      final SyncCursorRecoveryMetadata? metadata = await cursorRepository
          .readRecoveryMetadata(profileId: _profileId, backend: _backend);
      final String? encoded = metadata?.encodedRecord;
      final SyncPullRecovery? recovery = encoded == null
          ? null
          : SyncPullRecovery.tryDecode(encoded);
      final bool recoveryUnreadable =
          metadata != null &&
          (recovery == null ||
              recovery.profileId != _profileId ||
              recovery.backend != _backend ||
              metadata.proofFingerprint != recovery.proofFingerprint);

      final List<AppliedOperationFact> storedMarkers = await session
          .repositories
          .resolve<AppliedOperationRepository>()
          .listForBackend(
            profileId: _profileId,
            backend: _backend,
            limit: _maxAppliedOperationFacts + 1,
          );
      final bool truncated = storedMarkers.length > _maxAppliedOperationFacts;
      final List<AppliedOperationFact> boundedMarkers = truncated
          ? storedMarkers.sublist(0, _maxAppliedOperationFacts)
          : storedMarkers;
      final OutboxRecoveryFacts outbox = await session.repositories
          .resolve<OutboxRepository>()
          .recoveryFacts(_profileId);
      final int journalInFlight = await session.repositories
          .resolve<PendingCommandJournalRepository>()
          .inFlightCount(_profileId);

      return LegacyLocalRecoveryFacts(
        cursor: cursor,
        appliedOperations: <LegacyAppliedOperationFact>[
          for (final AppliedOperationFact marker in boundedMarkers)
            LegacyAppliedOperationFact(
              operationId: marker.operationId,
              epoch: marker.epoch,
            ),
        ],
        queuedEpochs: outbox.queuedEpochs,
        outboxInFlightCount: outbox.inFlightCount,
        journalInFlightCount: journalInFlight,
        schemaVersion: cursorRepository.currentSchemaVersion,
        factsTruncated: truncated,
        recoveryRecordUnreadable: recoveryUnreadable,
        recovery: recoveryUnreadable ? null : recovery,
      );
    });
  }

  @override
  Future<void> apply(LegacyRecoveryMutation mutation) {
    final SyncPullRecovery record = mutation.record;
    if (record.profileId != _profileId || record.backend != _backend) {
      throw const LegacySyncRecoveryException(
        'sync.recovery.record_identity_mismatch',
      );
    }
    return _unitOfWork.transaction<void>((TransactionSession session) async {
      final SyncCursorRepository cursorRepository = session.repositories
          .resolve<SyncCursorRepository>();
      if (mutation.resetInterrupted) {
        await session.repositories.resolve<OutboxRepository>().resetInterrupted(
          _profileId,
          record.updatedAtUtcMicros,
        );
        await session.repositories
            .resolve<PendingCommandJournalRepository>()
            .resetInterrupted(_profileId);
      }
      if (mutation.appliedOperationIdsToDelete.isNotEmpty) {
        await session.repositories
            .resolve<AppliedOperationRepository>()
            .deleteOperations(
              profileId: _profileId,
              backend: _backend,
              operationIds: mutation.appliedOperationIdsToDelete,
            );
      }

      final SyncCursor existing =
          await cursorRepository.read(_profileId, _backend) ??
          SyncCursor.initial();
      final SyncCursor cursor = mutation.rewindCursor ?? existing;
      if (mutation.rewindCursor != null &&
          cursor.epoch == existing.epoch &&
          cursor.serverSeq.value > existing.serverSeq.value) {
        throw const LegacySyncRecoveryException(
          'sync.recovery.rewind_advanced_cursor',
        );
      }
      await cursorRepository.saveRecoveryMetadata(
        profileId: _profileId,
        backend: _backend,
        cursor: cursor,
        proofFingerprint: record.proofFingerprint,
        encodedRecord: record.encode(),
        updatedAtUtc: record.updatedAtUtcMicros,
      );
    }, origin: WriteOrigin.bootstrapRebase);
  }

  @override
  Future<void> clearRecovery() {
    final int now = _clock.utcNow().microsecondsSinceEpoch;
    return _unitOfWork.transaction<void>((TransactionSession session) async {
      await session.repositories
          .resolve<SyncCursorRepository>()
          .clearRecoveryMetadata(
            profileId: _profileId,
            backend: _backend,
            updatedAtUtc: now,
          );
    }, origin: WriteOrigin.bootstrapRebase);
  }
}
