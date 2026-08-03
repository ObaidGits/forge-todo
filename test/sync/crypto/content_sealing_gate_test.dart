/// Content sealing gate and transition tests (R-SYNC-006, R-SYNC-007).
///
/// The bug these tests exist to prevent: treating "sealing is off" and "sealing is
/// on but the key is locked" as the same state. Both look like `sealer == null`,
/// and the wrong branch uploads cleartext for an account the user believes is
/// protected. Nothing throws, nothing looks wrong, and the operator gets readable
/// content.
///
/// They also pin the honesty rule for the mixed state. Enabling sealing does not
/// retroactively seal history, so an account that flips the switch and does nothing
/// else has sealed new writes and readable history. Calling that "encrypted" would
/// be the most damaging overstatement available, because it is wrong about exactly
/// the data the user cares most about.
///
/// **Validates: Requirements R-SYNC-006, R-SYNC-007**
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/content_sealing_gate.dart';
import 'package:forge/features/sync/application/sync_content_sealer.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/crypto/content_seal_transition.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_sync_content_cipher.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-SEALGATE-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

SyncContentSealer _sealer() {
  final Random random = Random(4);
  return SyncContentSealer(
    cipher: PointyCastleSyncContentCipher(),
    key: SyncContentKey(
      keyId: 'kid-1',
      material: Uint8List.fromList(
        List<int>.generate(
          SyncContentKey.requiredLength,
          (_) => random.nextInt(256),
        ),
      ),
    ),
  );
}

SyncIdentityTranslator _translator() => SyncIdentityTranslator(
  SyncProfileLink(
    localProfileId: ProfileId('profile-local-1'),
    backend: 'supabase',
    ownerUserId: OwnerUserId('owner-1'),
    remoteProfileId: RemoteProfileId('profile-remote-1'),
    state: SyncLinkState.linked,
  ),
);

ReplicationManifest _manifest() => ReplicationManifest(<ManifestEntry>[
  ManifestEntry(
    entityType: 'note',
    field: kManifestFieldWildcard,
    replicationClass: ReplicationClass.replicated,
    introducedVersion: 2,
  ),
]);

SemanticGroup _group() => SemanticGroup(
  groupId: 'group-1',
  snapshotEpoch: 3,
  operations: <SyncOperation>[
    SyncOperation(
      operationId: 'op-1',
      index: 0,
      entityType: 'note',
      entityId: 'note-1',
      kind: SyncOperationKind.insert,
      payload: <String, Object?>{'id': 'note-1', 'title': 'Private'},
    ),
  ],
);

PushBatch _build(ContentSealingGate? gate) =>
    PushEnvelopeBuilder(
      translator: _translator(),
      manifest: _manifest(),
      sealing: gate,
    ).build(
      localProfileId: ProfileId('profile-local-1'),
      deviceId: 'device-1',
      epoch: SnapshotEpoch(3),
      groups: <SemanticGroup>[_group()],
    );

void main() {
  group('locked is not the same as off', () {
    testWithEvidence(
      _evidence('OFF-PUSHES-CLEARTEXT', <String>['R-SYNC-007']),
      'an account that never enabled sealing pushes cleartext, as before',
      () {
        final ContentSealingGate gate = ContentSealingGate.off();

        expect(gate.isEnabledForAccount, isFalse);
        expect(gate.isSealing, isFalse);
        expect(gate.isEnabledButLocked, isFalse);
        expect(gate.blocksPush, isFalse);
        expect(
          _build(gate).groups.single.operations.single.payload['title'],
          'Private',
        );
      },
    );

    testWithEvidence(
      _evidence('LOCKED-BLOCKS-PUSH', <String>['R-SYNC-007']),
      'a sealed account with a locked key REFUSES to push instead of '
      'downgrading to cleartext',
      () {
        final ContentSealingGate gate = ContentSealingGate()
          ..markEnabledForAccount();

        expect(gate.isEnabledForAccount, isTrue);
        expect(gate.isSealing, isFalse);
        expect(gate.isEnabledButLocked, isTrue);
        expect(gate.blocksPush, isTrue);
        expect(
          () => _build(gate),
          throwsA(isA<ContentSealingLockedException>()),
          reason:
              'Pushing here would hand the operator content the user believes '
              'is protected, with nothing looking wrong.',
        );
      },
    );

    testWithEvidence(
      _evidence('UNLOCKED-SEALS', <String>['R-SYNC-007']),
      'unlocking makes sealing live and the payload becomes ciphertext',
      () {
        final ContentSealingGate gate = ContentSealingGate()
          ..markEnabledForAccount()
          ..unlock(_sealer());

        expect(gate.isSealing, isTrue);
        expect(gate.blocksPush, isFalse);
        expect(
          _build(gate).groups.single.operations.single.payload['title'],
          isNot('Private'),
        );
      },
    );

    testWithEvidence(
      _evidence('RELOCK-BLOCKS-AGAIN', <String>['R-SYNC-007']),
      'locking on app-lock drops the key and blocks the next push',
      () {
        final ContentSealingGate gate = ContentSealingGate.active(_sealer())
          ..lock();

        expect(gate.isEnabledForAccount, isTrue);
        expect(gate.sealer, isNull);
        expect(gate.blocksPush, isTrue);
        expect(
          () => _build(gate),
          throwsA(isA<ContentSealingLockedException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('DISABLE-STOPS-BLOCKING', <String>['R-SYNC-007']),
      'disabling for the account stops blocking and returns to cleartext',
      () {
        final ContentSealingGate gate = ContentSealingGate.active(_sealer())
          ..disableForAccount();

        expect(gate.isEnabledForAccount, isFalse);
        expect(gate.blocksPush, isFalse);
        expect(
          _build(gate).groups.single.operations.single.payload['title'],
          'Private',
        );
      },
    );

    testWithEvidence(
      _evidence('NULL-GATE-IS-OFF', <String>['R-SYNC-007']),
      'no gate at all behaves exactly like the pre-sealing build',
      () {
        expect(
          _build(null).groups.single.operations.single.payload['title'],
          'Private',
        );
      },
    );

    testWithEvidence(
      _evidence('LOCKED-BLOCKS-PULL', <String>['R-SYNC-007']),
      'a locked key also refuses to apply an inbound page it cannot open',
      () {
        final ContentSealingGate gate = ContentSealingGate()
          ..markEnabledForAccount();

        expect(
          () =>
              PullTranslator(_translator(), sealing: gate).openGroup(_group()),
          throwsA(isA<ContentSealingLockedException>()),
        );
      },
    );
  });

  group('the mixed state may not be called protected', () {
    testWithEvidence(
      _evidence('MIXED-NEEDS-RESEAL', <String>['R-SYNC-006', 'R-SYNC-007']),
      'sealing on with unsealed history is mixed, needs a bootstrap, and may not '
      'claim protection',
      () {
        const ContentSealTransition transition = ContentSealTransition(
          sealingEnabled: true,
          serverHasUnsealedRows: true,
          serverHasSealedRows: true,
        );

        expect(transition.consistency, ContentSealConsistency.mixedNeedsReseal);
        expect(transition.requiresBootstrap, isTrue);
        expect(
          transition.mayClaimContentProtected,
          isFalse,
          reason:
              'The history is still readable, so telling the user their content '
              'is protected would be wrong about the data they care most about.',
        );
      },
    );

    testWithEvidence(
      _evidence('CONSISTENT-SEALED', <String>['R-SYNC-007']),
      'sealing on with no unsealed rows may claim protection and needs no '
      'bootstrap',
      () {
        const ContentSealTransition transition = ContentSealTransition(
          sealingEnabled: true,
          serverHasUnsealedRows: false,
          serverHasSealedRows: true,
        );

        expect(transition.consistency, ContentSealConsistency.consistentSealed);
        expect(transition.mayClaimContentProtected, isTrue);
        expect(transition.requiresBootstrap, isFalse);
      },
    );

    testWithEvidence(
      _evidence('CONSISTENT-UNSEALED', <String>['R-SYNC-007']),
      'the transport-only default is consistent and claims nothing',
      () {
        expect(
          ContentSealTransition.freshAccount.consistency,
          ContentSealConsistency.consistentUnsealed,
        );
        expect(
          ContentSealTransition.freshAccount.mayClaimContentProtected,
          isFalse,
        );
        expect(ContentSealTransition.freshAccount.requiresBootstrap, isFalse);
      },
    );

    testWithEvidence(
      _evidence('DISABLE-MUST-RETAIN-KEY', <String>['R-SYNC-007']),
      'turning sealing off while sealed rows remain requires keeping the key',
      () {
        const ContentSealTransition transition = ContentSealTransition(
          sealingEnabled: false,
          serverHasUnsealedRows: false,
          serverHasSealedRows: true,
        );

        expect(
          transition.consistency,
          ContentSealConsistency.mixedNeedsUnsealReupload,
        );
        expect(
          transition.mustRetainKeyDespiteDisable,
          isTrue,
          reason:
              'Discarding the key here makes that data permanently unreadable; '
              'the switch was meant to reduce protection, not destroy data.',
        );
        expect(transition.requiresBootstrap, isTrue);
      },
    );

    testWithEvidence(
      _evidence('NO-KEY-RETENTION-WHEN-CLEAN', <String>['R-SYNC-007']),
      'with no sealed rows left, disabling need not retain the key',
      () {
        const ContentSealTransition transition = ContentSealTransition(
          sealingEnabled: false,
          serverHasUnsealedRows: true,
          serverHasSealedRows: false,
        );

        expect(transition.mustRetainKeyDespiteDisable, isFalse);
        expect(
          transition.consistency,
          ContentSealConsistency.consistentUnsealed,
        );
      },
    );

    testWithEvidence(
      _evidence('COPYWITH', <String>['R-SYNC-007']),
      'copyWith models the moment sealing is switched on over existing history',
      () {
        const ContentSealTransition before = ContentSealTransition(
          sealingEnabled: false,
          serverHasUnsealedRows: true,
          serverHasSealedRows: false,
        );

        final ContentSealTransition after = before.copyWith(
          sealingEnabled: true,
        );

        expect(before.mayClaimContentProtected, isFalse);
        expect(after.consistency, ContentSealConsistency.mixedNeedsReseal);
        expect(after.mayClaimContentProtected, isFalse);
        expect(after.requiresBootstrap, isTrue);
      },
    );
  });
}
