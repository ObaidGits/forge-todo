import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/time/timezone_resolver.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_repository.dart';
import 'package:forge/features/notifications/infrastructure/horizon_reminder_scheduler.dart';
import 'package:forge/features/notifications/infrastructure/in_app_reminder_transport.dart';
import 'package:forge/features/notifications/presentation/in_app_due_reminders_section.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A durable read repository returning a fixed reminder set, so the derived
/// due list can be exercised without a database.
final class _FakeReadRepo implements ReminderReadRepository {
  _FakeReadRepo(this._reminders);

  final List<Reminder> _reminders;

  @override
  Future<List<Reminder>> enabledReminders(String profileId) async =>
      _reminders.where((Reminder r) => r.enabled && !r.isDeleted).toList();

  @override
  Future<Reminder?> find(String profileId, String reminderId) async => null;

  @override
  Future<List<Reminder>> forOwner(
    String profileId, {
    required String ownerType,
    required String ownerId,
  }) async => _reminders;
}

final class _FixedUtcClock implements Clock {
  const _FixedUtcClock();

  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 1, 12);

  @override
  String timezoneId() => 'Etc/UTC';
}

Reminder _reminder({
  required String id,
  required LocalDateTime local,
  bool enabled = true,
}) => Reminder(
  id: ReminderId(id),
  profileId: ProfileId('profile-1'),
  ownerType: ReminderOwnerType.task,
  ownerId: 'task-$id',
  category: ReminderCategory.task,
  trigger: AbsoluteLocalTrigger(local: local),
  timezoneId: 'Etc/UTC',
  enabled: enabled,
  deliveryStatus: ReminderDeliveryStatus.pending,
  createdAtUtc: 0,
  updatedAtUtc: 0,
);

ReminderService _service(List<Reminder> reminders) {
  final InAppReminderTransport transport = InAppReminderTransport();
  return ReminderService(
    reads: _FakeReadRepo(reminders),
    scheduler: HorizonReminderScheduler(transport),
    transport: transport,
    resolver: TimezonePackageResolver.initialized(),
    clock: const _FixedUtcClock(),
  );
}

Widget _host({required bool inAppOnly, required ReminderService service}) {
  return ProviderScope(
    overrides: [
      remindersInAppOnlyProvider.overrideWithValue(inAppOnly),
      remindersConfiguredProvider.overrideWithValue(true),
      remindersProfileProvider.overrideWithValue(ProfileId('profile-1')),
      reminderServiceProvider.overrideWithValue(service),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ForgeTheme.light(),
      home: const Scaffold(body: InAppDueRemindersSection()),
    ),
  );
}

void main() {
  testWidgets(
    'lists due reminders in-app on the in-app-only platform (R-NOTIFY-003)',
    (WidgetTester tester) async {
      final ReminderService service = _service(<Reminder>[
        // Past -> due.
        _reminder(
          id: 'due',
          local: LocalDateTime(LocalDate(2024, 5, 30), LocalTime(9, 0)),
        ),
        // Future -> not due.
        _reminder(
          id: 'future',
          local: LocalDateTime(LocalDate(2024, 6, 30), LocalTime(9, 0)),
        ),
      ]);

      await tester.pumpWidget(_host(inAppOnly: true, service: service));
      await tester.pumpAndSettle();

      final AppLocalizations l10n = AppLocalizations.of(
        tester.element(find.byType(InAppDueRemindersSection)),
      );
      expect(find.text(l10n.inAppRemindersTitle), findsOneWidget);
      expect(find.text(l10n.inAppRemindersDescription), findsOneWidget);
      // Exactly the due reminder is rendered.
      expect(
        find.byKey(const ValueKey<String>('due-reminder-due')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('due-reminder-future')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'renders nothing on OS-notification platforms (no behavior change)',
    (WidgetTester tester) async {
      final ReminderService service = _service(<Reminder>[
        _reminder(
          id: 'due',
          local: LocalDateTime(LocalDate(2024, 5, 30), LocalTime(9, 0)),
        ),
      ]);

      await tester.pumpWidget(_host(inAppOnly: false, service: service));
      await tester.pumpAndSettle();

      final AppLocalizations l10n = AppLocalizations.of(
        tester.element(find.byType(InAppDueRemindersSection)),
      );
      expect(find.text(l10n.inAppRemindersTitle), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('due-reminder-due')),
        findsNothing,
      );
    },
  );
}
