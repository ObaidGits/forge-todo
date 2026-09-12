/// Host-only tests for adapter-side connectivity snapshots.
///
/// Local task: sync-live-convergence-hardening 3.5.
/// **Validates: Requirements 1.3, 2.3, 3.9**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_connectivity.dart';
import 'package:forge/features/sync/infrastructure/network_interface_sync_connectivity.dart';

void main() {
  test(
    'maps a usable interface to conservative metered connectivity',
    () async {
      final NetworkInterfaceSyncConnectivitySource source =
          NetworkInterfaceSyncConnectivitySource.forTesting(() async => true);

      final SyncEnvironment environment = await source.read();

      expect(environment.connectivity, Connectivity.metered);
      expect(environment.isOnline, isTrue);
    },
  );

  test('maps no usable interface to offline', () async {
    final NetworkInterfaceSyncConnectivitySource source =
        NetworkInterfaceSyncConnectivitySource.forTesting(() async => false);

    expect((await source.read()).connectivity, Connectivity.offline);
  });

  test('degrades a platform probe failure to honest unknown offline', () async {
    final NetworkInterfaceSyncConnectivitySource source =
        NetworkInterfaceSyncConnectivitySource.forTesting(() async {
          throw StateError('synthetic capability failure');
        });

    expect(await source.read(), SyncEnvironment.unknown);
  });
}
