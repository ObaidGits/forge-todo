import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/features/goals/domain/goal_progress.dart';
import 'package:forge/features/goals/domain/goal_progress_mode.dart';
import 'package:forge/features/goals/presentation/widgets/goal_progress_card.dart';
import 'package:forge/features/insights/domain/goal_progress_summary.dart';
import 'package:forge/features/insights/domain/insight_period.dart';
import 'package:forge/features/insights/domain/metric_policy.dart';
import 'package:forge/features/insights/domain/period_insight.dart';
import 'package:forge/features/insights/presentation/goal_progress_table.dart';
import 'package:forge/features/insights/presentation/insight_labels.dart';
import 'package:forge/features/insights/presentation/metric_progress.dart';
import 'package:forge/l10n/generated/app_localizations_en.dart';

/// Property 7: Explainable progress.
///
/// > Every metric names its range, filters, formula/policy,
/// > numerator/denominator, exclusions, and no-data behavior; no opaque score
/// > is introduced.
///
/// **Validates: Requirements UXR-FND-007, UXR-TDY-006, UXR-SCR-008**
/// (design.md "Correctness Properties" → Property 7, Requirements 1.7)
///
/// This is a generative property test following the established generative-
/// fixture convention in this repo (see
/// `quick_capture_committed_local_truth_property_test.dart` (Property 1),
/// `input_independent_reachability_property_test.dart` (Property 2),
/// `forge_context_draft_preservation_property_test.dart` (Property 3),
/// `forge_route_callback_safety_property_test.dart` (Property 4),
/// `forge_responsive_completeness_property_test.dart` (Property 5),
/// `reversible_safety_property_test.dart` (Property 6),
/// `forge_deterministic_shell_selection_property_test.dart` (Property 9), and
/// `redesign_fail_closed_rollout_property_test.dart` (Property 10)): a
/// fixed-seed [Random] drives ~400 iterations per group over the input space,
/// with example anchors pinning the canonical and fault-injection cases.
///
/// The metrics are produced by the *real* production explainable-metric mappers
/// built in tasks 10.1 and 9.1, never re-implemented here:
///
///  * [MetricProgress.ratio] — the Dashboard/Insights task-completion and
///    habit-consistency ratio metrics (task 10.1, `UXR-SCR-008`).
///  * [MetricProgress.goalSummary] — the Dashboard aggregate derived
///    goal-progress metric (task 10.1, `UXR-SCR-008`, R-INSIGHT-006).
///  * [goalProgressViewState] — the Goal/Roadmap `ProgressView` metric (task
///    9.1, `UXR-SCR-006`).
///
/// Every one of them targets the shared Foundry [ProgressViewState] contract
/// (`ProgressView`, `UXR-FND-007`), which is the single explainable-metric
/// vocabulary each mapper must speak.
///
/// The invariants proven across that space:
///
///   1. **A Dashboard/Insights metric is fully explainable** — every ratio and
///      goal-summary [ProgressViewState] names its range, active filters,
///      formula/policy, exclusions, and no-data behavior, and it exposes a
///      reachable detail (`UXR-FND-007`, `UXR-SCR-008`).
///   2. **No opaque score** — a determinate value is always backed by a
///      transparent numerator/denominator whose "N of M" text alternative is
///      non-empty, and the shown headline percentage is reconstructible from
///      those transparent counts. A no-data metric never fabricates a `0%`
///      score (`UXR-FND-007`, R-INSIGHT-002).
///   3. **A Goal/Roadmap metric exposes its derivation** — every
///      [goalProgressViewState] names its formula, its eligible-topic scope,
///      and its completed/total weight, states its no-data behavior in the
///      no-data state, and never presents an opaque score (`UXR-SCR-006`).
void main() {
  const int iterations = 400;

  final AppLocalizationsEn l10n = AppLocalizationsEn();
  const InsightLabels insightLabels = InsightLabels.en;
  const GoalProgressLabels goalLabels = GoalProgressLabels.en;

  // ---------------------------------------------------------------------------
  // Generators over the metric input space.
  // ---------------------------------------------------------------------------

  const List<String> timezones = <String>[
    'UTC',
    'America/New_York',
    'Europe/Berlin',
    'Asia/Tokyo',
    'Australia/Sydney',
  ];

  LocalDate randomAnchor(Random r) =>
      LocalDate(2020 + r.nextInt(8), 1 + r.nextInt(12), 1 + r.nextInt(28));

  InsightPeriod randomPeriod(Random r) {
    final LocalDate anchor = randomAnchor(r);
    final String tz = timezones[r.nextInt(timezones.length)];
    final int start = r.nextInt(1 << 30);
    final int end = start + r.nextInt(1 << 20);
    if (r.nextBool()) {
      return InsightPeriod.weekly(
        anchor,
        timezoneId: tz,
        rangeStartUtc: start,
        rangeEndUtc: end,
        weekStart: DateTime.monday + r.nextInt(7),
      );
    }
    return InsightPeriod.monthly(
      anchor,
      timezoneId: tz,
      rangeStartUtc: start,
      rangeEndUtc: end,
    );
  }

  String? randomLifeArea(Random r) =>
      r.nextInt(3) == 0 ? null : 'area-${r.nextInt(1000)}';

  /// A ratio across the whole eligible/no-data space; roughly one in four has a
  /// zero denominator (a genuine no-data metric).
  MetricRatio randomRatio(Random r) {
    if (r.nextInt(4) == 0) {
      return const MetricRatio.empty();
    }
    final int denominator = 1 + r.nextInt(50);
    final int numerator = r.nextInt(denominator + 1);
    return MetricRatio(numerator: numerator, denominator: denominator);
  }

  /// A valid [PeriodInsight] carrying a caller-chosen [taskCompletion] ratio.
  PeriodInsight buildInsight(
    Random r,
    InsightPeriod period,
    String? area, {
    required MetricRatio taskCompletion,
  }) {
    final int missed = r.nextInt(20);
    final int carried = r.nextInt(missed + 1);
    final int memberDays = period.dayKeys.length;
    final int closed = r.nextInt(memberDays + 1);
    final int combined = r.nextInt(100000);
    final int overlap = r.nextInt(combined + 1);
    return PeriodInsight(
      period: period,
      lifeAreaId: area,
      taskCompletion: taskCompletion,
      missedCount: missed,
      carriedCount: carried,
      habitConsistency: randomRatio(r),
      combinedFocusStudySeconds: combined,
      focusStudyOverlapSeconds: overlap,
      metricPolicyNumber: 1 + r.nextInt(3),
      sourceWatermarkCommitSeq: r.nextInt(1000),
      closedDayCount: closed,
      memberDayCount: memberDays,
    );
  }

  /// A goal-progress summary across the eligible/no-data space.
  GoalProgressSummary buildSummary(
    Random r,
    InsightPeriod period,
    String? area,
  ) {
    if (r.nextInt(4) == 0) {
      return GoalProgressSummary.empty(period, lifeAreaId: area);
    }
    final int eligible = 1 + r.nextInt(100);
    final int completed = r.nextInt(eligible + 1);
    final int goalCount = 1 + r.nextInt(5);
    return GoalProgressSummary(
      period: period,
      lifeAreaId: area,
      value: completed / eligible,
      eligibleWeight: eligible,
      completedWeight: completed,
      contributingGoalCount: goalCount,
      eligibleTopicCount: goalCount + r.nextInt(10),
      metricPolicyNumber: 1 + r.nextInt(3),
      sourceWatermarkCommitSeq: r.nextInt(1000),
      goals: const <GoalProgressEntry>[],
    );
  }

  /// A goal/roadmap [GoalProgress] across the manual/derived and
  /// computable/no-data space.
  GoalProgress randomGoalProgress(Random r) {
    if (r.nextBool()) {
      final bool hasValue = r.nextInt(4) != 0;
      return GoalProgressPolicy.manual(hasValue ? r.nextDouble() : null);
    }
    final int n = r.nextInt(8);
    return GoalProgressPolicy.derived(<GoalProgressLeaf>[
      for (int i = 0; i < n; i += 1)
        GoalProgressLeaf(
          eligible: r.nextInt(4) != 0,
          completed: r.nextBool(),
          weight: r.nextBool() ? null : r.nextInt(10).toDouble(),
        ),
    ]);
  }

  // ---------------------------------------------------------------------------
  // The property checkers (the "teeth" proven by the fault-injection group).
  // ---------------------------------------------------------------------------

  /// **No opaque score** (`UXR-FND-007`): a determinate value is always backed
  /// by a transparent numerator/denominator, its "N of M" text alternative is
  /// non-empty, and the shown headline percentage is reconstructible from those
  /// counts. A no-data / not-computable metric never fabricates a value.
  void expectNoOpaqueScore(ProgressViewState s, {required int seed}) {
    final String ctx = 'seed $seed';
    if (s.kind == ProgressViewKind.determinate) {
      expect(
        s.numerator,
        isNotNull,
        reason: '$ctx: a determinate score must expose its numerator',
      );
      expect(
        s.denominator,
        isNotNull,
        reason: '$ctx: a determinate score must expose its denominator',
      );
      expect(
        s.fractionText,
        isNotEmpty,
        reason: '$ctx: a determinate score needs an N-of-M text alternative',
      );
      expect(
        s.fractionText,
        contains(' of '),
        reason: '$ctx: the text alternative must read "N of M"',
      );
      expect(
        s.value,
        isNotNull,
        reason: '$ctx: a determinate ring has a value',
      );
      expect(
        s.value! >= 0 && s.value! <= 1,
        isTrue,
        reason: '$ctx: the ring value must be a fraction in 0..1',
      );
      // The headline percentage is reconstructible from the transparent
      // counts, so the score is never an opaque number.
      if (s.valueLabel != null && s.denominator != 0) {
        final int shown = int.parse(
          s.valueLabel!.replaceAll(RegExp('[^0-9-]'), ''),
        );
        final int reconstructed = (s.numerator! / s.denominator! * 100).round();
        expect(
          shown,
          reconstructed,
          reason:
              '$ctx: headline "${s.valueLabel}" must be reconstructible '
              'from ${s.numerator}/${s.denominator}',
        );
      }
    } else {
      // A no-data / not-computable metric never presents a fabricated score.
      expect(
        s.valueLabel,
        anyOf(isNull, isEmpty),
        reason: '$ctx: a ${s.kind} metric must not show a score label',
      );
    }
  }

  /// A Dashboard/Insights metric names every explainable dimension.
  void expectFullyExplainable(ProgressViewState s, {required int seed}) {
    final String ctx = 'seed $seed';
    expect(
      s.rangeLabel,
      isNotNull,
      reason: '$ctx: the metric must name its range',
    );
    expect(
      s.rangeLabel,
      isNotEmpty,
      reason: '$ctx: the metric must name its range',
    );
    expect(
      s.filtersLabel,
      isNotNull,
      reason: '$ctx: the metric must name its active filters',
    );
    expect(
      s.filtersLabel,
      isNotEmpty,
      reason: '$ctx: the metric must name its active filters',
    );
    expect(
      s.formulaLabel,
      isNotNull,
      reason: '$ctx: the metric must name its formula/policy',
    );
    expect(
      s.formulaLabel,
      isNotEmpty,
      reason: '$ctx: the metric must name its formula/policy',
    );
    expect(
      s.exclusionsLabel,
      isNotNull,
      reason: '$ctx: the metric must name its exclusions',
    );
    expect(
      s.exclusionsLabel,
      isNotEmpty,
      reason: '$ctx: the metric must name its exclusions',
    );
    expect(
      s.noDataLabel,
      isNotNull,
      reason: '$ctx: the metric must name its no-data behavior',
    );
    expect(
      s.noDataLabel,
      isNotEmpty,
      reason: '$ctx: the metric must name its no-data behavior',
    );
    expect(
      s.detailLabel,
      isNotNull,
      reason: '$ctx: the metric must expose a reachable detail',
    );
    expectNoOpaqueScore(s, seed: seed);
  }

  /// A Goal/Roadmap metric exposes its derivation (formula, eligible-topic
  /// scope, and completed/total weight), states no-data behavior in the no-data
  /// state, and never presents an opaque score. Goal progress is a point-in-
  /// time snapshot, so a temporal range is inherently not applicable.
  void expectGoalExplainable(ProgressViewState s, {required int seed}) {
    final String ctx = 'seed $seed';
    expect(
      s.formulaLabel,
      isNotNull,
      reason: '$ctx: goal progress must name its formula',
    );
    expect(
      s.formulaLabel,
      isNotEmpty,
      reason: '$ctx: goal progress must name its formula',
    );
    expect(
      s.filtersLabel,
      isNotNull,
      reason: '$ctx: goal progress must name its eligible-topic scope',
    );
    expect(
      s.filtersLabel,
      isNotEmpty,
      reason: '$ctx: goal progress must name its eligible-topic scope',
    );
    expect(
      s.exclusionsLabel,
      isNotNull,
      reason: '$ctx: goal progress must name its completed/total weight',
    );
    expect(
      s.exclusionsLabel,
      isNotEmpty,
      reason: '$ctx: goal progress must name its completed/total weight',
    );
    expect(
      s.detailLabel,
      isNotNull,
      reason: '$ctx: goal progress must expose a reachable detail',
    );
    if (s.kind == ProgressViewKind.noData) {
      expect(
        s.noDataLabel,
        isNotNull,
        reason: '$ctx: a no-data goal must state its no-data behavior',
      );
      expect(
        s.noDataLabel,
        isNotEmpty,
        reason: '$ctx: a no-data goal must state its no-data behavior',
      );
    }
    expectNoOpaqueScore(s, seed: seed);
  }

  // ===========================================================================
  // Property 7.1: the Dashboard task-completion ratio metric is explainable.
  // ===========================================================================
  group('Property 7.1: every Dashboard task-completion metric names range, '
      'filters, formula, exclusions, and no-data behavior with no opaque score '
      '(UXR-FND-007, UXR-SCR-008)', () {
    test('MetricProgress.ratio is fully explainable across the input space '
        '(generative)', () {
      final Random random = Random(0x7A5C001);

      for (int i = 0; i < iterations; i += 1) {
        final InsightPeriod period = randomPeriod(random);
        final String? area = randomLifeArea(random);
        final MetricRatio ratio = randomRatio(random);
        final PeriodInsight insight = buildInsight(
          random,
          period,
          area,
          taskCompletion: ratio,
        );

        final ProgressViewState state = MetricProgress.ratio(
          label: insightLabels.taskCompletion,
          ratio: ratio,
          insight: insight,
          formula: insightLabels.taskCompletionFormula,
          labels: insightLabels,
        );

        expectFullyExplainable(state, seed: i);
        // The determinate/no-data kind agrees with the underlying ratio.
        expect(
          state.kind,
          ratio.hasData
              ? ProgressViewKind.determinate
              : ProgressViewKind.noData,
          reason: 'seed $i: kind must track the ratio data state',
        );
      }
    });
  });

  // ===========================================================================
  // Property 7.2: the Dashboard habit-consistency ratio metric is explainable.
  // ===========================================================================
  group(
    'Property 7.2: every Dashboard habit-consistency metric is explainable '
    'and states its paused/skipped exclusions (UXR-FND-007, UXR-SCR-008)',
    () {
      test('MetricProgress.ratio for habit consistency is fully explainable '
          '(generative)', () {
        final Random random = Random(0x4AB17C0);

        for (int i = 0; i < iterations; i += 1) {
          final InsightPeriod period = randomPeriod(random);
          final String? area = randomLifeArea(random);
          final MetricRatio consistency = randomRatio(random);
          final PeriodInsight insight = buildInsight(
            random,
            period,
            area,
            taskCompletion: randomRatio(random),
          );

          final ProgressViewState state = MetricProgress.ratio(
            label: insightLabels.habitConsistency,
            ratio: consistency,
            insight: insight,
            formula: insightLabels.habitConsistencyFormula,
            labels: insightLabels,
          );

          expectFullyExplainable(state, seed: i);
          // The exclusions fact names the paused/skipped treatment.
          expect(
            state.exclusionsLabel,
            insightLabels.pausedSkippedNote,
            reason: 'seed $i: exclusions must state paused/skipped handling',
          );
        }
      });
    },
  );

  // ===========================================================================
  // Property 7.3: the Dashboard aggregate goal-progress metric is explainable.
  // ===========================================================================
  group('Property 7.3: the Dashboard aggregate goal-progress metric names its '
      'range, filters, formula, exclusions, and no-data behavior with no '
      'opaque score (UXR-FND-007, UXR-SCR-008)', () {
    test('MetricProgress.goalSummary is fully explainable across the input '
        'space (generative)', () {
      final Random random = Random(0x60A15C0);

      for (int i = 0; i < iterations; i += 1) {
        final InsightPeriod period = randomPeriod(random);
        final String? area = randomLifeArea(random);
        final GoalProgressSummary summary = buildSummary(random, period, area);

        final ProgressViewState state = MetricProgress.goalSummary(
          summary: summary,
          labels: goalLabels,
        );

        expectFullyExplainable(state, seed: i);
        // The numerator/denominator are the transparent completed/eligible
        // weight — never a composite productivity score (R-INSIGHT-006).
        if (state.kind == ProgressViewKind.determinate) {
          expect(
            state.numerator,
            summary.completedWeight,
            reason: 'seed $i: numerator must be the completed weight',
          );
          expect(
            state.denominator,
            summary.eligibleWeight,
            reason: 'seed $i: denominator must be the eligible weight',
          );
        }
      }
    });
  });

  // ===========================================================================
  // Property 7.4: the Goal/Roadmap ProgressView metric exposes its derivation.
  // ===========================================================================
  group('Property 7.4: every Goal/Roadmap progress metric exposes its formula, '
      'eligible-topic scope, and weight with no opaque score (UXR-SCR-006, '
      'UXR-FND-007)', () {
    test('goalProgressViewState is explainable across the manual/derived and '
        'computable/no-data space (generative)', () {
      final Random random = Random(0x90A1503);

      for (int i = 0; i < iterations; i += 1) {
        final GoalProgress progress = randomGoalProgress(random);
        final ProgressViewState state = goalProgressViewState(l10n, progress);

        expectGoalExplainable(state, seed: i);
        // The mapped kind agrees with computability, so a non-computable goal
        // renders as no-data, never a misleading 0%.
        expect(
          state.kind,
          progress.isComputable
              ? ProgressViewKind.determinate
              : ProgressViewKind.noData,
          reason: 'seed $i: kind must track goal computability',
        );
      }
    });
  });

  // ===========================================================================
  // Property 7.5: the checker has teeth (fault injection).
  // ===========================================================================
  group('Property 7.5: the explainability checker rejects opaque/incomplete '
      'metrics (fault injection)', () {
    ProgressViewState fullyExplainable() => const ProgressViewState(
      label: 'Task completion',
      value: 0.75,
      numerator: 3,
      denominator: 4,
      valueLabel: '75%',
      rangeLabel: 'Range: 2024-01-01 – 2024-01-07 · UTC',
      filtersLabel: 'Filter: all Life Areas · metric-policy-v1',
      formulaLabel: 'Completed eligible tasks ÷ eligible tasks.',
      exclusionsLabel: 'Paused occurrences are excluded.',
      noDataLabel: 'Shows "no data" when nothing is eligible.',
      detailLabel: 'View details',
    );

    test('the canonical fully-explainable metric passes both checkers', () {
      expectFullyExplainable(fullyExplainable(), seed: -1);
      expectNoOpaqueScore(fullyExplainable(), seed: -1);
    });

    test('an opaque determinate score with no numerator/denominator is '
        'rejected', () {
      const ProgressViewState opaque = ProgressViewState(
        label: 'Productivity',
        value: 0.75,
        valueLabel: '75%',
        rangeLabel: 'Range: 2024-01-01 – 2024-01-07 · UTC',
        filtersLabel: 'Filter: all Life Areas',
        formulaLabel: 'Secret weighting.',
        exclusionsLabel: 'None.',
        noDataLabel: 'Shows "no data".',
        detailLabel: 'View details',
      );
      expect(
        () => expectNoOpaqueScore(opaque, seed: -1),
        throwsA(isA<TestFailure>()),
      );
      expect(
        () => expectFullyExplainable(opaque, seed: -1),
        throwsA(isA<TestFailure>()),
      );
    });

    test('a headline percentage that is not reconstructible from the counts is '
        'rejected', () {
      // 3/4 = 75%, but the label claims 90% — an opaque, unexplained number.
      const ProgressViewState mismatched = ProgressViewState(
        label: 'Task completion',
        value: 0.75,
        numerator: 3,
        denominator: 4,
        valueLabel: '90%',
        rangeLabel: 'Range: 2024-01-01 – 2024-01-07 · UTC',
        filtersLabel: 'Filter: all Life Areas',
        formulaLabel: 'Completed ÷ eligible.',
        exclusionsLabel: 'None.',
        noDataLabel: 'Shows "no data".',
        detailLabel: 'View details',
      );
      expect(
        () => expectNoOpaqueScore(mismatched, seed: -1),
        throwsA(isA<TestFailure>()),
      );
    });

    test('a metric missing its range is rejected', () {
      final ProgressViewState noRange = ProgressViewState(
        label: fullyExplainable().label,
        value: fullyExplainable().value,
        numerator: fullyExplainable().numerator,
        denominator: fullyExplainable().denominator,
        valueLabel: fullyExplainable().valueLabel,
        filtersLabel: fullyExplainable().filtersLabel,
        formulaLabel: fullyExplainable().formulaLabel,
        exclusionsLabel: fullyExplainable().exclusionsLabel,
        noDataLabel: fullyExplainable().noDataLabel,
        detailLabel: fullyExplainable().detailLabel,
      );
      expect(
        () => expectFullyExplainable(noRange, seed: -1),
        throwsA(isA<TestFailure>()),
      );
    });

    test('a metric missing its formula, exclusions, or no-data behavior is '
        'rejected', () {
      final ProgressViewState base = fullyExplainable();
      ProgressViewState without({
        String? formula = 'f',
        String? exclusions = 'e',
        String? noData = 'n',
      }) => ProgressViewState(
        label: base.label,
        value: base.value,
        numerator: base.numerator,
        denominator: base.denominator,
        valueLabel: base.valueLabel,
        rangeLabel: base.rangeLabel,
        filtersLabel: base.filtersLabel,
        formulaLabel: formula,
        exclusionsLabel: exclusions,
        noDataLabel: noData,
        detailLabel: base.detailLabel,
      );

      expect(
        () => expectFullyExplainable(without(formula: null), seed: -1),
        throwsA(isA<TestFailure>()),
      );
      expect(
        () => expectFullyExplainable(without(exclusions: null), seed: -1),
        throwsA(isA<TestFailure>()),
      );
      expect(
        () => expectFullyExplainable(without(noData: null), seed: -1),
        throwsA(isA<TestFailure>()),
      );
    });

    test('a no-data metric that fabricates a score label is rejected', () {
      const ProgressViewState fabricated = ProgressViewState(
        label: 'Task completion',
        kind: ProgressViewKind.noData,
        valueLabel: '0%',
        noDataLabel: 'No data',
      );
      expect(
        () => expectNoOpaqueScore(fabricated, seed: -1),
        throwsA(isA<TestFailure>()),
      );
    });
  });

  // ===========================================================================
  // Example anchors (canonical + fault-injection cases through real mappers).
  // ===========================================================================
  group('Property 7: example anchors', () {
    InsightPeriod fixedWeek() => InsightPeriod.weekly(
      LocalDate(2024, 1, 3), // a Wednesday
      timezoneId: 'UTC',
      rangeStartUtc: 0,
      rangeEndUtc: 1,
    );

    test(
      'a determinate task-completion metric names 3 of 4 with a 75% headline',
      () {
        final InsightPeriod period = fixedWeek();
        final MetricRatio ratio = MetricRatio(numerator: 3, denominator: 4);
        // A concrete insight carrying the ratio.
        final PeriodInsight concrete = PeriodInsight(
          period: period,
          lifeAreaId: null,
          taskCompletion: ratio,
          missedCount: 1,
          carriedCount: 0,
          habitConsistency: const MetricRatio.empty(),
          combinedFocusStudySeconds: 0,
          focusStudyOverlapSeconds: 0,
          metricPolicyNumber: MetricPolicyV1.number,
          sourceWatermarkCommitSeq: 0,
          closedDayCount: period.dayKeys.length,
          memberDayCount: period.dayKeys.length,
        );

        final ProgressViewState state = MetricProgress.ratio(
          label: insightLabels.taskCompletion,
          ratio: ratio,
          insight: concrete,
          formula: insightLabels.taskCompletionFormula,
          labels: insightLabels,
        );

        expect(state.kind, ProgressViewKind.determinate);
        expect(state.numerator, 3);
        expect(state.denominator, 4);
        expect(state.valueLabel, '75%');
        expect(state.fractionText, '3 of 4');
        expect(state.rangeLabel, contains('–'));
        expect(state.rangeLabel, contains('UTC'));
        expect(state.filtersLabel, contains('metric-policy-v1'));
        expectFullyExplainable(state, seed: -1);
      },
    );

    test('a zero-denominator task-completion metric is no-data, never a '
        'misleading 0%', () {
      final InsightPeriod period = fixedWeek();
      const MetricRatio empty = MetricRatio.empty();
      final PeriodInsight insight = PeriodInsight.empty(period);

      final ProgressViewState state = MetricProgress.ratio(
        label: insightLabels.taskCompletion,
        ratio: empty,
        insight: insight,
        formula: insightLabels.taskCompletionFormula,
        labels: insightLabels,
      );

      expect(state.kind, ProgressViewKind.noData);
      expect(state.numerator, isNull);
      expect(state.denominator, isNull);
      expect(state.valueLabel, isNull);
      expect(state.noDataLabel, insightLabels.noData);
      expectFullyExplainable(state, seed: -1);
    });

    test(
      'the aggregate goal-progress summary exposes completed/eligible weight',
      () {
        final InsightPeriod period = fixedWeek();
        final GoalProgressSummary summary = GoalProgressSummary(
          period: period,
          lifeAreaId: null,
          value: 6 / 10,
          eligibleWeight: 10,
          completedWeight: 6,
          contributingGoalCount: 2,
          eligibleTopicCount: 5,
          metricPolicyNumber: MetricPolicyV1.number,
          sourceWatermarkCommitSeq: 42,
          goals: const <GoalProgressEntry>[],
        );

        final ProgressViewState state = MetricProgress.goalSummary(
          summary: summary,
          labels: goalLabels,
        );

        expect(state.kind, ProgressViewKind.determinate);
        expect(state.numerator, 6);
        expect(state.denominator, 10);
        expect(state.valueLabel, '60%');
        expect(state.fractionText, '6 of 10');
        expect(state.exclusionsLabel, goalLabels.exclusionsNote);
        expectFullyExplainable(state, seed: -1);
      },
    );

    test('an empty goal-progress summary is no-data with its no-data behavior '
        'named', () {
      final ProgressViewState state = MetricProgress.goalSummary(
        summary: GoalProgressSummary.empty(fixedWeek()),
        labels: goalLabels,
      );
      expect(state.kind, ProgressViewKind.noData);
      expect(state.valueLabel, isNull);
      expect(state.noDataLabel, goalLabels.noData);
      expectFullyExplainable(state, seed: -1);
    });

    test('a derived goal progress exposes its formula, scope, and weight', () {
      final GoalProgress progress =
          GoalProgressPolicy.derived(<GoalProgressLeaf>[
            GoalProgressLeaf(eligible: true, completed: true, weight: 2),
            GoalProgressLeaf(eligible: true, completed: false, weight: 2),
          ]);
      final ProgressViewState state = goalProgressViewState(l10n, progress);

      expect(state.kind, ProgressViewKind.determinate);
      expect(state.numerator, 2); // completed weight
      expect(state.denominator, 4); // total eligible weight
      expect(state.valueLabel, '50%');
      expect(state.formulaLabel, contains('Formula'));
      expectGoalExplainable(state, seed: -1);
    });

    test('a manual goal with no stored value is not-started, never 0%', () {
      final GoalProgress progress = GoalProgressPolicy.manual(null);
      expect(progress.mode, GoalProgressMode.manual);
      final ProgressViewState state = goalProgressViewState(l10n, progress);

      expect(state.kind, ProgressViewKind.noData);
      expect(state.value, isNull);
      expect(state.valueLabel, isNull);
      expect(state.noDataLabel, l10n.goalProgressNotStarted);
      expectGoalExplainable(state, seed: -1);
    });
  });
}
