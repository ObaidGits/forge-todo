import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/features/notifications/application/reminder_commands.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';
import 'package:forge/features/notifications/domain/reminder_reconciliation.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';

import 'reminder_test_support.dart';

/// The Windows in-app-only capability: an available in-app scheduler with no OS
/// notification transport (design §17, R-NOTIFY-003).
const SchedulerCapability _inAppCapability = SchedulerCapability(
  permission: PermissionStatus.granted,
  available: true,
  exactAlarms: true,
  actionsSupported: false,
  inAppOnly: true,
  evidenceId: 'WINDOWS-IN-APP-ONLY',
);

Future<void> _createAbsolute(
  ReminderHarness h, {
  required String seed,
  required LocalDateTime local,
  String timezoneId = 'Etc/UTC',
}) async {
  final result = await h.commands.create(
    commandId: h.cmd('create-$seed'),
    profileId: h.profileId,
    reminderId: h.rid(seed),
    input: CreateReminderInput(
      ownerType: ReminderOwnerType.task,
      ownerId: 'task-$seed',
      triggerKind: ReminderTriggerKind.absolute,
      timezoneId: timezoneId,
      absoluteLocal: local,
    ),
  );
  expect(result.failureOrNull, isNull);
}

/// **Validates: Requirements R-NOTIFY-003, R-NOTIFY-004, R-GEN-001**
void main() {
  group('given the Windows in-app-only reminder path', () {
    test(
      'reconcile records honest state in the encrypted store and surfaces the '
      'in-app-only diagnostic',
      () async {
        final ReminderHarness h = await ReminderHarness.open(
          initialUtc: DateTime.utc(2024, 6, 28, 12),
          capability: _inAppCapability,
        );
        addTearDown(h.close);
        // A future reminder is reconciled into the in-app scheduler.
        await _createAbsolute(
          h,
          seed: 'future',
          local: LocalDateTime(LocalDate(2024, 6, 30), LocalTime(9, 0)),
        );

        final ReconciliationOutcome outcome = await h.service.reconcile(
          h.profileId.value,
          ReconciliationTrigger.launch,
        );

        // Honest: OS notifications unavailable is reported...
        expect(
          outcome.diagnostics.any(
            (ReminderDiagnostic d) =>
                d.code == ReminderDiagnosticCode.osNotificationsUnavailable,
          ),
          isTrue,
        );
        // ...and OS-only degradations are not falsely reported.
        expect(
          outcome.diagnostics.any(
            (ReminderDiagnostic d) =>
                d.code == ReminderDiagnosticCode.unsupportedActions,
          ),
          isFalse,
        );

        // The reconciled state is durable in the encrypted store: the future
        // reminder is scheduled and its honest diagnostic is recorded.
        final Map<String, Object?>? row = await h.firstRow(
          'SELECT delivery_status, last_diagnostic_code, next_fire_at_utc '
          'FROM reminders WHERE id = ?',
          <Object?>[h.rid('future').value],
        );
        expect(row!['delivery_status'], 'scheduled');
        expect(row['last_diagnostic_code'], 'osNotificationsUnavailable');
        expect(row['next_fire_at_utc'], isNotNull);
      },
    );

    test('surfaces due reminders in the in-app due list', () async {
      final ReminderHarness h = await ReminderHarness.open(
        initialUtc: DateTime.utc(2024, 6, 28, 12),
        capability: _inAppCapability,
      );
      addTearDown(h.close);

      // One reminder already due (in the past) and one still in the future.
      await _createAbsolute(
        h,
        seed: 'due',
        local: LocalDateTime(LocalDate(2024, 6, 27), LocalTime(9, 0)),
      );
      await _createAbsolute(
        h,
        seed: 'future',
        local: LocalDateTime(LocalDate(2024, 6, 30), LocalTime(9, 0)),
      );

      final List<DueReminder> due = await h.service.dueReminders(
        h.profileId.value,
      );

      expect(due.map((DueReminder d) => d.reminder.id.value), <String>[
        h.rid('due').value,
      ]);
      expect(
        due.single.dueAtUtc,
        DateTime.utc(2024, 6, 27, 9).microsecondsSinceEpoch,
      );
    });
  });
}
