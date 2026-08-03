import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/notifications/application/reminder_command_service.dart';
import 'package:forge/features/notifications/application/reminder_commands.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/presentation/reminder_editor_screen.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A recording fake command service that can be told to fail the first N
/// create calls, so committed-result discipline and same-id retry can be
/// asserted without a real database.
final class _RecordingReminderCommands implements ReminderCommandService {
  _RecordingReminderCommands({this.failuresBeforeSuccess = 0});

  int failuresBeforeSuccess;
  final List<CommandId> createCommandIds = <CommandId>[];
  final List<ReminderId> createReminderIds = <ReminderId>[];
  final List<CreateReminderInput> createInputs = <CreateReminderInput>[];

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required ReminderId reminderId,
    required CreateReminderInput input,
  }) async {
    createCommandIds.add(commandId);
    createReminderIds.add(reminderId);
    createInputs.add(input);
    if (failuresBeforeSuccess > 0) {
      failuresBeforeSuccess -= 1;
      return const Failed<CommittedCommandResult>(
        Failure(
          kind: FailureKind.storage,
          code: 'reminder.test_failure',
          safeMessageKey: 'error.storage',
          retryable: true,
        ),
      );
    }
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

Widget _host({
  required _RecordingReminderCommands commands,
  int commandIdCounter = 0,
}) {
  int cmdSeq = commandIdCounter;
  int remSeq = 0;
  return ProviderScope(
    overrides: [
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
      home: const _Opener(),
    ),
  );
}

final class _Opener extends StatelessWidget {
  const _Opener();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Builder(
          builder: (BuildContext context) => ElevatedButton(
            onPressed: () => showReminderEditor(
              context,
              owner: const ReminderOwnerRef(
                ownerType: ReminderOwnerType.task,
                ownerId: 'task-1',
              ),
              allowedCategories: const <ReminderCategory>[
                ReminderCategory.task,
              ],
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
  }
}

void main() {
  testWidgets('confirm is disabled until exactly one trigger input is valid', (
    WidgetTester tester,
  ) async {
    final _RecordingReminderCommands commands = _RecordingReminderCommands();
    await tester.pumpWidget(_host(commands: commands));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final AppLocalizations l10n = AppLocalizations.of(
      tester.element(find.byType(ReminderEditorScreen)),
    );

    // Default kind is absolute with no date/time chosen: confirm is disabled.
    final Finder confirm = find.widgetWithText(
      FilledButton,
      l10n.reminderEditorConfirm,
    );
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);

    // Switch to offset and enter a positive number: confirm enables.
    await tester.tap(find.text(l10n.reminderTriggerOffset));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '30');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);

    // A non-positive value disables it again (invalid trigger input).
    await tester.enterText(find.byType(TextField), '0');
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
  });

  testWidgets(
    'on failure it retains values and retry reuses the same command id',
    (WidgetTester tester) async {
      final _RecordingReminderCommands commands = _RecordingReminderCommands(
        failuresBeforeSuccess: 1,
      );
      await tester.pumpWidget(_host(commands: commands));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final AppLocalizations l10n = AppLocalizations.of(
        tester.element(find.byType(ReminderEditorScreen)),
      );

      await tester.tap(find.text(l10n.reminderTriggerOffset));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '45');
      await tester.pumpAndSettle();

      // First submit fails: the editor stays open and shows the failure copy,
      // and the entered value is retained.
      await tester.tap(
        find.widgetWithText(FilledButton, l10n.reminderEditorConfirm),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.reminderSaveFailed), findsOneWidget);
      expect(find.text('45'), findsOneWidget);

      // Retry succeeds and closes the editor.
      await tester.tap(find.widgetWithText(FilledButton, l10n.reminderRetry));
      await tester.pumpAndSettle();
      expect(find.byType(ReminderEditorScreen), findsNothing);

      // Both attempts used the same command id and reminder id (idempotent
      // replay), and captured the entered offset (R-GEN-005).
      expect(commands.createCommandIds, hasLength(2));
      expect(
        commands.createCommandIds[0].value,
        commands.createCommandIds[1].value,
      );
      expect(
        commands.createReminderIds[0].value,
        commands.createReminderIds[1].value,
      );
      expect(commands.createInputs.last.offsetMinutes, 45);
    },
  );
}
