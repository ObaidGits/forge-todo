/// The notification permission decision (R-NOTIFY-002).
///
/// The rule these tests protect: **never offer an action that cannot work.**
/// Android stops presenting the permission dialog after repeated denial, so an
/// "Allow" button shown at that point is inert — the user taps it, nothing
/// happens, and there is no route to fix it. That was the app's real behaviour: a
/// red diagnostic line with no action at all.
///
/// So each state is pinned to exactly one useful action, and the escalation from
/// "ask again" to "open settings" to "here is what to do by hand" is asserted
/// rather than assumed.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/application/notification_permission.dart';
import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';

/// A transport whose permission answers are scripted.
final class _ScriptedTransport implements NotificationTransport {
  _ScriptedTransport({
    required this.status,
    this.requiresAppRunning = false,
    this.settingsAvailable = true,
    this.statusAfterRequest,
    this.requestThrows = false,
    this.openThrows = false,
  });

  PermissionStatus status;
  final bool requiresAppRunning;
  final bool settingsAvailable;

  /// What the OS reports once the prompt has been shown.
  final PermissionStatus? statusAfterRequest;
  final bool requestThrows;
  final bool openThrows;

  int requests = 0;
  int opens = 0;

  @override
  Future<SchedulerCapability> capability() async => SchedulerCapability(
    permission: status,
    available: true,
    exactAlarms: true,
    actionsSupported: false,
    requiresAppRunning: requiresAppRunning,
  );

  @override
  Future<PermissionStatus> requestPermission() async {
    requests += 1;
    if (requestThrows) {
      throw StateError('channel unavailable');
    }
    status = statusAfterRequest ?? status;
    return status;
  }

  @override
  Future<bool> canOpenSystemNotificationSettings() async => settingsAvailable;

  @override
  Future<bool> openSystemNotificationSettings() async {
    opens += 1;
    if (openThrows) {
      throw StateError('no activity');
    }
    return settingsAvailable;
  }

  @override
  Future<List<ScheduledNotification>> pending() async =>
      const <ScheduledNotification>[];

  @override
  Future<void> schedule(ScheduledNotification notification) async {}

  @override
  Future<bool> cancel(String reminderId) async => false;
}

SchedulerCapability _capability(
  PermissionStatus status, {
  bool inAppOnly = false,
  bool requiresAppRunning = false,
}) => SchedulerCapability(
  permission: status,
  available: true,
  exactAlarms: true,
  actionsSupported: false,
  inAppOnly: inAppOnly,
  requiresAppRunning: requiresAppRunning,
);

void main() {
  group('resolve: one useful action per state', () {
    test('granted shows no banner and no action', () {
      final NotificationPermissionView view = resolveNotificationPermission(
        capability: _capability(PermissionStatus.granted),
        canOpenSettings: true,
      );

      expect(view.action, PermissionAction.none);
      expect(view.blocking, isFalse);
    });

    test('never asked offers a request', () {
      final NotificationPermissionView view = resolveNotificationPermission(
        capability: _capability(PermissionStatus.notDetermined),
        canOpenSettings: true,
      );

      expect(view.action, PermissionAction.request);
      expect(view.blocking, isTrue);
    });

    test('denied once still offers a request, not settings', () {
      // A reflexive dismissal should not cost the feature permanently. Android
      // still presents the dialog a second time, so asking is the cheaper and
      // more likely-to-succeed path than sending the user into settings.
      final NotificationPermissionView view = resolveNotificationPermission(
        capability: _capability(PermissionStatus.denied),
        canOpenSettings: true,
      );

      expect(view.action, PermissionAction.request);
    });

    test('permanently denied escalates to settings, never to Allow', () {
      // The bug this prevents: an Allow button here is inert.
      final NotificationPermissionView view = resolveNotificationPermission(
        capability: _capability(PermissionStatus.permanentlyDenied),
        canOpenSettings: true,
      );

      expect(view.action, PermissionAction.openSettings);
      expect(view.action, isNot(PermissionAction.request));
    });

    test('permanently denied with no settings screen instructs instead', () {
      // iOS and macOS expose no API to deep-link app notification settings, so a
      // button there would be the same dead control in a different costume.
      final NotificationPermissionView view = resolveNotificationPermission(
        capability: _capability(PermissionStatus.permanentlyDenied),
        canOpenSettings: false,
      );

      expect(view.action, PermissionAction.instructOnly);
    });
  });

  group('resolve: platforms with no permission model', () {
    test('an in-app-only host is not a permission problem', () {
      // Windows in-app delivery has nothing to grant. Showing a permission
      // banner there would blame the user for a platform limitation.
      final NotificationPermissionView view = resolveNotificationPermission(
        capability: _capability(PermissionStatus.denied, inAppOnly: true),
        canOpenSettings: true,
      );

      expect(view.action, PermissionAction.none);
      expect(view.blocking, isFalse);
    });

    test('requiresAppRunning is reported even when permission is fine', () {
      // It is the OTHER reason a reminder may not arrive, so it must survive a
      // granted state rather than only appearing alongside an error.
      final NotificationPermissionView view = resolveNotificationPermission(
        capability: _capability(
          PermissionStatus.granted,
          requiresAppRunning: true,
        ),
        canOpenSettings: false,
      );

      expect(view.requiresAppRunning, isTrue);
      expect(view.blocking, isFalse);
    });
  });

  group('controller', () {
    test('read reflects the transport capability', () async {
      final NotificationPermissionController controller =
          NotificationPermissionController(
            transport: _ScriptedTransport(
              status: PermissionStatus.permanentlyDenied,
            ),
          );

      final NotificationPermissionView view = await controller.read();

      expect(view.action, PermissionAction.openSettings);
    });

    test('a granted request stops the banner blocking', () async {
      final _ScriptedTransport transport = _ScriptedTransport(
        status: PermissionStatus.notDetermined,
        statusAfterRequest: PermissionStatus.granted,
      );
      final NotificationPermissionController controller =
          NotificationPermissionController(transport: transport);

      final NotificationPermissionView view = await controller.request();

      expect(transport.requests, 1);
      expect(view.action, PermissionAction.none);
      expect(view.blocking, isFalse);
    });

    test('a refused request re-reads and escalates', () async {
      // The important behaviour: the view returned after a request reflects what
      // the OS actually decided. Returning the requested-for state would keep
      // offering a button that had just silently failed.
      final _ScriptedTransport transport = _ScriptedTransport(
        status: PermissionStatus.denied,
        statusAfterRequest: PermissionStatus.permanentlyDenied,
      );
      final NotificationPermissionController controller =
          NotificationPermissionController(transport: transport);

      final NotificationPermissionView view = await controller.request();

      expect(view.action, PermissionAction.openSettings);
    });

    test('a throwing request does not strand the surface', () async {
      // A refusing platform channel must resolve to the unchanged truth rather
      // than leaving a spinner running forever.
      final _ScriptedTransport transport = _ScriptedTransport(
        status: PermissionStatus.denied,
        requestThrows: true,
      );
      final NotificationPermissionController controller =
          NotificationPermissionController(transport: transport);

      final NotificationPermissionView view = await controller.request();

      expect(view.action, PermissionAction.request);
      expect(view.blocking, isTrue);
    });

    test('openSettings reports whether a screen opened', () async {
      final _ScriptedTransport transport = _ScriptedTransport(
        status: PermissionStatus.permanentlyDenied,
      );
      final NotificationPermissionController controller =
          NotificationPermissionController(transport: transport);

      expect(await controller.openSettings(), isTrue);
      expect(transport.opens, 1);
    });

    test('a throwing openSettings reports false, not a crash', () async {
      final NotificationPermissionController controller =
          NotificationPermissionController(
            transport: _ScriptedTransport(
              status: PermissionStatus.permanentlyDenied,
              openThrows: true,
            ),
          );

      expect(await controller.openSettings(), isFalse);
    });

    test('a host with no settings screen resolves to instructions', () async {
      // End-to-end through the controller, not just the pure resolver: the
      // "can I open settings?" answer comes from the transport, and getting it
      // from the platform instead of guessing is what avoids a dead button on
      // iOS and macOS.
      final NotificationPermissionController controller =
          NotificationPermissionController(
            transport: _ScriptedTransport(
              status: PermissionStatus.permanentlyDenied,
              settingsAvailable: false,
            ),
          );

      final NotificationPermissionView view = await controller.read();

      expect(view.action, PermissionAction.instructOnly);
    });

    test('requiresAppRunning survives the controller round trip', () async {
      // The desktop caveat has to reach the surface, or a user closes Forge and
      // silently misses every reminder.
      final NotificationPermissionController controller =
          NotificationPermissionController(
            transport: _ScriptedTransport(
              status: PermissionStatus.granted,
              requiresAppRunning: true,
            ),
          );

      final NotificationPermissionView view = await controller.read();

      expect(view.requiresAppRunning, isTrue);
      expect(view.action, PermissionAction.none);
    });

    test('a granted host is never probed for a settings screen', () async {
      // Avoids a platform-channel round trip on every reminder screen build for a
      // question that cannot matter when permission is already fine.
      final _ScriptedTransport transport = _ScriptedTransport(
        status: PermissionStatus.granted,
      );
      final NotificationPermissionController controller =
          NotificationPermissionController(transport: transport);

      final NotificationPermissionView view = await controller.read();

      expect(view.action, PermissionAction.none);
      expect(transport.opens, 0);
    });
  });
}
