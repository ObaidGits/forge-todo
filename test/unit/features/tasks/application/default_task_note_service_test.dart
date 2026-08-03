import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_command_service.dart';
import 'package:forge/features/notes/application/note_commands.dart';
import 'package:forge/features/tasks/application/default_task_note_service.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/tasks/application/task_detail.dart';
import 'package:forge/features/tasks/application/task_note_service.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/tasks/application/task_views.dart';

/// Composed task↔note service tests (R-TASK-010).
///
/// Uses light fakes for the tasks/notes application contracts to exercise the
/// resolve/create/bind/link flow and every composed-failure branch.
///
/// **Validates: Requirements R-TASK-010, R-GEN-005**
void main() {
  final ProfileId profile = ProfileId('p1');
  final TaskId taskId = TaskId('t1');
  final CommandId commandId = CommandId('cmd-1');

  TaskDetail detail({String? noteId}) => TaskDetail(
    id: taskId.value,
    title: 'Write spec',
    statusWire: 'open',
    priorityWire: 'none',
    priorityRank: 0,
    lifeAreaId: 'a1',
    isOverdue: false,
    isRecurring: false,
    createdAtUtc: 0,
    updatedAtUtc: 0,
    noteId: noteId,
  );

  Result<CommittedCommandResult> committed({String? payload}) =>
      Success<CommittedCommandResult>(
        CommittedCommandResult(
          commandId: commandId,
          resultCode: 'ok',
          payloadVersion: 1,
          commitSeq: 1,
          replayed: false,
          resultPayload: payload,
        ),
      );

  Result<CommittedCommandResult> failed(String code) =>
      Failed<CommittedCommandResult>(
        Failure(
          kind: FailureKind.validation,
          code: code,
          safeMessageKey: 'error.validation',
          retryable: false,
        ),
      );

  test('returns task_not_found when the task does not exist', () async {
    final DefaultTaskNoteService service = DefaultTaskNoteService(
      tasks: _FakeTasks(),
      taskQuery: _FakeTaskQuery(null),
      notes: _FakeNotes(),
    );
    final Result<TaskNoteRef> result = await service.openOrCreateNote(
      commandId: commandId,
      profileId: profile,
      taskId: taskId,
    );
    expect(result.failureOrNull?.code, 'task_note.task_not_found');
  });

  group('when the task already references a note', () {
    test('re-asserts the link and returns the existing note', () async {
      final DefaultTaskNoteService service = DefaultTaskNoteService(
        tasks: _FakeTasks(),
        taskQuery: _FakeTaskQuery(detail(noteId: 'note-9')),
        notes: _FakeNotes(linkResult: committed()),
      );
      final Result<TaskNoteRef> result = await service.openOrCreateNote(
        commandId: commandId,
        profileId: profile,
        taskId: taskId,
      );
      final TaskNoteRef ref = result.valueOrNull!;
      expect(ref.noteId, 'note-9');
      expect(ref.created, isFalse);
      expect(ref.taskId, taskId.value);
    });

    test('surfaces the link failure verbatim', () async {
      final DefaultTaskNoteService service = DefaultTaskNoteService(
        tasks: _FakeTasks(),
        taskQuery: _FakeTaskQuery(detail(noteId: 'note-9')),
        notes: _FakeNotes(linkResult: failed('note.link_failed')),
      );
      final Result<TaskNoteRef> result = await service.openOrCreateNote(
        commandId: commandId,
        profileId: profile,
        taskId: taskId,
      );
      expect(result.failureOrNull?.code, 'note.link_failed');
    });
  });

  group('when the task has no note yet', () {
    test('surfaces a note-create failure', () async {
      final DefaultTaskNoteService service = DefaultTaskNoteService(
        tasks: _FakeTasks(),
        taskQuery: _FakeTaskQuery(detail()),
        notes: _FakeNotes(createResult: failed('note.create_failed')),
      );
      final Result<TaskNoteRef> result = await service.openOrCreateNote(
        commandId: commandId,
        profileId: profile,
        taskId: taskId,
      );
      expect(result.failureOrNull?.code, 'note.create_failed');
    });

    test('fails when the create payload carries no note id', () async {
      final DefaultTaskNoteService service = DefaultTaskNoteService(
        tasks: _FakeTasks(),
        taskQuery: _FakeTaskQuery(detail()),
        notes: _FakeNotes(createResult: committed(payload: '{}')),
      );
      final Result<TaskNoteRef> result = await service.openOrCreateNote(
        commandId: commandId,
        profileId: profile,
        taskId: taskId,
      );
      expect(result.failureOrNull?.code, 'task_note.note_id_missing');
    });

    test('surfaces a bind (task update) failure', () async {
      final DefaultTaskNoteService service = DefaultTaskNoteService(
        tasks: _FakeTasks(updateResult: failed('task.update_failed')),
        taskQuery: _FakeTaskQuery(detail()),
        notes: _FakeNotes(createResult: committed(payload: '{"id":"note-7"}')),
      );
      final Result<TaskNoteRef> result = await service.openOrCreateNote(
        commandId: commandId,
        profileId: profile,
        taskId: taskId,
      );
      expect(result.failureOrNull?.code, 'task.update_failed');
    });

    test('surfaces a final entity-link failure', () async {
      final DefaultTaskNoteService service = DefaultTaskNoteService(
        tasks: _FakeTasks(updateResult: committed()),
        taskQuery: _FakeTaskQuery(detail()),
        notes: _FakeNotes(
          createResult: committed(payload: '{"id":"note-7"}'),
          linkResult: failed('note.link_failed'),
        ),
      );
      final Result<TaskNoteRef> result = await service.openOrCreateNote(
        commandId: commandId,
        profileId: profile,
        taskId: taskId,
      );
      expect(result.failureOrNull?.code, 'note.link_failed');
    });

    test('creates, binds, links, and reports the new note', () async {
      final DefaultTaskNoteService service = DefaultTaskNoteService(
        tasks: _FakeTasks(updateResult: committed()),
        taskQuery: _FakeTaskQuery(detail()),
        notes: _FakeNotes(
          createResult: committed(payload: '{"id":"note-7"}'),
          linkResult: committed(),
        ),
      );
      final Result<TaskNoteRef> result = await service.openOrCreateNote(
        commandId: commandId,
        profileId: profile,
        taskId: taskId,
      );
      final TaskNoteRef ref = result.valueOrNull!;
      expect(ref.noteId, 'note-7');
      expect(ref.created, isTrue);
      expect(ref.taskId, taskId.value);
    });
  });
}

final class _FakeTaskQuery implements TaskQueryService {
  _FakeTaskQuery(this._detail);

  final TaskDetail? _detail;

  @override
  Future<TaskDetail?> detail({
    required ProfileId profileId,
    required TaskId taskId,
    String? currentPlanningDate,
    int? nowUtcMicros,
  }) async => _detail;

  @override
  Future<TodayAgenda> todayAgenda({
    required ProfileId profileId,
    required String currentPlanningDate,
    required int dayStartUtcMicros,
    required int nowUtcMicros,
    LifeAreaId? lifeAreaId,
  }) => throw UnimplementedError();

  @override
  Future<List<TaskSummary>> list({
    required ProfileId profileId,
    required TaskListView view,
    TaskFilter filter = const TaskFilter(),
    String? currentPlanningDate,
    int? dayStartUtcMicros,
    int? nowUtcMicros,
  }) => throw UnimplementedError();

  @override
  Future<DailyActivity> dailyActivity({
    required ProfileId profileId,
    required ActivityWindow window,
    LifeAreaId? lifeAreaId,
  }) => throw UnimplementedError();
}

final class _FakeTasks implements TaskCommandService {
  _FakeTasks({this.updateResult});

  final Result<CommittedCommandResult>? updateResult;

  @override
  Future<Result<CommittedCommandResult>> update({
    required CommandId commandId,
    required ProfileId profileId,
    required TaskId taskId,
    required UpdateTaskInput input,
  }) async => updateResult!;

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateTaskInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> complete({
    required CommandId commandId,
    required ProfileId profileId,
    required TaskId taskId,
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

final class _FakeNotes implements NoteCommandService {
  _FakeNotes({this.createResult, this.linkResult});

  final Result<CommittedCommandResult>? createResult;
  final Result<CommittedCommandResult>? linkResult;

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateNoteInput input,
  }) async => createResult!;

  @override
  Future<Result<CommittedCommandResult>> linkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) async => linkResult!;

  @override
  Future<Result<CommittedCommandResult>> update({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required UpdateNoteInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> setPinned({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required bool pinned,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> setArchived({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required bool archived,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> resolveLink({
    required CommandId commandId,
    required ProfileId profileId,
    required String linkId,
    required NoteId chosenNoteId,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> unlinkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) => throw UnimplementedError();
}
