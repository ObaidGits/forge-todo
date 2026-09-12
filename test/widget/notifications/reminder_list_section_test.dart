import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/time/timezone_resolver.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/application/reminder_command_service.dart';
import 'package:forge/features/notifications/application/reminder_commands.dart';
import 'package:forge/features/notifications/application/reminder_read_service.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_diagnostics.dart';
import 'package:forge/features/notifications/domain/reminder_repository.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/infrastructure/horizon_reminder_scheduler.dart';
import 'package:forge/features/notifications/presentation/reminder_list_section.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A [NotificationTransport] whose capability and permission are directly
/// controllable, recording how many times a contextual request was made. No
/// real plugin or database is involved (design §9).
final class _FakeTransport implements NotificationTransport {
  _FakeTransport(this._capability);

  SchedulerCapability _capability;
  int requestCount = 0;

  @override
  Future<SchedulerCapability> capability() async => _capability;

  /// Records whether a surface asked to open OS notification settings, so the
  /// "permanently denied" path can be asserted without a platform channel.
  int openSettingsCalls = 0;

  @override
  Future<bool> canOpenSystemNotificationSettings() async => true;

  @override
  Future<bool> openSystemNotificationSettings() async {
    openSettingsCalls += 1;
    return true;
  }

  @override
  Future<PermissionStatus> requestPermission() async {
    requestCount += 1;
    _capability = SchedulerCapability(
      permission: PermissionStatus.granted,
      available: _capability.available,
      exactAlarms: _capability.exactAlarms,
      actionsSupported: _capability.actionsSupported,
    );
    return PermissionStatus.granted;
  }

  @override
  Future<List<ScheduledNotification>> pending() async =>
      const <ScheduledNotification>[];

  @override
  Future<void> schedule(ScheduledNotification notification) async {}

  @override
  Future<bool> cancel(String reminderId) async => false;
}

/// An empty durable read repository so [ReminderService.reconcile] can run
/// harmlessly during the fire-and-forget post-commit reconcile.
final class _EmptyReadRepo implements ReminderReadRepository {
  const _EmptyReadRepo();

  @override
  Future<List<Reminder>> enabledReminders(String profileId) async =>
      const <Reminder>[];

  @override
  Future<Reminder?> find(String profileId, String reminderId) async => null;

  @override
  Future<List<Reminder>> forOwner(
    String profileId, {
    required String ownerType,
    required String ownerId,
  }) async => const <Reminder>[];
}

/// A read projection returning a fixed reminder list for the owner screen.
final class _FakeReadService implements ReminderReadService {
  _FakeReadService(this._reminders);

  final List<Reminder> _reminders;

  @override
  Future<List<Reminder>> forOwner({
    required String profileId,
    required ReminderOwnerType ownerType,
    required String ownerId,
  }) async => _reminders;

  @override
  Future<Reminder?> find({
    required String profileId,
    required String reminderId,
  }) async => null;

  @override
  Future<NotificationSettings> settings(String profileId) async =>
      NotificationSettings.defaults();
}

/// A command service that records the last [setEnabled] flag and always
/// commits.
final class _RecordingCommands implements ReminderCommandService {
  bool? lastEnabled;

  @override
  Future<Result<CommittedCommandResult>> setEnabled({
    required CommandId commandId,
    required ProfileId profileId,
    required ReminderId reminderId,
    required bool enabled,
  }) async {
    lastEnabled = enabled;
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: commandId,
        resultCode: 'ok',
        payloadVersion: 1,
        commitSeq: 1,
        replayed: false,
        resultPayload: '{}',
      ),
    );
  }

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required ReminderId reminderId,
    required CreateReminderInput input,
  }) async => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> delete({
    required CommandId commandId,
    required ProfileId profileId,
    required ReminderId reminderId,
  }) async => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> applyAction({
    required CommandId commandId,
    required ProfileId profileId,
    required ReminderId reminderId,
    required ReminderAction action,
  }) async => throw UnimplementedError();
}

final class _FixedUtcClock implements Clock {
  const _FixedUtcClock();

  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 1, 12);

  @override
  String timezoneId() => 'Etc/UTC';
}

const ReminderOwnerRef _owner = ReminderOwnerRef(
  ownerType: ReminderOwnerType.task,
  ownerId: 'task-1',
);

Reminder _reminder({required bool enabled, String? lastDiagnosticCode}) =>
    Reminder(
      id: ReminderId('rem-1'),
      profileId: ProfileId('profile-1'),
      ownerType: ReminderOwnerType.task,
      ownerId: 'task-1',
      category: ReminderCategory.task,
      trigger: AbsoluteLocalTrigger(
        local: LocalDateTime(LocalDate(2024, 6, 2), LocalTime(9, 0)),
      ),
      timezoneId: 'Etc/UTC',
      enabled: enabled,
      deliveryStatus: lastDiagnosticCode == null
          ? ReminderDeliveryStatus.scheduled
          : ReminderDeliveryStatus.skipped,
      createdAtUtc: 0,
      updatedAtUtc: 0,
      lastDiagnosticCode: lastDiagnosticCode,
    );

Widget _host({
  required _RecordingCommands commands,
  required _FakeReadService reads,
  required ReminderService service,
}) {
  return ProviderScope(
    overrides: [
      remindersProfileProvider.overrideWithValue(ProfileId('profile-1')),
      reminderCommandServiceProvider.overrideWithValue(commands),
      reminderReadServiceProvider.overrideWithValue(reads),
      reminderServiceProvider.overrideWithValue(service),
      reminderTimezoneProvider.overrideWithValue('Etc/UTC'),
      reminderCommandIdFactoryProvider.overrideWithValue(
        () => CommandId('cmd-toggle'),
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ForgeTheme.light(),
      home: Scaffold(
        body: ReminderListSection(
          owner: _owner,
          allowedCategories: const <ReminderCategory>[ReminderCategory.task],
        ),
      ),
    ),
  );
}

ReminderService _service(_FakeTransport transport) => ReminderService(
  reads: const _EmptyReadRepo(),
  scheduler: HorizonReminderScheduler(transport),
  transport: transport,
  resolver: TimezonePackageResolver.initialized(),
  clock: const _FixedUtcClock(),
);

void main() {
  testWidgets(
    'enabling a reminder contextually requests notification permission '
    '(R-NOTIFY-002)',
    (WidgetTester tester) async {
      final _FakeTransport transport = _FakeTransport(
        const SchedulerCapability(
          permission: PermissionStatus.notDetermined,
          available: true,
          exactAlarms: true,
          actionsSupported: true,
        ),
      );
      final _RecordingCommands commands = _RecordingCommands();
      final _FakeReadService reads = _FakeReadService(<Reminder>[
        _reminder(enabled: false),
      ]);

      await tester.pumpWidget(
        _host(commands: commands, reads: reads, service: _service(transport)),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Switch));
      await tester.pumpAndSettle();

      expect(commands.lastEnabled, isTrue);
      expect(transport.requestCount, 1);
    },
  );

  testWidgets('disabling a reminder does not request notification permission '
      '(R-NOTIFY-002)', (WidgetTester tester) async {
    final _FakeTransport transport = _FakeTransport(
      const SchedulerCapability(
        permission: PermissionStatus.notDetermined,
        available: true,
        exactAlarms: true,
        actionsSupported: true,
      ),
    );
    final _RecordingCommands commands = _RecordingCommands();
    final _FakeReadService reads = _FakeReadService(<Reminder>[
      _reminder(enabled: true),
    ]);

    await tester.pumpWidget(
      _host(commands: commands, reads: reads, service: _service(transport)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(commands.lastEnabled, isFalse);
    expect(transport.requestCount, 0);
  });

  testWidgets('a permission-denied diagnostic is surfaced in the reminder row '
      '(R-NOTIFY-003)', (WidgetTester tester) async {
    final _FakeTransport transport = _FakeTransport(
      SchedulerCapability.fullyCapable(),
    );
    final _RecordingCommands commands = _RecordingCommands();
    final _FakeReadService reads = _FakeReadService(<Reminder>[
      _reminder(
        enabled: true,
        lastDiagnosticCode: ReminderDiagnosticCode.permissionDenied.wire,
      ),
    ]);

    await tester.pumpWidget(
      _host(commands: commands, reads: reads, service: _service(transport)),
    );
    await tester.pumpAndSettle();

    final AppLocalizations l10n = AppLocalizations.of(
      tester.element(find.byType(ReminderListSection)),
    );
    expect(find.text(l10n.reminderDiagnosticPermissionDenied), findsOneWidget);
  });
}
