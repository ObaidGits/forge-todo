import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/home/application/home_content.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';

/// A fixed wall anchor (UTC micros) for the focus-slot fixtures, so derived
/// elapsed values are deterministic and independent of the machine clock.
const int _anchorUtc = 1718452800000000; // 2024-06-15T12:00:00Z

/// Today content slot tests (R-HOME-001, R-HOME-003).
///
/// **Validates: Requirements R-HOME-001, R-HOME-003**
void main() {
  group('HomeProgressRing', () {
    test('hasData and fraction reflect the denominator', () {
      const HomeProgressRing ring = HomeProgressRing(
        id: 'tasks_today',
        completed: 3,
        total: 4,
      );
      expect(ring.hasData, isTrue);
      expect(ring.fraction, 0.75);
      expect(ring.metricPolicyVersion, 'v1');
    });

    test('an empty ring reports no data and a zero fraction', () {
      const HomeProgressRing ring = HomeProgressRing(
        id: 'x',
        completed: 0,
        total: 0,
      );
      expect(ring.hasData, isFalse);
      expect(ring.fraction, 0);
    });
  });

  group('FocusSlot', () {
    FocusSlot slot(String statusWire) => FocusSlot(
      sessionId: 's1',
      statusWire: statusWire,
      modeWire: 'count_up',
      accumulatedDurationSec: 60,
      wallAnchorUtc: _anchorUtc,
    );

    test('isRunning is true only for the running status', () {
      expect(slot('running').isRunning, isTrue);
      expect(slot('paused').isRunning, isFalse);
    });

    test('running elapsed derives from the wall anchor, not the accumulated '
        'anchor alone (R-FOCUS-002)', () {
      // The regression this guards: a freshly started session has
      // accumulatedDurationSec == 0 until its first pause. Rendering that value
      // directly showed "Running" beside a frozen 00:00.
      final FocusSlot fresh = FocusSlot(
        sessionId: 's1',
        statusWire: 'running',
        modeWire: 'count_up',
        accumulatedDurationSec: 0,
        wallAnchorUtc: _anchorUtc,
      );
      expect(fresh.elapsedSecAt(_anchorUtc), 0);
      expect(fresh.elapsedSecAt(_anchorUtc + 90 * 1000000), 90);
    });

    test('running elapsed adds the segment on top of accumulated work', () {
      expect(slot('running').elapsedSecAt(_anchorUtc + 30 * 1000000), 60 + 30);
    });

    test('paused elapsed reports the durable anchor and does not advance', () {
      expect(slot('paused').elapsedSecAt(_anchorUtc + 30 * 1000000), 60);
    });

    test('a backwards clock never yields a negative elapsed', () {
      expect(slot('running').elapsedSecAt(_anchorUtc - 30 * 1000000), 60);
    });

    test('isPaused is true only for the paused status', () {
      expect(slot('paused').isPaused, isTrue);
      expect(slot('running').isPaused, isFalse);
    });
  });

  group('QuickNoteSlot', () {
    test('carries the note id and preview', () {
      const QuickNoteSlot slot = QuickNoteSlot(
        noteId: 'n1',
        preview: 'Buy milk',
      );
      expect(slot.noteId, 'n1');
      expect(slot.preview, 'Buy milk');
    });
  });

  group('HabitOccurrenceSlot', () {
    HabitOccurrenceSlot slot({
      String statusWire = 'open',
      String targetKindWire = 'boolean',
    }) => HabitOccurrenceSlot(
      habitId: 'h1',
      title: 'Drink water',
      onDateIso: '2024-06-01',
      occurrenceKey: '2024-06-01',
      statusWire: statusWire,
      targetKindWire: targetKindWire,
      normalizedTotal: 0,
      isPaused: false,
    );

    test('isCompleted reflects the completed status', () {
      expect(slot(statusWire: 'completed').isCompleted, isTrue);
      expect(slot(statusWire: 'open').isCompleted, isFalse);
    });

    test('isSkipped reflects the skipped status', () {
      expect(slot(statusWire: 'skipped').isSkipped, isTrue);
      expect(slot(statusWire: 'open').isSkipped, isFalse);
    });

    test('isNumeric is true for count/duration/quantity targets', () {
      expect(slot(targetKindWire: 'count').isNumeric, isTrue);
      expect(slot(targetKindWire: 'duration').isNumeric, isTrue);
      expect(slot(targetKindWire: 'quantity').isNumeric, isTrue);
      expect(slot(targetKindWire: 'boolean').isNumeric, isFalse);
    });
  });

  group('DimensionActivity (cooling down, C3)', () {
    DimensionActivity cold(int days) => DimensionActivity(
      dimension: HomeDimension.work,
      lastActivityDateIso: '2024-06-01',
      daysSinceLastActivity: days,
    );

    test('the cooling threshold is three days: exactly 3 is cooling, 2 is '
        'not', () {
      expect(DimensionActivity.coolingThresholdDays, 3);
      expect(cold(0).isCoolingDown, isFalse);
      expect(cold(1).isCoolingDown, isFalse);
      expect(cold(2).isCoolingDown, isFalse);
      expect(cold(3).isCoolingDown, isTrue);
      expect(cold(4).isCoolingDown, isTrue);
      expect(cold(90).isCoolingDown, isTrue);
    });

    test('a dimension with no wired source is unavailable, never cold', () {
      const DimensionActivity fitness = DimensionActivity.unavailable(
        HomeDimension.fitness,
      );
      expect(fitness.available, isFalse);
      expect(fitness.isCoolingDown, isFalse);
      expect(fitness.hasNoDataYet, isFalse);
      expect(fitness.hasEverBeenActive, isFalse);
      expect(fitness.lastActivityDateIso, isNull);
      expect(fitness.daysSinceLastActivity, isNull);
    });

    test('a wired source that never recorded anything is no-data-yet, which is '
        'not cooling down', () {
      const DimensionActivity never = DimensionActivity(
        dimension: HomeDimension.study,
      );
      expect(never.available, isTrue);
      expect(never.hasNoDataYet, isTrue);
      expect(never.hasEverBeenActive, isFalse);
      // Crucially: never active is NOT the same statement as cold for N days.
      expect(never.isCoolingDown, isFalse);
    });

    test('an active dimension reports its last date and is not cooling', () {
      final DimensionActivity today = cold(0);
      expect(today.hasEverBeenActive, isTrue);
      expect(today.hasNoDataYet, isFalse);
      expect(today.lastActivityDateIso, '2024-06-01');
    });

    test('every dimension exposes a stable wire value', () {
      expect(HomeDimension.work.wire, 'work');
      expect(HomeDimension.habits.wire, 'habits');
      expect(HomeDimension.study.wire, 'study');
      expect(HomeDimension.fitness.wire, 'fitness');
    });
  });

  group('HeatStreakWindow (heat streak strip, C5)', () {
    HeatStreakWindow windowOf(List<int> counts) => HeatStreakWindow(
      days: <HeatStreakDay>[
        for (int i = 0; i < counts.length; i += 1)
          HeatStreakDay(
            dateIso: '2024-06-${(i + 1).toString().padLeft(2, '0')}',
            forged: counts[i],
          ),
      ],
    );

    test('normalizes against the window own maximum, not a fixed target', () {
      final HeatStreakWindow w = windowOf(<int>[0, 1, 2, 4]);
      expect(w.total, 7);
      expect(w.maximum, 4);
      expect(w.hasData, isTrue);
      expect(w.fractionOf(w.days[0]), 0);
      expect(w.fractionOf(w.days[1]), 0.25);
      expect(w.fractionOf(w.days[2]), 0.5);
      expect(w.fractionOf(w.days[3]), 1.0);
    });

    test('an all-cold window has no data and every fraction is zero', () {
      final HeatStreakWindow w = windowOf(<int>[0, 0, 0]);
      expect(w.total, 0);
      expect(w.maximum, 0);
      expect(w.hasData, isFalse);
      expect(w.fractionOf(w.days[1]), 0);
      expect(w.days.every((HeatStreakDay d) => d.isCold), isTrue);
    });

    test('a low-but-nonzero day is not cold', () {
      final HeatStreakWindow w = windowOf(<int>[0, 1]);
      expect(w.days[0].isCold, isTrue);
      expect(w.days[1].isCold, isFalse);
      // The count stays recoverable next to the colour (UXR-FND-007).
      expect(w.days[1].forged, 1);
    });

    test('an empty window carries the named metric policy', () {
      const HeatStreakWindow w = HeatStreakWindow.empty();
      expect(w.days, isEmpty);
      expect(w.metricPolicyVersion, 'v1');
      expect(w.hasData, isFalse);
    });
  });

  group('HomeTodayContent', () {
    test('the empty content collapses every optional slot', () {
      const HomeTodayContent content = HomeTodayContent.empty();
      expect(content.agenda.isEmpty, isTrue);
      expect(content.progressRings, isEmpty);
      expect(content.habitOccurrences, isEmpty);
      expect(content.studyRecommendation, isNull);
      expect(content.focus, isNull);
      expect(content.quickNote, isNull);
      expect(content.dimensionActivity, isEmpty);
      expect(content.heatStreak.days, isEmpty);
      expect(content.syncStatus, HomeSyncStatus.localOnly);
    });

    test('activityFor finds a projected dimension and null otherwise', () {
      const HomeTodayContent content = HomeTodayContent(
        agenda: TodayAgenda.empty(),
        progressRings: <HomeProgressRing>[],
        dimensionActivity: <DimensionActivity>[
          DimensionActivity(dimension: HomeDimension.work),
          DimensionActivity.unavailable(HomeDimension.fitness),
        ],
      );
      expect(content.activityFor(HomeDimension.work)?.available, isTrue);
      expect(content.activityFor(HomeDimension.fitness)?.available, isFalse);
      expect(content.activityFor(HomeDimension.study), isNull);
    });
  });
}
