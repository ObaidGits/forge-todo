/// Tests for [WidgetPublisher] (R-WIDGET-002, R-WIDGET-004).
///
/// The publisher turns the Today agenda into redacted, versioned snapshots for
/// each V1 mobile surface. It is lock-aware (locked/hide-previews → redacted)
/// and fail-safe (a task read error falls back to an empty content snapshot).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/features/tasks/application/task_detail.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/tasks/application/task_views.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/application/widget_publisher.dart';
import 'package:forge/features/widgets/application/widget_snapshot_builder.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';

import '../../../../helpers/fake_clock.dart';

/// A [WidgetBridge] that records every published snapshot in order.
final class _RecordingBridge implements WidgetBridge {
  final List<WidgetSnapshot> published = <WidgetSnapshot>[];

  WidgetSnapshot forSurface(WidgetSurface surface) => published.firstWhere(
    (WidgetSnapshot s) => s.surfaceWire == surface.wireName,
  );

  @override
  Future<void> publish(WidgetSnapshot snapshot) async {
    published.add(snapshot);
  }

  @override
  Future<Result<CommittedCommandResult>> execute(WidgetIntent intent) async {
    throw UnimplementedError();
  }
}

/// A [TaskQueryService] returning a fixed agenda or throwing on read.
final class _FakeTaskQuery implements TaskQueryService {
  _FakeTaskQuery({this.agenda, this.throwOnRead = false});

  final TodayAgenda? agenda;
  final bool throwOnRead;

  int agendaCalls = 0;
  String? lastPlanningDate;

  @override
  Future<TodayAgenda> todayAgenda({
    required ProfileId profileId,
    required String currentPlanningDate,
    required int dayStartUtcMicros,
    required int nowUtcMicros,
    LifeAreaId? lifeAreaId,
  }) async {
    agendaCalls += 1;
    lastPlanningDate = currentPlanningDate;
    if (throwOnRead) {
      throw StateError('read failed');
    }
    return agenda ?? const TodayAgenda.empty();
  }

  @override
  Future<TaskDetail?> detail({
    required ProfileId profileId,
    required TaskId taskId,
    String? currentPlanningDate,
    int? nowUtcMicros,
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

AppLockGate _gate({bool configured = false, PrivacyControls? privacy}) =>
    AppLockGate(
      elapsed: () => Duration.zero,
      configured: configured,
      privacy: privacy ?? const PrivacyControls(),
    );

TaskSummary _summary(
  String id,
  String title, {
  bool overdue = false,
  bool completed = false,
}) => TaskSummary(
  id: id,
  title: title,
  statusWire: completed ? 'completed' : 'open',
  priorityWire: 'none',
  priorityRank: 0,
  rank: 'm',
  isOverdue: overdue,
);

void main() {
  final ProfileId profile = ProfileId('profile-1');
  final Clock clock = FakeClock(initialUtc: DateTime.utc(2024, 6, 15, 9, 30));

  WidgetPublisher publisher({
    required WidgetBridge bridge,
    required TaskQueryService taskQuery,
    required AppLockGate lock,
  }) => WidgetPublisher(
    bridge: bridge,
    builder: WidgetSnapshotBuilder(clock: clock),
    clock: clock,
    taskQuery: taskQuery,
    lock: lock,
  );

  test('publishes EVERY surface on every pass', () async {
    // The bug this replaces: only today-tasks and a habits shell were published,
    // so quick-note, focus-countdown and roadmap-progress had no snapshot in the
    // shared container. A native provider reading an absent snapshot renders its
    // "open Forge" placeholder, so those three widgets were permanently blank —
    // which is exactly what a user saw after adding the Focus widget.
    final _RecordingBridge bridge = _RecordingBridge();
    final _FakeTaskQuery taskQuery = _FakeTaskQuery();
    await publisher(
      bridge: bridge,
      taskQuery: taskQuery,
      lock: _gate(),
    ).publishAll(profile);

    expect(bridge.published, hasLength(WidgetSurface.values.length));
    expect(
      bridge.published.map((WidgetSnapshot s) => s.surfaceWire).toSet(),
      WidgetSurface.values.map((WidgetSurface s) => s.wireName).toSet(),
      reason: 'a surface with no snapshot can only ever show "open Forge"',
    );
  });

  test('an unwired projection still publishes a valid empty surface', () async {
    // No habits/notes/goals/focus contracts are supplied here. Each such surface
    // must still get a snapshot: "nothing to show" is an honest state, whereas no
    // snapshot at all is indistinguishable from a broken install.
    final _RecordingBridge bridge = _RecordingBridge();
    await publisher(
      bridge: bridge,
      taskQuery: _FakeTaskQuery(),
      lock: _gate(),
    ).publishAll(profile);

    for (final WidgetSurface surface in WidgetSurface.values) {
      final WidgetSnapshot snapshot = bridge.forSurface(surface);
      expect(snapshot.redacted, isFalse);
      expect(snapshot.version, WidgetSnapshot.currentVersion);
    }
  });

  test(
    'an unlocked session projects overdue-first then due-today content',
    () async {
      final _RecordingBridge bridge = _RecordingBridge();
      final _FakeTaskQuery taskQuery = _FakeTaskQuery(
        agenda: TodayAgenda(
          overdue: <TaskSummary>[_summary('t-late', 'Late', overdue: true)],
          dueToday: <TaskSummary>[
            _summary('t-now', 'Now'),
            _summary('t-done', 'Done', completed: true),
          ],
          completedToday: const <TaskSummary>[],
        ),
      );

      await publisher(
        bridge: bridge,
        taskQuery: taskQuery,
        lock: _gate(),
      ).publishAll(profile);

      final WidgetSnapshot today = bridge.forSurface(WidgetSurface.todayTasks);
      expect(today.redacted, isFalse);
      expect(today.items.map((WidgetSnapshotItem i) => i.id).toList(), <String>[
        't-late',
        't-now',
        't-done',
      ]);
      // Overdue items carry the 'Overdue' subtitle; due-today items carry none.
      expect(today.items[0].subtitle, 'Overdue');
      expect(today.items[1].subtitle, isNull);
      expect(today.items[2].isComplete, isTrue);

      // The planning date is derived from the fixed clock (2024-06-15).
      expect(taskQuery.lastPlanningDate, '2024-06-15');
    },
  );

  test(
    'a locked session redacts both surfaces and never reads tasks',
    () async {
      final _RecordingBridge bridge = _RecordingBridge();
      final _FakeTaskQuery taskQuery = _FakeTaskQuery(
        agenda: TodayAgenda(
          overdue: <TaskSummary>[_summary('t', 'Secret', overdue: true)],
          dueToday: const <TaskSummary>[],
          completedToday: const <TaskSummary>[],
        ),
      );

      await publisher(
        bridge: bridge,
        taskQuery: taskQuery,
        lock: _gate(configured: true), // configured → starts locked
      ).publishAll(profile);

      for (final WidgetSnapshot snapshot in bridge.published) {
        expect(snapshot.redacted, isTrue, reason: snapshot.surfaceWire);
        expect(snapshot.items, isEmpty, reason: snapshot.surfaceWire);
      }
      // Content is not visible, so the agenda is never queried.
      expect(taskQuery.agendaCalls, 0);
    },
  );

  test(
    'a locked session that opts out of hiding previews shows content',
    () async {
      final _RecordingBridge bridge = _RecordingBridge();
      final _FakeTaskQuery taskQuery = _FakeTaskQuery(
        agenda: TodayAgenda(
          overdue: const <TaskSummary>[],
          dueToday: <TaskSummary>[_summary('t', 'Visible')],
          completedToday: const <TaskSummary>[],
        ),
      );
      // Locked, but the user disabled "hide widget previews", so the widget may
      // still show content (gate: isContentVisible || !hideWidgetPreviews).
      final AppLockGate lock = _gate(
        configured: true,
        privacy: const PrivacyControls(hideWidgetPreviews: false),
      );
      expect(lock.isContentVisible, isFalse);
      expect(lock.widgetPreviewVisible(), isTrue);

      await publisher(
        bridge: bridge,
        taskQuery: taskQuery,
        lock: lock,
      ).publishAll(profile);

      final WidgetSnapshot today = bridge.forSurface(WidgetSurface.todayTasks);
      expect(today.redacted, isFalse);
      expect(today.items.single.id, 't');
      expect(taskQuery.agendaCalls, 1);
    },
  );

  test(
    'a task read error falls back to an empty (valid) content snapshot',
    () async {
      final _RecordingBridge bridge = _RecordingBridge();
      final _FakeTaskQuery taskQuery = _FakeTaskQuery(throwOnRead: true);

      await publisher(
        bridge: bridge,
        taskQuery: taskQuery,
        lock: _gate(),
      ).publishAll(profile);

      final WidgetSnapshot today = bridge.forSurface(WidgetSurface.todayTasks);
      // Content is visible (not redacted) but empty after the swallowed error.
      expect(today.redacted, isFalse);
      expect(today.items, isEmpty);
      expect(taskQuery.agendaCalls, 1);
    },
  );
}
