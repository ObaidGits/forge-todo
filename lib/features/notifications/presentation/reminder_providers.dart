import 'dart:async';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notifications/application/notification_permission.dart';
import 'package:forge/features/notifications/application/notification_settings_writer.dart';
import 'package:forge/features/notifications/application/reminder_command_service.dart';
import 'package:forge/features/notifications/application/reminder_read_service.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/domain/notification_settings.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/reminder_reconciliation.dart';

// ---------------------------------------------------------------------------
// Composition seams. Defaults keep the running app safe and honest before the
// encrypted runtime is wired; the composition root (`main.dart`) and tests
// override them. The notifications feature owns its own seams so it never
// imports another feature's presentation (design.md §4, §17).
// ---------------------------------------------------------------------------

/// The active local profile, or null when no generation is open yet.
final Provider<ProfileId?> remindersProfileProvider = Provider<ProfileId?>(
  (Ref ref) => null,
);

/// The durable reminder command contract. Null until wired (R-NOTIFY-001).
final Provider<ReminderCommandService?> reminderCommandServiceProvider =
    Provider<ReminderCommandService?>((Ref ref) => null);

/// The reminder read projection. Null until wired (R-NOTIFY-003).
final Provider<ReminderReadService?> reminderReadServiceProvider =
    Provider<ReminderReadService?>((Ref ref) => null);

/// The durable notification-settings store. Null until wired (R-NOTIFY-006).
final Provider<MutableNotificationSettingsStore?>
notificationSettingsStoreProvider = Provider<MutableNotificationSettingsStore?>(
  (Ref ref) => null,
);

/// The unified reminder scheduling service, used to request permission after a
/// reminder is enabled and to reconcile the rolling horizon after a committed
/// change (R-NOTIFY-002, R-NOTIFY-004). Null until wired.
final Provider<ReminderService?> reminderServiceProvider =
    Provider<ReminderService?>((Ref ref) => null);

/// A trusted clock for default trigger times and the reminder timezone.
final Provider<Clock> remindersClockProvider = Provider<Clock>(
  (Ref ref) => const _SystemUtcClock(),
);

/// The IANA timezone new reminders are created in. Defaults to the trusted
/// clock's zone so wall-clock triggers resolve deterministically (R-GEN-004).
final Provider<String> reminderTimezoneProvider = Provider<String>(
  (Ref ref) => ref.watch(remindersClockProvider).timezoneId(),
);

/// Produces a fresh unique [CommandId] per durable command (R-GEN-005).
final Provider<CommandId Function()> reminderCommandIdFactoryProvider =
    Provider<CommandId Function()>((Ref ref) => _defaultCommandId);

/// Produces a fresh unique [ReminderId] for a newly created reminder.
final Provider<ReminderId Function()> reminderIdFactoryProvider =
    Provider<ReminderId Function()>((Ref ref) => _defaultReminderId);

/// Whether the reminder write + read stack is wired at all (used for the
/// empty/unavailable distinction in the UI).
final Provider<bool> remindersConfiguredProvider = Provider<bool>((Ref ref) {
  return ref.watch(remindersProfileProvider) != null &&
      ref.watch(reminderCommandServiceProvider) != null &&
      ref.watch(reminderReadServiceProvider) != null;
});

/// True on platforms that cannot place a reminder with the OS (Windows and
/// Linux), where reminders are surfaced in Forge's in-app due list instead
/// (design §17, R-NOTIFY-003, ADR 0004). Defaults to false so Android, iOS and
/// macOS are unaffected; the composition root overrides it per platform.
final Provider<bool> remindersInAppOnlyProvider = Provider<bool>(
  (Ref ref) => false,
);

/// The reminders that are currently due, backing the in-app due list surfaced
/// on the in-app-only platform (R-NOTIFY-003). Derived from committed,
/// encrypted-store state through the scheduling service so it is always
/// available offline and reflects the last reconciled state (R-GEN-001).
final dueRemindersProvider = FutureProvider.autoDispose<List<DueReminder>>((
  Ref ref,
) async {
  final ReminderService? service = ref.watch(reminderServiceProvider);
  final ProfileId? profile = ref.watch(remindersProfileProvider);
  if (service == null || profile == null) {
    return const <DueReminder>[];
  }
  return service.dueReminders(profile.value);
});

// ---------------------------------------------------------------------------
// Owner-scoped reminder list (R-NOTIFY-001, R-NOTIFY-003).
// ---------------------------------------------------------------------------

/// An owner aggregate a reminder list is scoped to. Value-equal so it is a
/// stable `family` key across rebuilds.
final class ReminderOwnerRef {
  const ReminderOwnerRef({required this.ownerType, required this.ownerId});

  final ReminderOwnerType ownerType;
  final String ownerId;

  @override
  bool operator ==(Object other) =>
      other is ReminderOwnerRef &&
      other.ownerType == ownerType &&
      other.ownerId == ownerId;

  @override
  int get hashCode => Object.hash(ownerType, ownerId);
}

/// Loads an owner's non-deleted reminders. Reads run against the active local
/// generation, so the list is always available offline and always reflects the
/// last committed state (R-GEN-001, R-GEN-005).
final ownerRemindersProvider = FutureProvider.autoDispose
    .family<List<Reminder>, ReminderOwnerRef>((
      Ref ref,
      ReminderOwnerRef owner,
    ) async {
      final ProfileId? profile = ref.watch(remindersProfileProvider);
      final ReminderReadService? reads = ref.watch(reminderReadServiceProvider);
      if (profile == null || reads == null) {
        return const <Reminder>[];
      }
      return reads.forOwner(
        profileId: profile.value,
        ownerType: owner.ownerType,
        ownerId: owner.ownerId,
      );
    });

/// Loads the active notification settings (quiet hours + per-category
/// enablement) for the current profile (R-NOTIFY-006).
final notificationSettingsProvider =
    FutureProvider.autoDispose<NotificationSettings>((Ref ref) async {
      final ProfileId? profile = ref.watch(remindersProfileProvider);
      final ReminderReadService? reads = ref.watch(reminderReadServiceProvider);
      if (profile == null || reads == null) {
        return NotificationSettings.defaults();
      }
      return reads.settings(profile.value);
    });

// ---------------------------------------------------------------------------
// Shared post-commit reconciliation.
// ---------------------------------------------------------------------------

/// Reconciles the rolling horizon after a committed reminder or settings change
/// (R-NOTIFY-004 "data changes"). Best-effort and fire-and-forget: the service
/// already maps OS/transport failures to visible diagnostics on reminder rows,
/// so a reconcile must never surface as an unhandled error or block the UI.
void reconcileAfterCommit(Ref ref) => _reconcile(
  ref.read(reminderServiceProvider),
  ref.read(remindersProfileProvider),
);

/// The [WidgetRef] variant used from widget callbacks.
void reconcileAfterCommitWidget(WidgetRef ref) => _reconcile(
  ref.read(reminderServiceProvider),
  ref.read(remindersProfileProvider),
);

void _reconcile(ReminderService? service, ProfileId? profile) {
  if (service == null || profile == null) {
    return;
  }
  unawaited(
    service
        .reconcile(profile.value, ReconciliationTrigger.dataChange)
        .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
  );
}

// ---------------------------------------------------------------------------
// Helpers.
// ---------------------------------------------------------------------------

final Random _random = Random();

CommandId _defaultCommandId() {
  final int micros = DateTime.now().toUtc().microsecondsSinceEpoch;
  final String salt = _random.nextInt(1 << 32).toRadixString(16);
  return CommandId('cmd-$micros-$salt');
}

ReminderId _defaultReminderId() {
  final int micros = DateTime.now().toUtc().microsecondsSinceEpoch;
  final String salt = _random.nextInt(1 << 32).toRadixString(16);
  return ReminderId('rem-$micros-$salt');
}

final class _SystemUtcClock implements Clock {
  const _SystemUtcClock();

  @override
  DateTime utcNow() => DateTime.now().toUtc();

  @override
  String timezoneId() => 'UTC';
}

/// The notification-permission controller, derived from the wired reminder
/// service's transport.
///
/// Null when reminders are not composed, so a surface renders no permission
/// banner rather than a banner about a feature that does not exist here.
final Provider<NotificationPermissionController?>
notificationPermissionControllerProvider =
    Provider<NotificationPermissionController?>((Ref ref) {
      final ReminderService? service = ref.watch(reminderServiceProvider);
      if (service == null) {
        return null;
      }
      return NotificationPermissionController(transport: service.transport);
    });

/// The current permission view. Auto-disposes so returning to a reminder surface
/// re-reads the OS state — which is required, not merely tidy: the user may have
/// changed the setting in system settings while Forge was backgrounded, and a
/// cached "blocked" would keep nagging after they had already fixed it.
final FutureProvider<NotificationPermissionView?>
notificationPermissionViewProvider =
    FutureProvider.autoDispose<NotificationPermissionView?>((Ref ref) async {
      final NotificationPermissionController? controller = ref.watch(
        notificationPermissionControllerProvider,
      );
      return controller?.read();
    });
