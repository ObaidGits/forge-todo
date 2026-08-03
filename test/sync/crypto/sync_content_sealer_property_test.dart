/// Generative properties of content sealing (R-SYNC-002, R-SYNC-004, R-SYNC-007).
///
/// The example-based suite pins specific payloads. Those catch a broken
/// implementation, but they cannot catch a payload *shape* nobody thought to
/// write — and a sealer that leaks on one value type, or mangles one nesting
/// depth, leaks exactly as badly as one that fails on everything.
///
/// So these are the invariants asserted over generated payloads:
///
///  1. **Round trip is exact.** Opening a sealed operation reproduces the payload
///     it started from, value for value and type for type.
///  2. **No plaintext survives.** No sealed string appears anywhere in the
///     serialized wire bytes.
///  3. **Structure stays legible.** Every structural field keeps its exact value,
///     because `R-SYNC-004`'s disjoint-field merge reads them.
///  4. **Sealing is not deterministic.** Two seals of one payload differ, so equal
///     values are not linkable by an operator who cannot read them.
///  5. **Relocation fails.** A sealed value moved to another field or entity fails
///     authentication rather than decrypting in the wrong place.
///
/// Seeded generation, so a failure is reproducible from the reported seed rather
/// than being a story about a run nobody can repeat.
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

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-SEALPROP-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-SYNC-007'),
  ],
);

/// Structural field names the policy exempts, so the generator can produce both
/// classes and the test can assert each behaves correctly.
const List<String> _structuralNames = <String>[
  'id',
  'life_area_id',
  'parent_id',
  'position',
  'sort_order',
  'created_at_utc',
  'updated_at_utc',
  'row_version',
  'client_revision',
];

/// Content field names, including ones that look structural but are not.
const List<String> _contentNames = <String>[
  'title',
  'notes',
  'body',
  'description',
  'label',
  'status',
  'amount',
  'external_id',
  'source_id',
  'a_column_nobody_classified',
];

/// Distinctive plaintext markers, so a leak is searchable in the wire bytes.
const List<String> _secrets = <String>[
  'PLAINTEXT-MARKER-ALPHA',
  'PLAINTEXT-MARKER-BETA',
  'therapy session notes',
  'insulin 100 unit pen',
  'p@ssw0rd-like text',
  'multi\nline\tvalue',
  'unicode \u65e5\u672c\u8a9e \u00e9\u00e8',
  '{"looks":"like json"}',
];

SyncContentKey _key(Random rng, {String keyId = 'kid-1'}) => SyncContentKey(
  keyId: keyId,
  material: Uint8List.fromList(
    List<int>.generate(SyncContentKey.requiredLength, (_) => rng.nextInt(256)),
  ),
);

SyncContentSealer _sealer(Random rng, {String keyId = 'kid-1'}) =>
    SyncContentSealer(
      cipher: PointyCastleSyncContentCipher(),
      key: _key(rng, keyId: keyId),
    );

/// A generated JSON value of a random shape, bounded in depth so the generator
/// terminates.
Object? _value(Random rng, int depth) {
  final int choice = rng.nextInt(depth <= 0 ? 6 : 8);
  switch (choice) {
    case 0:
      return _secrets[rng.nextInt(_secrets.length)];
    case 1:
      return rng.nextInt(1 << 31);
    case 2:
      return -rng.nextInt(1 << 20);
    case 3:
      return rng.nextInt(1000) / 8.0;
    case 4:
      return rng.nextBool();
    case 5:
      return '';
    case 6:
      return <Object?>[
        for (int i = 0; i < rng.nextInt(3) + 1; i += 1) _value(rng, depth - 1),
      ];
    default:
      return <String, Object?>{
        for (int i = 0; i < rng.nextInt(3) + 1; i += 1)
          'k$i': _value(rng, depth - 1),
      };
  }
}

/// A generated operation plus the structural values it must preserve verbatim.
({SyncOperation operation, Map<String, Object?> structural}) _operation(
  Random rng,
) {
  final Map<String, Object?> payload = <String, Object?>{};
  final Map<String, Object?> structural = <String, Object?>{};

  // Always an id, so the entity is well-formed.
  payload['id'] = 'entity-${rng.nextInt(1 << 20)}';
  structural['id'] = payload['id'];

  for (final String name in _structuralNames) {
    if (name == 'id' || rng.nextBool()) {
      continue;
    }
    // Structural values are always present; nullable would misdescribe them.
    final Object value = rng.nextBool()
        ? 'ref-${rng.nextInt(1 << 16)}'
        : rng.nextInt(1 << 20);
    payload[name] = value;
    structural[name] = value;
  }
  for (final String name in _contentNames) {
    if (rng.nextBool()) {
      continue;
    }
    // Occasionally null, which the sealer must pass through as a plain null so
    // "cleared" stays distinguishable from "unchanged".
    payload[name] = rng.nextInt(8) == 0 ? null : _value(rng, 2);
  }

  // Kind and changedFields are chosen together, not independently: the domain
  // rejects a patch with no changed fields, so generating them separately yields
  // invalid operations rather than interesting ones.
  final bool isPatch = rng.nextInt(4) == 0;
  final List<String> candidates = <String>[
    for (final String name in payload.keys)
      if (rng.nextBool()) name,
  ];
  final List<String> changed = !isPatch
      ? const <String>[]
      : (candidates.isEmpty ? <String>['id'] : candidates);

  return (
    operation: SyncOperation(
      operationId: 'op-${rng.nextInt(1 << 20)}',
      index: 0,
      entityType: <String>['task', 'note', 'habit', 'goal'][rng.nextInt(4)],
      entityId: payload['id']! as String,
      kind: isPatch ? SyncOperationKind.patch : SyncOperationKind.insert,
      payload: payload,
      changedFields: changed,
    ),
    structural: structural,
  );
}

/// Collects every string that appears anywhere inside a JSON-ish value.
List<String> _strings(Object? value) {
  if (value is String) {
    return <String>[value];
  }
  if (value is List) {
    return value.expand(_strings).toList(growable: false);
  }
  if (value is Map) {
    return value.values.expand(_strings).toList(growable: false);
  }
  return const <String>[];
}

void main() {
  const int seeds = 200;

  testWithEvidence(
    _evidence('PROP-ROUNDTRIP-EXACT'),
    'opening a sealed operation reproduces the payload exactly, for any shape',
    () {
      for (int seed = 0; seed < seeds; seed += 1) {
        final Random rng = Random(seed);
        final SyncContentSealer sealer = _sealer(rng);
        final SyncOperation original = _operation(rng).operation;

        final SyncOperation opened = sealer.openOperation(
          sealer.sealOperation(original),
        );

        expect(
          opened.payload,
          original.payload,
          reason: 'round trip diverged at seed=$seed',
        );
      }
    },
  );

  testWithEvidence(
    _evidence('PROP-NO-PLAINTEXT-LEAK'),
    'no sealed string appears in the serialized wire bytes, for any shape',
    () {
      for (int seed = 0; seed < seeds; seed += 1) {
        final Random rng = Random(seed);
        final SyncContentSealer sealer = _sealer(rng);
        final ({SyncOperation operation, Map<String, Object?> structural})
        made = _operation(rng);

        final SyncOperation sealed = sealer.sealOperation(made.operation);
        // Serialize the way the transport would: a map-level check would miss a
        // value nested inside a string.
        final String wire = jsonEncode(sealed.payload);

        for (final MapEntry<String, Object?> entry
            in made.operation.payload.entries) {
          if (ContentFieldPolicy.isStructural(entry.key)) {
            continue;
          }
          for (final String leaked in _strings(entry.value)) {
            if (leaked.isEmpty) {
              continue;
            }
            expect(
              wire.contains(leaked),
              isFalse,
              reason:
                  'seed=$seed leaked "$leaked" from field "${entry.key}" onto '
                  'the wire',
            );
          }
        }
      }
    },
  );

  testWithEvidence(
    _evidence('PROP-STRUCTURE-LEGIBLE'),
    'every structural field keeps its exact value, so the server can still merge',
    () {
      for (int seed = 0; seed < seeds; seed += 1) {
        final Random rng = Random(seed);
        final SyncContentSealer sealer = _sealer(rng);
        final ({SyncOperation operation, Map<String, Object?> structural})
        made = _operation(rng);

        final SyncOperation sealed = sealer.sealOperation(made.operation);

        for (final MapEntry<String, Object?> entry in made.structural.entries) {
          expect(
            sealed.payload[entry.key],
            entry.value,
            reason:
                'seed=$seed altered structural field "${entry.key}", which '
                'R-SYNC-004 disjoint-field merge reads',
          );
        }
        expect(
          sealed.changedFields,
          made.operation.changedFields,
          reason: 'seed=$seed altered changedFields',
        );
      }
    },
  );

  testWithEvidence(
    _evidence('PROP-NOT-DETERMINISTIC'),
    'sealing the same payload twice never produces the same ciphertext',
    () {
      for (int seed = 0; seed < seeds; seed += 1) {
        final Random rng = Random(seed);
        final SyncContentSealer sealer = _sealer(rng);
        final SyncOperation original = _operation(rng).operation;

        final SyncOperation first = sealer.sealOperation(original);
        final SyncOperation second = sealer.sealOperation(original);

        for (final String field in original.payload.keys) {
          if (!SyncContentEnvelope.isEnvelope(first.payload[field])) {
            continue;
          }
          final SyncContentEnvelope a = SyncContentEnvelope.fromJson(
            first.payload[field],
          );
          final SyncContentEnvelope b = SyncContentEnvelope.fromJson(
            second.payload[field],
          );
          expect(
            a.ciphertext,
            isNot(b.ciphertext),
            reason:
                'seed=$seed produced deterministic ciphertext for "$field", '
                'which would let an operator tell that two rows hold the same '
                'value without reading either',
          );
        }
      }
    },
  );

  testWithEvidence(
    _evidence('PROP-RELOCATION-FAILS'),
    'a sealed value moved to another field or entity fails authentication',
    () {
      int exercised = 0;
      for (int seed = 0; seed < seeds; seed += 1) {
        final Random rng = Random(seed);
        final SyncContentSealer sealer = _sealer(rng);
        final SyncOperation original = _operation(rng).operation;
        final SyncOperation sealed = sealer.sealOperation(original);

        // Two distinct sealed fields are needed to swap one onto the other.
        final List<String> sealedFields = sealed.payload.entries
            .where(
              (MapEntry<String, Object?> e) =>
                  SyncContentEnvelope.isEnvelope(e.value),
            )
            .map((MapEntry<String, Object?> e) => e.key)
            .toList(growable: false);
        if (sealedFields.length < 2) {
          continue;
        }
        exercised += 1;

        final Map<String, Object?> moved = Map<String, Object?>.from(
          sealed.payload,
        )..[sealedFields[1]] = sealed.payload[sealedFields[0]];
        expect(
          () => sealer.openOperation(
            SyncOperation(
              operationId: sealed.operationId,
              index: 0,
              entityType: sealed.entityType,
              entityId: sealed.entityId,
              kind: sealed.kind,
              payload: moved,
              changedFields: sealed.changedFields,
            ),
          ),
          // Specifically an authentication failure. `isA<Exception>()` would also
          // be satisfied by an unrelated throw, which would let this property
          // pass while proving nothing.
          throwsA(isA<SyncContentCipherException>()),
          reason: 'seed=$seed allowed a field swap',
        );

        // And onto a different entity id.
        expect(
          () => sealer.openOperation(
            SyncOperation(
              operationId: sealed.operationId,
              index: 0,
              entityType: sealed.entityType,
              entityId: '${sealed.entityId}-OTHER',
              kind: sealed.kind,
              payload: sealed.payload,
              changedFields: sealed.changedFields,
            ),
          ),
          throwsA(isA<SyncContentCipherException>()),
          reason: 'seed=$seed allowed an entity replay',
        );
      }
      expect(
        exercised,
        greaterThan(20),
        reason:
            'the generator must actually produce multi-sealed-field payloads, '
            'or this property passes without testing anything',
      );
    },
  );
}
