import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/global_capture_shortcut_providers.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for the global capture shortcut wired through the shell
/// (`UXR-CAP-011`).
///
/// The tests assert:
///  * the resolved chord opens Quick Capture from the in-app `Shortcuts`
///    binding when assigned;
///  * when "Not assigned", the chord does nothing but the app-bar action,
///    command palette, and compact FAB remain available to open capture;
///  * the shortcuts help dialog reflects the resolved chord (label vs
///    "Not assigned").
///
/// **Validates: Requirements UXR-CAP-011**
void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/notes',
    '/settings',
  ];

  final CaptureChord ctrlN = captureChordFrom(
    LogicalKeyboardKey.keyN,
    label: 'N',
    modifiers: const <CaptureModifier>{CaptureModifier.control},
  );

  GoRouter buildRouter({
    required String initialLocation,
    required GlobalCaptureShortcut capture,
    VoidCallback? onQuickCapture,
  }) {
    return GoRouter(
      initialLocation: initialLocation,
      routes: <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) =>
              ForgeScaffold(
                showMenuBar: false,
                onQuickCapture: onQuickCapture,
                captureShortcut: capture,
                child: child,
              ),
          routes: <RouteBase>[
            for (final String path in shellRoutes)
              GoRoute(
                path: path,
                builder: (BuildContext context, GoRouterState state) =>
                    const SizedBox.shrink(),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> pumpShell(
    WidgetTester tester, {
    required GlobalCaptureShortcut capture,
    Size size = const Size(400, 800),
    String initialLocation = '/tasks',
    VoidCallback? onQuickCapture,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(
      initialLocation: initialLocation,
      capture: capture,
      onQuickCapture: onQuickCapture,
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        routerConfig: router,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pressCtrlN(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
  }

  group('assigned chord opens capture (UXR-CAP-011)', () {
    testWidgets('pressing the resolved Ctrl+N chord invokes Quick Capture', (
      WidgetTester tester,
    ) async {
      int invocations = 0;
      await pumpShell(
        tester,
        capture: CaptureShortcutAssigned(ctrlN),
        onQuickCapture: () => invocations++,
      );
      await pressCtrlN(tester);
      expect(invocations, 1);
    });
  });

  group('not-assigned state keeps fallbacks available (UXR-CAP-011)', () {
    testWidgets('the chord no longer opens capture when Not assigned', (
      WidgetTester tester,
    ) async {
      int invocations = 0;
      await pumpShell(
        tester,
        capture: const CaptureShortcutNotAssigned(
          conflictingCommand: 'New window',
        ),
        onQuickCapture: () => invocations++,
      );
      await pressCtrlN(tester);
      expect(invocations, 0);
    });

    testWidgets('the app-bar Quick Capture action still opens capture', (
      WidgetTester tester,
    ) async {
      int invocations = 0;
      // Use a medium width so the compact FAB is not shown and the app-bar
      // action is the single "Quick capture" affordance under test.
      await pumpShell(
        tester,
        size: const Size(700, 900),
        capture: const CaptureShortcutNotAssigned(),
        onQuickCapture: () => invocations++,
      );
      final AppLocalizations l10n = AppLocalizations.of(
        tester.element(find.byType(ForgeScaffold)),
      );
      await tester.tap(find.byTooltip(l10n.actionQuickCapture));
      await tester.pumpAndSettle();
      expect(invocations, 1);
    });

    testWidgets('the app-bar control still opens capture', (
      WidgetTester tester,
    ) async {
      // An unassigned chord must never leave capture unreachable. The affordance
      // is the app-bar action on every route and width (the FAB was removed), so
      // this asserts the surviving path rather than a specific control's type.
      int invocations = 0;
      await pumpShell(
        tester,
        capture: const CaptureShortcutNotAssigned(),
        initialLocation: '/tasks',
        onQuickCapture: () => invocations++,
      );
      final Finder capture = find.descendant(
        of: find.byType(AppBar),
        matching: find.byTooltip('Quick capture'),
      );
      expect(capture, findsOneWidget);
      await tester.tap(capture);
      await tester.pumpAndSettle();
      expect(invocations, 1);
    });
  });

  group('help dialog reflects the resolved chord (UXR-CAP-011)', () {
    testWidgets('shows the chord label when assigned', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, capture: CaptureShortcutAssigned(ctrlN));
      // Invoked through its binding: the cheatsheet's app-bar button moved to
      // Settings, but the key stays bound — which is the contract that matters.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(find.textContaining('Ctrl+N'), findsOneWidget);
    });

    testWidgets('shows Not assigned when unbound', (WidgetTester tester) async {
      await pumpShell(tester, capture: const CaptureShortcutNotAssigned());
      final AppLocalizations l10n = AppLocalizations.of(
        tester.element(find.byType(ForgeScaffold)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();
      expect(
        find.textContaining(l10n.shortcutQuickCaptureNotAssigned),
        findsOneWidget,
      );
    });
  });
}
