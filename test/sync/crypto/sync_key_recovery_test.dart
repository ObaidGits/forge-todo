/// Content-key recovery model tests (R-SYNC-007, R-SYNC-008).
///
/// The recovery code is what stands between a forgotten passphrase and
/// re-uploading everything from a local device, so it has to survive being
/// written on paper and typed back months later. These tests assert the
/// transcription properties that makes possible — the excluded ambiguous glyphs,
/// the substitutions a human actually makes, and a checksum that catches
/// transpositions rather than merely single-character slips.
///
/// The transposition case matters specifically: an unweighted checksum accepts
/// `AB` where `BA` was written, and swapping two adjacent characters is among the
/// most common transcription errors there is.
///
/// **Validates: Requirements R-SYNC-007, R-SYNC-008**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-RECOVERY-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

/// A deterministic well-formed payload over the alphabet.
String _payload({int offset = 0}) => List<String>.generate(
  SyncRecoveryCode.payloadLength,
  (int i) =>
      SyncRecoveryCode.alphabet[(i * 7 + offset) %
          SyncRecoveryCode.alphabet.length],
).join();

void main() {
  group('code shape', () {
    testWithEvidence(
      _evidence('LENGTH-AND-ENTROPY', <String>['R-SYNC-007']),
      'a generated code is the agreed length and carries at least 128 bits',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());

        expect(code.normalized, hasLength(SyncRecoveryCode.totalLength));
        expect(
          SyncRecoveryCode.entropyBits,
          greaterThanOrEqualTo(128),
          reason:
              'The code is the sole alternative unwrap path, so it must not be '
              'the weak link against an offline attack on the wrapped key.',
        );
      },
    );

    testWithEvidence(
      _evidence('ALPHABET-EXCLUDES-AMBIGUOUS', <String>['R-SYNC-007']),
      'the alphabet omits the glyphs that are misread on paper',
      () {
        for (final String ambiguous in <String>['I', 'L', 'O', 'U']) {
          expect(
            SyncRecoveryCode.alphabet,
            isNot(contains(ambiguous)),
            reason:
                '"$ambiguous" is confusable and must not appear in a code a '
                'human transcribes.',
          );
        }
        expect(SyncRecoveryCode.alphabet, hasLength(32));
      },
    );

    testWithEvidence(
      _evidence('FORMATTED-GROUPED', <String>['R-SYNC-007']),
      'the display form is grouped, which is what makes it transcribable',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());

        expect(code.formatted, contains('-'));
        expect(
          code.formatted.replaceAll('-', ''),
          code.normalized,
          reason: 'Grouping must be presentation only.',
        );
        for (final String group in code.formatted.split('-')) {
          expect(group.length, lessThanOrEqualTo(SyncRecoveryCode.groupSize));
        }
      },
    );
  });

  group('parsing what a human types', () {
    testWithEvidence(
      _evidence('ROUNDTRIP', <String>['R-SYNC-007']),
      'a generated code parses back to itself',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());
        expect(SyncRecoveryCode.parse(code.formatted), code);
        expect(SyncRecoveryCode.parse(code.normalized), code);
      },
    );

    testWithEvidence(
      _evidence('TOLERATES-FORMATTING', <String>['R-SYNC-007']),
      'separators, whitespace and lower case are all accepted',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());

        expect(SyncRecoveryCode.parse(code.formatted.toLowerCase()), code);
        expect(
          SyncRecoveryCode.parse(code.formatted.replaceAll('-', ' ')),
          code,
        );
        expect(SyncRecoveryCode.parse('  ${code.formatted}\n'), code);
      },
    );

    testWithEvidence(
      _evidence('MAPS-CONFUSED-GLYPHS', <String>['R-SYNC-007']),
      'O maps to 0 and I/L map to 1, the substitutions people actually write',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());
        // Write the code back the way a human would, substituting the glyphs the
        // alphabet deliberately excludes.
        final String handwritten = code.normalized
            .replaceAll('0', 'O')
            .replaceAll('1', 'I');

        expect(
          SyncRecoveryCode.parse(handwritten),
          code,
          reason:
              'Rejecting this would strand a user holding a correctly written '
              'code, for no security gain.',
        );
      },
    );
  });

  group('mistyped codes are caught before the KDF runs', () {
    testWithEvidence(
      _evidence('SINGLE-CHAR-TYPO', <String>['R-SYNC-007']),
      'a single altered character is rejected by the checksum',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());
        int rejected = 0;
        for (int i = 0; i < SyncRecoveryCode.payloadLength; i += 1) {
          final String original = code.normalized[i];
          final String replacement =
              SyncRecoveryCode.alphabet[(SyncRecoveryCode.alphabet.indexOf(
                        original,
                      ) +
                      1) %
                  SyncRecoveryCode.alphabet.length];
          final String typo = code.normalized.replaceRange(
            i,
            i + 1,
            replacement,
          );
          if (!SyncRecoveryCode.isValid(typo)) {
            rejected += 1;
          }
        }
        expect(
          rejected,
          SyncRecoveryCode.payloadLength,
          reason: 'Every single-character substitution must be caught.',
        );
      },
    );

    testWithEvidence(
      _evidence('TRANSPOSITION', <String>['R-SYNC-007']),
      'swapping two adjacent characters is rejected, which an unweighted '
      'checksum would not catch',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());
        int swaps = 0;
        int rejected = 0;
        for (int i = 0; i < SyncRecoveryCode.payloadLength - 1; i += 1) {
          final String a = code.normalized[i];
          final String b = code.normalized[i + 1];
          if (a == b) {
            continue; // swapping identical characters is not an error
          }
          swaps += 1;
          final String swapped = code.normalized.replaceRange(i, i + 2, '$b$a');
          if (!SyncRecoveryCode.isValid(swapped)) {
            rejected += 1;
          }
        }
        expect(swaps, greaterThan(0));
        expect(
          rejected,
          swaps,
          reason:
              'Position weighting is what makes a transposition detectable; a '
              'plain sum accepts AB for BA.',
        );
      },
    );

    testWithEvidence(
      _evidence('WRONG-LENGTH', <String>['R-SYNC-007']),
      'a code of the wrong length is rejected with a length reason',
      () {
        expect(
          () => SyncRecoveryCode.parse('ABC'),
          throwsA(
            isA<RecoveryCodeException>().having(
              (RecoveryCodeException e) => e.rejection,
              'rejection',
              RecoveryCodeRejection.malformedLength,
            ),
          ),
        );
      },
    );

    testWithEvidence(
      _evidence('INVALID-CHARACTER', <String>['R-SYNC-007']),
      'a character outside the alphabet is rejected',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());
        expect(
          () => SyncRecoveryCode.parse(code.normalized.replaceRange(0, 1, '!')),
          throwsA(
            isA<RecoveryCodeException>().having(
              (RecoveryCodeException e) => e.rejection,
              'rejection',
              RecoveryCodeRejection.invalidCharacter,
            ),
          ),
        );
      },
    );
  });

  group('loss model is stated honestly', () {
    testWithEvidence(
      _evidence('LOSS-OUTCOME', <String>['R-SYNC-007', 'R-SYNC-008']),
      'losing every unwrap path costs the server copy, not local data',
      () {
        expect(
          ContentKeyLossOutcome.localDataLost,
          isFalse,
          reason:
              'Local data is encrypted under the independent KeyVault key, so '
              'the content key cannot affect it. This is the property that makes '
              'a passphrase model safe here.',
        );
        expect(ContentKeyLossOutcome.serverCopyUnreadable, isTrue);
        expect(
          ContentKeyLossOutcome.recoverableByReSealingFromLocalData,
          isTrue,
        );
        expect(
          ContentKeyLossOutcome.orphanedRemoteOnlyDataLost,
          isTrue,
          reason:
              'The one genuine loss must stay stated, not softened: it is why '
              'issuing a recovery code is not optional.',
        );
      },
    );

    testWithEvidence(
      _evidence('BOTH-PATHS-EXIST', <String>['R-SYNC-007']),
      'the model offers two independent unwrap paths',
      () {
        expect(
          ContentKeyUnwrapPath.values,
          containsAll(<ContentKeyUnwrapPath>[
            ContentKeyUnwrapPath.passphrase,
            ContentKeyUnwrapPath.recoveryCode,
          ]),
        );
      },
    );

    testWithEvidence(
      _evidence('CODE-NOT-IN-TOSTRING', <String>['R-SEC-004']),
      'a recovery code never renders itself into a log line',
      () {
        final SyncRecoveryCode code = SyncRecoveryCode.fromPayload(_payload());
        expect(code.toString(), contains('redacted'));
        expect(code.toString(), isNot(contains(code.normalized)));
      },
    );
  });
}
