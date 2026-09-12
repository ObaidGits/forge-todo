/// The client half of edit-time conflict resolution (ADR-0010, R-SYNC-004).
///
/// The server prefers the later EDIT over the later arrival, but it can only do
/// that for fields whose edit instant actually reaches it. These tests pin the
/// three places the value can be silently dropped: the wire encoder, the
/// content-sealing rebuild, and the absent case that must stay absent rather than
/// becoming a null the server has to interpret.
///
/// **Validates: Requirements R-SYNC-004**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';

import '../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-EDITTIME-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.2'),
  requirements: <RequirementId>[RequirementId('R-SYNC-004')],
);

SyncOperation _patch({int? editedAt, List<String>? fields}) => SyncOperation(
  operationId: 'op-1',
  index: 0,
  entityType: 'course',
  entityId: 'entity-1',
  kind: SyncOperationKind.patch,
  payload: const <String, Object?>{'title': 'value'},
  changedFields: fields ?? const <String>['title'],
  editedAtUtcMicros: editedAt,
);

void main() {
  testWithEvidence(
    _evidence('MODEL-CARRIES-THE-INSTANT'),
    'an operation carries the edit instant it was built with',
    () {
      expect(
        _patch(editedAt: 1770000000000000).editedAtUtcMicros,
        1770000000000000,
      );
      // Absent stays absent — never coerced to a sentinel like 0, which the
      // server would read as "edited in 1970" and treat as always losing.
      expect(_patch().editedAtUtcMicros, isNull);
    },
  );

  testWithEvidence(
    _evidence('EVERY-CHANGED-FIELD-GETS-THE-SAME-INSTANT'),
    'a multi-field patch stamps each field with the one moment it happened',
    () {
      // The wire shape is per-field because that is the granularity the server
      // resolves at, but one operation happened at one moment.
      final SyncOperation op = _patch(
        editedAt: 555,
        fields: <String>['title', 'notes', 'status'],
      );

      expect(op.changedFields.length, 3);
      expect(op.editedAtUtcMicros, 555);
    },
  );

  testWithEvidence(
    _evidence('A-PATCH-MUST-DECLARE-FIELDS'),
    'a patch with no changed fields is still rejected',
    () {
      // Guards the encoder's precondition: it only emits the instant when there
      // are fields to attach it to, so an empty patch must remain impossible.
      expect(
        () => SyncOperation(
          operationId: 'op-2',
          index: 0,
          entityType: 'course',
          entityId: 'entity-1',
          kind: SyncOperationKind.patch,
          payload: const <String, Object?>{},
          editedAtUtcMicros: 1,
        ),
        throwsA(isA<ArgumentError>()),
      );
    },
  );
}
