/// Tests for [HabitWidgetCommandHandler] (R-WIDGET-003, R-HABIT-003).
///
/// The handler only accepts the `check_in_habit` action, derives a stable
/// command id from the intent id, and stamps today's local date from the
/// injected clock before routing to the durable [HabitCommandService].
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/habits/application/habit_command_service.dart';
import 'package:forge/features/habits/application/habit_commands.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/infrastructure/habit_widget_command_handler.dart';

import '../../../../helpers/fake_clock.dart';

/// A [HabitCommandService] that records the check-in arguments and returns a
/// canned committed result. Every other method is never exercised here.
final class _FakeHabitCommandService implements HabitCommandService {
  CommandId? lastCommandId;
  ProfileId? lastProfileId;
  HabitId? lastHabitId;
  CheckInInput? lastInput;

  @override
  Future<Result<CommittedCommandResult>> checkIn({
    required CommandId commandId,
    required ProfileId profileId,
    required HabitId habitId,
    required CheckInInput input,
  }) async {
    lastCommandId = commandId;
    lastProfileId = profileId;
    lastHabitId = habitId;
    lastInput = input;
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: commandId,
        resultCode: 'checked_in',
        payloadVersion: 1,
        commitSeq: 7,
        replayed: false,
      ),
    );
  }

  @override
  Future<Result<CommittedCommandResult>> createHabit({
    required CommandId commandId,
    required ProfileId profileId,
    required HabitId habitId,
    required CreateHabitInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> correctObservation({
    required CommandId commandId,
    required ProfileId profileId,
    required HabitId habitId,
    required CorrectObservationInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> skipOccurrence({
    required CommandId commandId,
    required ProfileId profileId,
    required HabitId habitId,
    required SkipOccurrenceInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> closeOccurrence({
    required CommandId commandId,
    required ProfileId profileId,
    required HabitId habitId,
    required CloseOccurrenceInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> editSchedule({
    required CommandId commandId,
    required ProfileId profileId,
    required HabitId habitId,
    required EditScheduleInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> pauseHabit({
    required CommandId commandId,
    required ProfileId profileId,
    required HabitId habitId,
    required PauseHabitInput input,
  }) => throw UnimplementedError();
}

VerifiedWidgetCommand _command({
  String intentId = 'intent-1',
  String profileId = 'profile-1',
  String targetEntityId = 'habit-1',
}) => VerifiedWidgetCommand(
  intentId: intentId,
  profileId: profileId,
  action: WidgetIntentAction.checkInHabit,
  surfaceWire: 'habit_checklist',
  targetEntityId: targetEntityId,
  canonicalPayload: '{}',
);

void main() {
  group('supports', () {
    test('supports only the check-in-habit action', () {
      final handler = HabitWidgetCommandHandler(
        _FakeHabitCommandService(),
        FakeClock(initialUtc: DateTime.utc(2024, 1, 1)),
      );
      expect(handler.supports(WidgetIntentAction.checkInHabit), isTrue);
      expect(handler.supports(WidgetIntentAction.completeTask), isFalse);
    });
  });

  group('handle', () {
    test(
      'routes to checkIn with the derived id, ids, and today\'s date',
      () async {
        final _FakeHabitCommandService commands = _FakeHabitCommandService();
        final handler = HabitWidgetCommandHandler(
          commands,
          FakeClock(initialUtc: DateTime.utc(2024, 3, 7, 23, 59)),
        );

        final Result<CommittedCommandResult> result = await handler.handle(
          _command(intentId: 'abc', targetEntityId: 'h-9'),
        );

        expect(result, isA<Success<CommittedCommandResult>>());
        expect(commands.lastCommandId!.value, 'widget-abc');
        expect(commands.lastProfileId!.value, 'profile-1');
        expect(commands.lastHabitId!.value, 'h-9');
        expect(commands.lastInput!.onDate, LocalDate(2024, 3, 7));
        expect(commands.lastInput!.kind, ObservationInputKind.booleanTrue);
      },
    );

    test('derives the date from UTC, not the local wall clock', () async {
      final _FakeHabitCommandService commands = _FakeHabitCommandService();
      final handler = HabitWidgetCommandHandler(
        commands,
        // A late-UTC instant still resolves to that UTC calendar date.
        FakeClock(initialUtc: DateTime.utc(2024, 12, 31, 12)),
      );

      await handler.handle(_command());

      expect(commands.lastInput!.onDate, LocalDate(2024, 12, 31));
    });
  });
}
