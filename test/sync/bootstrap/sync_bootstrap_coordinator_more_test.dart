/// Additional coverage for the bootstrap session's rebase-preview counters:
/// the new-epoch-group and durable-conflict tallies a staged merge presents
/// before deciding to activate (R-SYNC-006).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/bootstrap/command_quiescence_gate.dart';
import 'package:forge/features/sync/application/bootstrap/journal_replay_rebaser.dart';
import 'package:forge/features/sync/application/bootstrap/sync_bootstrap_coordinator.dart';
import 'package:forge/features/sync/domain/bootstrap/bootstrap_phase.dart';
import 'package:forge/features/sync/domain/bootstrap/local_inventory.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';

import '../../helpers/evidence.dart';
import 'bootstrap_fakes.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-BOOTSTRAP-COORDINATOR-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.5'),
  requirements: <RequirementId>[RequirementId('R-SYNC-006')],
);

final ProfileId _profile = ProfileId('profile-b');
final RemoteProfileId _remote = RemoteProfileId('profile-a');

PendingCommandRecord _pending(
  String id,
  int commitSeq, {
  int? baseRowVersion,
}) => PendingCommandRecord(
  commandId: id,
  commitSeq: commitSeq,
  commandType: 'task.update',
  entityType: 'task',
  entityId: 'entity-$id',
  canonicalPayload: '{"id":"$id"}',
  originalResultCode: 'ok',
  originalPayloadVersion: 1,
  baseRowVersion: baseRowVersion,
);

void main() {
  group('BootstrapSession rebase preview counters', () {
    testWithEvidence(
      _evidence('COUNTS-NEW-EPOCH-GROUPS-AND-CONFLICTS'),
      'the paused session reports its new-epoch-group and durable-conflict '
      'counts from the rebase results',
      () async {
        // "clean" applies against an empty staged base -> new-epoch group.
        // "conflict" diverges from the staged base version -> durable conflict.
        final FakeStagedGenerationBuilder builder = FakeStagedGenerationBuilder(
          baseVersions: <String, int>{'task:entity-conflict': 5},
        );
        final SyncBootstrapCoordinator coordinator = SyncBootstrapCoordinator(
          gate: CommandQuiescenceGate(),
          inventory: FakeLocalGenerationInventory(
            LocalInventory(
              commitSeq: 12,
              pendingCommands: <PendingCommandRecord>[
                _pending('clean', 1),
                _pending('conflict', 2, baseRowVersion: 2),
              ],
            ),
          ),
          stagedBuilder: builder,
          rebaser: const JournalReplayRebaser(),
          gateway: FakeRemoteBootstrapGateway(),
          verifier: FakeManifestVerifier(),
        );

        final BootstrapSession session = await coordinator.begin(
          profile: _profile,
          remoteProfileId: _remote,
          serverEpoch: 3,
          watermark: 0,
          trigger: BootstrapTrigger.stagedMerge,
        );

        expect(session.rebaseResults.length, 2);
        expect(session.newEpochGroupCount, 1);
        expect(session.durableConflictCount, 1);

        await session.cancel();
      },
    );
  });
}
