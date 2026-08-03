/// Sealed push/pull envelope integration tests (R-SYNC-002, R-SYNC-007).
///
/// The sealer and the replication manifest both filter the payload, and the
/// **order matters**. Projection must run first so a local-only field is
/// *dropped*, not sealed: sealing first would ship ciphertext for a field the
/// manifest says never crosses the wire at all, leaking both its existence and
/// its size. That ordering is asserted here rather than left to the reading of
/// the implementation.
///
/// These tests also pin that the whole feature is **opt-in**: a builder with no
/// sealer produces byte-identical output to the pre-sealing behaviour, so an
/// account that never enabled content encryption is unaffected and its existing
/// unsealed server rows stay readable by it.
///
/// **Validates: Requirements R-SYNC-001, R-SYNC-002, R-SYNC-007**
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/content_sealing_gate.dart';
import 'package:forge/features/sync/application/sync_content_sealer.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_envelope.dart';
import 'package:forge/features/sync/domain/replication_manifest.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_sync_content_cipher.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-SEALED-PUSH-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

const String _localProfile = 'profile-local-1';
const String _remoteProfile = 'profile-remote-1';

SyncContentSealer _sealer() {
  final Random random = Random(11);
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

/// A manifest where `note` is replicated but its `content_hash` is local-only —
/// the real Forge classification, and exactly the case the ordering must handle.
ReplicationManifest _manifest() => ReplicationManifest(<ManifestEntry>[
  ManifestEntry(
    entityType: 'note',
    field: kManifestFieldWildcard,
    replicationClass: ReplicationClass.replicated,
    introducedVersion: 2,
  ),
  ManifestEntry(
    entityType: 'note',
    field: 'content_hash',
    replicationClass: ReplicationClass.localOnly,
    introducedVersion: 2,
  ),
]);

SyncIdentityTranslator _translator() => SyncIdentityTranslator(
  SyncProfileLink(
    localProfileId: ProfileId(_localProfile),
    backend: 'supabase',
    ownerUserId: OwnerUserId('owner-1'),
    remoteProfileId: RemoteProfileId(_remoteProfile),
    state: SyncLinkState.linked,
  ),
);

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
      payload: <String, Object?>{
        'id': 'note-1',
        'title': 'Therapy notes',
        'body': 'Session on the 3rd went badly',
        'content_hash': 'LOCAL-ONLY-HASH-VALUE',
        'created_at_utc': '2026-08-02T12:00:00Z',
      },
    ),
  ],
);

PushBatch _push({SyncContentSealer? sealer}) =>
    PushEnvelopeBuilder(
      translator: _translator(),
      manifest: _manifest(),
      sealing: sealer == null ? null : ContentSealingGate.active(sealer),
    ).build(
      localProfileId: ProfileId(_localProfile),
      deviceId: 'device-1',
      epoch: SnapshotEpoch(3),
      groups: <SemanticGroup>[_group()],
    );

void main() {
  group('projection runs before sealing', () {
    testWithEvidence(
      _evidence('LOCAL-ONLY-DROPPED-NOT-SEALED', <String>[
        'R-SYNC-002',
        'R-SYNC-007',
      ]),
      'a local-only field is dropped entirely rather than shipped as ciphertext',
      () {
        final PushBatch batch = _push(sealer: _sealer());
        final Map<String, Object?> payload =
            batch.groups.single.operations.single.payload;

        expect(
          payload.containsKey('content_hash'),
          isFalse,
          reason:
              'Sealing before projecting would ship an envelope here, leaking '
              'that the field exists and roughly how large it is, for a field '
              'the manifest says never crosses the wire.',
        );
        expect(jsonEncode(payload), isNot(contains('LOCAL-ONLY-HASH-VALUE')));
      },
    );

    testWithEvidence(
      _evidence('REPLICATED-CONTENT-SEALED', <String>['R-SYNC-007']),
      'replicated content survives projection and is then sealed',
      () {
        final PushBatch batch = _push(sealer: _sealer());
        final Map<String, Object?> payload =
            batch.groups.single.operations.single.payload;
        final String wire = jsonEncode(payload);

        expect(SyncContentEnvelope.isEnvelope(payload['title']), isTrue);
        expect(SyncContentEnvelope.isEnvelope(payload['body']), isTrue);
        expect(wire, isNot(contains('Therapy notes')));
        expect(wire, isNot(contains('went badly')));
      },
    );

    testWithEvidence(
      _evidence('STRUCTURE-STILL-LEGIBLE', <String>['R-SYNC-004']),
      'identity and timestamps stay legible so the server can still merge',
      () {
        final Map<String, Object?> payload = _push(
          sealer: _sealer(),
        ).groups.single.operations.single.payload;

        expect(payload['id'], 'note-1');
        expect(payload['created_at_utc'], '2026-08-02T12:00:00Z');
      },
    );

    testWithEvidence(
      _evidence('IDENTITY-TRANSLATED', <String>['R-SYNC-001']),
      'sealing does not disturb local-to-remote identity translation',
      () {
        final PushBatch batch = _push(sealer: _sealer());

        expect(batch.remoteProfileId.value, _remoteProfile);
        expect(batch.deviceId, 'device-1');
        expect(batch.snapshotEpoch.value, 3);
      },
    );
  });

  group('sealing is opt-in', () {
    testWithEvidence(
      _evidence('NO-SEALER-UNCHANGED', <String>['R-SYNC-002', 'R-SYNC-007']),
      'without a sealer the wire is exactly the pre-sealing payload',
      () {
        final PushBatch batch = _push();
        final Map<String, Object?> payload =
            batch.groups.single.operations.single.payload;

        expect(payload['title'], 'Therapy notes');
        expect(payload['body'], 'Session on the 3rd went badly');
        expect(payload.containsKey('content_hash'), isFalse);
        expect(
          PushEnvelopeBuilder(
            translator: _translator(),
            manifest: _manifest(),
          ).sealsContent,
          isFalse,
        );
      },
    );

    testWithEvidence(
      _evidence('BUILDER-REPORTS-MODE', <String>['R-SYNC-007']),
      'the builder and translator report whether they seal, so the trust '
      'disclosure cannot disagree with the wire',
      () {
        expect(
          PushEnvelopeBuilder(
            translator: _translator(),
            manifest: _manifest(),
            sealing: ContentSealingGate.active(_sealer()),
          ).sealsContent,
          isTrue,
        );
        expect(
          PullTranslator(
            _translator(),
            sealing: ContentSealingGate.active(_sealer()),
          ).opensSealedContent,
          isTrue,
        );
        expect(PullTranslator(_translator()).opensSealedContent, isFalse);
      },
    );
  });

  group('inbound opening', () {
    testWithEvidence(
      _evidence('PULL-ROUNDTRIP', <String>['R-SYNC-007']),
      'a sealed group pushed out opens back to the projected plaintext',
      () {
        final SyncContentSealer sealer = _sealer();
        final SemanticGroup sealed = _push(sealer: sealer).groups.single;

        final SemanticGroup opened = PullTranslator(
          _translator(),
          sealing: ContentSealingGate.active(sealer),
        ).openGroup(sealed);

        final Map<String, Object?> payload = opened.operations.single.payload;
        expect(payload['title'], 'Therapy notes');
        expect(payload['body'], 'Session on the 3rd went badly');
        expect(payload['id'], 'note-1');
        expect(
          payload.containsKey('content_hash'),
          isFalse,
          reason: 'The dropped local-only field must not reappear.',
        );
      },
    );

    testWithEvidence(
      _evidence('PULL-WITHOUT-SEALER-PASSTHROUGH', <String>['R-SYNC-007']),
      'a translator with no sealer leaves an unsealed group untouched',
      () {
        final SemanticGroup plain = _push().groups.single;

        final SemanticGroup opened = PullTranslator(
          _translator(),
        ).openGroup(plain);

        expect(opened.operations.single.payload['title'], 'Therapy notes');
      },
    );

    testWithEvidence(
      _evidence('PULL-FAILS-CLOSED', <String>['R-SYNC-007']),
      'a sealed group opened with the wrong key throws instead of writing an '
      'envelope into a domain field',
      () {
        final SemanticGroup sealed = _push(sealer: _sealer()).groups.single;
        final Random other = Random(999);
        final SyncContentSealer wrongKey = SyncContentSealer(
          cipher: PointyCastleSyncContentCipher(),
          key: SyncContentKey(
            keyId: 'kid-1',
            material: Uint8List.fromList(
              List<int>.generate(
                SyncContentKey.requiredLength,
                (_) => other.nextInt(256),
              ),
            ),
          ),
        );

        expect(
          () => PullTranslator(
            _translator(),
            sealing: ContentSealingGate.active(wrongKey),
          ).openGroup(sealed),
          throwsA(isA<SyncContentCipherException>()),
          reason:
              'Falling back to plaintext would write a JSON envelope into a '
              'typed column and corrupt the local database.',
        );
      },
    );
  });
}
