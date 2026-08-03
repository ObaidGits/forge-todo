import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/tasks/application/task_views.dart';

/// Presentation-safe task view/filter tests (R-TASK-002, R-TASK-008).
///
/// **Validates: Requirements R-TASK-002, R-TASK-008**
void main() {
  group('TaskListView', () {
    test('wire is the enum name and round-trips through fromWire', () {
      for (final TaskListView view in TaskListView.values) {
        expect(view.wire, view.name);
        expect(TaskListView.fromWire(view.wire), view);
      }
    });

    test('an unknown wire falls back to today', () {
      expect(TaskListView.fromWire('not_a_view'), TaskListView.today);
    });

    test('isTrash is only true for the trash view', () {
      expect(TaskListView.trash.isTrash, isTrue);
      expect(TaskListView.today.isTrash, isFalse);
      expect(TaskListView.completed.isTrash, isFalse);
    });

    test('needsClock is true only for today and upcoming', () {
      expect(TaskListView.today.needsClock, isTrue);
      expect(TaskListView.upcoming.needsClock, isTrue);
      expect(TaskListView.inbox.needsClock, isFalse);
      expect(TaskListView.completed.needsClock, isFalse);
      expect(TaskListView.trash.needsClock, isFalse);
    });
  });

  group('TaskRelationRef', () {
    TaskRelationRef ref() => const TaskRelationRef(
      relation: 'belongs_to_goal',
      targetType: 'goal',
      targetId: 'g1',
    );

    test('exposes its fields', () {
      final TaskRelationRef r = ref();
      expect(r.relation, 'belongs_to_goal');
      expect(r.targetType, 'goal');
      expect(r.targetId, 'g1');
    });

    test('value equality and hashCode hold for identical fields', () {
      expect(ref(), ref());
      expect(ref().hashCode, ref().hashCode);
    });

    test('differs when any field differs', () {
      expect(
        ref(),
        isNot(
          const TaskRelationRef(
            relation: 'supports_habit',
            targetType: 'goal',
            targetId: 'g1',
          ),
        ),
      );
      expect(
        ref(),
        isNot(
          const TaskRelationRef(
            relation: 'belongs_to_goal',
            targetType: 'habit',
            targetId: 'g1',
          ),
        ),
      );
      expect(
        ref(),
        isNot(
          const TaskRelationRef(
            relation: 'belongs_to_goal',
            targetType: 'goal',
            targetId: 'g2',
          ),
        ),
      );
      expect(ref(), isNot(<String>['x']));
    });
  });

  group('TaskFilter isEmpty / activeCount', () {
    test('a default filter is empty with zero active facets', () {
      const TaskFilter filter = TaskFilter();
      expect(filter.isEmpty, isTrue);
      expect(filter.activeCount, 0);
    });

    test('whitespace-only text does not count as an active facet', () {
      const TaskFilter filter = TaskFilter(text: '   ');
      expect(filter.isEmpty, isTrue);
      expect(filter.activeCount, 0);
    });

    test('every facet contributes exactly one to activeCount', () {
      final TaskFilter filter = TaskFilter(
        statusWires: const <String>{'open'},
        priorityWires: const <String>{'high'},
        lifeAreaId: LifeAreaId('a1'),
        tagId: 't1',
        hasRecurrence: true,
        relation: const TaskRelationRef(
          relation: 'belongs_to_goal',
          targetType: 'goal',
          targetId: 'g1',
        ),
        text: 'spec',
        dueFromDate: '2024-01-01',
        dueToDate: '2024-12-31',
      );
      expect(filter.isEmpty, isFalse);
      expect(filter.activeCount, 8);
    });

    test('a due range counts once even when only one bound is set', () {
      const TaskFilter fromOnly = TaskFilter(dueFromDate: '2024-01-01');
      const TaskFilter toOnly = TaskFilter(dueToDate: '2024-12-31');
      expect(fromOnly.activeCount, 1);
      expect(toOnly.activeCount, 1);
      expect(fromOnly.isEmpty, isFalse);
      expect(toOnly.isEmpty, isFalse);
    });
  });

  group('TaskFilter copyWith', () {
    final TaskFilter base = TaskFilter(
      statusWires: const <String>{'open'},
      priorityWires: const <String>{'low'},
      lifeAreaId: LifeAreaId('a1'),
      tagId: 't1',
      hasRecurrence: true,
      relation: const TaskRelationRef(
        relation: 'r',
        targetType: 'goal',
        targetId: 'g1',
      ),
      text: 'x',
      dueFromDate: '2024-01-01',
      dueToDate: '2024-12-31',
    );

    test('omitting arguments preserves every field', () {
      final TaskFilter copy = base.copyWith();
      expect(copy, base);
      expect(copy.hashCode, base.hashCode);
    });

    test('non-sentinel arguments replace collections and scalars', () {
      final TaskFilter copy = base.copyWith(
        statusWires: const <String>{'completed'},
        priorityWires: const <String>{'urgent'},
      );
      expect(copy.statusWires, const <String>{'completed'});
      expect(copy.priorityWires, const <String>{'urgent'});
      expect(copy.tagId, 't1');
    });

    test('passing null clears each nullable field', () {
      final TaskFilter cleared = base.copyWith(
        lifeAreaId: null,
        tagId: null,
        hasRecurrence: null,
        relation: null,
        text: null,
        dueFromDate: null,
        dueToDate: null,
      );
      expect(cleared.lifeAreaId, isNull);
      expect(cleared.tagId, isNull);
      expect(cleared.hasRecurrence, isNull);
      expect(cleared.relation, isNull);
      expect(cleared.text, isNull);
      expect(cleared.dueFromDate, isNull);
      expect(cleared.dueToDate, isNull);
      // The status/priority sets were not passed, so they are retained.
      expect(cleared.statusWires, const <String>{'open'});
      expect(cleared.priorityWires, const <String>{'low'});
    });

    test('setting new non-null values through the sentinel branch', () {
      final TaskFilter copy = base.copyWith(
        lifeAreaId: LifeAreaId('a2'),
        tagId: 't2',
        hasRecurrence: false,
        relation: const TaskRelationRef(
          relation: 'r2',
          targetType: 'course',
          targetId: 'c1',
        ),
        text: 'y',
        dueFromDate: '2025-01-01',
        dueToDate: '2025-12-31',
      );
      expect(copy.lifeAreaId, LifeAreaId('a2'));
      expect(copy.tagId, 't2');
      expect(copy.hasRecurrence, isFalse);
      expect(copy.relation!.targetId, 'c1');
      expect(copy.text, 'y');
      expect(copy.dueFromDate, '2025-01-01');
      expect(copy.dueToDate, '2025-12-31');
    });
  });

  group('TaskFilter equality and hashCode', () {
    test('filters with equal facets are equal with equal hashCodes', () {
      final TaskFilter a = TaskFilter(
        statusWires: const <String>{'open', 'in_progress'},
        priorityWires: const <String>{'high'},
        lifeAreaId: LifeAreaId('a1'),
        tagId: 't1',
        hasRecurrence: true,
        relation: const TaskRelationRef(
          relation: 'r',
          targetType: 'goal',
          targetId: 'g1',
        ),
        text: 'x',
        dueFromDate: '2024-01-01',
        dueToDate: '2024-12-31',
      );
      final TaskFilter b = TaskFilter(
        statusWires: const <String>{'in_progress', 'open'},
        priorityWires: const <String>{'high'},
        lifeAreaId: LifeAreaId('a1'),
        tagId: 't1',
        hasRecurrence: true,
        relation: const TaskRelationRef(
          relation: 'r',
          targetType: 'goal',
          targetId: 'g1',
        ),
        text: 'x',
        dueFromDate: '2024-01-01',
        dueToDate: '2024-12-31',
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a different status set breaks equality', () {
      const TaskFilter a = TaskFilter(statusWires: <String>{'open'});
      const TaskFilter b = TaskFilter(statusWires: <String>{'completed'});
      expect(a, isNot(b));
    });

    test('a different priority set breaks equality', () {
      const TaskFilter a = TaskFilter(priorityWires: <String>{'low'});
      const TaskFilter b = TaskFilter(priorityWires: <String>{'high', 'low'});
      expect(a, isNot(b));
    });

    test('differing scalar facets break equality', () {
      expect(
        const TaskFilter(tagId: 't1'),
        isNot(const TaskFilter(tagId: 't2')),
      );
      expect(const TaskFilter(text: 'a'), isNot(const TaskFilter(text: 'b')));
      expect(
        const TaskFilter(dueFromDate: '2024-01-01'),
        isNot(const TaskFilter(dueFromDate: '2024-02-01')),
      );
      expect(
        const TaskFilter(dueToDate: '2024-01-01'),
        isNot(const TaskFilter(dueToDate: '2024-02-01')),
      );
      expect(
        const TaskFilter(hasRecurrence: true),
        isNot(const TaskFilter(hasRecurrence: false)),
      );
    });

    test('is not equal to a non-filter object', () {
      expect(const TaskFilter(), isNot(<String>['x']));
    });
  });
}
