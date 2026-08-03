/// Protocol-v2 primitive value types: SnapshotEpoch and ServerSeq (R-SYNC-003,
/// data-model.md §6).
///
/// Both are nonnegative, ordered, value-equal primitives. These lock the
/// validation guards, comparison, staleness check, equality/hashCode and the
/// rendering.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';

import '../../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-PROTOCOL-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-SYNC-003')],
);

void main() {
  group('kSyncProtocolVersion', () {
    testWithEvidence(
      _evidence('VERSION-IS-2'),
      'the fixed wire protocol version is 2',
      () {
        expect(kSyncProtocolVersion, 2);
      },
    );
  });

  group('SnapshotEpoch', () {
    testWithEvidence(
      _evidence('GENESIS-IS-ZERO'),
      'the genesis epoch is zero',
      () {
        expect(SnapshotEpoch.genesis.value, 0);
      },
    );

    testWithEvidence(
      _evidence('REJECTS-NEGATIVE'),
      'a negative epoch is rejected',
      () {
        expect(() => SnapshotEpoch(-1), throwsA(isA<ArgumentError>()));
      },
    );

    testWithEvidence(
      _evidence('STALE-AGAINST-NEWER'),
      'an epoch is stale only against a strictly newer server epoch',
      () {
        expect(SnapshotEpoch(3).isStaleAgainst(SnapshotEpoch(4)), isTrue);
        expect(SnapshotEpoch(4).isStaleAgainst(SnapshotEpoch(4)), isFalse);
        expect(SnapshotEpoch(5).isStaleAgainst(SnapshotEpoch(4)), isFalse);
      },
    );

    testWithEvidence(
      _evidence('COMPARE-EQUALITY-HASH-STRING'),
      'compareTo, equality, hashCode and toString behave consistently',
      () {
        expect(SnapshotEpoch(1).compareTo(SnapshotEpoch(2)), lessThan(0));
        expect(SnapshotEpoch(2).compareTo(SnapshotEpoch(2)), 0);
        expect(SnapshotEpoch(2), SnapshotEpoch(2));
        expect(SnapshotEpoch(2).hashCode, SnapshotEpoch(2).hashCode);
        expect(SnapshotEpoch(2) == SnapshotEpoch(3), isFalse);
        expect(SnapshotEpoch(7).toString(), 'SnapshotEpoch(7)');
      },
    );
  });

  group('ServerSeq', () {
    testWithEvidence(
      _evidence('ZERO-SENTINEL'),
      'the zero sequence sentinel is zero',
      () {
        expect(ServerSeq.zero.value, 0);
      },
    );

    testWithEvidence(
      _evidence('REJECTS-NEGATIVE'),
      'a negative server sequence is rejected',
      () {
        expect(() => ServerSeq(-5), throwsA(isA<ArgumentError>()));
      },
    );

    testWithEvidence(
      _evidence('COMPARE-EQUALITY-HASH-STRING'),
      'compareTo, equality, hashCode and toString behave consistently',
      () {
        expect(ServerSeq(1).compareTo(ServerSeq(9)), lessThan(0));
        expect(ServerSeq(9).compareTo(ServerSeq(9)), 0);
        expect(ServerSeq(4), ServerSeq(4));
        expect(ServerSeq(4).hashCode, ServerSeq(4).hashCode);
        expect(ServerSeq(4) == ServerSeq(5), isFalse);
        expect(ServerSeq(12).toString(), 'ServerSeq(12)');
      },
    );
  });
}
