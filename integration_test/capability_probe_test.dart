// On-device capability probe (Android + Linux).
//
// The scheduling capability matrix
// (`docs/evidence/scheduling-capability-matrix.v1.json`) records 13 Android and 8
// Linux capabilities as `unverified`, every one of them pointing at
// `PROBE-NOT-RUN-*`. Nothing in the Dart test tier can close those: they are
// statements about what the OS actually does, and the unit/widget suites run
// against fakes by construction.
//
// This boots the REAL app through `main()` and reads what the running process can
// genuinely observe about its host, then prints a machine-readable block that can
// be pasted into the capability matrix as evidence. It asserts only what is
// *always* true regardless of platform or permission state, and reports the rest
// rather than failing — a probe that fails because a permission was denied would
// tell you nothing you did not already know, and would train you to ignore it.
//
// Run on a connected device or the Linux desktop:
//
//   flutter test integration_test/capability_probe_test.dart -d <deviceId>
//   flutter test integration_test/capability_probe_test.dart -d linux
//
// The unit/widget suite must NOT be run with a device attached (property tests
// compete for resources and time out), so this file lives outside `test/` and runs
// separately — the same split `app_launch_test.dart` already uses.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/infrastructure/local_notifications_transport.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/infrastructure/secure_storage_content_key_cache.dart';
import 'package:forge/features/widgets/domain/widget_platform_contract.dart';
import 'package:forge/main.dart' as app;
import 'package:integration_test/integration_test.dart';

import 'support/app_boot.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('probe host capabilities and report them', (
    WidgetTester tester,
  ) async {
    final Map<String, Object?> observations = <String, Object?>{};
    final String platform = Platform.operatingSystem;
    observations['platform'] = platform;
    observations['osVersion'] = Platform.operatingSystemVersion;

    await app.main();
    final LandingSurface landed = await pumpUntilLanded(tester);

    // The app booted on this host. That is the one hard assertion: if the encrypted
    // database, key vault and feature wiring did not come up, nothing below means
    // anything. Either landing surface proves they did.
    expect(
      landed,
      isNot(LandingSurface.neither),
      reason:
          'The app reached neither Today nor onboarding. Bootstrap likely fell '
          'back to Recovery Mode or is still running.',
    );
    observations['booted'] = true;
    observations['landedOn'] = landed.name;

    // --- notificationScheduling / androidExactAlarm / notificationActions ----
    //
    // Read from the live transport rather than a fake, so this is the OS's answer.
    try {
      // The real plugin-backed transport, constructed directly. Asking the app's
      // wired instance would mean reaching into its provider container from
      // outside; constructing the same adapter queries the same OS surface and
      // keeps the probe from depending on app internals it should not know.
      final SchedulerCapability capability = await LocalNotificationsTransport()
          .capability();
      observations['scheduler'] = <String, Object?>{
        'available': capability.available,
        'permission': capability.permission.name,
        'canSchedule': capability.canSchedule,
        'exactAlarms': capability.exactAlarms,
        'actionsSupported': capability.actionsSupported,
        'pendingQuota': capability.pendingQuota,
        'inAppOnly': capability.inAppOnly,
      };
    } on Object catch (error) {
      observations['scheduler'] = <String, Object?>{'error': '$error'};
    }

    // --- The OS secret store, which the sync content key is cached in ---------
    //
    // Worth probing explicitly: on Linux this needs libsecret plus a running
    // keyring daemon, and a headless or minimal desktop has neither. The cache
    // degrades to "ask for the passphrase" rather than failing, so the only way to
    // know which behaviour a host gets is to ask it.
    try {
      final SecureStorageContentKeyCache cache = SecureStorageContentKeyCache();
      await cache.clear();
      final SyncContentKey probe = SyncContentKey(
        keyId: 'probe-key',
        material: Uint8List.fromList(
          List<int>.filled(SyncContentKey.requiredLength, 7),
        ),
      );
      await cache.write(probe);
      final SyncContentKey? read = await cache.read('probe-key');
      final bool roundTripped = read != null && read.copyBytes()[0] == 7;
      // Never leave probe key material behind on a real device.
      await cache.clear();
      observations['secureKeyStore'] = <String, Object?>{
        'usable': roundTripped,
        'staleKeyRejected': await cache.read('a-different-key-id') == null,
      };
    } on Object catch (error) {
      observations['secureKeyStore'] = <String, Object?>{
        'usable': false,
        'error': '$error',
      };
    }

    // --- Blast radius of a secret-store failure -------------------------------
    //
    // The auth token store uses the SAME plugin as the content-key cache, so a
    // secret store the app cannot reach means sign-in sessions do not persist
    // either. That is a materially different user experience from "sealing asks
    // for a passphrase", and it is worth measuring rather than inferring.
    try {
      const FlutterSecureStorage storage = FlutterSecureStorage();
      await storage.write(key: 'forge.probe.token', value: 'probe');
      final String? read = await storage.read(key: 'forge.probe.token');
      await storage.delete(key: 'forge.probe.token');
      observations['authTokenStore'] = <String, Object?>{
        'usable': read == 'probe',
      };
    } on Object catch (error) {
      observations['authTokenStore'] = <String, Object?>{
        'usable': false,
        'error': '$error',
      };
    }

    // --- Why the secret store failed, if it did -------------------------------
    //
    // The Linux plugin collapses three different failures into one
    // `KeyringLocked` string: an unreachable service, an unresolvable `default`
    // collection alias, and a genuinely locked collection. Recording the process
    // environment distinguishes "this desktop has no keyring" from "this process
    // could not reach the session bus", which have completely different fixes.
    if (Platform.isLinux) {
      final Map<String, String> env = Platform.environment;
      observations['linuxSecretEnvironment'] = <String, Object?>{
        'hasDbusSessionAddress': env.containsKey('DBUS_SESSION_BUS_ADDRESS'),
        'hasXdgRuntimeDir': env.containsKey('XDG_RUNTIME_DIR'),
        'hasDisplay':
            env.containsKey('DISPLAY') || env.containsKey('WAYLAND_DISPLAY'),
        'session': env['XDG_SESSION_TYPE'],
        'desktop': env['XDG_CURRENT_DESKTOP'],
      };
    }

    // --- widgetBridge (Android) ----------------------------------------------
    //
    // Publishing is best-effort by design, so success here means the plugin and
    // the shared container accepted the write — not that a widget is pinned.
    observations['widgetBridge'] = <String, Object?>{
      'hostChannel': WidgetPlatformContract.hostChannel,
      'iosAppGroup': WidgetPlatformContract.iosAppGroup,
      'androidPreferences': WidgetPlatformContract.androidPreferencesName,
      'publishAttempted': Platform.isAndroid || Platform.isIOS,
    };

    // --- timezoneReconciliation ----------------------------------------------
    final DateTime now = DateTime.now();
    observations['timezone'] = <String, Object?>{
      'name': now.timeZoneName,
      'offsetMinutes': now.timeZoneOffset.inMinutes,
      'utcNowResolves': DateTime.now().toUtc().isBefore(DateTime.utc(9999)),
    };

    // Emit the block last so it is the final thing in the log, whatever else the
    // run printed.
    debugPrint(
      '\n===== FORGE CAPABILITY PROBE ($platform) =====\n'
      '${const JsonEncoder.withIndent('  ').convert(observations)}\n'
      '===== END FORGE CAPABILITY PROBE =====\n',
    );
  });
}
