/// Tests for [TaskWidgetCommandHandler] (R-WIDGET-003, R-GEN-005).
///
/// The handler accepts only the `complete_task` action and routes the verified
/// command to the durable [TaskCommandService.complete] with a stable command
/// id derived from the intent id.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/infrastructure/task_widget_command_handler.dart';

/// A [TaskCommandService] that records the completion arguments and returns a
/// canned committed result.
final class _FakeTaskCommandService implements TaskCommandService {
  CommandId? lastCommandId;
  ProfileId? lastProfileId;
  TaskId? lastTaskId;

  @override
  Future<Result<CommittedCommandResult>> complete({
    required CommandId commandId,
    required ProfileId profileId,
    required TaskId taskId,
  }) async {
    lastCommandId = commandId;
    lastProfileId = profileId;
    lastTaskId = taskId;
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: commandId,
        resultCode: 'completed',
        payloadVersion: 1,
        commitSeq: 3,
        replayed: false,
      ),
    );
  }

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateTaskInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> update({
    required CommandId commandId,
    required ProfileId profileId,
    required TaskId taskId,
    required UpdateTaskInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> reopen({
    required CommandId commandId,
    required ProfileId profileId,
    required TaskId taskId,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> cancel({
    required CommandId commandId,
    required ProfileId profileId,
    required TaskId taskId,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> move({
    required CommandId commandId,
    required ProfileId profileId,
    required TaskId taskId,
    required MoveTaskInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> completeMany({
    required CommandId commandId,
    required ProfileId profileId,
    required List<TaskId> taskIds,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> cancelMany({
    required CommandId commandId,
    required ProfileId profileId,
    required List<TaskId> taskIds,
  }) => throw UnimplementedError();
}

VerifiedWidgetCommand _command({
  String intentId = 'intent-1',
  String profileId = 'profile-1',
  String targetEntityId = 'task-1',
}) => VerifiedWidgetCommand(
  intentId: intentId,
  profileId: profileId,
  action: WidgetIntentAction.completeTask,
  surfaceWire: 'today_tasks',
  targetEntityId: targetEntityId,
  canonicalPayload: '{}',
);

void main() {
  test('supports only the complete-task action', () {
    final handler = TaskWidgetCommandHandler(_FakeTaskCommandService());
    expect(handler.supports(WidgetIntentAction.completeTask), isTrue);
    expect(handler.supports(WidgetIntentAction.checkInHabit), isFalse);
  });

  test(
    'routes to complete with the derived command id and typed ids',
    () async {
      final _FakeTaskCommandService commands = _FakeTaskCommandService();
      final handler = TaskWidgetCommandHandler(commands);

      final Result<CommittedCommandResult> result = await handler.handle(
        _command(intentId: 'xyz', profileId: 'p-2', targetEntityId: 't-5'),
      );

      expect(result, isA<Success<CommittedCommandResult>>());
      expect(commands.lastCommandId!.value, 'widget-xyz');
      expect(commands.lastProfileId!.value, 'p-2');
      expect(commands.lastTaskId!.value, 't-5');
    },
  );

  test('propagates the committed result from the service', () async {
    final _FakeTaskCommandService commands = _FakeTaskCommandService();
    final handler = TaskWidgetCommandHandler(commands);

    final Result<CommittedCommandResult> result = await handler.handle(
      _command(),
    );
    final CommittedCommandResult receipt =
        (result as Success<CommittedCommandResult>).value;
    expect(receipt.resultCode, 'completed');
    expect(receipt.commitSeq, 3);
  });
}
