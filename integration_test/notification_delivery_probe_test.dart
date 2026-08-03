// On-device notification DELIVERY probe (Android + Linux).
//
// `capability_probe_test.dart` reads what the OS *claims*. This file goes one
// step further and makes the OS actually do the work: it places a real scheduled
// notification through the real plugin, waits past its fire instant, and reports
// whether the request left the pending queue. That transition is the difference
// between "the platform says it can schedule" and "the platform scheduled".
//
// Why this exists separately: the scheduling capability matrix records
// `notificationScheduling`, `androidExactAlarm` and `notificationActions` as
// `unverified`, and a capability read alone cannot honestly close them. Only a
// placed-and-fired request can.
//
// ## The permission problem, and why the request is made in-app
//
// `flutter test -d <device>` installs a fresh debug package for every run, so
// `POST_NOTIFICATIONS` is always in its initial denied state. Granting it over
// `adb` does not work on every device — ColorOS (Realme/Oppo) strips
// `GRANT_RUNTIME_PERMISSIONS` from the shell user, so `pm grant` fails with a
// `SecurityException`. The probe therefore calls the transport's real
// `requestPermission()`, which raises the genuine system dialog, and
// `tool/probe_notification_delivery.sh` accepts it by locating the affirmative
// button through `uiautomator` and tapping it.
//
// That keeps the observation honest in both directions: the grant is a real OS
// grant through the real dialog, and the *design* of the contextual pre-permission
// explanation (`contextualPermission`) is still a human judgement this does not
// claim to make.
//
// ## Why the app is booted first
//
// The app must be running and rendering. On a ColorOS device the security scanner
// takes the foreground shortly after a sideloaded package is installed, and
// `OplusHansManager` then freezes the background process about ten seconds later —
// the VM service disappears and the run reports `did not complete` with no crash
// in logcat. A probe that never mounted a surface was reliably killed that way.
//
// Run through the host script so the dialog is accepted:
//
//   bash tool/probe_notification_delivery.sh <deviceId>
//
// Running it directly on Android reports `permissionGranted: false` and skips the
// delivery leg rather than failing — a probe that failed on a denied permission
// would only teach you to ignore it. On Linux there is no per-app permission, so
// it runs end to end unaided.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/infrastructure/local_notifications_transport.dart';
import 'package:forge/main.dart' as app;
import 'package:integration_test/integration_test.dart';

import 'support/app_boot.dart';

/// How long to wait for the system dialog to be accepted.
///
/// Generous because the host drives the dialog through `uiautomator`, and a
/// single dump-and-tap cycle costs a second or two on a mid-range phone.
const Duration _permissionBudget = Duration(seconds: 60);

/// How far ahead the probe reminder is placed. Long enough that the request is
/// observably pending first, short enough to stay inside a test run.
const Duration _fireDelay = Duration(seconds: 15);

/// How long past the fire instant the pending queue is polled before giving up.
///
/// This is minutes, not seconds, and the length is the finding rather than a
/// convenience. With no exact-alarm permission the transport falls back to
/// `inexactAllowWhileIdle`, and Android batches inexact alarms — it guarantees
/// only that the alarm is not delivered *early*. A 30-second window reported "it
/// never fired", which is indistinguishable from a broken scheduler. Polling for
/// minutes and recording the observed lateness answers the question that actually
/// matters: how far from its requested time a reminder lands on this device.
const Duration _fireBudget = Duration(minutes: 5);

/// Gap between pending-queue reads while waiting for the alarm.
const Duration _firePollInterval = Duration(seconds: 2);

const String _probeReminderId = 'probe-delivery-reminder';
const String _cancelReminderId = 'probe-cancel-reminder';

/// Advances real time while keeping the widget tree pumping.
///
/// A bare `Future.delayed` would stall the app's frames, and a process that stops
/// drawing is exactly what an OEM freezer looks for.
Future<void> _pumpFor(WidgetTester tester, Duration total) async {
  final int slices = total.inMilliseconds ~/ 200;
  for (int i = 0; i < slices; i += 1) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// Polls [transport] until the OS reports the notification permission granted.
Future<SchedulerCapability> _awaitPermission(
  WidgetTester tester,
  NotificationTransport transport,
) async {
  final Stopwatch clock = Stopwatch()..start();
  SchedulerCapability capability = await transport.capability();
  while (capability.permission != PermissionStatus.granted &&
      clock.elapsed < _permissionBudget) {
    await _pumpFor(tester, const Duration(seconds: 1));
    capability = await transport.capability();
  }
  return capability;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'place a real scheduled notification and report delivery',
    (WidgetTester tester) async {
      final Map<String, Object?> observations = <String, Object?>{
        'platform': Platform.operatingSystem,
        'osVersion': Platform.operatingSystemVersion,
        'probe': 'notification-delivery',
      };

      // Boot the real app so there is a live foreground surface for the duration.
      await app.main();
      final LandingSurface landed = await pumpUntilLanded(tester);
      observations['landedOn'] = landed.name;
      expect(
        landed,
        isNot(LandingSurface.neither),
        reason:
            'The app reached neither Today nor onboarding, so nothing below is a '
            'statement about a running app.',
      );

      // The real plugin-backed transport. Deliberately not the app's wired
      // instance: this probe is a statement about the OS, and constructing the
      // same adapter asks the same OS surface without depending on app internals.
      final LocalNotificationsTransport transport =
          LocalNotificationsTransport();

      final SchedulerCapability initial = await transport.capability();
      observations['initialCapability'] = <String, Object?>{
        'available': initial.available,
        'permission': initial.permission.name,
        'canSchedule': initial.canSchedule,
        'exactAlarms': initial.exactAlarms,
        'actionsSupported': initial.actionsSupported,
        'evidenceId': initial.evidenceId,
      };

      // `available` is reported, never asserted. An earlier version required it
      // to be true and then failed on Linux for telling the truth: the corrected
      // transport reports `available: false` there because
      // `flutter_local_notifications_linux` implements no `zonedSchedule` at all
      // (ADR-0004). Asserting a capability turns an honest negative answer into a
      // test failure, which is the opposite of what a probe is for.

      // Raise the real system dialog. The returned status is the plugin's own
      // answer; `_awaitPermission` then re-reads the OS in case the dialog is
      // accepted after this future completes.
      final PermissionStatus requested = await transport.requestPermission();
      observations['requestPermissionReturned'] = requested.name;

      final SchedulerCapability granted = await _awaitPermission(
        tester,
        transport,
      );
      observations['grantedCapability'] = <String, Object?>{
        'permission': granted.permission.name,
        'canSchedule': granted.canSchedule,
        'exactAlarms': granted.exactAlarms,
        'evidenceId': granted.evidenceId,
      };
      observations['permissionGranted'] =
          granted.permission == PermissionStatus.granted;

      // Gate on `canSchedule`, not on the permission alone: it folds in
      // `available`, so a platform that has no scheduler at all is separated from
      // one whose user said no. Both skip the delivery leg, for different
      // reasons, and the reason is recorded.
      if (!granted.canSchedule) {
        observations['delivery'] = <String, Object?>{
          'attempted': false,
          'reason': granted.available
              ? 'Notification permission was not granted within '
                    '${_permissionBudget.inSeconds}s. Run via '
                    'tool/probe_notification_delivery.sh so the host accepts '
                    'the system dialog, or accept it by hand.'
              : 'This platform reports no notification scheduler '
                    '(evidenceId=${granted.evidenceId}), so there is nothing to '
                    'place. On Linux that is expected and correct: see ADR-0004.',
        };
      } else {
        // --- notificationScheduling: place a request the OS must honour --------
        final DateTime fireAt = DateTime.now().toUtc().add(_fireDelay);
        final ScheduledNotification request = ScheduledNotification(
          reminderId: _probeReminderId,
          fireAtUtc: fireAt.microsecondsSinceEpoch,
          category: ReminderCategory.task,
          wantsActions: true,
        );
        final Map<String, Object?> delivery = <String, Object?>{
          'attempted': true,
          'fireAtUtc': fireAt.toIso8601String(),
          'scheduleMode': granted.exactAlarms
              ? 'exactAllowWhileIdle'
              : 'inexact',
        };
        try {
          await transport.schedule(request);
          delivery['accepted'] = true;
        } on NotificationTransportException catch (error) {
          delivery['accepted'] = false;
          delivery['error'] = error.message;
        }

        if (delivery['accepted'] == true) {
          // Present in the pending queue => the OS holds a real alarm for it.
          final List<ScheduledNotification> beforeFire = await transport
              .pending();
          delivery['pendingBeforeFire'] = beforeFire.any(
            (ScheduledNotification n) => n.reminderId == _probeReminderId,
          );
          delivery['pendingCountBeforeFire'] = beforeFire.length;

          // Poll until the request leaves the pending queue. Leaving it means
          // the OS consumed the alarm, i.e. it fired; the host script
          // cross-checks the posted notification through `dumpsys notification`,
          // because a fired one-shot leaves no trace on this side.
          await _pumpFor(tester, _fireDelay);
          final Stopwatch sinceFireAt = Stopwatch()..start();
          bool stillPending = true;
          while (stillPending && sinceFireAt.elapsed < _fireBudget) {
            await _pumpFor(tester, _firePollInterval);
            final List<ScheduledNotification> now = await transport.pending();
            stillPending = now.any(
              (ScheduledNotification n) => n.reminderId == _probeReminderId,
            );
          }
          delivery['fired'] = !stillPending;
          delivery['observedLatenessSeconds'] = stillPending
              ? null
              : sinceFireAt.elapsed.inSeconds;
          delivery['budgetSeconds'] = _fireBudget.inSeconds;
        }
        observations['delivery'] = delivery;

        // --- cancellation: place far ahead, cancel, confirm it left ------------
        final Map<String, Object?> cancellation = <String, Object?>{};
        try {
          await transport.schedule(
            ScheduledNotification(
              reminderId: _cancelReminderId,
              fireAtUtc: DateTime.now()
                  .toUtc()
                  .add(const Duration(hours: 6))
                  .microsecondsSinceEpoch,
              category: ReminderCategory.deadline,
              wantsActions: false,
            ),
          );
          final List<ScheduledNotification> placed = await transport.pending();
          cancellation['placed'] = placed.any(
            (ScheduledNotification n) => n.reminderId == _cancelReminderId,
          );
          cancellation['cancelReportedPresent'] = await transport.cancel(
            _cancelReminderId,
          );
          final List<ScheduledNotification> after = await transport.pending();
          cancellation['goneAfterCancel'] = !after.any(
            (ScheduledNotification n) => n.reminderId == _cancelReminderId,
          );
          // Cancelling an id the OS does not hold must be a no-op, not an error.
          cancellation['absentCancelIsNoop'] =
              await transport.cancel('probe-never-scheduled') == false;
        } on NotificationTransportException catch (error) {
          cancellation['error'] = error.message;
        }
        observations['cancellation'] = cancellation;
      }

      // Never leave probe alarms on a real device.
      await transport.cancel(_probeReminderId);
      await transport.cancel(_cancelReminderId);

      debugPrint(
        '\n===== FORGE NOTIFICATION DELIVERY PROBE '
        '(${Platform.operatingSystem}) =====\n'
        '${const JsonEncoder.withIndent('  ').convert(observations)}\n'
        '===== END FORGE NOTIFICATION DELIVERY PROBE =====\n',
      );
    },
    timeout: const Timeout(Duration(minutes: 12)),
  );
}
