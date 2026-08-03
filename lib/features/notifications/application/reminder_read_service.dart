import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';

/// A thin read projection over the durable reminder model used by the
/// presentation layer (R-NOTIFY-001, R-NOTIFY-003, R-NOTIFY-006).
///
/// It is deliberately query-only: every mutation still flows through the
/// durable [ReminderCommandService] so the UI only ever reflects committed
/// state (R-GEN-005). Ordering is deterministic so lists are stable across
/// rebuilds and tests.
abstract interface class ReminderReadService {
  /// Every non-deleted reminder attached to a given owner aggregate, ordered
  /// deterministically. Backs the per-owner reminder list surfaced from each
  /// task/habit/workout/study/deadline detail flow (R-NOTIFY-001, R-NOTIFY-003).
  Future<List<Reminder>> forOwner({
    required String profileId,
    required ReminderOwnerType ownerType,
    required String ownerId,
  });

  /// A single reminder by id, or null when it does not exist for [profileId].
  Future<Reminder?> find({
    required String profileId,
    required String reminderId,
  });

  /// The active notification settings governing quiet hours and per-category
  /// enablement for [profileId] (R-NOTIFY-006).
  Future<NotificationSettings> settings(String profileId);
}
