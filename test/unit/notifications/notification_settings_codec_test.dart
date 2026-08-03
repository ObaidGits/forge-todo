import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/infrastructure/notification_settings_codec.dart';

/// **Validates: Requirements R-NOTIFY-006**
void main() {
  group('NotificationSettingsCodec', () {
    test('round-trips quiet hours and per-category enablement', () {
      final NotificationSettings settings = NotificationSettings(
        quietHours: QuietHours(
          enabled: true,
          start: LocalTime(22, 0),
          end: LocalTime(7, 30),
        ),
        categoryEnabled: <ReminderCategory, bool>{
          ReminderCategory.task: true,
          ReminderCategory.habit: false,
          ReminderCategory.study: true,
          ReminderCategory.deadline: false,
          ReminderCategory.workout: true,
        },
        horizonDays: 21,
        maxScheduled: 40,
      );

      final NotificationSettings decoded = NotificationSettingsCodec.decode(
        NotificationSettingsCodec.encode(settings),
      );

      expect(decoded.quietHours.enabled, isTrue);
      expect(decoded.quietHours.start, LocalTime(22, 0));
      expect(decoded.quietHours.end, LocalTime(7, 30));
      expect(decoded.isCategoryEnabled(ReminderCategory.habit), isFalse);
      expect(decoded.isCategoryEnabled(ReminderCategory.deadline), isFalse);
      expect(decoded.isCategoryEnabled(ReminderCategory.task), isTrue);
      expect(decoded.horizonDays, 21);
      expect(decoded.maxScheduled, 40);
    });

    test('decodes null or empty as defaults', () {
      expect(
        NotificationSettingsCodec.decode(null).quietHours.enabled,
        isFalse,
      );
      expect(
        NotificationSettingsCodec.decode('').horizonDays,
        NotificationSettings.defaultHorizonDays,
      );
    });

    test('decodes malformed JSON as defaults rather than throwing', () {
      final NotificationSettings decoded = NotificationSettingsCodec.decode(
        '{not valid json',
      );
      expect(decoded.quietHours.enabled, isFalse);
      for (final ReminderCategory c in ReminderCategory.values) {
        expect(decoded.isCategoryEnabled(c), isTrue);
      }
    });

    test('missing category keys default to enabled', () {
      // A forward-compatible payload that omits a category still enables it.
      const String partial =
          '{"v":1,"quiet_hours":{"enabled":false,"start":"00:00:00",'
          '"end":"00:00:00"},"category_enabled":{"task":false}}';
      final NotificationSettings decoded = NotificationSettingsCodec.decode(
        partial,
      );
      expect(decoded.isCategoryEnabled(ReminderCategory.task), isFalse);
      expect(decoded.isCategoryEnabled(ReminderCategory.habit), isTrue);
    });
  });
}
