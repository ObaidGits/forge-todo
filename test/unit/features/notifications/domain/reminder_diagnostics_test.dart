import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';

/// Reminder diagnostic model tests (R-NOTIFY-003).
///
/// **Validates: Requirements R-NOTIFY-003**
void main() {
  group('ReminderDiagnosticCode', () {
    test('wire is the enum name and message key is namespaced', () {
      expect(ReminderDiagnosticCode.permissionDenied.wire, 'permissionDenied');
      expect(
        ReminderDiagnosticCode.permissionDenied.safeMessageKey,
        'reminder.diagnostic.permissionDenied',
      );
      expect(
        ReminderDiagnosticCode.osNotificationsUnavailable.safeMessageKey,
        'reminder.diagnostic.osNotificationsUnavailable',
      );
    });
  });

  group('ReminderDiagnostic equality and hashCode', () {
    ReminderDiagnostic build({
      ReminderDiagnosticCode code = ReminderDiagnosticCode.schedulerFailure,
      String? detail = 'boom',
      String? evidenceId = 'E1',
      String? reminderId = 'r1',
    }) => ReminderDiagnostic(
      code: code,
      detail: detail,
      evidenceId: evidenceId,
      reminderId: reminderId,
    );

    test('diagnostics with identical fields are equal', () {
      expect(build(), build());
      expect(build().hashCode, build().hashCode);
    });

    test('each field participates in equality', () {
      expect(
        build(),
        isNot(build(code: ReminderDiagnosticCode.categoryDisabled)),
      );
      expect(build(), isNot(build(detail: 'other')));
      expect(build(), isNot(build(evidenceId: 'E2')));
      expect(build(), isNot(build(reminderId: 'r2')));
    });

    test('a scheduler-wide diagnostic leaves optional fields null', () {
      const ReminderDiagnostic diag = ReminderDiagnostic(
        code: ReminderDiagnosticCode.schedulerUnavailable,
      );
      expect(diag.detail, isNull);
      expect(diag.evidenceId, isNull);
      expect(diag.reminderId, isNull);
    });

    test('is not equal to a non-diagnostic object', () {
      expect(build(), isNot('r1'));
    });

    test('toString names the code, reminder, and evidence', () {
      final String text = build().toString();
      expect(text, contains('schedulerFailure'));
      expect(text, contains('r1'));
      expect(text, contains('E1'));
    });
  });
}
