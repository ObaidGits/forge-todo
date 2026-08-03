import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';
import 'package:forge/features/notifications/domain/reminder_reconciliation.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/infrastructure/in_app_reminder_transport.dart';

/// Linux reminder delivery contract (ADR-0004, R-NOTIFY-001/003/004).
///
/// `flutter_local_notifications_linux` 8.0.1 implements no `zonedSchedule`, so a
/// Linux desktop can show a notification now but cannot hold one for later. A
/// real probe run on Ubuntu 26.04
/// (`integration_test/notification_delivery_probe_test.dart`) got
/// `UnimplementedError: zonedSchedule() has not been implemented` for every
/// placement while the capability claimed `canSchedule: true, exactAlarms: true`.
///
/// The reconciler's in-app-only behaviour is already covered by
/// `test/unit/notifications/reminder_reconciliation_test.dart`. What is pinned
/// here is only what the correction added: Linux carries its own evidence id,
/// that id reaches the user-visible diagnostic, and the in-app transport honours
/// the placement contract the composition root now depends on.
///
/// The composition itself (`bootstrap.dart` branching on `Platform.isLinux`) is
/// deliberately not asserted: it reads the real host platform and this suite runs
/// on Linux, so the assertion would pass for the wrong reason on the one OS where
/// the branch cannot be told apart from the default.
void main() {
  InAppReminderTransport linuxTransport() =>
      InAppReminderTransport(evidenceId: InAppReminderTransport.linuxEvidence);

  group('Linux in-app-only reminder transport', () {
    test('carries a Linux evidence id, distinct from Windows', () async {
      final SchedulerCapability linux = await linuxTransport().capability();
      final SchedulerCapability windows = await InAppReminderTransport(
        evidenceId: InAppReminderTransport.windowsEvidence,
      ).capability();

      expect(linux.inAppOnly, isTrue);
      expect(windows.inAppOnly, isTrue);
      // The user-visible consequence is identical; the cause is not. Keeping the
      // ids apart is the only record of which platform a future upstream fix
      // would unblock, so equality here would be a silent loss of information.
      expect(linux.evidenceId, isNot(equals(windows.evidenceId)));
      expect(linux.evidenceId, 'LINUX-IN-APP-ONLY');
    });

    test('the Linux evidence id reaches the visible diagnostic', () async {
      final SchedulerCapability capability = await linuxTransport()
          .capability();

      final ReconciliationPlan plan = HorizonReconciler.plan(
        nowUtc: 1000,
        horizonEndUtc: 100000,
        resolved: <ResolvedReminder>[
          const ResolvedReminder(
            reminderId: 'rem-linux-1',
            category: ReminderCategory.task,
            fireAtUtc: 50000,
          ),
        ],
        currentlyScheduled: const <ScheduledEntry>[],
        settings: NotificationSettings.defaults(),
        capability: capability,
      );

      final ReminderDiagnostic diagnostic = plan.diagnostics.singleWhere(
        (ReminderDiagnostic d) =>
            d.code == ReminderDiagnosticCode.osNotificationsUnavailable,
      );
      expect(diagnostic.evidenceId, 'LINUX-IN-APP-ONLY');
      // The reminder is still reconciled, so state lands in the encrypted store
      // rather than being dropped for want of an OS scheduler.
      expect(plan.toSchedule.map((DesiredSchedule d) => d.reminderId), <String>[
        'rem-linux-1',
      ]);
    });

    test('accepts and cancels placements without throwing', () async {
      final InAppReminderTransport transport = linuxTransport();
      const ScheduledNotification notification = ScheduledNotification(
        reminderId: 'rem-linux-1',
        fireAtUtc: 50000,
        category: ReminderCategory.task,
        wantsActions: true,
      );

      await transport.schedule(notification);

      expect(
        (await transport.pending()).map(
          (ScheduledNotification n) => n.reminderId,
        ),
        <String>['rem-linux-1'],
      );
      expect(await transport.cancel('rem-linux-1'), isTrue);
      expect(await transport.pending(), isEmpty);
      // Cancelling an absent id is a no-op, not an error: reconciliation cancels
      // speculatively from its own diff.
      expect(await transport.cancel('rem-linux-1'), isFalse);
    });
  });
}
