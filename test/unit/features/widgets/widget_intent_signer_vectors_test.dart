/// Widget-intent signer known-answer vectors (R-WIDGET-003).
///
/// The Dart signer is the **verifier**: a widget tap is signed by the Kotlin or
/// Swift mirror and checked here. That makes the rendered tag a wire format, and
/// a rendering difference between platforms is indistinguishable from a forgery —
/// the tap is silently rejected as `invalidSignature` and the widget's action
/// simply never works.
///
/// That is not hypothetical. The Dart signer previously rendered each lane with
/// `int.toRadixString(16).padLeft(16, '0')`, which on a **negative** Dart int
/// emits a signed 17-character form like `-1616e623805a029e`. Lane hashes land
/// negative about half the time, while the Kotlin/Swift mirrors accumulate into
/// an unsigned 64-bit type and emit `e9e919dc7fa5fd62` for the same bits. The
/// platforms therefore disagreed on roughly half of all tags, and no test caught
/// it because every existing test signed *and* verified through the same Dart
/// code path — a self-consistent bug is invisible to a round-trip test.
///
/// These vectors are the fix for that class of miss. They assert absolute,
/// pinned tag *values* rather than round-trip consistency, so the Dart signer
/// cannot drift from the native mirrors undetected. The same vectors are embedded
/// in the Kotlin and Swift unit tests, and
/// `tool/widgets/check_signer_vectors.py` proves those embedded copies still
/// match this fixture — closing MANUAL-WIDGET-SIGNER-CROSSCHECK on Linux rather
/// than deferring it to a device forever.
///
/// **Validates: Requirement R-WIDGET-003**
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/widgets/infrastructure/keyed_hash_widget_intent_signer.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('WIDGET-SIGNER-VECTORS-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('11.4'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

/// The shared fixture the native cross-check also reads.
const String _fixturePath =
    'test/fixtures/widgets/widget_intent_signer_vectors.json';

final class _Vector {
  const _Vector({
    required this.name,
    required this.secret,
    required this.canonicalPayload,
    required this.expectedTag,
  });

  final String name;
  final String secret;
  final String canonicalPayload;
  final String expectedTag;
}

List<_Vector> _loadVectors() {
  final File file = File(_fixturePath);
  if (!file.existsSync()) {
    throw StateError(
      'Missing signer vector fixture at $_fixturePath. Regenerate it with '
      '`dart run tool/widgets/generate_signer_vectors.dart`.',
    );
  }
  final Map<String, Object?> decoded =
      jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  final List<Object?> raw = decoded['vectors']! as List<Object?>;
  return raw
      .cast<Map<String, Object?>>()
      .map(
        (Map<String, Object?> entry) => _Vector(
          name: entry['name']! as String,
          secret: entry['secret']! as String,
          canonicalPayload: entry['canonical_payload']! as String,
          expectedTag: entry['expected_tag']! as String,
        ),
      )
      .toList(growable: false);
}

void main() {
  final List<_Vector> vectors = _loadVectors();

  testWithEvidence(
    _evidence('FIXTURE-NONEMPTY', <String>['R-WIDGET-003']),
    'the fixture carries vectors, so an empty file cannot silently pass',
    () {
      expect(vectors, isNotEmpty);
      expect(
        vectors.map((_Vector v) => v.name).toSet(),
        hasLength(vectors.length),
        reason: 'Vector names must be unique so a failure names one case.',
      );
    },
  );

  group('known-answer agreement', () {
    for (final _Vector vector in vectors) {
      testWithEvidence(
        // Evidence IDs are dash-separated, so the fixture's snake_case vector
        // names are mapped rather than embedded verbatim.
        _evidence(
          'KAT-${vector.name.toUpperCase().replaceAll('_', '-')}',
          <String>['R-WIDGET-003'],
        ),
        'the signer reproduces the pinned tag for ${vector.name}',
        () {
          final KeyedHashWidgetIntentSigner signer =
              KeyedHashWidgetIntentSigner(secret: vector.secret);
          expect(
            signer.sign(vector.canonicalPayload),
            vector.expectedTag,
            reason:
                'The Kotlin and Swift signers embed this exact tag. A mismatch '
                'here means a natively signed widget tap will be rejected as a '
                'forgery.',
          );
          expect(
            signer.verify(vector.canonicalPayload, vector.expectedTag),
            isTrue,
            reason: 'The verifier must accept the tag the mirrors produce.',
          );
        },
      );
    }
  });

  group('tag wire format', () {
    testWithEvidence(
      _evidence('WELL-FORMED', <String>['R-WIDGET-003']),
      'every tag is exactly 64 lowercase hex characters with no sign or '
      'separator',
      () {
        final RegExp wellFormed = RegExp(r'^[0-9a-f]{64}$');
        for (final _Vector vector in vectors) {
          expect(
            vector.expectedTag,
            matches(wellFormed),
            reason:
                'Tag for ${vector.name} is not unsigned fixed-width hex. A '
                'signed rendering ("-1616e...") is 17 characters per lane and '
                'is exactly the cross-platform divergence these vectors exist '
                'to prevent.',
          );
          expect(
            vector.expectedTag,
            hasLength(KeyedHashWidgetIntentSigner.tagLength),
          );
        }
      },
    );

    testWithEvidence(
      _evidence('LIVE-WELL-FORMED', <String>['R-WIDGET-003']),
      'a freshly signed tag is well-formed for payloads that drive lanes '
      'negative',
      () {
        final KeyedHashWidgetIntentSigner signer = KeyedHashWidgetIntentSigner(
          secret: 'forge-widget-secret-profile-1',
        );
        final RegExp wellFormed = RegExp(r'^[0-9a-f]{64}$');
        // Sweep a range of payloads so the sample reliably includes lanes whose
        // hash is negative; a single payload could pass by luck.
        for (int i = 0; i < 256; i += 1) {
          final String tag = signer.sign(
            '{"action":"complete_task","intent_id":"intent-$i",'
            '"issued_at_utc_micros":${1730000000000000 + i},'
            '"profile_id":"profile-1","surface":"today_tasks",'
            '"target_entity_id":"task-$i"}',
          );
          expect(
            tag,
            matches(wellFormed),
            reason: 'Payload $i produced a malformed tag: $tag',
          );
        }
      },
    );
  });

  group('the tag is keyed and payload-bound', () {
    testWithEvidence(
      _evidence('KEYED', <String>['R-WIDGET-003']),
      'the same payload under a different secret yields a different tag',
      () {
        final _Vector? base = vectors
            .where((_Vector v) => v.name == 'complete_task_minimal')
            .firstOrNull;
        final _Vector? other = vectors
            .where((_Vector v) => v.name == 'different_secret_same_payload')
            .firstOrNull;
        expect(base, isNotNull);
        expect(other, isNotNull);
        expect(other!.canonicalPayload, base!.canonicalPayload);
        expect(other.expectedTag, isNot(base.expectedTag));
      },
    );

    testWithEvidence(
      _evidence('PAYLOAD-BOUND', <String>['R-WIDGET-003']),
      'a one-microsecond timestamp change yields a different tag',
      () {
        final _Vector base = vectors.firstWhere(
          (_Vector v) => v.name == 'complete_task_minimal',
        );
        final _Vector shifted = vectors.firstWhere(
          (_Vector v) => v.name == 'timestamp_sensitivity',
        );
        expect(shifted.secret, base.secret);
        expect(shifted.expectedTag, isNot(base.expectedTag));
      },
    );

    testWithEvidence(
      _evidence('TAMPER-REJECTED', <String>['R-WIDGET-003']),
      'a tag with any character altered fails verification',
      () {
        final _Vector vector = vectors.first;
        final KeyedHashWidgetIntentSigner signer = KeyedHashWidgetIntentSigner(
          secret: vector.secret,
        );
        for (int i = 0; i < vector.expectedTag.length; i += 8) {
          final String original = vector.expectedTag[i];
          final String replacement = original == 'a' ? 'b' : 'a';
          final String tampered = vector.expectedTag.replaceRange(
            i,
            i + 1,
            replacement,
          );
          expect(
            signer.verify(vector.canonicalPayload, tampered),
            isFalse,
            reason: 'A tag altered at index $i must not verify.',
          );
        }
      },
    );
  });
}
