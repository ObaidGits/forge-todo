import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/id.dart';

/// The exported fitness application contract that projects per-day fitness
/// activity for a caller-supplied planning-day window (R-HOME-001, R-FIT-001,
/// R-FIT-004).
///
/// Home composes this contract only — never the fitness feature's domain
/// aggregates or infrastructure (design.md §4). It is a pure read: projecting
/// training history never mutates a template, a session, a log, a measurement,
/// or a water event (R-HOME-005).
///
/// The unit of activity is a **logged workout session** (R-FIT-001), counted by
/// its durable `started_at_utc`. Fitness holds three plausible candidates and
/// only one of them honestly means "the fitness dimension was worked":
///
///  * **workout sessions** are the training record itself — a session exists
///    because a person trained and logged it, which is exactly the statement the
///    strength panel and the heat strip make. This is the unit.
///  * **body-weight measurements** (R-FIT-002) record the body, not the work
///    done to it. Counting a weigh-in as effort would also edge into the
///    interpretation R-FIT-004 rules out, so measurements are excluded; they are
///    a separate metric with their own chart.
///  * **water events** (R-FIT-003) are optional, disabled by default, and very
///    high frequency — a single well-hydrated day can hold a dozen of them.
///    Because the heat strip normalizes each day against the window's own
///    busiest day, admitting water would let one day of sipping outrank every
///    real training day and flatten the rest of the strip to nothing. They are
///    excluded for that reason, not because hydration does not matter.
///
/// Exercise and set logs are children of a session and are deliberately not
/// counted either: they would make one thorough workout read as ten, which is
/// the same inflation in a different disguise.
abstract interface class FitnessActivityContract {
  /// The per-day fitness activity for [profileId] over [window]: one count per
  /// window day of the workout sessions whose start instant falls in that day,
  /// plus the most recent workout date at or before the window's end.
  ///
  /// Session start instants are bucketed onto the planning-day grid the caller
  /// supplies in [window], so this read never consults a clock or a timezone
  /// database. Soft-deleted sessions never count. [lifeAreaId] scopes the
  /// projection to one Life Area — `workout_sessions` is a direct-area owner, so
  /// the filter is applied in the query rather than approximated.
  ///
  /// [DailyActivity.lastActiveDateIso] looks back without bound and is null only
  /// when no workout was ever logged — that is "no data yet", which is a
  /// different statement from "nothing trained lately" and MUST NOT be conflated
  /// with it. Implementations run one query over the whole window rather than one
  /// per day.
  Future<DailyActivity> dailyActivity(
    ProfileId profileId, {
    required ActivityWindow window,
    LifeAreaId? lifeAreaId,
  });
}
