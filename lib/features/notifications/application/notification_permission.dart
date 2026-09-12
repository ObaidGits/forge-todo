/// The notification permission state a surface needs, and the one action that is
/// actually useful in each state (R-NOTIFY-002).
///
/// ## Why this exists as its own type
///
/// Forge already had `PermissionStatus`, but every surface that wanted to act on
/// it had to re-derive the same question: *can I still prompt, or must I send the
/// user to system settings?* Getting that wrong is not cosmetic — Android stops
/// presenting the dialog after two denials, so an "Allow" button offered at that
/// point does nothing at all, and the user is left tapping a dead control with no
/// route to fix it. That was the actual state of the app: a red diagnostic line
/// with no action attached.
///
/// So the decision is made once, here, and expressed as [PermissionAction]. The
/// widget renders whatever action it is handed and never re-derives the rule.
library;

import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';

/// What a surface should offer the user right now.
enum PermissionAction {
  /// Nothing to do: notifications are allowed, or the platform has no permission
  /// model at all (desktop). No banner should be shown.
  none,

  /// The OS will still present its prompt, so offer to request it.
  request,

  /// The OS will not prompt again. Offer to open system settings instead; an
  /// "Allow" button here would be inert.
  openSettings,

  /// The OS will not prompt again AND this platform exposes no settings screen to
  /// open. Show written instructions rather than a button that cannot work.
  instructOnly,
}

/// A resolved view of notification permission for one platform.
final class NotificationPermissionView {
  const NotificationPermissionView({
    required this.status,
    required this.action,
    required this.requiresAppRunning,
    required this.blocking,
  });

  final PermissionStatus status;
  final PermissionAction action;

  /// Whether delivery depends on Forge staying open (a desktop timer rather than
  /// an OS alarm). Surfaced even when permission is fine, because it is the other
  /// reason a reminder might not arrive.
  final bool requiresAppRunning;

  /// Whether reminders are currently unable to reach the user. Drives whether a
  /// banner appears at all, so a granted state renders nothing.
  final bool blocking;
}

/// Resolves the permission view for a capability snapshot.
///
/// [canOpenSettings] is asked of the transport rather than inferred from the
/// platform: whether a settings screen can be opened is a property of the host,
/// and guessing it produces exactly the dead button this type exists to prevent.
NotificationPermissionView resolveNotificationPermission({
  required SchedulerCapability capability,
  required bool canOpenSettings,
}) {
  // A platform with no OS notification path at all (in-app only) is not a
  // permission problem, and offering a permission button there would be a lie.
  // Its limitation is reported through requiresAppRunning / diagnostics instead.
  if (capability.inAppOnly) {
    return NotificationPermissionView(
      status: capability.permission,
      action: PermissionAction.none,
      requiresAppRunning: capability.requiresAppRunning,
      blocking: false,
    );
  }

  final PermissionStatus status = capability.permission;
  if (status.isGranted) {
    return NotificationPermissionView(
      status: status,
      action: PermissionAction.none,
      requiresAppRunning: capability.requiresAppRunning,
      blocking: false,
    );
  }

  // `notDetermined` is the only state the OS is guaranteed to prompt for.
  // `denied` is deliberately treated as still-promptable: Android allows a second
  // ask, and a user who declined by reflex should get one more chance from a
  // button they chose to press.
  final PermissionAction action = switch (status) {
    PermissionStatus.notDetermined ||
    PermissionStatus.denied => PermissionAction.request,
    PermissionStatus.permanentlyDenied =>
      canOpenSettings
          ? PermissionAction.openSettings
          : PermissionAction.instructOnly,
    PermissionStatus.granted => PermissionAction.none,
  };

  return NotificationPermissionView(
    status: status,
    action: action,
    requiresAppRunning: capability.requiresAppRunning,
    blocking: true,
  );
}

/// Drives permission reads and requests for a surface.
///
/// Owns the escalation rule: a request that comes back still-denied is re-read
/// from the transport, because Android reports `denied` for both "asked and
/// refused once" and "will never ask again" depending on version, and only a
/// fresh capability read distinguishes them. Without the re-read the banner would
/// keep offering a button that had just silently failed.
final class NotificationPermissionController {
  NotificationPermissionController({required this.transport});

  final NotificationTransport transport;

  /// Reads the current view.
  Future<NotificationPermissionView> read() async {
    final SchedulerCapability capability = await transport.capability();
    return resolveNotificationPermission(
      capability: capability,
      canOpenSettings: await _canOpenSettings(capability),
    );
  }

  /// Requests permission, then re-reads so the returned view reflects what the OS
  /// actually decided rather than what was asked for.
  Future<NotificationPermissionView> request() async {
    try {
      await transport.requestPermission();
    } on Object {
      // A refusing platform channel must not leave the surface stuck in a
      // "requesting" state; the re-read below reports the unchanged truth.
    }
    return read();
  }

  /// Opens system notification settings. Returns whether a screen was opened, so
  /// a surface can fall back to instructions instead of appearing to do nothing.
  Future<bool> openSettings() async {
    try {
      return await transport.openSystemNotificationSettings();
    } on Object {
      return false;
    }
  }

  Future<bool> _canOpenSettings(SchedulerCapability capability) async {
    // Only asked when it could matter. Probing on a granted or in-app-only host
    // would open no screen but could still cost a platform-channel round trip on
    // every reminder screen build.
    if (capability.inAppOnly || capability.permission.isGranted) {
      return false;
    }
    try {
      return await transport.canOpenSystemNotificationSettings();
    } on Object {
      return false;
    }
  }
}
