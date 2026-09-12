import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';

/// The [NotificationTransport] used on platforms that cannot place a reminder
/// with the OS, where reminders are surfaced in Forge's in-app due list instead
/// (design §17, R-NOTIFY-003).
///
/// Two platforms qualify, for different reasons, and the reasons are kept
/// distinguishable through [evidenceId] rather than collapsed into one id:
///
/// * **Windows** — a deliberate scope decision recorded by the scope-change ADR
///   (task 14.14). Nothing is attempted.
/// * **Linux** — `flutter_local_notifications_linux` implements no
///   `zonedSchedule`, so a placement throws `UnimplementedError` however it is
///   called (ADR 0004). The daemon can show an immediate notification; it cannot
///   hold one for later, which is the only thing a reminder needs.
///
/// It deliberately touches no platform plugin. Its [capability] honestly
/// reports `inAppOnly`, so the pure [HorizonReconciler] adds the visible
/// `osNotificationsUnavailable` diagnostic and reconciles reminder state into
/// the encrypted store rather than into an OS scheduler. Placements are held
/// in memory only for the running session so the reconciler can compute a
/// minimal diff; the durable, local-first source of truth remains the
/// encrypted `reminders` table (R-GEN-001).
final class InAppReminderTransport implements NotificationTransport {
  InAppReminderTransport({this.evidenceId = windowsEvidence});

  /// Stable evidence id for the deliberate Windows in-app-only scope decision
  /// (recorded by the scope-change ADR, task 14.14).
  static const String windowsEvidence = 'WINDOWS-IN-APP-ONLY';

  /// Stable evidence id for Linux, where the platform package implements no
  /// scheduler (ADR 0004).
  static const String linuxEvidence = 'LINUX-IN-APP-ONLY';

  /// Which of the two reasons above put this host on the in-app path. Surfaced
  /// on the capability so a diagnostic can name the actual cause.
  final String evidenceId;

  final Map<String, ScheduledNotification> _placed =
      <String, ScheduledNotification>{};

  @override
  Future<SchedulerCapability> capability() async => SchedulerCapability(
    // No OS permission model applies; delivery is entirely in-app.
    permission: PermissionStatus.granted,
    // The in-app scheduler is present and functional, so reminders resolve and
    // are recorded in the encrypted store.
    available: true,
    // In-app resolution is exact and needs no interactive OS actions.
    exactAlarms: true,
    actionsSupported: false,
    inAppOnly: true,
    evidenceId: evidenceId,
  );

  /// No OS permission prompt exists; delivery is always in-app.
  @override
  @override
  Future<bool> canOpenSystemNotificationSettings() async => false;

  /// Desktop has no per-app notification settings screen to send the user to, so
  /// this reports `false` and the surface shows instructions instead of a button
  /// that would do nothing.
  @override
  Future<bool> openSystemNotificationSettings() async => false;

  @override
  Future<PermissionStatus> requestPermission() async =>
      PermissionStatus.granted;

  @override
  Future<List<ScheduledNotification>> pending() async =>
      _placed.values.toList(growable: false);

  @override
  Future<void> schedule(ScheduledNotification notification) async {
    _placed[notification.reminderId] = notification;
  }

  @override
  Future<bool> cancel(String reminderId) async =>
      _placed.remove(reminderId) != null;
}
