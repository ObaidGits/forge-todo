import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';

/// A [NotificationSettingsStore] that also persists changes (R-NOTIFY-006).
///
/// The reminder scheduling service only needs to *load* settings, so it keeps
/// depending on the narrower read-only [NotificationSettingsStore]. The
/// settings UI needs to durably save quiet-hours and per-category changes, so
/// it depends on this wider contract. Splitting the write capability keeps the
/// scheduler's dependency minimal and leaves existing read-only fakes valid.
abstract interface class MutableNotificationSettingsStore
    implements NotificationSettingsStore {
  /// Durably persists [settings] for [profileId] as a local-only setting row
  /// (never synced; R-SYNC-002 local-only class). The next reconciliation pass
  /// reads the saved value (R-NOTIFY-004).
  Future<void> save(String profileId, NotificationSettings settings);
}
