import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';

/// Notification settings / quiet-hours value tests (R-NOTIFY-006).
///
/// **Validates: Requirements R-NOTIFY-006**
void main() {
  group('QuietHours equality and hashCode', () {
    QuietHours build({bool enabled = true, LocalTime? start, LocalTime? end}) =>
        QuietHours(
          enabled: enabled,
          start: start ?? LocalTime(22, 0),
          end: end ?? LocalTime(7, 0),
        );

    test('windows with identical fields are equal with equal hashCodes', () {
      expect(build(), build());
      expect(build().hashCode, build().hashCode);
    });

    test('each field participates in equality', () {
      expect(build(), isNot(build(enabled: false)));
      expect(build(), isNot(build(start: LocalTime(21, 0))));
      expect(build(), isNot(build(end: LocalTime(6, 0))));
    });

    test('is not equal to a non-QuietHours object', () {
      expect(build(), isNot('quiet'));
    });

    test('the disabled window equals another disabled window', () {
      expect(QuietHours.disabled(), QuietHours.disabled());
      expect(QuietHours.disabled().hashCode, QuietHours.disabled().hashCode);
      expect(QuietHours.disabled().enabled, isFalse);
    });
  });

  group('NotificationSettings', () {
    test('defaults enable every category with no quiet hours', () {
      final NotificationSettings settings = NotificationSettings.defaults();
      expect(settings.quietHours.enabled, isFalse);
      expect(settings.horizonDays, NotificationSettings.defaultHorizonDays);
      expect(settings.maxScheduled, NotificationSettings.defaultMaxScheduled);
      for (final ReminderCategory c in ReminderCategory.values) {
        expect(settings.isCategoryEnabled(c), isTrue);
      }
    });

    test('isCategoryEnabled defaults to true for an unmapped category', () {
      const NotificationSettings settings = NotificationSettings(
        quietHours: QuietHours(
          enabled: false,
          start: LocalTime.midnight,
          end: LocalTime.midnight,
        ),
        categoryEnabled: <ReminderCategory, bool>{
          ReminderCategory.habit: false,
        },
      );
      expect(settings.isCategoryEnabled(ReminderCategory.habit), isFalse);
      expect(settings.isCategoryEnabled(ReminderCategory.task), isTrue);
    });
  });
}
