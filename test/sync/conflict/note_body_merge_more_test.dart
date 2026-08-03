/// Additional note-merge coverage: exercises the line splitter through the
/// diff3 path for an empty side and for bodies without a trailing newline
/// (R-NOTE-007, data-model.md §6 rule 5).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/conflict/note_body_merge.dart';

import '../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-NOTE-MERGE-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.3'),
  requirements: <RequirementId>[RequirementId('R-NOTE-007')],
);

void main() {
  group('mergeNoteBody line splitting', () {
    testWithEvidence(
      _evidence('EMPTY-SIDE-REACHES-SPLITTER'),
      'an emptied side that diverges from the base yields a conflict copy',
      () {
        // base != local != remote and none equals another, so the diff3 path
        // runs and splits the empty local body.
        final NoteMergeResult result = mergeNoteBody(
          base: 'x\n',
          local: '',
          remote: 'y\n',
        );
        expect(result.isConflictCopy, isTrue);
        expect(result.local, '');
        expect(result.remote, 'y\n');
      },
    );

    testWithEvidence(
      _evidence('NO-TRAILING-NEWLINE-DISJOINT-MERGE'),
      'disjoint edits on bodies without a trailing newline merge cleanly',
      () {
        // A shared unchanged middle line anchors the two edits: local changes
        // the first line, remote changes the last line. No body ends in a
        // newline, exercising the trailing-line split branch.
        final NoteMergeResult result = mergeNoteBody(
          base: 'a\nb\nc',
          local: 'X\nb\nc',
          remote: 'a\nb\nY',
        );
        expect(result.isMerged, isTrue);
        expect(result.mergedBody, 'X\nb\nY');
      },
    );
  });
}
