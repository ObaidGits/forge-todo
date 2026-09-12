/// Adapter-side connectivity snapshots for the sync runtime host.
///
/// No timer or subscription lives here. [SyncRuntimeHost] owns cadence and calls
/// [read] from its single one-shot wake. Platform networking types therefore do
/// not cross into application or domain policy.
library;

import 'dart:io' as io;

import 'package:forge/features/sync/domain/sync_connectivity.dart';

/// Injectable platform availability probe used by host-only tests.
typedef SyncNetworkAvailabilityProbe = Future<bool> Function();

/// Conservatively maps usable non-loopback interfaces to sync connectivity.
///
/// Interface presence is only an acceleration hint. A captive portal or route
/// failure still reaches transport backoff, while a missing interface prevents
/// doomed automatic attempts. Online is classified as metered because this
/// dependency-free adapter cannot prove Wi-Fi/cellular cost; data-saver policy
/// can therefore remain conservative.
final class NetworkInterfaceSyncConnectivitySource {
  const NetworkInterfaceSyncConnectivitySource._(this._probe);

  factory NetworkInterfaceSyncConnectivitySource.production() =>
      const NetworkInterfaceSyncConnectivitySource._(_hasUsableInterface);

  /// Test seam containing no [io.NetworkInterface] values.
  const NetworkInterfaceSyncConnectivitySource.forTesting(
    SyncNetworkAvailabilityProbe probe,
  ) : _probe = probe;

  final SyncNetworkAvailabilityProbe _probe;

  Future<SyncEnvironment> read() async {
    try {
      final bool online = await _probe();
      return SyncEnvironment(
        connectivity: online ? Connectivity.metered : Connectivity.offline,
      );
    } on Object {
      // Capability failure is honest unknown/offline, never an invented online
      // state. Foreground cadence tries again from the host's next one-shot wake.
      return SyncEnvironment.unknown;
    }
  }

  static Future<bool> _hasUsableInterface() async {
    final List<io.NetworkInterface> interfaces = await io.NetworkInterface.list(
      includeLoopback: false,
      includeLinkLocal: false,
    );
    return interfaces.any(
      (io.NetworkInterface interface) => interface.addresses.isNotEmpty,
    );
  }
}
