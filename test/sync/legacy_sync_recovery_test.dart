/// Focused and generated tests for legacy stranded-row recovery.
///
/// **Validates: Requirements 1.13, 2.13, 3.3, 3.12**
/// **Validates: Requirements R-GEN-003, R-GEN-005, R-SYNC-003,
/// R-SYNC-004, R-SYNC-006, R-SYNC-008, NFR-MAIN-004, NFR-REL-002,
/// NFR-REL-003, NFR-REL-004**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../helpers/evidence.dart';
import '../helpers/fake_clock.dart';

const String _profileId = 'profile-recovery';
const String _backend = 'supabase';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-LEGACY-RECOVERY-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.9'),
  requirements: <RequirementId>[
    RequirementId('R-GEN-003'),
    RequirementId('R-GEN-005'),
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-SYNC-006'),
    RequirementId('R-SYNC-008'),
    RequirementId('NFR-MAIN-004'),
    RequirementId('NFR-REL-002'),
    RequirementId('NFR-REL-003'),
    RequirementId('NFR-REL-004'),
  ],
);

LegacyRemoteCheckpointProof _proof({
  int epoch = 1,
  int head = 3,
  int protocolVersion = kSyncProtocolVersion,
  int minimumSchemaVersion = 1,
  bool complete = true,
  String fingerprint = 'proof-v1',
}) => LegacyRemoteCheckpointProof(
  epoch: epoch,
  headServerSeq: head,
  protocolVersion: protocolVersion,
  minimumSchemaVersion: minimumSchemaVersion,
  completeFromGenesis: complete,
  inventoryFingerprint: fingerprint,
  changes: <LegacyRemoteChangeProof>[
    for (int seq = 1; seq <= head; seq += 1)
      LegacyRemoteChangeProof(
        operationId: 'op-$seq',
        serverSeq: seq,
        entityType: seq.isEven ? 'task' : 'note',
      ),
  ],
);

List<LegacyAppliedOperationFact> _markers(
  Iterable<int> sequences, {
  int epoch = 1,
}) => <LegacyAppliedOperationFact>[
  for (final int seq in sequences)
    LegacyAppliedOperationFact(operationId: 'op-$seq', epoch: epoch),
];

final class _FakeStore implements LegacySyncRecoveryStore {
  _FakeStore({
    required this.cursor,
    required Iterable<LegacyAppliedOperationFact> markers,
    Iterable<int> queuedEpochs = const <int>[],
    this.outboxInFlight = 0,
    this.journalInFlight = 0,
    this.schemaVersion = 19,
  }) : markers = List<LegacyAppliedOperationFact>.of(markers),
       queuedEpochs = Set<int>.of(queuedEpochs);

  SyncCursor cursor;
  List<LegacyAppliedOperationFact> markers;
  Set<int> queuedEpochs;
  int outboxInFlight;
  int journalInFlight;
  int schemaVersion;
  bool factsTruncated = false;
  bool recoveryRecordUnreadable = false;
  SyncPullRecovery? recovery;

  int applyCalls = 0;
  int clearCalls = 0;
  final List<int> rewindHistory = <int>[];
  final Set<String> deletedMarkers = <String>{};
  final Map<String, Object> preserved = <String, Object>{
    'localRows': <String>['task-local', 'note-local'],
    'receipts': <String>['command-1:stable-result'],
    'tombstones': <String>['deleted-1'],
    'conflicts': <String>['conflict-1'],
    'pendingIntent': <String>['group-1'],
  };

  @override
  Future<LegacyLocalRecoveryFacts> readFacts() async =>
      LegacyLocalRecoveryFacts(
        cursor: cursor,
        appliedOperations: markers,
        queuedEpochs: queuedEpochs,
        outboxInFlightCount: outboxInFlight,
        journalInFlightCount: journalInFlight,
        schemaVersion: schemaVersion,
        factsTruncated: factsTruncated,
        recoveryRecordUnreadable: recoveryRecordUnreadable,
        recovery: recovery,
      );

  @override
  Future<void> apply(LegacyRecoveryMutation mutation) async {
    applyCalls += 1;
    recovery = mutation.record;
    recoveryRecordUnreadable = false;
    if (mutation.resetInterrupted) {
      outboxInFlight = 0;
      journalInFlight = 0;
    }
    if (mutation.appliedOperationIdsToDelete.isNotEmpty) {
      deletedMarkers.addAll(mutation.appliedOperationIdsToDelete);
      markers = markers
          .where(
            (LegacyAppliedOperationFact marker) => !mutation
                .appliedOperationIdsToDelete
                .contains(marker.operationId),
          )
          .toList(growable: false);
    }
    final SyncCursor? rewind = mutation.rewindCursor;
    if (rewind != null) {
      cursor = rewind;
      rewindHistory.add(rewind.serverSeq.value);
    }
  }

  @override
  Future<void> clearRecovery() async {
    clearCalls += 1;
    recovery = null;
    recoveryRecordUnreadable = false;
  }

  void convergeTo(LegacyRemoteCheckpointProof proof) {
    cursor = SyncCursor(
      epoch: SnapshotEpoch(proof.epoch),
      serverSeq: ServerSeq(proof.headServerSeq),
    );
    markers = <LegacyAppliedOperationFact>[
      for (final LegacyRemoteChangeProof change in proof.changes)
        LegacyAppliedOperationFact(
          operationId: change.operationId,
          epoch: proof.epoch,
        ),
    ];
    if (queuedEpochs.isNotEmpty) {
      queuedEpochs = <int>{proof.epoch};
    }
    outboxInFlight = 0;
    journalInFlight = 0;
  }
}

LegacySyncRecoveryCoordinator _coordinator({
  required _FakeStore store,
  required LegacyRecoveryProofLoader loadProof,
  required LegacyRecoveryBootstrap bootstrap,
}) => LegacySyncRecoveryCoordinator(
  store: store,
  loadProof: loadProof,
  bootstrap: bootstrap,
  clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 6)),
  profileId: _profileId,
  backend: _backend,
);

void main() {
  group('legacy stranded-row recovery', () {
    testWithEvidence(
      _evidence('SAFE-REWIND'),
      'rewinds only to the checkpoint immediately before first unapplied row',
      () async {
        final LegacyRemoteCheckpointProof proof = _proof();
        final _FakeStore store = _FakeStore(
          cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(3)),
          markers: _markers(<int>[1, 3]),
        );
        final Map<String, Object> preservedBefore = Map<String, Object>.of(
          store.preserved,
        );
        int pulls = 0;
        int bootstraps = 0;
        final LegacySyncRecoveryReport report =
            await _coordinator(
              store: store,
              loadProof: () async => proof,
              bootstrap: () async {
                bootstraps += 1;
              },
            ).recoverBeforeExchange(
              pull: () async {
                pulls += 1;
                expect(store.cursor.serverSeq.value, 1);
                expect(store.recovery?.state, SyncPullRecoveryState.recovering);
                store.convergeTo(proof);
              },
            );

        expect(store.rewindHistory, <int>[1]);
        expect(store.deletedMarkers, contains('op-3'));
        expect(pulls, 1);
        expect(bootstraps, 0);
        expect(report.rewindCount, 1);
        expect(
          report.reasons,
          contains(LegacySyncRecoveryReason.cursorBeyondUnapplied),
        );
        expect(store.recovery, isNull);
        expect(store.preserved, preservedBefore);
      },
    );

    testWithEvidence(
      _evidence('FORCED-BOOTSTRAP'),
      'retention expiry forces verified bootstrap before pull or push',
      () async {
        LegacyRemoteCheckpointProof proof = _proof(
          complete: false,
          fingerprint: 'retention-gap',
        );
        final _FakeStore store = _FakeStore(
          cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(3)),
          markers: _markers(<int>[1, 2, 3]),
        );
        int pulls = 0;
        int bootstraps = 0;
        final LegacySyncRecoveryReport report =
            await _coordinator(
              store: store,
              loadProof: () async => proof,
              bootstrap: () async {
                bootstraps += 1;
                expect(
                  store.recovery?.state,
                  SyncPullRecoveryState.bootstrapRequired,
                );
                proof = _proof(fingerprint: 'post-bootstrap');
                store.convergeTo(proof);
              },
            ).recoverBeforeExchange(
              pull: () async {
                pulls += 1;
              },
            );

        expect(bootstraps, 1);
        expect(pulls, 0);
        expect(report.bootstrapCount, 1);
        expect(
          report.reasons,
          contains(LegacySyncRecoveryReason.retentionExpired),
        );
        expect(store.cursor.epoch.value, 1);
        expect(store.recovery, isNull);
      },
    );

    testWithEvidence(
      _evidence('STALE-ZERO-EPOCH'),
      'zero-epoch queued intent on a later epoch bootstraps and rebases',
      () async {
        final LegacyRemoteCheckpointProof proof = _proof(epoch: 7);
        final _FakeStore store = _FakeStore(
          cursor: SyncCursor(epoch: SnapshotEpoch(7), serverSeq: ServerSeq(3)),
          markers: _markers(<int>[1, 2, 3], epoch: 7),
          queuedEpochs: <int>{0},
        );
        int bootstraps = 0;
        final LegacySyncRecoveryReport report = await _coordinator(
          store: store,
          loadProof: () async => proof,
          bootstrap: () async {
            bootstraps += 1;
            store.convergeTo(proof);
          },
        ).recoverBeforeExchange(pull: () async {});

        expect(bootstraps, 1);
        expect(store.queuedEpochs, <int>{7});
        expect(
          report.reasons,
          contains(LegacySyncRecoveryReason.staleQueuedEpoch),
        );
      },
    );

    testWithEvidence(
      _evidence('INTERRUPTED-IN-FLIGHT'),
      'interrupted journal and outbox rows return to pending idempotently',
      () async {
        final LegacyRemoteCheckpointProof proof = _proof(head: 0);
        final _FakeStore store = _FakeStore(
          cursor: SyncCursor(
            epoch: SnapshotEpoch(1),
            serverSeq: ServerSeq.zero,
          ),
          markers: const <LegacyAppliedOperationFact>[],
          queuedEpochs: <int>{1},
          outboxInFlight: 2,
          journalInFlight: 1,
        );
        int sideEffects = 0;
        final LegacySyncRecoveryReport first =
            await _coordinator(
              store: store,
              loadProof: () async => proof,
              bootstrap: () async {
                sideEffects += 1;
              },
            ).recoverBeforeExchange(
              pull: () async {
                sideEffects += 1;
              },
            );
        final LegacySyncRecoveryReport second =
            await _coordinator(
              store: store,
              loadProof: () async => proof,
              bootstrap: () async {
                sideEffects += 1;
              },
            ).recoverBeforeExchange(
              pull: () async {
                sideEffects += 1;
              },
            );

        expect(first.interruptedResetCount, 1);
        expect(second.interruptedResetCount, 0);
        expect(store.outboxInFlight, 0);
        expect(store.journalInFlight, 0);
        expect(sideEffects, 0);
      },
    );

    testWithEvidence(
      _evidence('OBSOLETE-DEDUPE'),
      'obsolete dedupe markers clear without deleting current markers',
      () async {
        final LegacyRemoteCheckpointProof proof = _proof(head: 1);
        final _FakeStore store = _FakeStore(
          cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(1)),
          markers: <LegacyAppliedOperationFact>[
            ..._markers(<int>[1]),
            const LegacyAppliedOperationFact(
              operationId: 'retired-op',
              epoch: 0,
            ),
          ],
        );
        await _coordinator(
          store: store,
          loadProof: () async => proof,
          bootstrap: () async {},
        ).recoverBeforeExchange(pull: () async {});

        expect(store.deletedMarkers, <String>{'retired-op'});
        expect(
          store.markers.map(
            (LegacyAppliedOperationFact marker) => marker.operationId,
          ),
          <String>['op-1'],
        );
        expect(store.recovery, isNull);
      },
    );

    testWithEvidence(
      _evidence('WIRE-SCHEMA-COMPATIBILITY'),
      'incompatible wire and schema proofs each force verified bootstrap',
      () async {
        LegacyRemoteCheckpointProof wireProof = _proof(protocolVersion: 1);
        final _FakeStore wireStore = _FakeStore(
          cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(3)),
          markers: _markers(<int>[1, 2, 3]),
        );
        int wireBootstraps = 0;
        await _coordinator(
          store: wireStore,
          loadProof: () async => wireProof,
          bootstrap: () async {
            wireBootstraps += 1;
            wireProof = _proof(fingerprint: 'wire-v2');
            wireStore.convergeTo(wireProof);
          },
        ).recoverBeforeExchange(pull: () async {});

        LegacyRemoteCheckpointProof schemaProof = _proof(
          minimumSchemaVersion: 19,
        );
        final _FakeStore schemaStore = _FakeStore(
          cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(3)),
          markers: _markers(<int>[1, 2, 3]),
          schemaVersion: 18,
        );
        int schemaBootstraps = 0;
        await _coordinator(
          store: schemaStore,
          loadProof: () async => schemaProof,
          bootstrap: () async {
            schemaBootstraps += 1;
            schemaStore.schemaVersion = 19;
            schemaProof = _proof(fingerprint: 'schema-19');
            schemaStore.convergeTo(schemaProof);
          },
        ).recoverBeforeExchange(pull: () async {});

        expect(wireBootstraps, 1);
        expect(schemaBootstraps, 1);
      },
    );

    testWithEvidence(
      _evidence('RESTART-IDEMPOTENCE'),
      'crash after rewind resumes from durable recovery on next restart',
      () async {
        final LegacyRemoteCheckpointProof proof = _proof();
        final _FakeStore store = _FakeStore(
          cursor: SyncCursor(epoch: SnapshotEpoch(1), serverSeq: ServerSeq(3)),
          markers: _markers(<int>[1, 3]),
        );
        final LegacySyncRecoveryCoordinator first = _coordinator(
          store: store,
          loadProof: () async => proof,
          bootstrap: () async {},
        );
        await expectLater(
          first.recoverBeforeExchange(
            pull: () async {
              throw StateError('simulated crash');
            },
          ),
          throwsStateError,
        );
        expect(store.cursor.serverSeq.value, 1);
        expect(store.recovery, isNotNull);

        final LegacySyncRecoveryCoordinator restarted = _coordinator(
          store: store,
          loadProof: () async => proof,
          bootstrap: () async {},
        );
        await restarted.recoverBeforeExchange(
          pull: () async => store.convergeTo(proof),
        );
        await restarted.recoverBeforeExchange(pull: () async {});

        expect(store.rewindHistory, <int>[1]);
        expect(store.cursor.serverSeq.value, 3);
        expect(store.recovery, isNull);
      },
    );

    testWithEvidence(
      _evidence('GENERATED-IDEMPOTENCE'),
      'generated cursor holes recover once without data loss or duplication',
      () async {
        // Property 5/9 strategy: deterministic heads and first-unapplied
        // positions, with arbitrary later markers representing legacy partial
        // application. **Validates: Requirements 1.13, 2.13, 3.3, 3.12**
        for (int seed = 0; seed < 96; seed += 1) {
          final Random random = Random(seed);
          final int head = 1 + random.nextInt(24);
          final int firstUnapplied = 1 + random.nextInt(head);
          final LegacyRemoteCheckpointProof proof = _proof(
            head: head,
            fingerprint: 'seed-$seed',
          );
          final List<int> applied = <int>[
            for (int seq = 1; seq <= head; seq += 1)
              if (seq != firstUnapplied) seq,
          ];
          final _FakeStore store = _FakeStore(
            cursor: SyncCursor(
              epoch: SnapshotEpoch(1),
              serverSeq: ServerSeq(head),
            ),
            markers: _markers(applied),
          );
          final Map<String, Object> preservedBefore = Map<String, Object>.of(
            store.preserved,
          );
          int pulls = 0;
          final LegacySyncRecoveryCoordinator coordinator = _coordinator(
            store: store,
            loadProof: () async => proof,
            bootstrap: () async {
              fail('complete retained proof must choose rewind; seed=$seed');
            },
          );
          await coordinator.recoverBeforeExchange(
            pull: () async {
              pulls += 1;
              store.convergeTo(proof);
            },
          );
          await coordinator.recoverBeforeExchange(pull: () async {});

          expect(store.rewindHistory, <int>[
            firstUnapplied - 1,
          ], reason: 'seed=$seed');
          expect(pulls, 1, reason: 'seed=$seed');
          expect(store.cursor.serverSeq.value, head, reason: 'seed=$seed');
          expect(
            store.markers.map(
              (LegacyAppliedOperationFact marker) => marker.operationId,
            ),
            hasLength(head),
            reason: 'seed=$seed',
          );
          expect(store.preserved, preservedBefore, reason: 'seed=$seed');
          expect(store.recovery, isNull, reason: 'seed=$seed');
        }
      },
    );
  });
}
