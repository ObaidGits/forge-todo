/// Regression: a home-screen widget tap must open its surface, never the
/// invalid-link page (R-WIDGET-003).
///
/// The user reported tapping a Focus widget and landing on "This link cannot be
/// opened". Cause: nothing in the app consumed `forge://widget/…`, so go_router
/// could not match it and `onException` sent every widget tap to the error page.
/// Mirrors `oauth_callback_router_integration_test.dart`, which pins the same
/// class of bug for the OAuth callback.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/app_router.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/widgets/application/widget_link_dispatcher.dart';
import 'package:forge/features/widgets/domain/widget_deep_link.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

void main() {
  Future<GoRouter> pumpRouter(WidgetTester tester, {List<Uri>? seen}) async {
    final GoRouter router = createForgeRouter(
      showMenuBar: false,
      onWidgetLink: (Uri uri) {
        seen?.add(uri);
        return const WidgetLinkDispatcher().resolve(uri).route;
      },
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  String pathOf(GoRouter router) =>
      router.routerDelegate.currentConfiguration.uri.path;

  testWidgets('every surface tap opens that surface, not the error page', (
    WidgetTester tester,
  ) async {
    const Map<WidgetSurface, String> expected = <WidgetSurface, String>{
      WidgetSurface.todayTasks: '/tasks/today',
      WidgetSurface.habitChecklist: '/habits',
      WidgetSurface.quickNote: '/notes',
      WidgetSurface.studyFocusCountdown: '/focus',
      WidgetSurface.roadmapProgress: '/goals',
    };
    // Asserts the whole enum so a new surface cannot ship unopenable.
    expect(expected.length, WidgetSurface.values.length);

    final List<Uri> seen = <Uri>[];
    final GoRouter router = await pumpRouter(tester, seen: seen);

    for (final MapEntry<WidgetSurface, String> entry in expected.entries) {
      router.go(WidgetDeepLink.buildOpenUri(entry.key).toString());
      await tester.pumpAndSettle();

      expect(
        pathOf(router),
        entry.value,
        reason: '${entry.key.wireName} did not open its surface',
      );
      expect(find.text('This link cannot be opened'), findsNothing);
    }
    expect(seen.length, expected.length);
  });

  testWidgets('a malformed widget link opens Today, not an error', (
    WidgetTester tester,
  ) async {
    // A bad link is not something the user did wrong, so it must not accuse them.
    final GoRouter router = await pumpRouter(tester);

    router.go('forge://widget/open?surface=not_a_real_surface');
    await tester.pumpAndSettle();

    expect(pathOf(router), '/today');
    expect(find.text('This link cannot be opened'), findsNothing);
  });

  testWidgets('a genuinely bad link still reports itself', (
    WidgetTester tester,
  ) async {
    // The invalid-link surface must not become collateral damage of the fix.
    final GoRouter router = await pumpRouter(tester);

    router.go('/definitely-not-a-route');
    await tester.pumpAndSettle();

    expect(pathOf(router), forgeInvalidLinkRoute);
  });

  testWidgets('an OAuth callback is still handled by its own branch', (
    WidgetTester tester,
  ) async {
    final GoRouter router = await pumpRouter(tester);

    router.go('forge://auth/callback?error=synthetic');
    await tester.pumpAndSettle();

    expect(pathOf(router), '/account-sync');
  });
}
