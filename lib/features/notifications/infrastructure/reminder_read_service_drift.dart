import 'package:forge/features/notifications/application/reminder_read_service.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_repository.dart';

/// [ReminderReadService] over the existing [ReminderReadRepository] and the
/// active [NotificationSettingsStore] (R-NOTIFY-001, R-NOTIFY-003, R-NOTIFY-006).
///
/// This is a pure read projection: it introduces no schema and performs no
/// writes, so it composes safely alongside the durable command service without
/// touching the command/transaction path.
final class DriftReminderReadService implements ReminderReadService {
  const DriftReminderReadService({
    required this.reads,
    required this.settingsStore,
  });

  final ReminderReadRepository reads;
  final NotificationSettingsStore settingsStore;

  @override
  Future<List<Reminder>> forOwner({
    required String profileId,
    required ReminderOwnerType ownerType,
    required String ownerId,
  }) => reads.forOwner(profileId, ownerType: ownerType.wire, ownerId: ownerId);

  @override
  Future<Reminder?> find({
    required String profileId,
    required String reminderId,
  }) => reads.find(profileId, reminderId);

  @override
  Future<NotificationSettings> settings(String profileId) =>
      settingsStore.load(profileId);
}
