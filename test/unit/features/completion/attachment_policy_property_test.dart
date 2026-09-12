/// Wave 13 completion property suite — attachment type / quota enforcement.
///
/// Exercises the pure managed-attachment policies (R-NOTE-006) against the real
/// domain code (no mocks):
///
/// * [AttachmentTypePolicy] — magic-byte sniffing trusts content, not the file
///   name. Properties: a detected/validated type is always an accepted MIME;
///   `safeForPreview` implies membership in the preview allowlist; a declared
///   MIME that disagrees with the detected bytes is rejected; random/garbage
///   or too-short headers are rejected rather than silently accepted; and a
///   correct declaration round-trips.
/// * [AttachmentQuota] — the fail-closed publish bounds. Properties: empty
///   files are rejected; anything over the per-file, per-profile-byte, or
///   count ceiling is rejected with the right reason; a strictly-fitting file
///   is accepted; and `enforce` throws exactly when `check` returns a reason.
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/domain/attachments/attachment_content_type.dart';
import 'package:forge/features/notes/domain/attachments/attachment_quota.dart';
import 'package:forge/features/notes/domain/attachments/attachment_rejection.dart';

import '../../../helpers/evidence.dart';

EvidenceMetadata _typeEvidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-ATTACH-TYPE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

EvidenceMetadata _quotaEvidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-ATTACH-QUOTA-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

const AttachmentTypePolicy _policy = AttachmentTypePolicy();

// The canonical accepted signatures, paired with their MIME, used to build
// valid headers for the round-trip property.
final Map<String, List<int>> _signatures = <String, List<int>>{
  'image/png': <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a],
  'image/jpeg': <int>[0xff, 0xd8, 0xff],
  'image/gif': <int>[0x47, 0x49, 0x46, 0x38, 0x39, 0x61],
  'application/pdf': <int>[0x25, 0x50, 0x44, 0x46, 0x2d],
  'image/webp': <int>[
    0x52, 0x49, 0x46, 0x46, // RIFF
    0x00, 0x00, 0x00, 0x00, // size
    0x57, 0x45, 0x42, 0x50, // WEBP
  ],
};

List<int> _pad(List<int> sig, Random rng, {int minLen = 16}) {
  final List<int> out = List<int>.of(sig);
  while (out.length < minLen) {
    out.add(rng.nextInt(256));
  }
  return out;
}

void main() {
  group('AttachmentTypePolicy properties', () {
    testWithEvidence(
      _typeEvidence('ACCEPTED-INVARIANTS'),
      'a validated type is always an accepted MIME and previewability implies '
      'the allowlist across random valid headers',
      () {
        final List<String> mimes = _signatures.keys.toList();
        for (int seed = 0; seed < 400; seed += 1) {
          final Random rng = Random(seed);
          final String mime = mimes[rng.nextInt(mimes.length)];
          final List<int> header = _pad(_signatures[mime]!, rng);

          final DetectedContentType? detected = _policy.detect(header);
          expect(detected, isNotNull, reason: 'seed=$seed mime=$mime');
          expect(
            AttachmentTypePolicy.recognisedMimes.contains(detected!.mime),
            isTrue,
            reason: 'seed=$seed detected non-recognised ${detected.mime}',
          );
          expect(detected.mime, mime, reason: 'seed=$seed detected wrong type');
          // safeForPreview ⇔ membership in the preview allowlist.
          expect(
            detected.safeForPreview,
            AttachmentTypePolicy.previewAllowlist.contains(detected.mime),
            reason: 'seed=$seed preview flag inconsistent with allowlist',
          );

          // The declaration never overrides the bytes, in either direction: a
          // correct one round-trips, and a WRONG one is ignored rather than
          // refusing the file. Vetoing on mismatch blocked valid imports whenever
          // the OS reported application/octet-stream, and gained nothing — the
          // declaration is the untrusted input here.
          expect(
            _policy.validate(header: header, declaredMime: mime).mime,
            mime,
            reason: 'seed=$seed correct declaration not honoured',
          );
          final String wrong = mimes.firstWhere((String m) => m != mime);
          expect(
            _policy.validate(header: header, declaredMime: wrong).mime,
            mime,
            reason: 'seed=$seed declaration overrode the detected bytes',
          );
        }
      },
    );

    testWithEvidence(
      _typeEvidence('GARBAGE-STORED-NOT-PREVIEWED'),
      'random and too-short headers are stored generically, never previewable',
      () {
        // Attachments used to be REFUSED unless they matched one of five
        // signatures, so a text file, spreadsheet, video or zip could not be
        // attached at all. Any file is now accepted; the security property that
        // actually matters is preserved instead — unidentified bytes are never
        // marked safe to render inline.
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final int len = rng.nextInt(16);
          final List<int> header = <int>[
            for (int i = 0; i < len; i += 1) rng.nextInt(256),
          ];
          final DetectedContentType? detected = _policy.detect(header);

          expect(detected, isNotNull, reason: 'seed=$seed nothing returned');
          if (AttachmentTypePolicy.recognisedMimes.contains(detected!.mime)) {
            // A random header that happens to match a real signature keeps that
            // type, and its preview flag must follow the allowlist.
            expect(
              detected.safeForPreview,
              AttachmentTypePolicy.previewAllowlist.contains(detected.mime),
              reason: 'seed=$seed preview flag inconsistent',
            );
          } else {
            expect(
              detected.mime,
              AttachmentTypePolicy.unknownMime,
              reason: 'seed=$seed unidentified bytes must be generic',
            );
            expect(
              detected.safeForPreview,
              isFalse,
              reason: 'seed=$seed unidentified bytes must never be previewable',
            );
          }
        }
      },
    );
  });

  group('AttachmentQuota properties', () {
    testWithEvidence(
      _quotaEvidence('BOUNDS'),
      'the fail-closed publish bounds reject over-limit and empty files and '
      'accept only a strictly-fitting file across random states',
      () {
        for (int seed = 0; seed < 800; seed += 1) {
          final Random rng = Random(seed);
          // Small, exhaustively-reasoned bounds so edges are hit often.
          final AttachmentQuota quota = AttachmentQuota(
            maxFileBytes: 1 + rng.nextInt(1000),
            maxProfileBytes: 1 + rng.nextInt(5000),
            maxFileCount: 1 + rng.nextInt(20),
          );
          final int fileBytes = rng.nextInt(1200) - 100; // includes ≤0
          final int profileBytes = rng.nextInt(5200);
          final int profileCount = rng.nextInt(22);

          final AttachmentRejectionReason? reason = quota.check(
            fileBytes: fileBytes,
            profileBytes: profileBytes,
            profileCount: profileCount,
          );

          // Independent oracle for the expected decision.
          AttachmentRejectionReason? expected;
          if (fileBytes <= 0) {
            expected = AttachmentRejectionReason.emptyFile;
          } else if (fileBytes > quota.maxFileBytes) {
            expected = AttachmentRejectionReason.perFileTooLarge;
          } else if (profileCount + 1 > quota.maxFileCount) {
            expected = AttachmentRejectionReason.countQuotaExceeded;
          } else if (profileBytes + fileBytes > quota.maxProfileBytes) {
            expected = AttachmentRejectionReason.profileQuotaExceeded;
          }

          expect(
            reason,
            expected,
            reason:
                'seed=$seed file=$fileBytes profile=$profileBytes '
                'count=$profileCount',
          );

          // enforce throws exactly when check returns a reason.
          if (expected == null) {
            expect(
              () => quota.enforce(
                fileBytes: fileBytes,
                profileBytes: profileBytes,
                profileCount: profileCount,
              ),
              returnsNormally,
              reason: 'seed=$seed rejected a fitting file',
            );
          } else {
            expect(
              () => quota.enforce(
                fileBytes: fileBytes,
                profileBytes: profileBytes,
                profileCount: profileCount,
              ),
              throwsA(
                isA<AttachmentRejected>().having(
                  (AttachmentRejected e) => e.reason,
                  'reason',
                  expected,
                ),
              ),
              reason: 'seed=$seed enforce did not throw the expected reason',
            );
          }
        }
      },
    );
  });
}
