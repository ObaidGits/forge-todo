/// Generated truth table for durable convergence status.
///
/// **Validates: Requirements 1.7, 2.7, 3.1, 3.7**
/// **Validates: Requirements R-GEN-001, R-HOME-005, R-SYNC-005,
/// R-SEC-004, NFR-UX-001**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/sync_inventory_reader.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

import '../database/schema/schema_test_database.dart';

const String _durableProfileId = 'profile-1';
const String _durableBackend = 'supabase';

/// The durable record the pull path writes when a delivered page could not be
/// applied (bugfix clauses 1.7, 2.7, 2.8; task 3.10).
String _encodedPullRecovery({
  required SyncPullRecoveryState state,
  required int? firstUnappliedServerSeq,
}) => SyncPullRecovery(
  profileId: _durableProfileId,
  backend: _durableBackend,
  epoch: 0,
  lastSafeServerSeq: 0,
  firstUnappliedServerSeq: firstUnappliedServerSeq,
  reason: LegacySyncRecoveryReason.deliveredPageUnapplied,
  redactedEntityType: 'planning_period',
  redactedChangeFingerprint: 'fnv1a64:0000000000000000',
  attemptCount: 3,
  state: state,
  wireVersion: 2,
  schemaVersion: 19,
  proofFingerprint: 'pull:sync.local_store.constraint_violation:fnv1a64:0',
  updatedAtUtcMicros: 1,
).encode();

void main() {
  test('Property 6: Status Truth - generated durable fact truth table', () {
    var generatedCases = 0;
    for (int mask = 0; mask < 64; mask += 1) {
      final bool fresh = mask & 1 != 0;
      final bool pending = mask & 2 != 0;
      final bool inFlight = mask & 4 != 0;
      final bool failedAcknowledgement = mask & 8 != 0;
      final bool unapplied = mask & 16 != 0;
      final bool conflict = mask & 32 != 0;

      for (final SyncRecoveryState recovery in SyncRecoveryState.values) {
        for (final SyncConnectivity connectivity in SyncConnectivity.values) {
          for (final SyncInboundCompleteness inbound
              in SyncInboundCompleteness.values) {
            for (final SyncActivity activity in const <SyncActivity>[
              SyncActivity.idle(),
              SyncActivity(phase: SyncPhase.pulling),
            ]) {
              generatedCases += 1;
              final SyncDurableConvergenceFacts facts =
                  SyncDurableConvergenceFacts(
                    isFresh: fresh,
                    pendingGroupCount: pending ? 1 : 0,
                    inFlightGroupCount: inFlight ? 1 : 0,
                    failedAcknowledgementCount: failedAcknowledgement ? 1 : 0,
                    firstUnappliedServerSeq: unapplied ? 17 : null,
                    recoveryState: recovery,
                    openUserResolvableConflictCount: conflict ? 1 : 0,
                  );
              final SyncStatus projected =
                  const SyncStatus(
                    linkState: SyncLinkState.linked,
                    pendingOperationCount: 0,
                    openConflictCount: 0,
                    error: SyncErrorKind.none,
                  ).projectConvergence(
                    durableFacts: facts,
                    inboundCompleteness: inbound,
                    connectivity: connectivity,
                    activity: activity,
                    pendingOperationCount: pending || inFlight ? 1 : 0,
                    error: SyncErrorKind.none,
                    currentErrorCode: null,
                    successAtUtcMicros: 123,
                  );

              final bool expectedUpToDate =
                  fresh &&
                  !pending &&
                  !inFlight &&
                  !failedAcknowledgement &&
                  !unapplied &&
                  !conflict &&
                  recovery == SyncRecoveryState.none &&
                  connectivity == SyncConnectivity.online &&
                  inbound == SyncInboundCompleteness.complete &&
                  !activity.isRunning;
              final String reason =
                  'mask=$mask recovery=${recovery.name} '
                  'connectivity=${connectivity.name} inbound=${inbound.name} '
                  'phase=${activity.phase.name}';

              expect(projected.isUpToDate, expectedUpToDate, reason: reason);
              expect(
                projected.convergenceState == SyncConvergenceState.upToDate,
                expectedUpToDate,
                reason: reason,
              );
              expect(
                projected.lastSuccessAtUtcMicros,
                expectedUpToDate ? 123 : isNull,
                reason: reason,
              );
            }
          }
        }
      }
    }
    expect(generatedCases, 5760);
  });

  test('deferred work cannot coexist with last success or a full ratio', () {
    const SyncDurableConvergenceFacts facts = SyncDurableConvergenceFacts(
      isFresh: true,
      firstUnappliedServerSeq: 15,
      recoveryState: SyncRecoveryState.retryableGap,
    );
    const SyncInventory inventory = SyncInventory(
      inboundCompleteness: SyncInboundCompleteness.incomplete,
      entries: <SyncInventoryEntry>[
        SyncInventoryEntry(
          categoryId: 'tasks',
          label: 'Tasks',
          totalCount: 28,
          pendingCount: 0,
        ),
      ],
    );
    final SyncStatus status =
        const SyncStatus(
          linkState: SyncLinkState.linked,
          pendingOperationCount: 0,
          openConflictCount: 0,
          error: SyncErrorKind.none,
        ).projectConvergence(
          durableFacts: facts,
          inboundCompleteness: SyncInboundCompleteness.incomplete,
          connectivity: SyncConnectivity.online,
          activity: const SyncActivity.idle(),
          pendingOperationCount: 0,
          error: SyncErrorKind.unexpected,
          currentErrorCode: 'sync.pull.deferred: 14',
          successAtUtcMicros: 456,
        );

    expect(inventory.totalCount, 28);
    expect(inventory.pendingCount, 0);
    expect(inventory.acknowledgedLocalCount, 28);
    expect(inventory.syncedCount, isNull);
    expect(inventory.syncedFraction, isNull);
    expect(inventory.isFullySynced, isFalse);
    expect(status.durableFacts.firstUnappliedServerSeq, 15);
    expect(status.isUpToDate, isFalse);
    expect(status.lastSuccessAtUtcMicros, isNull);
  });

  // The in-memory truth table above cannot see whether any writer ever puts a
  // failing pull into durable state. The live local-backend gate found exactly
  // that hole: five devices held 73 unapplied changes and every one of them
  // still reported `provesNoBlockingWork == true`, because a device whose pull
  // was failing wrote no durable record at all. This extends the same property
  // over the *durable* combinations, so the missing writer cannot come back.
  test(
    'Property 6: Status Truth - generated durable pull-stop truth table',
    () async {
      var generatedCases = 0;
      for (final SyncPullRecoveryState? stored in <SyncPullRecoveryState?>[
        null,
        ...SyncPullRecoveryState.values,
      ]) {
        for (final int? firstUnapplied in <int?>[null, 1, 42]) {
          generatedCases += 1;
          final ForgeSchemaDatabase db = openSchemaDatabase();
          try {
            await insertProfile(db, id: _durableProfileId);
            await db.customStatement(
              'INSERT INTO sync_cursors '
              '(profile_id, backend, epoch, server_seq, bootstrap_generation, '
              'bootstrap_state, updated_at_utc) VALUES (?, ?, 0, 0, ?, ?, 0)',
              <Object?>[
                _durableProfileId,
                _durableBackend,
                stored == null ? null : 'pull-fingerprint',
                stored == null
                    ? null
                    : _encodedPullRecovery(
                        state: stored,
                        firstUnappliedServerSeq: firstUnapplied,
                      ),
              ],
            );
            final SyncConvergenceSnapshot snapshot =
                await DriftSyncInventoryReader(db).readConvergenceSnapshot(
                  ProfileId(_durableProfileId),
                  backend: _durableBackend,
                );
            final SyncDurableConvergenceFacts facts = snapshot.facts;
            final String reason =
                'stored=${stored?.name} firstUnapplied=$firstUnapplied';
            final SyncRecoveryState expectedRecovery = switch (stored) {
              null || SyncPullRecoveryState.cleared => SyncRecoveryState.none,
              SyncPullRecoveryState.retryableGap =>
                SyncRecoveryState.retryableGap,
              SyncPullRecoveryState.bootstrapRequired =>
                SyncRecoveryState.bootstrapRequired,
              SyncPullRecoveryState.recovering => SyncRecoveryState.recovering,
            };
            expect(facts.isFresh, isTrue, reason: reason);
            expect(facts.recoveryState, expectedRecovery, reason: reason);
            expect(
              facts.firstUnappliedServerSeq,
              stored == null ? isNull : firstUnapplied,
              reason: reason,
            );
            final bool expectedConverged =
                expectedRecovery == SyncRecoveryState.none &&
                facts.firstUnappliedServerSeq == null;
            expect(
              facts.provesNoBlockingWork,
              expectedConverged,
              reason: reason,
            );
            final SyncStatus projected =
                const SyncStatus(
                  linkState: SyncLinkState.linked,
                  pendingOperationCount: 0,
                  openConflictCount: 0,
                  error: SyncErrorKind.none,
                ).projectConvergence(
                  durableFacts: facts,
                  inboundCompleteness: SyncInboundCompleteness.complete,
                  connectivity: SyncConnectivity.online,
                  activity: const SyncActivity.idle(),
                  pendingOperationCount: 0,
                  error: SyncErrorKind.none,
                  currentErrorCode: null,
                  successAtUtcMicros: 4242,
                );
            expect(projected.isUpToDate, expectedConverged, reason: reason);
            expect(
              projected.lastSuccessAtUtcMicros,
              expectedConverged ? 4242 : isNull,
              reason: reason,
            );
            // A synced ratio may never be published while a blocker is durable.
            expect(
              snapshot.inventory
                  .withInboundCompleteness(
                    expectedConverged
                        ? SyncInboundCompleteness.complete
                        : SyncInboundCompleteness.incomplete,
                  )
                  .syncedCount,
              expectedConverged ? isNotNull : isNull,
              reason: reason,
            );
          } finally {
            await db.close();
          }
        }
      }
      expect(generatedCases, 15);
    },
  );
}
