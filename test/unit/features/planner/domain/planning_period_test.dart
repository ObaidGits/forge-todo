import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/planner/domain/planning_period.dart';
import 'package:forge/features/planner/domain/planning_period_kind.dart';

/// A [PlanningPeriod] is one immutable area-scoped record (R-PLAN-001): the
/// constructor rejects sections outside its kind and [PlanningPeriod.copyWith]
/// uses a sentinel to distinguish "unchanged" from "clear to null".
void main() {
  PlanningPeriod dayRecord() => PlanningPeriod(
    id: PlanningPeriodId('pp-1'),
    profileId: ProfileId('p-1'),
    lifeAreaId: LifeAreaId('area-1'),
    kind: PlanningPeriodKind.day,
    periodKey: '2024-06-05',
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    morningPlanMd: 'plan',
    dailyPlanMd: 'daily',
    eveningReflectionMd: 'reflect',
  );

  PlanningPeriod weekRecord() => PlanningPeriod(
    id: PlanningPeriodId('pp-2'),
    profileId: ProfileId('p-1'),
    lifeAreaId: LifeAreaId('area-1'),
    kind: PlanningPeriodKind.week,
    periodKey: '2024-W23',
    createdAtUtc: 1000,
    updatedAtUtc: 1000,
    planIntentionMd: 'intent',
    reflectionMd: 'reflect',
  );

  group('validation', () {
    test('rejects an empty period key', () {
      expect(
        () => PlanningPeriod(
          id: PlanningPeriodId('pp-1'),
          profileId: ProfileId('p-1'),
          lifeAreaId: LifeAreaId('area-1'),
          kind: PlanningPeriodKind.day,
          periodKey: '   ',
          createdAtUtc: 1,
          updatedAtUtc: 1,
        ),
        throwsFormatException,
      );
    });

    test('rejects a prompt version below 1', () {
      expect(
        () => PlanningPeriod(
          id: PlanningPeriodId('pp-1'),
          profileId: ProfileId('p-1'),
          lifeAreaId: LifeAreaId('area-1'),
          kind: PlanningPeriodKind.day,
          periodKey: '2024-06-05',
          createdAtUtc: 1,
          updatedAtUtc: 1,
          promptVersion: 0,
        ),
        throwsFormatException,
      );
    });

    test('rejects daily sections on a non-day record', () {
      expect(
        () => PlanningPeriod(
          id: PlanningPeriodId('pp-1'),
          profileId: ProfileId('p-1'),
          lifeAreaId: LifeAreaId('area-1'),
          kind: PlanningPeriodKind.week,
          periodKey: '2024-W23',
          createdAtUtc: 1,
          updatedAtUtc: 1,
          morningPlanMd: 'nope',
        ),
        throwsFormatException,
      );
    });

    test('rejects aggregate sections on a day record', () {
      expect(
        () => PlanningPeriod(
          id: PlanningPeriodId('pp-1'),
          profileId: ProfileId('p-1'),
          lifeAreaId: LifeAreaId('area-1'),
          kind: PlanningPeriodKind.day,
          periodKey: '2024-06-05',
          createdAtUtc: 1,
          updatedAtUtc: 1,
          planIntentionMd: 'nope',
        ),
        throwsFormatException,
      );
    });
  });

  test('isDeleted reflects the tombstone', () {
    expect(dayRecord().isDeleted, isFalse);
    expect(dayRecord().copyWith(deletedAtUtc: 9000).isDeleted, isTrue);
  });

  group('copyWith', () {
    test('with no arguments preserves every field', () {
      final PlanningPeriod original = dayRecord();
      final PlanningPeriod copy = original.copyWith();
      expect(copy.morningPlanMd, original.morningPlanMd);
      expect(copy.dailyPlanMd, original.dailyPlanMd);
      expect(copy.eveningReflectionMd, original.eveningReflectionMd);
      expect(copy.promptVersion, original.promptVersion);
      expect(copy.revision, original.revision);
      expect(copy.updatedAtUtc, original.updatedAtUtc);
      expect(copy.deletedAtUtc, original.deletedAtUtc);
    });

    test('overrides daily section values explicitly', () {
      final PlanningPeriod copy = dayRecord().copyWith(
        morningPlanMd: 'new morning',
        dailyPlanMd: 'new daily',
        eveningReflectionMd: 'new reflection',
        eveningPromptsJson: '{}',
        promptVersion: 2,
        revision: 3,
        updatedAtUtc: 5000,
      );
      expect(copy.morningPlanMd, 'new morning');
      expect(copy.dailyPlanMd, 'new daily');
      expect(copy.eveningReflectionMd, 'new reflection');
      expect(copy.eveningPromptsJson, '{}');
      expect(copy.promptVersion, 2);
      expect(copy.revision, 3);
      expect(copy.updatedAtUtc, 5000);
    });

    test('clears a section by passing null', () {
      final PlanningPeriod copy = dayRecord().copyWith(morningPlanMd: null);
      expect(copy.morningPlanMd, isNull);
      // Other sections stay unchanged.
      expect(copy.dailyPlanMd, 'daily');
    });

    test('overrides aggregate section values on a week record', () {
      final PlanningPeriod copy = weekRecord().copyWith(
        planIntentionMd: 'new intent',
        reflectionMd: null,
      );
      expect(copy.planIntentionMd, 'new intent');
      expect(copy.reflectionMd, isNull);
    });

    test('unchangedSentinel is the shared leave-unchanged marker', () {
      expect(PlanningPeriod.unchangedSentinel, isNotNull);
    });
  });
}
