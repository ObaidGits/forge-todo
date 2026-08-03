/// Sync content sealing tests (R-SYNC-002, R-SYNC-004, R-SYNC-007).
///
/// Sealing has to hold two promises that pull against each other: the operator
/// must not be able to read content, and the server must still be able to perform
/// the disjoint-field merge `R-SYNC-004` requires. These tests assert both halves
/// explicitly, plus the fail-closed behaviour that keeps a decrypt failure from
/// becoming local data corruption.
///
/// The assertions are deliberately about **absolute observable bytes** — "this
/// plaintext does not appear anywhere in the wire payload" — rather than about
/// whether a seal method was called. A round-trip-only test would pass against a
/// sealer that returned its input unchanged.
///
/// **Validates: Requirements R-SYNC-002, R-SYNC-004, R-SYNC-007**
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/sync_content_sealer.dart';
import 'package:forge/features/sync/domain/crypto/content_field_policy.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_envelope.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_sync_content_cipher.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-SEAL-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

SyncContentKey _key({String keyId = 'kid-1', int seed = 7}) {
  final Random random = Random(seed);
  return SyncContentKey(
    keyId: keyId,
    material: Uint8List.fromList(
      List<int>.generate(
        SyncContentKey.requiredLength,
        (_) => random.nextInt(256),
      ),
    ),
  );
}

SyncContentSealer _sealer({String keyId = 'kid-1', int seed = 7}) =>
    SyncContentSealer(
      cipher: PointyCastleSyncContentCipher(),
      key: _key(keyId: keyId, seed: seed),
    );

SyncOperation _operation({
  SyncOperationKind kind = SyncOperationKind.insert,
  Map<String, Object?>? payload,
  List<String> changedFields = const <String>[],
}) => SyncOperation(
  operationId: 'op-1',
  index: 0,
  entityType: 'task',
  entityId: 'task-1',
  kind: kind,
  payload:
      payload ??
      <String, Object?>{
        'id': 'task-1',
        'life_area_id': 'area-1',
        'title': 'Buy insulin',
        'notes': 'Pharmacy on 5th, ask for the 100 unit pen',
        'position': 3,
        'created_at_utc': '2026-08-02T12:00:00Z',
      },
  changedFields: changedFields,
);

void main() {
  group('content is unreadable on the wire', () {
    testWithEvidence(
      _evidence('CONTENT-ABSENT', <String>['R-SYNC-007']),
      'no sealed plaintext appears anywhere in the serialized payload',
      () {
        final SyncOperation sealed = _sealer().sealOperation(_operation());
        // Serialize the way the transport would, then search the actual bytes.
        // Asserting on the map alone would miss a value nested inside a string.
        final String wire = jsonEncode(sealed.payload);

        expect(wire, isNot(contains('Buy insulin')));
        expect(wire, isNot(contains('Pharmacy')));
        expect(wire, isNot(contains('100 unit pen')));
        expect(wire, isNot(contains('insulin')));
      },
    );

    testWithEvidence(
      _evidence('EVERY-CONTENT-FIELD-SEALED', <String>['R-SYNC-007']),
      'every content field becomes an envelope and every structural field does '
      'not',
      () {
        final SyncOperation sealed = _sealer().sealOperation(_operation());

        for (final MapEntry<String, Object?> entry in sealed.payload.entries) {
          final bool isEnvelope = SyncContentEnvelope.isEnvelope(entry.value);
          expect(
            isEnvelope,
            ContentFieldPolicy.isSealed(entry.key),
            reason:
                'Field "${entry.key}" is classified '
                '${ContentFieldPolicy.classOf(entry.key).name} but was '
                '${isEnvelope ? 'sealed' : 'left in the clear'}.',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('UNKNOWN-FIELD-SEALED', <String>['R-SYNC-007']),
      'an unrecognized field is sealed, so a newly added column cannot leak by '
      'omission',
      () {
        final SyncOperation sealed = _sealer().sealOperation(
          _operation(
            payload: <String, Object?>{
              'id': 'task-1',
              'a_brand_new_column_nobody_classified': 'secret value',
            },
          ),
        );

        expect(
          SyncContentEnvelope.isEnvelope(
            sealed.payload['a_brand_new_column_nobody_classified'],
          ),
          isTrue,
        );
        expect(jsonEncode(sealed.payload), isNot(contains('secret value')));
      },
    );
  });

  group('the disjoint-field merge still works (R-SYNC-004)', () {
    testWithEvidence(
      _evidence('FIELD-NAMES-VISIBLE', <String>['R-SYNC-004']),
      'changed field names stay in the clear so the server can tell which '
      'fields a patch touched',
      () {
        final SyncOperation sealed = _sealer().sealOperation(
          _operation(
            kind: SyncOperationKind.patch,
            changedFields: <String>['title', 'notes'],
          ),
        );

        expect(
          sealed.changedFields,
          <String>['title', 'notes'],
          reason:
              'Sealing these names would collapse every concurrent edit into a '
              'same-field conflict, breaking disjoint-field merge outright.',
        );
        expect(sealed.payload.keys, containsAll(<String>['title', 'notes']));
      },
    );

    testWithEvidence(
      _evidence('MERGE-INPUTS-VISIBLE', <String>['R-SYNC-004']),
      'identity, ordering, timestamps and versions stay legible to the server',
      () {
        final SyncOperation sealed = _sealer().sealOperation(_operation());

        expect(sealed.payload['id'], 'task-1');
        expect(sealed.payload['life_area_id'], 'area-1');
        expect(sealed.payload['position'], 3);
        expect(sealed.payload['created_at_utc'], '2026-08-02T12:00:00Z');
      },
    );

    testWithEvidence(
      _evidence('STRUCTURE-PRESERVED', <String>['R-SYNC-003', 'R-SYNC-004']),
      'group structure, operation order and parent refs survive sealing',
      () {
        final SemanticGroup group = SemanticGroup(
          groupId: 'group-1',
          snapshotEpoch: 4,
          operations: <SyncOperation>[
            SyncOperation(
              operationId: 'op-1',
              index: 0,
              entityType: 'roadmap',
              entityId: 'roadmap-1',
              kind: SyncOperationKind.insert,
              payload: <String, Object?>{'id': 'roadmap-1', 'title': 'Parent'},
            ),
            SyncOperation(
              operationId: 'op-2',
              index: 1,
              entityType: 'roadmap_section',
              entityId: 'section-1',
              kind: SyncOperationKind.insert,
              payload: <String, Object?>{'id': 'section-1', 'title': 'Child'},
              parentEntityId: 'roadmap-1',
            ),
          ],
        );

        final SemanticGroup sealed = _sealer().sealGroup(group);

        expect(sealed.groupId, 'group-1');
        expect(sealed.snapshotEpoch, 4);
        expect(sealed.operations.map((SyncOperation o) => o.index), <int>[
          0,
          1,
        ]);
        expect(sealed.operations[1].parentEntityId, 'roadmap-1');
        expect(sealed.operations[1].entityId, 'section-1');
      },
    );
  });

  group('round trip', () {
    testWithEvidence(
      _evidence('ROUNDTRIP-EXACT', <String>['R-SYNC-007']),
      'opening a sealed operation restores the original payload exactly',
      () {
        final SyncContentSealer sealer = _sealer();
        final SyncOperation original = _operation();

        final SyncOperation opened = sealer.openOperation(
          sealer.sealOperation(original),
        );

        expect(opened.payload, original.payload);
      },
    );

    testWithEvidence(
      _evidence('ROUNDTRIP-TYPES', <String>['R-SYNC-007']),
      'JSON types survive the round trip, so a typed column never receives the '
      'wrong type',
      () {
        final SyncContentSealer sealer = _sealer();
        final Map<String, Object?> payload = <String, Object?>{
          'id': 'task-1',
          'a_string': '5',
          'an_int': 5,
          'a_double': 5.5,
          'a_bool': true,
          'a_null': null,
          'a_list': <Object?>[1, 'two', false],
          'a_map': <String, Object?>{'nested': 'value'},
        };

        final SyncOperation opened = sealer.openOperation(
          sealer.sealOperation(_operation(payload: payload)),
        );

        expect(opened.payload['a_string'], isA<String>());
        expect(opened.payload['an_int'], isA<int>());
        expect(opened.payload['a_double'], isA<double>());
        expect(opened.payload['a_bool'], isA<bool>());
        expect(opened.payload['a_null'], isNull);
        expect(opened.payload['a_list'], <Object?>[1, 'two', false]);
        expect(opened.payload['a_map'], <String, Object?>{'nested': 'value'});
        expect(
          opened.payload,
          payload,
          reason: 'The string "5" and the int 5 must not converge.',
        );
      },
    );

    testWithEvidence(
      _evidence('DELETE-UNTOUCHED', <String>['R-SYNC-007']),
      'a delete passes through unchanged, since a tombstone carries no content',
      () {
        final SyncOperation delete = _operation(
          kind: SyncOperationKind.delete,
          payload: const <String, Object?>{},
        );

        final SyncOperation sealed = _sealer().sealOperation(delete);

        expect(sealed.payload, isEmpty);
        expect(sealed.entityId, 'task-1');
      },
    );

    testWithEvidence(
      _evidence('NONCE-UNIQUE', <String>['R-SYNC-007']),
      'sealing the same value twice yields different ciphertext, so equal '
      'values are not linkable',
      () {
        final SyncContentSealer sealer = _sealer();
        final SyncOperation first = sealer.sealOperation(_operation());
        final SyncOperation second = sealer.sealOperation(_operation());

        final SyncContentEnvelope a = SyncContentEnvelope.fromJson(
          first.payload['title'],
        );
        final SyncContentEnvelope b = SyncContentEnvelope.fromJson(
          second.payload['title'],
        );

        expect(a.nonce, isNot(b.nonce));
        expect(
          a.ciphertext,
          isNot(b.ciphertext),
          reason:
              'Deterministic ciphertext would let an operator tell that two '
              'rows hold the same value without reading either.',
        );
      },
    );
  });

  group('fail closed', () {
    testWithEvidence(
      _evidence('WRONG-KEY-THROWS', <String>['R-SYNC-007']),
      'a different key fails authentication instead of returning plaintext',
      () {
        final SyncOperation sealed = _sealer(
          keyId: 'kid-1',
          seed: 7,
        ).sealOperation(_operation());
        // Same key id, different material: the id cannot be trusted to imply the
        // bytes, so authentication has to be what rejects this.
        final SyncContentSealer wrong = _sealer(keyId: 'kid-1', seed: 99);

        expect(
          () => wrong.openOperation(sealed),
          throwsA(isA<SyncContentCipherException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('UNKNOWN-KEY-ID-THROWS', <String>['R-SYNC-007']),
      'an envelope naming a key this device does not hold is refused',
      () {
        final SyncOperation sealed = _sealer(
          keyId: 'kid-OTHER',
        ).sealOperation(_operation());

        expect(
          () => _sealer(keyId: 'kid-1').openOperation(sealed),
          throwsA(isA<SyncContentSealerException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('TAMPER-THROWS', <String>['R-SYNC-007']),
      'altered ciphertext fails authentication',
      () {
        final SyncContentSealer sealer = _sealer();
        final SyncOperation sealed = sealer.sealOperation(_operation());
        final SyncContentEnvelope envelope = SyncContentEnvelope.fromJson(
          sealed.payload['title'],
        );

        final String flipped = envelope.ciphertext.replaceRange(
          0,
          1,
          envelope.ciphertext.startsWith('A') ? 'B' : 'A',
        );
        final Map<String, Object?> tampered =
            Map<String, Object?>.from(sealed.payload)
              ..['title'] = SyncContentEnvelope(
                algorithm: envelope.algorithm,
                keyId: envelope.keyId,
                nonce: envelope.nonce,
                ciphertext: flipped,
              ).toJson();

        expect(
          () => sealer.openOperation(
            _operation(kind: sealed.kind, payload: tampered),
          ),
          throwsA(isA<Exception>()),
        );
      },
    );

    testWithEvidence(
      _evidence('FIELD-MOVE-THROWS', <String>['R-SYNC-007']),
      'a sealed value moved to another field fails, because the field name is '
      'bound as associated data',
      () {
        final SyncContentSealer sealer = _sealer();
        final SyncOperation sealed = sealer.sealOperation(_operation());

        // The operator can read structure, so it could try to relocate content
        // it cannot read. Binding the field name is what stops that.
        final Map<String, Object?> moved = Map<String, Object?>.from(
          sealed.payload,
        )..['notes'] = sealed.payload['title'];

        expect(
          () => sealer.openOperation(
            _operation(kind: sealed.kind, payload: moved),
          ),
          throwsA(isA<SyncContentCipherException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('ENTITY-REPLAY-THROWS', <String>['R-SYNC-007']),
      'a sealed value replayed onto a different entity id fails',
      () {
        final SyncContentSealer sealer = _sealer();
        final SyncOperation sealed = sealer.sealOperation(_operation());

        final SyncOperation replayed = SyncOperation(
          operationId: 'op-2',
          index: 0,
          entityType: 'task',
          entityId: 'task-DIFFERENT',
          kind: sealed.kind,
          payload: sealed.payload,
        );

        expect(
          () => sealer.openOperation(replayed),
          throwsA(isA<SyncContentCipherException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('DOWNGRADE-REFUSED', <String>['R-SYNC-007']),
      'a content field arriving in plaintext is refused rather than accepted',
      () {
        expect(
          () => _sealer().openOperation(
            _operation(
              payload: <String, Object?>{
                'id': 'task-1',
                'title': 'injected by the operator',
              },
            ),
          ),
          throwsA(isA<SyncContentSealerException>()),
          reason:
              'Accepting this would let an operator write readable content into '
              'an account that believes it is sealed.',
        );
      },
    );

    testWithEvidence(
      _evidence('NEWER-ENVELOPE-REFUSED', <String>['R-SYNC-007']),
      'an envelope from a newer format is refused rather than guessed at',
      () {
        expect(
          () => SyncContentEnvelope.fromJson(<String, Object?>{
            SyncContentEnvelope.sentinelKey:
                SyncContentEnvelope.currentVersion + 1,
            'alg': SyncContentEnvelope.algorithmA256Gcm,
            'kid': 'kid-1',
            'iv': 'AAAA',
            'ct': 'AAAA',
          }),
          throwsA(isA<SyncContentEnvelopeException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('DOUBLE-SEAL-REFUSED', <String>['R-SYNC-007']),
      'a payload already carrying the reserved sentinel key is refused',
      () {
        expect(
          () => _sealer().sealOperation(
            _operation(
              payload: <String, Object?>{
                'id': 'task-1',
                SyncContentEnvelope.sentinelKey: 1,
              },
            ),
          ),
          throwsA(isA<SyncContentSealerException>()),
        );
      },
    );
  });

  group('key hygiene', () {
    testWithEvidence(
      _evidence('KEY-NOT-IN-TOSTRING', <String>['R-SEC-004', 'R-SYNC-007']),
      'a content key never renders its material',
      () {
        final SyncContentKey key = _key();
        expect(key.toString(), contains('redacted'));
        expect(key.toString(), isNot(contains(key.copyBytes()[0].toString())));
      },
    );

    testWithEvidence(
      _evidence('KEY-WIPE', <String>['R-SEC-004']),
      'wiping a key zeroizes its material',
      () {
        final SyncContentKey key = _key();
        expect(key.isWiped, isFalse);
        key.wipe();
        expect(key.isWiped, isTrue);
      },
    );

    testWithEvidence(
      _evidence('KEY-LENGTH-ENFORCED', <String>['R-SYNC-007']),
      'a key of the wrong length is rejected at construction',
      () {
        expect(
          () => SyncContentKey(
            keyId: 'kid-1',
            material: Uint8List.fromList(<int>[1, 2, 3]),
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('KEY-COPY-DEFENSIVE', <String>['R-SEC-004']),
      'copyBytes hands out a copy, so a caller cannot mutate the key in place',
      () {
        final SyncContentKey key = _key();
        final Uint8List first = key.copyBytes();
        first[0] = first[0] ^ 0xff;
        expect(key.copyBytes()[0], isNot(first[0]));
      },
    );
  });
}
