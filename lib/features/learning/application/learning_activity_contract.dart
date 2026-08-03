import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/id.dart';

/// The exported learning application contract that projects per-day study
/// activity for a caller-supplied planning-day window (R-HOME-001,
/// R-LEARN-005).
///
/// Home composes this contract only — never the learning feature's domain
/// repository or infrastructure (design.md §4). It is a pure read: projecting
/// study history never mutates a resource, an item, or a session (R-HOME-005).
/// The unit of activity is a **logged study session**, which is what "the user
/// studied that day" durably means in the learning model; item completions are
/// a separate metric and are not counted here.
abstract interface class LearningActivityContract {
  /// The per-day study activity for [profileId] over [window]: one count per
  /// window day of the study sessions whose start instant falls in that day,
  /// plus the most recent study date at or before the window's end.
  ///
  /// Session start instants are bucketed onto the planning-day grid the caller
  /// supplies in [window], so this read never consults a clock or a timezone
  /// database. [DailyActivity.lastActiveDateIso] looks back without bound and is
  /// null only when nothing was ever studied — that is "no data yet", which is
  /// a different statement from "nothing studied lately". Implementations run
  /// one query over the whole window rather than one per day.
  Future<DailyActivity> dailyActivity(
    ProfileId profileId, {
    required ActivityWindow window,
    LifeAreaId? lifeAreaId,
  });
}
