/// Additional coverage for link/adoption: the staged-merge handle's rebase
/// preview counters and the exception's diagnostic string
/// (R-SYNC-001, R-SYNC-006).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/application/bootstrap/command_quiescence_gate.dart';
import 'package:forge/features/sync/application/bootstrap/journal_replay_rebaser.dart';
import 'package:forge/features/sync/application/bootstrap/link_adoption_service.dart';
import 'package:forge/features/sync/application/bootstrap/sync_bootstrap_coordinator.dart';
import 'package:forge/features/sync/domain/bootstrap/link_preview.dart';
import 'package:forge/features/sync/domain/bootstrap/local_inventory.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';

import '../../helpers/evidence.dart';
import 'bootstrap_fakes.dart';

EvidenceMetadata _evidence(
  String suffix, {
  List<String> requirements = const <String>['R-SYNC-001'],
}) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-BOOTSTRAP-ADOPTION-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.5'),
  requirements: requirements
      .map((String id) => RequirementId(id))
      .toList(growable: false),
);

final OwnerUserId _owner = OwnerUserId('owner-1');
const String _backend = 'supabase';

ManifestDigest _digest(int count, String hash) =>
    ManifestDigest(protocolVersion: 2, entityCount: count, rootHash: hash);

RemoteProfileSnapshot _remoteProfile() => RemoteProfileSnapshot(
  remoteProfileId: RemoteProfileId('profile-a'),
  ownerUserId: _owner,
  epoch: 7,
  watermark: 100,
  digest: _digest(5, 'remote'),
);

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
  group('StagedMergeHandle rebase preview counters', () {
    testWithEvidence(
      _evidence(
        'HANDLE-EXPOSES-GROUP-AND-CONFLICT-COUNTS',
        requirements: <String>['R-SYNC-001', 'R-SYNC-006'],
      ),
      'the staged-merge handle surfaces the new-epoch-group and durable-'
      'conflict counts before the user confirms',
      () async {
        final FakeRemoteBootstrapGateway gateway = FakeRemoteBootstrapGateway(
          remoteProfile: _remoteProfile(),
        );
        final SyncBootstrapCoordinator coordinator = SyncBootstrapCoordinator(
          gate: CommandQuiescenceGate(),
          inventory: FakeLocalGenerationInventory(
            LocalInventory(
              commitSeq: 4,
              pendingCommands: <PendingCommandRecord>[
                _pending('clean', 1),
                _pending('conflict', 2, baseRowVersion: 2),
              ],
            ),
          ),
          stagedBuilder: FakeStagedGenerationBuilder(
            baseVersions: <String, int>{'task:entity-conflict': 5},
          ),
          rebaser: const JournalReplayRebaser(),
          gateway: gateway,
          verifier: FakeManifestVerifier(),
        );
        final LinkAdoptionService service = LinkAdoptionService(
          coordinator: coordinator,
          gateway: gateway,
          linkStore: InMemorySyncProfileLinkStore(),
          localDigest: FakeLocalManifestDigestSource(_digest(3, 'local')),
          auth: FakeAuthSessionController(),
        );

        final StagedMergeHandle handle = await service.stageMerge(
          owner: _owner,
          localProfile: ProfileId('profile-b'),
          backend: _backend,
        );

        expect(handle.remoteProfileId.value, 'profile-a');
        expect(handle.newEpochGroupCount, 1);
        expect(handle.durableConflictCount, 1);

        await handle.cancel();
      },
    );
  });

  group('LinkAdoptionException', () {
    testWithEvidence(
      _evidence('TO-STRING-CARRIES-REASON'),
      'the exception string carries its reason for diagnostics',
      () {
        const LinkAdoptionException error = LinkAdoptionException(
          'account swap detected',
        );
        expect(error.reason, 'account swap detected');
        expect(
          error.toString(),
          'LinkAdoptionException: account swap detected',
        );
      },
    );
  });
}
