/// A pull that stopped with a typed non-success outcome must say so durably
/// (bugfix clauses 1.7, 2.7, 2.8; tasks 3.8, 3.10, 4.2).
///
/// The selected local Supabase gate reproduced the `28 of 28 synced` beside
/// `sync.pull.deferred: 14` contradiction against a real backend: five devices
/// each held 73 unapplied changes and every one of them still reported
/// `provesNoBlockingWork == true`. The reason is that the durable convergence
/// facts are read from `sync_cursors.bootstrap_state`, and only the pre-exchange
/// legacy-recovery coordinator ever wrote it — a device whose *pull* failed left
/// no durable trace at all, so the next fresh read proved a convergence that
/// never happened.
///
/// These tests bind the engine's pull to that durable record: a typed
/// retry/bootstrap stop writes it, a clean pull to head clears it, and a
/// transient local-store failure still retries rather than becoming a permanent
/// stop.
///
/// **Property 5: Pull Progress - No Cursor Beyond Unapplied Work**
/// **Property 6: Status Truth - Convergence Is a Durable Fact**
/// **Validates: Requirements 1.7, 1.8, 2.6, 2.7, 2.8**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/sync_inventory_reader.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:sqlite3/common.dart' as sqlite;

import '../../helpers/fake_clock.dart';
import '../schema/schema_test_database.dart';

const String _profileId = 'profile-1';
const String _remoteProfileId = 'remote-unapplied';
const String _backend = 'supabase';

/// The synthetic entity the failing page carries. `tag` is a real replicated
/// entity type, so the manifest and the translator behave exactly as they do in
/// production; only the applier is substituted.
const String _entityType = 'tag';

SyncIdentityTranslator _identity() => SyncIdentityTranslator(
  SyncProfileLink(
    localProfileId: ProfileId(_profileId),
    backend: _backend,
    ownerUserId: OwnerUserId('owner-unapplied'),
    remoteProfileId: RemoteProfileId(_remoteProfileId),
    state: SyncLinkState.linked,
  ),
);

/// An applier whose local write fails with a real SQLite constraint exception
/// for the first [failures] attempts, then succeeds.
///
/// `failures` of `-1` never clears, which is what a duplicate natural key
/// behaves like: the same row fails identically on every retry.
final class _FailingApplier implements RemoteApplier {
  _FailingApplier({required this.failures, required this.message});

  final int failures;
  final String message;

  int attempts = 0;
  int applied = 0;

  @override
  String get entityType => _entityType;

  @override
  Future<void> apply(TransactionSession tx, RemoteChange change) async {
    attempts += 1;
    if (failures < 0 || attempts <= failures) {
      throw sqlite.SqliteException(extendedResultCode: 2067, message: message);
    }
    applied += 1;
  }
}

/// A server holding exactly one change at sequence one.
///
/// A device sitting at sequence zero is always offered that change again, which
/// is what makes an unclearable local failure loop; a device that applied it is
/// already at head.
final class _OnePageTransport implements SyncTransport {
  int pullCalls = 0;

  @override
  Future<PullPage> pull(SyncCursor cursor) async {
    pullCalls += 1;
    if (cursor.serverSeq.value >= 1) {
      return PullPage(
        remoteProfileId: RemoteProfileId(_remoteProfileId),
        epoch: cursor.epoch,
        fromSeq: cursor.serverSeq,
        toSeq: cursor.serverSeq,
        changes: const <RemoteChange>[],
        nextCursor: cursor,
      );
    }
    return PullPage(
      remoteProfileId: RemoteProfileId(_remoteProfileId),
      epoch: cursor.epoch,
      fromSeq: cursor.serverSeq,
      toSeq: ServerSeq(1),
      changes: <RemoteChange>[
        RemoteChange(
          changeId: 'change-duplicate-key',
          entityType: _entityType,
          entityId: 'row-duplicate-key',
          kind: SyncOperationKind.insert,
          serverSeq: ServerSeq(1),
          serverVersion: 1,
          payload: const <String, Object?>{},
        ),
      ],
      nextCursor: SyncCursor(
        epoch: cursor.epoch,
        serverSeq: ServerSeq(1),
        opaqueToken: 'next-1',
      ),
    );
  }

  @override
  Future<PushResponse> push(PushBatch batch) async => PushResponse(
    serverEpoch: SnapshotEpoch.genesis,
    results: const <SemanticGroupResult>[],
  );
}

final class _Fixture {
  _Fixture({
    required this.db,
    required this.engine,
    required this.reader,
    required this.applier,
    required this.transport,
  });

  final ForgeSchemaDatabase db;
  final SupabaseSyncEngine engine;
  final DriftSyncInventoryReader reader;
  final _FailingApplier applier;
  final _OnePageTransport transport;

  Future<SyncConvergenceSnapshot> readConvergence() =>
      reader.readConvergenceSnapshot(ProfileId(_profileId), backend: _backend);

  Future<SyncPullRecovery?> readRecovery() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT epoch, server_seq, bootstrap_state FROM sync_cursors '
          'WHERE profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(_profileId),
            Variable<String>(_backend),
          ],
        )
        .get();
    if (rows.isEmpty) {
      return null;
    }
    final String? encoded = rows.single.readNullable<String>('bootstrap_state');
    return encoded == null ? null : SyncPullRecovery.tryDecode(encoded);
  }

  Future<int> cursorSeq() async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT server_seq FROM sync_cursors '
          'WHERE profile_id = ? AND backend = ?',
          variables: <Variable<Object>>[
            Variable<String>(_profileId),
            Variable<String>(_backend),
          ],
        )
        .get();
    return rows.isEmpty
        ? 0
        : (rows.single.readNullable<int>('server_seq') ?? 0);
  }

  Future<void> close() => db.close();
}

Future<_Fixture> _openFixture({
  required int failures,
  String message =
      'UNIQUE constraint failed: '
      'planning_periods.profile_id, planning_periods.period_key',
}) async {
  final ForgeSchemaDatabase db = openSchemaDatabase();
  await insertProfile(db, id: _profileId);
  final DriftUnitOfWork unitOfWork = DriftUnitOfWork(
    db,
    activeProfileResolver: () => _profileId,
  );
  final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 7));
  final SyncIdentityTranslator identity = _identity();
  final _FailingApplier applier = _FailingApplier(
    failures: failures,
    message: message,
  );
  final _OnePageTransport transport = _OnePageTransport();
  return _Fixture(
    db: db,
    reader: DriftSyncInventoryReader(db),
    applier: applier,
    transport: transport,
    engine: SupabaseSyncEngine(
      unitOfWork: unitOfWork,
      transport: transport,
      pullApply: PullApplyCoordinator(
        unitOfWork: unitOfWork,
        appliers: RemoteApplierRegistry(<RemoteApplier>[applier]),
        clock: clock,
      ),
      acknowledgements: SyncAcknowledgementService(
        unitOfWork: unitOfWork,
        clock: clock,
      ),
      envelopeBuilder: PushEnvelopeBuilder(
        translator: identity,
        manifest: buildForgeReplicationManifestV1(),
      ),
      pullTranslator: PullTranslator(identity),
      clock: clock,
      profileId: ProfileId(_profileId),
      deviceId: DeviceId('device-unapplied'),
      workBudget: SyncEngineWorkBudget(
        maxPullPages: 4,
        maxPushGroups: 1,
        maxSerializedPushBytes: 1024,
      ),
      backend: _backend,
    ),
  );
}

void main() {
  test(
    'a device that cannot apply a delivered page never proves convergence',
    () async {
      final _Fixture fixture = await _openFixture(failures: -1);
      try {
        final SyncRunReport report = await fixture.engine.syncNow();
        expect(report.pullStopOutcome, PullApplyOutcome.retryableGap);
        expect(report.deferredChanges, 1);
        expect(
          report.pullFailureEvidence?.errorClass,
          'sync.local_store.constraint_violation',
        );

        final SyncConvergenceSnapshot convergence = await fixture
            .readConvergence();
        expect(
          convergence.facts.isFresh,
          isTrue,
          reason: 'the durable read itself must be fresh',
        );
        expect(
          convergence.facts.firstUnappliedServerSeq,
          1,
          reason:
              'the durable facts must record which delivered sequence is still '
              'unapplied',
        );
        expect(
          convergence.facts.recoveryState,
          SyncRecoveryState.retryableGap,
          reason: 'the durable facts must record the recovery state',
        );
        expect(
          convergence.facts.provesNoBlockingWork,
          isFalse,
          reason:
              'a device holding an unapplied delivered page must never prove '
              'convergence',
        );

        // Nothing derived from those facts may publish convergence either.
        final SyncStatus status =
            const SyncStatus(
              linkState: SyncLinkState.linked,
              pendingOperationCount: 0,
              openConflictCount: 0,
              error: SyncErrorKind.none,
            ).projectConvergence(
              durableFacts: convergence.facts,
              inboundCompleteness: SyncInboundCompleteness.incomplete,
              connectivity: SyncConnectivity.online,
              activity: const SyncActivity.idle(),
              pendingOperationCount: 0,
              error: SyncErrorKind.unexpected,
              currentErrorCode: 'sync.pull.deferred: 1',
              successAtUtcMicros: 999,
            );
        expect(status.isUpToDate, isFalse);
        expect(status.lastSuccessAtUtcMicros, isNull);
        expect(
          convergence.inventory
              .withInboundCompleteness(SyncInboundCompleteness.incomplete)
              .syncedCount,
          isNull,
          reason: 'no full synced ratio may be published',
        );

        // The redacted record carries no payload, id, or exception text.
        final SyncPullRecovery recovery = (await fixture.readRecovery())!;
        expect(recovery.firstUnappliedServerSeq, 1);
        expect(recovery.state, SyncPullRecoveryState.retryableGap);
        expect(recovery.redactedEntityType, _entityType);
        expect(recovery.redactedChangeFingerprint, startsWith('fnv1a64:'));
        expect(recovery.encode(), isNot(contains('row-duplicate-key')));
        expect(recovery.encode(), isNot(contains('UNIQUE constraint')));
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'bounded retry of an unclearable page holds the cursor and stays honest',
    () async {
      final _Fixture fixture = await _openFixture(failures: -1);
      try {
        int? previousAttemptCount;
        for (int attempt = 1; attempt <= 3; attempt += 1) {
          final SyncRunReport report = await fixture.engine.syncNow();
          expect(
            report.pullStopOutcome,
            PullApplyOutcome.retryableGap,
            reason: 'attempt $attempt changed the typed outcome',
          );
          expect(
            await fixture.cursorSeq(),
            0,
            reason: 'attempt $attempt advanced the cursor past unapplied work',
          );
          final SyncPullRecovery recovery = (await fixture.readRecovery())!;
          expect(
            recovery.firstUnappliedServerSeq,
            1,
            reason: 'attempt $attempt lost the unapplied sequence',
          );
          expect(
            recovery.attemptCount,
            previousAttemptCount == null ? 1 : previousAttemptCount + 1,
            reason:
                'attempt $attempt did not accumulate the durable attempt count',
          );
          previousAttemptCount = recovery.attemptCount;
          final SyncConvergenceSnapshot convergence = await fixture
              .readConvergence();
          expect(
            convergence.facts.provesNoBlockingWork,
            isFalse,
            reason: 'attempt $attempt claimed convergence',
          );
        }
        expect(fixture.applier.applied, 0);
      } finally {
        await fixture.close();
      }
    },
  );

  test(
    'a transient local-store failure is still retried, not permanently stopped',
    () async {
      final _Fixture fixture = await _openFixture(
        failures: 1,
        message: 'database is locked',
      );
      try {
        final SyncRunReport first = await fixture.engine.syncNow();
        expect(first.pullStopOutcome, PullApplyOutcome.retryableGap);
        expect(await fixture.readRecovery(), isNotNull);
        expect(
          (await fixture.readConvergence()).facts.provesNoBlockingWork,
          isFalse,
        );

        // The second run is an ordinary retry. It must apply, reach head, and
        // clear the durable blocker — a constraint class must not become a
        // permanent stop.
        final SyncRunReport second = await fixture.engine.syncNow();
        expect(second.pullStopOutcome, isNull);
        expect(second.appliedChanges, greaterThan(0));
        expect(second.reachedHead, isTrue);
        expect(
          await fixture.readRecovery(),
          isNull,
          reason: 'a converged pull must clear its own durable blocker',
        );
        final SyncConvergenceSnapshot convergence = await fixture
            .readConvergence();
        expect(convergence.facts.recoveryState, SyncRecoveryState.none);
        expect(convergence.facts.firstUnappliedServerSeq, isNull);
        expect(convergence.facts.provesNoBlockingWork, isTrue);
      } finally {
        await fixture.close();
      }
    },
  );
}
