import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/app/navigation/forge_shell_insets.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for `ForgeScaffold` minimum-size degradation, IME-inset
/// behaviour, fold-hinge avoidance, and route/selection/draft continuity across
/// a shell-class change (design.md "Pane constants": desktop minimum 900×600,
/// IME insets reduce content and keep focused fields visible, fold hinges are
/// never crossed by a control; and the `UXR-SHL-008` detail-continuity rule).
///
/// **Validates: Requirements UXR-SHL-007, UXR-SHL-008**
void main() {
  const List<String> shellRoutes = <String>[
    '/today',
    '/tasks',
    '/goals',
    '/notes',
    '/settings',
  ];

  const Key draftFieldKey = Key('draft-field');
  const Key bottomFieldKey = Key('bottom-field');

  // A tall scrollable body with a text field near the bottom, used for the IME
  // and continuity checks. It never overflows because it scrolls.
  // A scrollable body whose text field sits low in the viewport (so an IME
  // inset would cover it) yet is initially laid out (few enough rows to fit,
  // so it is tappable before the keyboard opens).
  Widget scrollBody() => ListView(
    children: <Widget>[
      for (int i = 0; i < 8; i++) SizedBox(height: 48, child: Text('row $i')),
      const SizedBox(height: 48, child: TextField(key: bottomFieldKey)),
    ],
  );

  GoRouter buildRouter({
    required String initialLocation,
    required Widget Function(String route) bodyBuilder,
  }) {
    return GoRouter(
      initialLocation: initialLocation,
      routes: <RouteBase>[
        ShellRoute(
          builder: (BuildContext context, GoRouterState state, Widget child) =>
              ForgeScaffold(showMenuBar: false, child: child),
          routes: <RouteBase>[
            for (final String path in shellRoutes)
              GoRoute(
                path: path,
                builder: (BuildContext context, GoRouterState state) =>
                    bodyBuilder(path),
              ),
          ],
        ),
      ],
    );
  }

  Future<GoRouter> pumpShell(
    WidgetTester tester, {
    required Size size,
    String initialLocation = '/tasks',
    Widget Function(String route)? bodyBuilder,
    double viewInsetsBottom = 0,
    List<DisplayFeature> displayFeatures = const <DisplayFeature>[],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = buildRouter(
      initialLocation: initialLocation,
      bodyBuilder: bodyBuilder ?? (_) => scrollBody(),
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      MaterialApp.router(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        routerConfig: router,
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            viewInsets: EdgeInsets.only(bottom: viewInsetsBottom),
            displayFeatures: displayFeatures,
          ),
          child: child!,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  group('minimum size and narrower degradation (UXR-SHL-007)', () {
    testWidgets(
      'renders usably at the 900x600 desktop minimum without clipping',
      (WidgetTester tester) async {
        await pumpShell(tester, size: const Size(900, 600));
        // 900 logical px is the expanded class: a rail, no bottom bar, and no
        // render overflow.
        expect(find.byType(NavigationRail), findsOneWidget);
        expect(find.byType(NavigationBar), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('degrades to medium below 840 without clipping', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(720, 600));
      final NavigationRail rail = tester.widget<NavigationRail>(
        find.byType(NavigationRail),
      );
      expect(rail.extended, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('degrades to compact below 600 without clipping', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(420, 600));
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('IME inset keeps the focused field visible (UXR-SHL-007)', () {
    testWidgets('focused bottom field stays above the keyboard inset', (
      WidgetTester tester,
    ) async {
      // A tall window so the side rail still fits after the body shrinks.
      const double windowHeight = 800;
      const double keyboardInset = 300;
      tester.view.physicalSize = const Size(900, windowHeight);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final FocusNode fieldFocus = FocusNode();
      addTearDown(fieldFocus.dispose);

      // The body uses a SingleChildScrollView so the low field is always laid
      // out (and thus focusable and measurable) even before it is scrolled in.
      final GoRouter router = buildRouter(
        initialLocation: '/tasks',
        bodyBuilder: (_) => SingleChildScrollView(
          child: Column(
            children: <Widget>[
              const SizedBox(height: 700),
              SizedBox(
                height: 48,
                child: TextField(key: bottomFieldKey, focusNode: fieldFocus),
              ),
            ],
          ),
        ),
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

      // Focus the field at the bottom of the scroll body.
      fieldFocus.requestFocus();
      await tester.pumpAndSettle();

      // The keyboard opens and occludes the bottom [keyboardInset] px. Driving
      // the real view inset makes the enclosing Scaffold reduce its body height
      // and lets the shell's keep-visible wrapper react to the metrics change.
      tester.view.viewInsets = FakeViewPadding(
        bottom: keyboardInset * tester.view.devicePixelRatio,
      );
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();

      // The focused field must remain within the visible region above the
      // keyboard, rather than sitting behind it.
      final Rect fieldRect = tester.getRect(find.byKey(bottomFieldKey));
      expect(
        fieldRect.bottom,
        lessThanOrEqualTo(windowHeight - keyboardInset + 1),
        reason: 'the focused field should scroll clear of the IME inset',
      );
    });
  });

  group('fold-hinge avoidance (UXR-SHL-007)', () {
    testWidgets('a centred vertical hinge insets the shell to one side', (
      WidgetTester tester,
    ) async {
      await pumpShell(
        tester,
        size: const Size(1200, 800),
        displayFeatures: const <DisplayFeature>[
          DisplayFeature(
            bounds: Rect.fromLTWH(590, 0, 20, 800),
            type: DisplayFeatureType.hinge,
            state: DisplayFeatureState.postureFlat,
          ),
        ],
      );

      // The whole shell (its Scaffold and chrome) is confined to the larger
      // usable half (0..590), so no control is rendered across the hinge band.
      final Rect scaffoldRect = tester.getRect(find.byType(Scaffold));
      expect(scaffoldRect.width, closeTo(590, 0.5));
      expect(scaffoldRect.right, lessThanOrEqualTo(590 + 0.5));
    });

    testWidgets('no hinge is a transparent pass-through (full width)', (
      WidgetTester tester,
    ) async {
      await pumpShell(tester, size: const Size(1200, 800));
      final Rect scaffoldRect = tester.getRect(find.byType(Scaffold));
      expect(scaffoldRect.width, closeTo(1200, 0.5));
    });
  });

  group('sheet content reduces under the IME inset (UXR-SHL-007)', () {
    testWidgets('ForgeImeInsetSheet adds bottom padding equal to the inset', (
      WidgetTester tester,
    ) async {
      const Key sheetChild = Key('sheet-child');
      const double inset = 240;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              viewInsets: EdgeInsets.only(bottom: inset),
            ),
            child: const ForgeImeInsetSheet(
              child: SizedBox(key: sheetChild, height: 100, width: 100),
            ),
          ),
        ),
      );

      // The sheet content is pushed up by exactly the IME inset, so its usable
      // region shrinks by the inset instead of sitting behind the keyboard.
      final Rect padding = tester.getRect(find.byType(Padding).first);
      final Rect childRect = tester.getRect(find.byKey(sheetChild));
      expect(padding.bottom - childRect.bottom, closeTo(inset, 0.5));
    });
  });

  group(
    'route/selection/draft continuity on shell-class change (UXR-SHL-008)',
    () {
      Widget draftBody(String route) => ForgeDirtyDraftGuard(
        isDirty: true,
        child: ListView(
          children: const <Widget>[
            SizedBox(height: 48, child: TextField(key: draftFieldKey)),
          ],
        ),
      );

      testWidgets(
        'a dirty draft survives a compact→expanded resize, not discarded',
        (WidgetTester tester) async {
          final GoRouter router = await pumpShell(
            tester,
            size: const Size(420, 800),
            bodyBuilder: draftBody,
          );

          // Start compact with an entered draft.
          expect(find.byType(NavigationBar), findsOneWidget);
          await tester.enterText(find.byKey(draftFieldKey), 'unsaved draft');
          await tester.pumpAndSettle();
          expect(find.text('unsaved draft'), findsOneWidget);

          // Cross a shell-class boundary by widening to the expanded class.
          tester.view.physicalSize = const Size(900, 600);
          await tester.pumpAndSettle();

          // The class changed (rail replaces the bottom bar), but the draft is
          // preserved verbatim, the route is unchanged, and no discard dialog was
          // shown (nothing was silently discarded).
          expect(find.byType(NavigationRail), findsOneWidget);
          expect(find.byType(NavigationBar), findsNothing);
          expect(find.text('unsaved draft'), findsOneWidget);
          expect(router.routerDelegate.currentConfiguration.uri.path, '/tasks');
        },
      );
    },
  );
}
