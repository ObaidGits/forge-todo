/// The projections for the three surfaces that were never published
/// (R-WIDGET-001, R-WIDGET-002, R-WIDGET-004).
///
/// Quick note, focus countdown and roadmap progress had **no publish path at
/// all** — `publishAll` covered only today-tasks and an empty habits shell. Their
/// container slot stayed empty, so the native provider always fell back to its
/// "open Forge" placeholder. That is what a user saw after adding the Focus
/// widget: a card that could never show anything.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/security/app_lock.dart';
import 'package:forge/features/goals/application/goal_progress_contract.dart';
import 'package:forge/features/habits/application/habit_query_service.dart';
import 'package:forge/features/notes/application/note_recent_read_contract.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/widgets/application/widget_bridge.dart';
import 'package:forge/features/widgets/application/widget_publisher.dart';
import 'package:forge/features/widgets/application/widget_snapshot_builder.dart';
import 'package:forge/features/widgets/domain/widget_intent.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';

import '../../../../helpers/fake_clock.dart';

final class _Bridge implements WidgetBridge {
  final List<WidgetSnapshot> published = <WidgetSnapshot>[];

  WidgetSnapshot forSurface(WidgetSurface surface) => published.firstWhere(
    (WidgetSnapshot s) => s.surfaceWire == surface.wireName,
  );

  @override
  Future<void> publish(WidgetSnapshot snapshot) async =>
      published.add(snapshot);

  @override
  Future<Result<CommittedCommandResult>> execute(WidgetIntent intent) async =>
      throw UnimplementedError();
}

final class _EmptyTasks implements TaskQueryService {
  @override
  Future<TodayAgenda> todayAgenda({
    required ProfileId profileId,
    required String currentPlanningDate,
    required int dayStartUtcMicros,
    required int nowUtcMicros,
    LifeAreaId? lifeAreaId,
  }) async => const TodayAgenda.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Notes implements NoteRecentReadContract {
  _Notes(this._notes);

  final List<RecentNoteView> _notes;

  @override
  Future<List<RecentNoteView>> recentNotes({
    required ProfileId profileId,
    int limit = 3,
  }) async => _notes.take(limit).toList(growable: false);
}

final class _Goals implements GoalProgressReadContract {
  _Goals(this._goals);

  final List<GoalDerivedProgress> _goals;

  @override
  Future<GoalProgressReadResult> activeGoalProgress(
    ProfileId profileId, {
    LifeAreaId? lifeAreaId,
  }) async =>
      GoalProgressReadResult(goals: _goals, sourceWatermarkCommitSeq: 1);
}

final class _Habits implements HabitQueryService {
  _Habits(this._entries);

  final List<HabitTodayEntry> _entries;

  @override
  Future<List<HabitTodayEntry>> todayChecklist({
    required ProfileId profileId,
    required LocalDate onDate,
  }) async => _entries;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final ProfileId profile = ProfileId('profile-1');
  final Clock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 12, 9));

  // Unlocked unless `configured`, matching the existing publisher tests.
  AppLockGate gate({bool configured = false}) => AppLockGate(
    elapsed: () => Duration.zero,
    configured: configured,
    privacy: const PrivacyControls(),
  );

  WidgetPublisher publisherWith({
    required _Bridge bridge,
    NoteRecentReadContract? notes,
    GoalProgressReadContract? goals,
    HabitQueryService? habits,
    FocusCountdownReader? focus,
    WidgetPreferences preferences = WidgetPreferences.defaults,
  }) => WidgetPublisher(
    bridge: bridge,
    builder: WidgetSnapshotBuilder(clock: clock),
    clock: clock,
    taskQuery: _EmptyTasks(),
    lock: gate(),
    notes: notes,
    goals: goals,
    habits: habits,
    focus: focus,
    preferences: preferences,
  );

  group('quick note', () {
    test('publishes the most recent notes', () async {
      final _Bridge bridge = _Bridge();
      await publisherWith(
        bridge: bridge,
        notes: _Notes(<RecentNoteView>[
          const RecentNoteView(
            noteId: 'n-1',
            title: 'Groceries',
            preview: 'milk, bread',
          ),
        ]),
      ).publishAll(profile);

      final WidgetSnapshot snapshot = bridge.forSurface(
        WidgetSurface.quickNote,
      );
      expect(snapshot.items, hasLength(1));
      expect(snapshot.items.single.title, 'Groceries');
      expect(snapshot.items.single.subtitle, 'milk, bread');
    });
  });

  group('focus countdown', () {
    test('publishes remaining seconds for a running session', () async {
      final _Bridge bridge = _Bridge();
      await publisherWith(
        bridge: bridge,
        focus: (ProfileId _) async => const WidgetFocusReading(
          label: 'Deep work',
          remainingSeconds: 900,
          isRunning: true,
        ),
      ).publishAll(profile);

      final WidgetSnapshotItem item = bridge
          .forSurface(WidgetSurface.studyFocusCountdown)
          .items
          .single;
      expect(item.title, 'Deep work');
      expect(item.countdownRemainingSeconds, 900);
      // A running session must not be labelled paused, or the countdown reads as
      // frozen when it is actually ticking.
      expect(item.subtitle, isNull);
    });

    test('a paused session says so instead of appearing to tick', () async {
      final _Bridge bridge = _Bridge();
      await publisherWith(
        bridge: bridge,
        focus: (ProfileId _) async => const WidgetFocusReading(
          label: 'Deep work',
          remainingSeconds: 300,
          isRunning: false,
        ),
      ).publishAll(profile);

      expect(
        bridge
            .forSurface(WidgetSurface.studyFocusCountdown)
            .items
            .single
            .subtitle,
        'Paused',
      );
    });

    test('no open session publishes an empty surface', () async {
      final _Bridge bridge = _Bridge();
      await publisherWith(
        bridge: bridge,
        focus: (ProfileId _) async => null,
      ).publishAll(profile);

      final WidgetSnapshot snapshot = bridge.forSurface(
        WidgetSurface.studyFocusCountdown,
      );
      expect(snapshot.items, isEmpty);
      // Still published: "nothing running" is honest, no snapshot is not.
      expect(snapshot.redacted, isFalse);
    });
  });

  group('roadmap progress', () {
    test('reports a percentage of the goal own eligible weight', () async {
      final _Bridge bridge = _Bridge();
      await publisherWith(
        bridge: bridge,
        goals: _Goals(<GoalDerivedProgress>[
          const GoalDerivedProgress(
            goalId: 'g-1',
            title: 'Ship Forge',
            eligibleWeight: 4,
            completedWeight: 1,
            eligibleTopicCount: 4,
            sourceCommitSeq: 1,
          ),
        ]),
      ).publishAll(profile);

      final WidgetSnapshotItem item = bridge
          .forSurface(WidgetSurface.roadmapProgress)
          .items
          .single;
      expect(item.title, 'Ship Forge');
      expect(item.subtitle, '25% done');
    });

    test(
      'a goal with no eligible weight shows no invented percentage',
      () async {
        final _Bridge bridge = _Bridge();
        await publisherWith(
          bridge: bridge,
          goals: _Goals(<GoalDerivedProgress>[
            const GoalDerivedProgress(
              goalId: 'g-1',
              title: 'Empty goal',
              eligibleWeight: 0,
              completedWeight: 0,
              eligibleTopicCount: 1,
              sourceCommitSeq: 1,
            ),
          ]),
        ).publishAll(profile);

        expect(
          bridge
              .forSurface(WidgetSurface.roadmapProgress)
              .items
              .single
              .subtitle,
          isNull,
        );
      },
    );
  });

  group('habit checklist', () {
    test('publishes real habits with their check state', () async {
      final _Bridge bridge = _Bridge();
      await publisherWith(
        bridge: bridge,
        habits: _Habits(<HabitTodayEntry>[
          const HabitTodayEntry(
            habitId: 'h-1',
            title: 'Read',
            onDateIso: '2026-08-12',
            occurrenceKey: '2026-08-12',
            statusWire: 'completed',
            targetKindWire: 'boolean',
            normalizedTotal: 1,
            isPaused: false,
          ),
          const HabitTodayEntry(
            habitId: 'h-2',
            title: 'Run',
            onDateIso: '2026-08-12',
            occurrenceKey: '2026-08-12',
            statusWire: 'open',
            targetKindWire: 'boolean',
            normalizedTotal: 0,
            isPaused: true,
          ),
        ]),
      ).publishAll(profile);

      final List<WidgetSnapshotItem> items = bridge
          .forSurface(WidgetSurface.habitChecklist)
          .items;
      expect(items.map((WidgetSnapshotItem i) => i.title), <String>[
        'Read',
        'Run',
      ]);
      expect(items[0].isComplete, isTrue);
      // Paused is neutral, never a miss (R-HABIT-004/006).
      expect(items[1].isComplete, isFalse);
      expect(items[1].subtitle, 'Paused');
    });
  });

  group('the user row limit is applied at publish time', () {
    test('a surface is truncated to its chosen row count', () async {
      // The launcher picks the widget height, so anything beyond the limit would
      // simply be clipped. Trimming here means the snapshot matches the preview.
      final _Bridge bridge = _Bridge();
      await publisherWith(
        bridge: bridge,
        notes: _Notes(<RecentNoteView>[
          const RecentNoteView(noteId: 'n-1', title: 'One'),
          const RecentNoteView(noteId: 'n-2', title: 'Two'),
          const RecentNoteView(noteId: 'n-3', title: 'Three'),
        ]),
        preferences: WidgetPreferences.defaults.withRowLimit(
          WidgetSurface.quickNote,
          1,
        ),
      ).publishAll(profile);

      expect(bridge.forSurface(WidgetSurface.quickNote).items, hasLength(1));
    });
  });

  group('a locked session redacts every surface', () {
    test('no titles survive to any snapshot', () async {
      final _Bridge bridge = _Bridge();
      await WidgetPublisher(
        bridge: bridge,
        builder: WidgetSnapshotBuilder(clock: clock),
        clock: clock,
        taskQuery: _EmptyTasks(),
        lock: gate(configured: true), // configured → starts locked
        notes: _Notes(<RecentNoteView>[
          const RecentNoteView(noteId: 'n-1', title: 'Private note'),
        ]),
        goals: _Goals(<GoalDerivedProgress>[
          const GoalDerivedProgress(
            goalId: 'g-1',
            title: 'Private goal',
            eligibleWeight: 2,
            completedWeight: 1,
            eligibleTopicCount: 2,
            sourceCommitSeq: 1,
          ),
        ]),
      ).publishAll(profile);

      expect(bridge.published, hasLength(WidgetSurface.values.length));
      for (final WidgetSnapshot snapshot in bridge.published) {
        expect(snapshot.redacted, isTrue);
        expect(snapshot.items, isEmpty);
      }
    });
  });
}
