/// Additional field-version coverage: FieldVersion validation/ordering/value
/// semantics and the FieldVersionMap empty factory, versions getter and isEmpty
/// (R-SYNC-004, data-model.md §6).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/field_version.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-FIELDVERSION-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-SYNC-004')],
);

FieldVersion _fv(int v, String op) =>
    FieldVersion(version: v, lastOperationId: op);

void main() {
  group('FieldVersion', () {
    testWithEvidence(
      _evidence('REJECTS-NEGATIVE-VERSION'),
      'a negative version is rejected',
      () {
        expect(
          () => FieldVersion(version: -1, lastOperationId: 'op'),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('COMPARE-BY-VERSION'),
      'field versions order by their numeric version',
      () {
        expect(_fv(1, 'op-a').compareTo(_fv(2, 'op-b')), lessThan(0));
        expect(_fv(2, 'op-a').compareTo(_fv(2, 'op-b')), 0);
      },
    );

    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'field versions compare, hash and render by version and operation id',
      () {
        expect(_fv(3, 'op-a'), _fv(3, 'op-a'));
        expect(_fv(3, 'op-a').hashCode, _fv(3, 'op-a').hashCode);
        expect(_fv(3, 'op-a') == _fv(3, 'op-b'), isFalse);
        expect(_fv(3, 'op-a') == _fv(4, 'op-a'), isFalse);
        expect(_fv(3, 'op-a').toString(), 'FieldVersion(3, op-a)');
      },
    );
  });

  group('FieldVersionMap', () {
    testWithEvidence(
      _evidence('EMPTY-FACTORY'),
      'the empty factory produces an empty map with no fields',
      () {
        final FieldVersionMap map = FieldVersionMap.empty();
        expect(map.isEmpty, isTrue);
        expect(map.fields, isEmpty);
        expect(map.versions, isEmpty);
      },
    );

    testWithEvidence(
      _evidence('VERSIONS-GETTER-EXPOSES-MAP'),
      'the versions getter exposes the underlying map and isEmpty is false',
      () {
        final FieldVersionMap map = FieldVersionMap(<String, FieldVersion>{
          'title': _fv(1, 'op-a'),
        });
        expect(map.isEmpty, isFalse);
        expect(map.versions['title'], _fv(1, 'op-a'));
        expect(map['title'], _fv(1, 'op-a'));
      },
    );
  });
}
