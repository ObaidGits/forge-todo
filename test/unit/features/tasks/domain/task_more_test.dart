import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/tasks/domain/task.dart';
import 'package:forge/features/tasks/domain/task_due.dart';
import 'package:forge/features/tasks/domain/task_priority.dart';
import 'package:forge/features/tasks/domain/task_rank.dart';
import 'package:forge/features/tasks/domain/task_status.dart';

/// Additional Task aggregate tests (R-TASK-001, R-TASK-003, R-TASK-004).
///
/// Complements `task_due_test.dart` by covering the scheduled-date/estimate
/// invariants, the derived flags, and the full `copyWith` keep/clear matrix.
///
/// **Validates: Requirements R-TASK-001, R-TASK-003, R-TASK-004, R-TASK-010**
void main() {
  Task buildTask({
    String? scheduledDate,
    int? estimateMinutes,
    TaskId? parentTaskId,
    int? deletedAtUtc,
    NoteId? noteId,
  }) => Task(
    id: TaskId('t1'),
    profileId: ProfileId('p1'),
    lifeAreaId: LifeAreaId('a1'),
    title: 'Write spec',
    status: TaskStatus.open,
    priority: TaskPriority.none,
    due: TaskDue.none,
    rank: TaskRank.initial,
    createdAtUtc: 10,
    updatedAtUtc: 20,
    scheduledDate: scheduledDate,
    estimateMinutes: estimateMinutes,
    parentTaskId: parentTaskId,
    deletedAtUtc: deletedAtUtc,
    noteId: noteId,
  );

  group('construction invariants', () {
    test('a malformed scheduled_date is rejected', () {
      expect(() => buildTask(scheduledDate: '2024-6-1'), throwsFormatException);
    });

    test('a well-formed scheduled_date is accepted', () {
      expect(
        buildTask(scheduledDate: '2024-06-01').scheduledDate,
        '2024-06-01',
      );
    });

    test('a negative estimate is rejected', () {
      expect(() => buildTask(estimateMinutes: -1), throwsFormatException);
    });
  });

  group('derived flags', () {
    test('isSubtask reflects the presence of a parent', () {
      expect(buildTask().isSubtask, isFalse);
      expect(buildTask(parentTaskId: TaskId('p0')).isSubtask, isTrue);
    });

    test('isDeleted reflects the deleted_at instant', () {
      expect(buildTask().isDeleted, isFalse);
      expect(buildTask(deletedAtUtc: 99).isDeleted, isTrue);
    });
  });

  group('copyWith', () {
    test('preserves identity fields and unspecified values', () {
      final Task original = buildTask(
        scheduledDate: '2024-06-01',
        estimateMinutes: 30,
        noteId: NoteId('n1'),
        parentTaskId: TaskId('p0'),
        deletedAtUtc: 5,
      );
      final Task copy = original.copyWith();
      expect(copy.id, original.id);
      expect(copy.profileId, original.profileId);
      expect(copy.createdAtUtc, 10);
      expect(copy.scheduledDate, '2024-06-01');
      expect(copy.estimateMinutes, 30);
      expect(copy.noteId, NoteId('n1'));
      expect(copy.parentTaskId, TaskId('p0'));
      expect(copy.deletedAtUtc, 5);
      expect(copy.revision, original.revision);
    });

    test('replaces provided non-sentinel fields', () {
      final Task copy = buildTask().copyWith(
        title: 'Renamed',
        status: TaskStatus.inProgress,
        priority: TaskPriority.high,
        due: TaskDue.onDate('2024-07-01'),
        lifeAreaId: LifeAreaId('a2'),
        rank: TaskRank.parse('q'),
        revision: 7,
        updatedAtUtc: 99,
        scheduledDate: '2024-07-01',
        estimateMinutes: 45,
        noteId: NoteId('n2'),
        parentTaskId: TaskId('p2'),
        recurrenceRuleId: 'rule-1',
        recurrenceVersion: 2,
      );
      expect(copy.title, 'Renamed');
      expect(copy.status, TaskStatus.inProgress);
      expect(copy.priority, TaskPriority.high);
      expect(copy.due.dueDate, '2024-07-01');
      expect(copy.lifeAreaId, LifeAreaId('a2'));
      expect(copy.rank, TaskRank.parse('q'));
      expect(copy.revision, 7);
      expect(copy.updatedAtUtc, 99);
      expect(copy.scheduledDate, '2024-07-01');
      expect(copy.estimateMinutes, 45);
      expect(copy.noteId, NoteId('n2'));
      expect(copy.parentTaskId, TaskId('p2'));
      expect(copy.recurrenceRuleId, 'rule-1');
      expect(copy.recurrenceVersion, 2);
    });

    test('passing null clears the clearable fields', () {
      final Task original = buildTask(
        scheduledDate: '2024-06-01',
        estimateMinutes: 30,
        noteId: NoteId('n1'),
        parentTaskId: TaskId('p0'),
        deletedAtUtc: 5,
      );
      final Task cleared = original.copyWith(
        scheduledDate: null,
        estimateMinutes: null,
        noteId: null,
        parentTaskId: null,
        deletedAtUtc: null,
        recurrenceRuleId: null,
        recurrenceVersion: null,
        completedAtUtc: null,
      );
      expect(cleared.scheduledDate, isNull);
      expect(cleared.estimateMinutes, isNull);
      expect(cleared.noteId, isNull);
      expect(cleared.parentTaskId, isNull);
      expect(cleared.deletedAtUtc, isNull);
      expect(cleared.recurrenceRuleId, isNull);
      expect(cleared.recurrenceVersion, isNull);
      expect(cleared.completedAtUtc, isNull);
    });

    test('completing through copyWith keeps the completion instant', () {
      final Task completed = buildTask().copyWith(
        status: TaskStatus.completed,
        completedAtUtc: 123,
      );
      expect(completed.status, TaskStatus.completed);
      expect(completed.completedAtUtc, 123);
    });
  });

  test('unchanged is the public keep-sentinel', () {
    expect(Task.unchanged, isNotNull);
  });
}
