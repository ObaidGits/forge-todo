/// Additional link-preview coverage: ManifestDigest validation guards, value
/// semantics, and the LinkPreviewException rendering (R-SYNC-001).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/bootstrap/link_preview.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-BOOTSTRAP-PREVIEW-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.5'),
  requirements: <RequirementId>[RequirementId('R-SYNC-001')],
);

ManifestDigest _digest({
  int protocolVersion = 2,
  int entityCount = 3,
  String rootHash = 'root',
}) => ManifestDigest(
  protocolVersion: protocolVersion,
  entityCount: entityCount,
  rootHash: rootHash,
);

void main() {
  group('ManifestDigest validation', () {
    testWithEvidence(
      _evidence('REJECTS-NEGATIVE-PROTOCOL'),
      'a negative protocol version is rejected',
      () {
        expect(
          () => _digest(protocolVersion: -1),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('REJECTS-NEGATIVE-COUNT'),
      'a negative entity count is rejected',
      () {
        expect(() => _digest(entityCount: -1), throwsA(isA<ArgumentError>()));
      },
    );

    testWithEvidence(
      _evidence('REJECTS-EMPTY-HASH'),
      'an empty root hash is rejected',
      () {
        expect(() => _digest(rootHash: ''), throwsA(isA<ArgumentError>()));
      },
    );
  });

  group('ManifestDigest value semantics', () {
    testWithEvidence(
      _evidence('IS-EMPTY-WHEN-NO-ENTITIES'),
      'a digest with zero entities is empty',
      () {
        expect(_digest(entityCount: 0).isEmpty, isTrue);
        expect(_digest(entityCount: 1).isEmpty, isFalse);
      },
    );

    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'digests compare, hash and render by their three fields',
      () {
        expect(_digest(), _digest());
        expect(_digest().hashCode, _digest().hashCode);
        expect(_digest() == _digest(entityCount: 4), isFalse);
        expect(_digest() == _digest(rootHash: 'other'), isFalse);
        expect(_digest() == _digest(protocolVersion: 3), isFalse);
        expect(_digest(rootHash: 'h').toString(), 'ManifestDigest(v2, n=3, h)');
      },
    );
  });

  group('LinkPreviewException', () {
    testWithEvidence(
      _evidence('TOSTRING-CARRIES-REASON'),
      'the exception renders its reason',
      () {
        const LinkPreviewException exception = LinkPreviewException(
          'ambiguous ownership',
        );
        expect(exception.reason, 'ambiguous ownership');
        expect(
          exception.toString(),
          'LinkPreviewException: ambiguous ownership',
        );
      },
    );
  });
}
