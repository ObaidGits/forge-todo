// Wave 13 reachability journeys — reminders cluster (tasks 14.1, 14.2, 14.3).
//
// Drives the reminder editor/list UI and the Windows in-app-only due list over
// the real ReminderService, asserting committed-result discipline, the Android
// contextual permission request on enable, and the platform-divergent in-app
// due list. Reminder transports are controllable fakes (no plugin/DB), matching
// the notifications design (§9).
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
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
import 'package:forge/features/notifications/domain/reminder_repository.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/infrastructure/horizon_reminder_scheduler.dart';
import 'package:forge/features/notifications/infrastructure/in_app_reminder_transport.dart';
import 'package:forge/features/notifications/presentation/in_app_due_reminders_section.dart';
import 'package:forge/features/notifications/presentation/reminder_editor_screen.dart';
import 'package:forge/features/notifications/presentation/reminder_list_section.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:integration_test/integration_test.dart';

const ReminderOwnerRef _owner = ReminderOwnerRef(
  ownerType: ReminderOwnerType.task,
  ownerId: 'task-1',
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('14.1 reminder create + committed-result discipline', () {
    testWidgets(
      'reachable: opening the editor from an owner and confirming a valid '
      'trigger commits and closes',
      (WidgetTester tester) async {
        final _RecordingCommands commands = _RecordingCommands();
        await tester.pumpWidget(_editorHost(commands));
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();

        final AppLocalizations l10n = AppLocalizations.of(
          tester.element(find.byType(ReminderEditorScreen)),
        );

        await tester.tap(find.text(l10n.reminderTriggerOffset));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '30');
        await tester.pumpAndSettle();

        await tester.tap(
          find.widgetWithText(FilledButton, l10n.reminderEditorConfirm),
        );
        await tester.pumpAndSettle();

        // Only a committed result closes the editor.
        expect(find.byType(ReminderEditorScreen), findsNothing);
        expect(commands.createInputs, hasLength(1));
        expect(commands.createInputs.single.offsetMinutes, 30);
      },
    );
  });

  group('14.2 Android POST_NOTIFICATIONS contextual permission', () {
    testWidgets(
      'reachable: enabling a reminder contextually requests notification '
      'permission (flow; real OS dialog is manual on device)',
      (WidgetTester tester) async {
        final _FakeTransport transport = _FakeTransport(
          const SchedulerCapability(
            permission: PermissionStatus.notDetermined,
            available: true,
            exactAlarms: true,
            actionsSupported: true,
          ),
        );
        final _ToggleCommands commands = _ToggleCommands();
        await tester.pumpWidget(
          _listHost(
            commands: commands,
            reads: _FakeReadService(<Reminder>[_reminder(enabled: false)]),
            service: _service(transport),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byType(Switch));
        await tester.pumpAndSettle();

        expect(commands.lastEnabled, isTrue);
        expect(transport.requestCount, 1);
      },
    );
  });

  group('14.3 Windows in-app-only reminders due list', () {
    testWidgets(
      'reachable: on the in-app-only platform the due reminders surface in an '
      'in-app list',
      (WidgetTester tester) async {
        final ReminderService service = _dueService(<Reminder>[
          _dueReminder(
            id: 'due',
            local: LocalDateTime(LocalDate(2024, 5, 30), LocalTime(9, 0)),
          ),
          _dueReminder(
            id: 'future',
            local: LocalDateTime(LocalDate(2024, 6, 30), LocalTime(9, 0)),
          ),
        ]);

        await tester.pumpWidget(_inAppHost(inAppOnly: true, service: service));
        await tester.pumpAndSettle();

        final AppLocalizations l10n = AppLocalizations.of(
          tester.element(find.byType(InAppDueRemindersSection)),
        );
        expect(find.text(l10n.inAppRemindersTitle), findsOneWidget);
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
  });
}

// --- Hosts ------------------------------------------------------------------

Widget _editorHost(_RecordingCommands commands) {
  int cmdSeq = 0;
  int remSeq = 0;
  return ProviderScope(
    overrides: <Override>[
      remindersProfileProvider.overrideWithValue(ProfileId('profile-1')),
      reminderCommandServiceProvider.overrideWithValue(commands),
      reminderTimezoneProvider.overrideWithValue('Etc/UTC'),
      reminderCommandIdFactoryProvider.overrideWithValue(
        () => CommandId('cmd-${cmdSeq++}'),
      ),
      reminderIdFactoryProvider.overrideWithValue(
        () => ReminderId('rem-${remSeq++}'),
      ),
    ],
    child: MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ForgeTheme.light(),
      home: Scaffold(
        body: Center(
          child: Builder(
            builder: (BuildContext context) => ElevatedButton(
              onPressed: () => showReminderEditor(
                context,
                owner: _owner,
                allowedCategories: const <ReminderCategory>[
                  ReminderCategory.task,
                ],
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
}

Widget _listHost({
  required _ToggleCommands commands,
  required _FakeReadService reads,
  required ReminderService service,
}) {
  return ProviderScope(
    overrides: <Override>[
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

Widget _inAppHost({required bool inAppOnly, required ReminderService service}) {
  return ProviderScope(
    overrides: <Override>[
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

// --- Services ---------------------------------------------------------------

ReminderService _service(_FakeTransport transport) => ReminderService(
  reads: const _EmptyReadRepo(),
  scheduler: HorizonReminderScheduler(transport),
  transport: transport,
  resolver: TimezonePackageResolver.initialized(),
  clock: const _FixedUtcClock(),
);

ReminderService _dueService(List<Reminder> reminders) {
  final InAppReminderTransport transport = InAppReminderTransport();
  return ReminderService(
    reads: _FakeReadRepo(reminders),
    scheduler: HorizonReminderScheduler(transport),
    transport: transport,
    resolver: TimezonePackageResolver.initialized(),
    clock: const _FixedUtcClock(),
  );
}

// --- Fixtures & fakes -------------------------------------------------------

Reminder _reminder({required bool enabled}) => Reminder(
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
  deliveryStatus: ReminderDeliveryStatus.scheduled,
  createdAtUtc: 0,
  updatedAtUtc: 0,
);

Reminder _dueReminder({required String id, required LocalDateTime local}) =>
    Reminder(
      id: ReminderId(id),
      profileId: ProfileId('profile-1'),
      ownerType: ReminderOwnerType.task,
      ownerId: 'task-$id',
      category: ReminderCategory.task,
      trigger: AbsoluteLocalTrigger(local: local),
      timezoneId: 'Etc/UTC',
      enabled: true,
      deliveryStatus: ReminderDeliveryStatus.pending,
      createdAtUtc: 0,
      updatedAtUtc: 0,
    );

final class _FixedUtcClock implements Clock {
  const _FixedUtcClock();
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 1, 12);
  @override
  String timezoneId() => 'Etc/UTC';
}

final class _FakeTransport implements NotificationTransport {
  _FakeTransport(this._capability);

  SchedulerCapability _capability;
  int requestCount = 0;

  @override
  Future<SchedulerCapability> capability() async => _capability;

  @override
  Future<bool> canOpenSystemNotificationSettings() async => false;

  @override
  Future<bool> openSystemNotificationSettings() async => false;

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

final class _ToggleCommands implements ReminderCommandService {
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

final class _RecordingCommands implements ReminderCommandService {
  final List<CreateReminderInput> createInputs = <CreateReminderInput>[];

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required ReminderId reminderId,
    required CreateReminderInput input,
  }) async {
    createInputs.add(input);
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: commandId,
        resultCode: 'created',
        payloadVersion: 1,
        commitSeq: 1,
        replayed: false,
        resultPayload: '{"id":"${reminderId.value}"}',
      ),
    );
  }

  @override
  Future<Result<CommittedCommandResult>> setEnabled({
    required CommandId commandId,
    required ProfileId profileId,
    required ReminderId reminderId,
    required bool enabled,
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
