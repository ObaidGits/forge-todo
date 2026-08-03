import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/features/notifications/application/reminder_commands.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/infrastructure/reminder_read_service_drift.dart';
import 'package:forge/features/notifications/infrastructure/settings_notification_settings_store.dart';

import 'reminder_test_support.dart';

CreateReminderInput _absolute(String ownerId, {int hour = 9}) =>
    CreateReminderInput(
      ownerType: ReminderOwnerType.task,
      ownerId: ownerId,
      triggerKind: ReminderTriggerKind.absolute,
      timezoneId: 'Etc/UTC',
      absoluteLocal: LocalDateTime(LocalDate(2024, 7, 1), LocalTime(hour, 0)),
    );

/// **Validates: Requirements R-NOTIFY-001, R-NOTIFY-003, R-NOTIFY-006**
void main() {
  group('DriftReminderReadService', () {
    test('forOwner returns only the owner\'s non-deleted reminders', () async {
      final ReminderHarness h = await ReminderHarness.open();
      addTearDown(h.close);
      final SettingsNotificationSettingsStore store =
          SettingsNotificationSettingsStore(h.db, h.clock);
      final DriftReminderReadService service = DriftReminderReadService(
        reads: h.reads,
        settingsStore: store,
      );

      await h.commands.create(
        commandId: h.cmd('c1'),
        profileId: h.profileId,
        reminderId: h.rid('a'),
        input: _absolute('task-a'),
      );
      await h.commands.create(
        commandId: h.cmd('c2'),
        profileId: h.profileId,
        reminderId: h.rid('b'),
        input: _absolute('task-b'),
      );
      // Delete the task-b reminder: it must not appear for its owner.
      await h.commands.delete(
        commandId: h.cmd('d1'),
        profileId: h.profileId,
        reminderId: h.rid('b'),
      );

      final List<Reminder> forA = await service.forOwner(
        profileId: h.profileId.value,
        ownerType: ReminderOwnerType.task,
        ownerId: 'task-a',
      );
      expect(forA, hasLength(1));
      expect(forA.single.id, h.rid('a'));

      final List<Reminder> forB = await service.forOwner(
        profileId: h.profileId.value,
        ownerType: ReminderOwnerType.task,
        ownerId: 'task-b',
      );
      expect(forB, isEmpty);
    });

    test('settings default to enabled with no quiet hours', () async {
      final ReminderHarness h = await ReminderHarness.open();
      addTearDown(h.close);
      final DriftReminderReadService service = DriftReminderReadService(
        reads: h.reads,
        settingsStore: SettingsNotificationSettingsStore(h.db, h.clock),
      );
      final NotificationSettings settings = await service.settings(
        h.profileId.value,
      );
      expect(settings.quietHours.enabled, isFalse);
      for (final ReminderCategory c in ReminderCategory.values) {
        expect(settings.isCategoryEnabled(c), isTrue);
      }
    });

    test(
      'durably saves and reloads quiet hours and category switches',
      () async {
        final ReminderHarness h = await ReminderHarness.open();
        addTearDown(h.close);
        final SettingsNotificationSettingsStore store =
            SettingsNotificationSettingsStore(h.db, h.clock);

        final NotificationSettings next = NotificationSettings.defaults()
            .copyWith(
              quietHours: QuietHours(
                enabled: true,
                start: LocalTime(23, 0),
                end: LocalTime(6, 0),
              ),
              categoryEnabled: <ReminderCategory, bool>{
                for (final ReminderCategory c in ReminderCategory.values)
                  c: true,
                ReminderCategory.workout: false,
              },
            );
        await store.save(h.profileId.value, next);

        // A fresh read service instance reads the durable value back.
        final DriftReminderReadService service = DriftReminderReadService(
          reads: h.reads,
          settingsStore: SettingsNotificationSettingsStore(h.db, h.clock),
        );
        final NotificationSettings loaded = await service.settings(
          h.profileId.value,
        );
        expect(loaded.quietHours.enabled, isTrue);
        expect(loaded.quietHours.start, LocalTime(23, 0));
        expect(loaded.isCategoryEnabled(ReminderCategory.workout), isFalse);
        expect(loaded.isCategoryEnabled(ReminderCategory.task), isTrue);
      },
    );

    test('saving is idempotent and upserts a single settings row', () async {
      final ReminderHarness h = await ReminderHarness.open();
      addTearDown(h.close);
      final SettingsNotificationSettingsStore store =
          SettingsNotificationSettingsStore(h.db, h.clock);
      await store.save(h.profileId.value, NotificationSettings.defaults());
      await store.save(
        h.profileId.value,
        NotificationSettings.defaults().copyWith(
          quietHours: QuietHours(
            enabled: true,
            start: LocalTime(22, 0),
            end: LocalTime(7, 0),
          ),
        ),
      );
      final int rows = await h.scalarInt(
        "SELECT COUNT(*) FROM settings WHERE setting_key = "
        "'notifications.settings.v1'",
      );
      expect(rows, 1);
    });
  });
}
