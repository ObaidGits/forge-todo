/// Real desktop notifications on a platform with no OS scheduler
/// (R-NOTIFY-002, R-NOTIFY-003; ADR-0004).
///
/// ## The problem this solves
///
/// `flutter_local_notifications_linux` implements `show()` but **not**
/// `zonedSchedule()`, so a placement for a future instant throws
/// `UnimplementedError` however it is called. Forge therefore routed Linux to
/// [InAppReminderTransport], which reports honestly but posts nothing: a reminder
/// appeared in an in-app list and the desktop never made a sound. For a user,
/// that is indistinguishable from reminders being broken.
///
/// The daemon can show a notification *now*; it just cannot hold one for later.
/// So the holding is done here, in Dart: a timer per reminder, and a real
/// `show()` at the moment it fires. The notification is a genuine desktop
/// notification with the session's sound, not an in-app row.
///
/// ## The honest limitation
///
/// A Dart timer only exists while the process does. An OS-scheduled alarm fires
/// whether the app is running or not; this does not. So [capability] reports
/// `requiresAppRunning: true` and the reminder surface says so, rather than
/// implying parity with Android. Closing Forge means missing the reminder, and a
/// user is entitled to know that before they rely on it.
///
/// This is still strictly better than the previous behaviour: while the app is
/// open — which for a desktop productivity app is most of the working day — the
/// reminder now actually arrives.
library;

import 'dart:async';

import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';

/// Posts one notification to the desktop session immediately.
///
/// A port so the transport is testable without a notification daemon: the tests
/// assert what was posted and when, with no plugin and no D-Bus.
///
/// Takes a [category] rather than user text, preserving the same privacy rule the
/// plugin transport follows — no task or note content is ever handed to the OS.
typedef DesktopNotificationPresenter =
    Future<void> Function({
      required int id,
      required ReminderCategory category,
    });

/// The clock and timer seam, so tests drive time instead of waiting for it.
typedef DesktopTimerFactory =
    Timer Function(Duration delay, void Function() onFire);

final class DesktopTimerNotificationTransport implements NotificationTransport {
  DesktopTimerNotificationTransport({
    required this.present,
    required this.now,
    required this.evidenceId,
    DesktopTimerFactory? timerFactory,
  }) : _timerFactory = timerFactory ?? Timer.new;

  /// Stable evidence id for the Linux timer-backed path, distinct from the old
  /// in-app-only id so the capability matrix cannot silently keep crediting the
  /// superseded behaviour.
  static const String linuxEvidence = 'LINUX-TIMER-DESKTOP';

  final DesktopNotificationPresenter present;
  final DateTime Function() now;
  final String evidenceId;
  final DesktopTimerFactory _timerFactory;

  final Map<String, ScheduledNotification> _placed =
      <String, ScheduledNotification>{};
  final Map<String, Timer> _timers = <String, Timer>{};

  @override
  Future<SchedulerCapability> capability() async => SchedulerCapability(
    // No per-app OS permission gate exists for the desktop notification
    // session, so there is nothing to request and nothing to be denied.
    permission: PermissionStatus.granted,
    available: true,
    // A timer fires at the instant asked for; there is no inexact-alarm
    // batching to degrade to.
    exactAlarms: true,
    actionsSupported: false,
    // NOT in-app only any more: a real desktop notification is posted.
    inAppOnly: false,
    // But it only fires while Forge is running, which the surface must say.
    requiresAppRunning: true,
    evidenceId: evidenceId,
  );

  /// Nothing to request: the desktop session has no per-app notification grant.
  @override
  Future<PermissionStatus> requestPermission() async =>
      PermissionStatus.granted;

  @override
  Future<bool> canOpenSystemNotificationSettings() async => false;

  /// Desktop exposes no per-app notification settings screen to deep-link to.
  @override
  Future<bool> openSystemNotificationSettings() async => false;

  @override
  Future<List<ScheduledNotification>> pending() async =>
      _placed.values.toList(growable: false);

  @override
  Future<void> schedule(ScheduledNotification notification) async {
    // Replace rather than add: re-placing the same reminder must not leave the
    // previous timer armed, or one edit produces two notifications.
    _timers.remove(notification.reminderId)?.cancel();
    _placed[notification.reminderId] = notification;

    final Duration delay = DateTime.fromMillisecondsSinceEpoch(
      notification.fireAtUtc,
      isUtc: true,
    ).difference(now());
    if (delay.isNegative || delay == Duration.zero) {
      // Already due. Posted immediately rather than dropped: a reminder that
      // came due while the app was closed is exactly the one the user wants to
      // see on reopening, and the reconciler is what decides it is still
      // relevant enough to place.
      await _fire(notification);
      return;
    }
    _timers[notification.reminderId] = _timerFactory(
      delay,
      () => unawaited(_fire(notification)),
    );
  }

  @override
  Future<bool> cancel(String reminderId) async {
    _timers.remove(reminderId)?.cancel();
    return _placed.remove(reminderId) != null;
  }

  Future<void> _fire(ScheduledNotification notification) async {
    // Dropped from the placed set before presenting: a fired notification is no
    // longer pending, and leaving it would make the reconciler believe it is
    // still armed and skip re-placing a recurrence.
    _placed.remove(notification.reminderId);
    _timers.remove(notification.reminderId)?.cancel();
    try {
      await present(
        id: _osId(notification.reminderId),
        category: notification.category,
      );
    } on Object {
      // A missing or refusing daemon must not take down the reconcile pass. The
      // reminder stays recorded in the encrypted store, which is the durable
      // source of truth; only the transient toast was lost.
    }
  }

  /// A stable 31-bit id derived from the reminder id, matching the plugin
  /// transport's derivation so the same reminder keeps one identity across
  /// platforms and a replacement replaces rather than stacks.
  int _osId(String reminderId) {
    const int fnvOffset = 0x811c9dc5;
    const int fnvPrime = 0x01000193;
    int hash = fnvOffset;
    for (final int unit in reminderId.codeUnits) {
      hash = (hash ^ unit) & 0xffffffff;
      hash = (hash * fnvPrime) & 0xffffffff;
    }
    return hash & 0x7fffffff;
  }

  /// Cancels every armed timer. Called on shutdown so no timer outlives the app.
  void dispose() {
    for (final Timer timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _placed.clear();
  }
}
