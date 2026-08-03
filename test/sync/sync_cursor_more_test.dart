/// Additional sync-cursor coverage: the malformed-page and older-epoch-reset
/// guards plus the cursor value semantics (R-SYNC-003, data-model.md §6).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CURSOR-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-SYNC-003')],
);

SyncCursor _cursor(int epoch, int seq, {String? token}) => SyncCursor(
  epoch: SnapshotEpoch(epoch),
  serverSeq: ServerSeq(seq),
  opaqueToken: token,
);

void main() {
  group('SyncCursor guards', () {
    testWithEvidence(
      _evidence('MALFORMED-PAGE-THROWS'),
      'a page whose fromSeq exceeds toSeq is rejected',
      () {
        final SyncCursor cursor = _cursor(1, 5);
        expect(
          () => cursor.decide(
            pageEpoch: SnapshotEpoch(1),
            fromSeq: ServerSeq(8),
            toSeq: ServerSeq(6),
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('RESET-TO-OLDER-EPOCH-THROWS'),
      'resetting onto an older epoch is rejected',
      () {
        final SyncCursor cursor = _cursor(3, 10);
        expect(
          () => cursor.resetToEpoch(SnapshotEpoch(2)),
          throwsA(isA<ArgumentError>()),
        );
      },
    );
  });

  group('SyncCursor value semantics', () {
    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'cursors compare, hash and render by epoch, sequence and token',
      () {
        expect(_cursor(2, 5, token: 't'), _cursor(2, 5, token: 't'));
        expect(
          _cursor(2, 5, token: 't').hashCode,
          _cursor(2, 5, token: 't').hashCode,
        );
        expect(_cursor(2, 5, token: 't') == _cursor(2, 5, token: 'u'), isFalse);
        expect(_cursor(2, 5) == _cursor(3, 5), isFalse);
        expect(_cursor(2, 5) == _cursor(2, 6), isFalse);
        expect(_cursor(2, 5).toString(), 'SyncCursor(epoch=2, seq=5)');
      },
    );

    testWithEvidence(
      _evidence('INITIAL-IS-GENESIS-ZERO'),
      'the initial cursor is at the genesis epoch and zero sequence',
      () {
        final SyncCursor initial = SyncCursor.initial();
        expect(initial.epoch.value, 0);
        expect(initial.serverSeq.value, 0);
      },
    );
  });
}
