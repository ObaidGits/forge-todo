import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/app_router.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Regression for Android warm OAuth callback routing.
///
/// Validates R-SYNC-001, R-SEC-005; tasks 2.3, 9.4, 9.9.
void main() {
  testWidgets('OAuth callback returns to Account & Sync, not invalid link', (
    WidgetTester tester,
  ) async {
    final GoRouter router = createForgeRouter(showMenuBar: false);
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

    router.go('forge://auth/callback?error=synthetic');
    await tester.pumpAndSettle();

    expect(
      router.routerDelegate.currentConfiguration.uri.path,
      '/account-sync',
    );
    expect(find.text('This link cannot be opened'), findsNothing);
    expect(find.text('Account & Sync'), findsWidgets);
  });
}
