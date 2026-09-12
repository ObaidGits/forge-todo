/// Capture placement consistency in the app shell (`UXR-CAP-001`, `UXR-SHL-009`).
///
/// ## What this replaces
///
/// Capture used to move. A 56 dp FAB appeared bottom-right on narrow routes, the
/// app-bar action appeared on Today and on medium-and-wider, and each placement
/// was chosen for local reachability. The effect on a phone was that the primary
/// action changed position depending on which page you were on, with Today as an
/// unguessable exception.
///
/// These tests pin the replacement: **exactly one capture control, in the app bar,
/// on every route and every width.** They are written as an invariant across a
/// matrix rather than as one case per route, because the bug being prevented was
/// precisely that one route behaved differently from its neighbours.
///
/// The router wraps the real [ForgeScaffold] in a `ShellRoute` with inert
/// placeholder bodies, so only shell behaviour is exercised. A test-supplied
/// `onQuickCapture` intercepts the tap so "opens capture" is asserted without a
/// live provider scope.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/notes',
    '/settings',
  ];

  /// Widths covering compact, medium and large shell classes.
  const List<double> widths = <double>[400, 800, 1300];

  GoRouter buildRouter(String initialLocation, VoidCallback? onQuickCapture) {
    return GoRouter(
      initialLocation: initialLocation,
      routes: <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) =>
              ForgeScaffold(
                showMenuBar: false,
                onQuickCapture: onQuickCapture,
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
    required Size size,
    String initialLocation = '/tasks',
    double textScale = 1.0,
    VoidCallback? onQuickCapture,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(initialLocation, onQuickCapture);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        routerConfig: router,
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The capture control inside the app bar, wherever it renders.
  Finder headerCapture() => find.descendant(
    of: find.byType(AppBar),
    matching: find.byTooltip('Quick capture'),
  );

  group('capture is in the app bar on every route and width', () {
    for (final String route in shellRoutes) {
      for (final double width in widths) {
        testWidgets('$route at ${width.toInt()}dp', (
          WidgetTester tester,
        ) async {
          await pumpShell(
            tester,
            size: Size(width, 900),
            initialLocation: route,
          );

          expect(
            headerCapture(),
            findsOneWidget,
            reason: 'capture must not move or disappear per route/width',
          );
        });
      }
    }
  });

  group('there is no floating capture control', () {
    for (final String route in shellRoutes) {
      testWidgets('$route compact has no FAB', (WidgetTester tester) async {
        // The whole point of the change: nothing floats over the content, so the
        // action cannot relocate to the corner on some screens.
        await pumpShell(
          tester,
          size: const Size(400, 800),
          initialLocation: route,
        );

        expect(find.byType(FloatingActionButton), findsNothing);
      });
    }

    testWidgets('and none appears on a short viewport either', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(400, 380),
        initialLocation: '/tasks',
      );

      expect(find.byType(FloatingActionButton), findsNothing);
      expect(headerCapture(), findsOneWidget);
      expect(
        find.byType(NavigationBar),
        findsOneWidget,
        reason: 'the navigation bar is never suppressed',
      );
    });
  });

  group('capture stays a single control', () {
    testWidgets('exactly one capture affordance exists at compact', (
      WidgetTester tester,
    ) async {
      // Guards the duplication the old design was avoiding: with the FAB gone the
      // fix must not be "show both".
      await pumpShell(
        tester,
        size: const Size(400, 800),
        initialLocation: '/tasks',
      );

      expect(find.byTooltip('Quick capture'), findsOneWidget);
    });

    testWidgets('and at large width', (WidgetTester tester) async {
      await pumpShell(
        tester,
        size: const Size(1300, 900),
        initialLocation: '/tasks',
      );

      expect(find.byTooltip('Quick capture'), findsOneWidget);
    });
  });

  group('the header control opens capture', () {
    for (final double width in widths) {
      testWidgets('tapping at ${width.toInt()}dp invokes Quick Capture', (
        WidgetTester tester,
      ) async {
        int captureInvocations = 0;
        await pumpShell(
          tester,
          size: Size(width, 900),
          initialLocation: '/tasks',
          onQuickCapture: () => captureInvocations++,
        );

        await tester.tap(headerCapture());
        await tester.pumpAndSettle();

        expect(captureInvocations, 1);
      });
    }

    testWidgets('remains operable at large text scale', (
      WidgetTester tester,
    ) async {
      // A 48 dp target that collapses at 2x text would make the only capture path
      // untappable, which is worse than the inconsistency this change removed.
      int captureInvocations = 0;
      await pumpShell(
        tester,
        size: const Size(400, 800),
        initialLocation: '/tasks',
        textScale: 2,
        onQuickCapture: () => captureInvocations++,
      );

      expect(headerCapture(), findsOneWidget);
      await tester.tap(headerCapture());
      await tester.pumpAndSettle();
      expect(captureInvocations, 1);
    });
  });

  group('keyboard-only affordances are platform-gated, not latched', () {
    /// Runs [body] with [platform] active, resetting inside the test body — the
    /// framework asserts foundation debug vars are unset BEFORE tearDown runs.
    Future<void> withPlatform(
      TargetPlatform platform,
      Future<void> Function() body,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await body();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    for (final TargetPlatform mobile in <TargetPlatform>[
      TargetPlatform.android,
      TargetPlatform.iOS,
    ]) {
      testWidgets('${mobile.name} shows no command-palette bolt', (
        WidgetTester tester,
      ) async {
        // The bolt is meaningless on touch: the icon says nothing on its own and
        // its tooltip never appears. The old gate keyed off observed key events
        // and latched permanently, so one stray event gave a phone an icon it
        // never lost — two identical phones, two different app bars.
        await withPlatform(mobile, () async {
          await pumpShell(tester, size: const Size(400, 800));

          expect(find.byTooltip('Command palette'), findsNothing);
        });
      });
    }

    for (final TargetPlatform desktop in <TargetPlatform>[
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    ]) {
      testWidgets('${desktop.name} shows the command-palette bolt', (
        WidgetTester tester,
      ) async {
        await withPlatform(desktop, () async {
          await pumpShell(tester, size: const Size(1300, 900));

          expect(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.byTooltip('Command palette'),
            ),
            findsOneWidget,
          );
        });
      });
    }

    testWidgets('the shortcuts cheatsheet is never in the app bar', (
      WidgetTester tester,
    ) async {
      // It moved to Settings: reference material, read once, that previously held
      // a permanent top-bar slot on every screen while being hidden on touch —
      // which left phone users with the shortcuts documented nowhere.
      await withPlatform(TargetPlatform.linux, () async {
        await pumpShell(tester, size: const Size(1300, 900));

        expect(find.byTooltip('Keyboard shortcuts'), findsNothing);
      });
    });
  });
}
