/// The notification-permission banner (R-NOTIFY-002).
///
/// The invariant under test: **the banner never shows a control that cannot
/// work.** A permanently-denied user must not be offered "Allow" (Android will
/// not present the dialog again, so the tap does nothing), and a platform with no
/// settings screen must not be offered "Open settings".
///
/// Also pinned: a granted state renders nothing. Reminders working is the normal
/// case and does not earn permanent screen space.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notifications/application/notification_permission.dart';
import 'package:forge/features/notifications/domain/scheduler_capability.dart';
import 'package:forge/features/notifications/presentation/notification_permission_banner.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

void main() {
  int requests = 0;
  int opens = 0;

  setUp(() {
    requests = 0;
    opens = 0;
  });

  Future<void> pump(
    WidgetTester tester,
    NotificationPermissionView view, {
    bool busy = false,
    String? message,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: NotificationPermissionBanner(
            view: view,
            busy: busy,
            message: message,
            onRequest: () async => requests += 1,
            onOpenSettings: () async => opens += 1,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  NotificationPermissionView view({
    required PermissionAction action,
    bool blocking = true,
    bool requiresAppRunning = false,
    PermissionStatus status = PermissionStatus.denied,
  }) => NotificationPermissionView(
    status: status,
    action: action,
    requiresAppRunning: requiresAppRunning,
    blocking: blocking,
  );

  testWidgets('granted renders nothing at all', (WidgetTester tester) async {
    await pump(
      tester,
      view(
        action: PermissionAction.none,
        blocking: false,
        status: PermissionStatus.granted,
      ),
    );

    expect(
      find.byKey(const Key('notification-permission-blocked')),
      findsNothing,
    );
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('a blocked-but-promptable state offers Allow', (
    WidgetTester tester,
  ) async {
    await pump(tester, view(action: PermissionAction.request));

    expect(
      find.byKey(const Key('notification-permission-blocked')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('notification-permission-allow')));
    await tester.pumpAndSettle();

    expect(requests, 1);
    expect(opens, 0);
  });

  testWidgets('permanently denied offers settings and NOT Allow', (
    WidgetTester tester,
  ) async {
    // The dead-button case. Allow must be absent, not merely disabled.
    await pump(
      tester,
      view(
        action: PermissionAction.openSettings,
        status: PermissionStatus.permanentlyDenied,
      ),
    );

    expect(
      find.byKey(const Key('notification-permission-allow')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const Key('notification-permission-open-settings')),
    );
    await tester.pumpAndSettle();

    expect(opens, 1);
    expect(requests, 0);
  });

  testWidgets('with no settings screen it instructs and offers no button', (
    WidgetTester tester,
  ) async {
    // iOS and macOS cannot deep-link app notification settings, so a button there
    // would be the same inert control wearing a different label.
    await pump(tester, view(action: PermissionAction.instructOnly));

    expect(
      find.byKey(const Key('notification-permission-manual-hint')),
      findsOneWidget,
    );
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('busy disables the action so the prompt cannot double-fire', (
    WidgetTester tester,
  ) async {
    await pump(tester, view(action: PermissionAction.request), busy: true);

    final FilledButton button = tester.widget<FilledButton>(
      find.byKey(const Key('notification-permission-allow')),
    );
    expect(button.onPressed, isNull);
  });

  testWidgets('a transient message is shown under the action', (
    WidgetTester tester,
  ) async {
    // Returning from settings without granting must say so, or the banner just
    // persists with no explanation and looks broken.
    await pump(
      tester,
      view(action: PermissionAction.openSettings),
      message: 'Notifications are still blocked in system settings.',
    );

    expect(
      find.byKey(const Key('notification-permission-message')),
      findsOneWidget,
    );
  });

  testWidgets('the app-open note shows even when permission is fine', (
    WidgetTester tester,
  ) async {
    // Desktop timers are the OTHER reason a reminder may not arrive. It is not an
    // error, so it renders as information with no action and no error colour.
    await pump(
      tester,
      view(
        action: PermissionAction.none,
        blocking: false,
        requiresAppRunning: true,
        status: PermissionStatus.granted,
      ),
    );

    expect(
      find.byKey(const Key('notification-permission-app-open-note')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('notification-permission-blocked')),
      findsNothing,
    );
  });

  testWidgets('both problems can be shown together', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      view(action: PermissionAction.request, requiresAppRunning: true),
    );

    expect(
      find.byKey(const Key('notification-permission-blocked')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('notification-permission-app-open-note')),
      findsOneWidget,
    );
  });
}
