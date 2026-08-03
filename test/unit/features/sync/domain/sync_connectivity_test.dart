/// The connectivity/data-saver environment the sync scheduler observes
/// (NFR-PERF-005; design.md §14).
///
/// SyncEnvironment is a pure value: it reports online status, decides whether
/// background/opportunistic sync is permitted under the data-saver policy, and
/// supports copyWith/equality/hashCode/toString.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';

import '../../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-CONNECTIVITY-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.7'),
  requirements: <RequirementId>[RequirementId('NFR-PERF-005')],
);

void main() {
  group('SyncEnvironment.isOnline', () {
    testWithEvidence(
      _evidence('UNKNOWN-DEFAULTS-OFFLINE'),
      'the unknown environment is offline so no doomed sync is attempted',
      () {
        expect(SyncEnvironment.unknown.connectivity, Connectivity.offline);
        expect(SyncEnvironment.unknown.isOnline, isFalse);
      },
    );

    testWithEvidence(
      _evidence('ONLINE-WHEN-NOT-OFFLINE'),
      'metered and unmetered links are online',
      () {
        expect(
          const SyncEnvironment(connectivity: Connectivity.metered).isOnline,
          isTrue,
        );
        expect(
          const SyncEnvironment(connectivity: Connectivity.unmetered).isOnline,
          isTrue,
        );
      },
    );
  });

  group('SyncEnvironment.allowsBackgroundSync', () {
    testWithEvidence(
      _evidence('OFFLINE-BLOCKS-BACKGROUND'),
      'an offline environment never allows background sync',
      () {
        expect(SyncEnvironment.unknown.allowsBackgroundSync, isFalse);
      },
    );

    testWithEvidence(
      _evidence('DATA-SAVER-RESTRICTS-METERED'),
      'data-saver restricts metered background sync but not unmetered',
      () {
        expect(
          const SyncEnvironment(
            connectivity: Connectivity.metered,
            dataSaverEnabled: true,
          ).allowsBackgroundSync,
          isFalse,
        );
        expect(
          const SyncEnvironment(
            connectivity: Connectivity.unmetered,
            dataSaverEnabled: true,
          ).allowsBackgroundSync,
          isTrue,
        );
        expect(
          const SyncEnvironment(
            connectivity: Connectivity.metered,
          ).allowsBackgroundSync,
          isTrue,
        );
      },
    );
  });

  group('SyncEnvironment value semantics', () {
    testWithEvidence(
      _evidence('COPYWITH-OVERRIDES-AND-KEEPS'),
      'copyWith overrides only the provided fields',
      () {
        const SyncEnvironment base = SyncEnvironment(
          connectivity: Connectivity.metered,
        );
        final SyncEnvironment onlyConnectivity = base.copyWith(
          connectivity: Connectivity.unmetered,
        );
        expect(onlyConnectivity.connectivity, Connectivity.unmetered);
        expect(onlyConnectivity.dataSaverEnabled, isFalse);

        final SyncEnvironment onlySaver = base.copyWith(dataSaverEnabled: true);
        expect(onlySaver.connectivity, Connectivity.metered);
        expect(onlySaver.dataSaverEnabled, isTrue);
      },
    );

    testWithEvidence(
      _evidence('EQUALITY-HASH-STRING'),
      'equality, hashCode and toString reflect connectivity and data-saver',
      () {
        const SyncEnvironment a = SyncEnvironment(
          connectivity: Connectivity.unmetered,
          dataSaverEnabled: true,
        );
        const SyncEnvironment b = SyncEnvironment(
          connectivity: Connectivity.unmetered,
          dataSaverEnabled: true,
        );
        expect(a, b);
        expect(a.hashCode, b.hashCode);
        expect(
          a ==
              const SyncEnvironment(
                connectivity: Connectivity.metered,
                dataSaverEnabled: true,
              ),
          isFalse,
        );
        expect(a.toString(), contains('unmetered'));
        expect(a.toString(), contains('dataSaver=true'));
      },
    );
  });
}
