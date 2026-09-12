/// The keyboard shortcuts reference in Settings (`UXR-A11Y-002`, `UXR-CAP-011`).
///
/// The cheatsheet used to be an app-bar icon gated on a keyboard being detected.
/// That had two consequences worth pinning against: it consumed a top-bar slot on
/// every screen to show something that never changes, and on a touch-only device
/// it was hidden — so the shortcuts were documented nowhere at all, even though
/// the keys stay bound and a keyboard can be attached at any time.
///
/// So the tile is asserted to exist on a touch platform too. That is the case the
/// old design got wrong.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/settings/presentation/keyboard_shortcuts_setting_tile.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

void main() {
  Future<void> pumpTile(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: KeyboardShortcutsSettingTile()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('renders on a touch-only platform', (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pumpTile(tester);

      expect(
        find.byKey(const Key('settings-keyboard-shortcuts')),
        findsOneWidget,
        reason:
            'a phone user must be able to find the shortcuts; hiding the '
            'documentation never unbinds the keys',
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('opening it lists the shortcuts', (WidgetTester tester) async {
    await pumpTile(tester);

    await tester.tap(find.byKey(const Key('settings-keyboard-shortcuts')));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    // The Quick capture line reflects the resolved binding rather than a static
    // default, so the sheet never tells the user to press a key that does nothing.
    expect(find.textContaining('Quick capture'), findsWidgets);
  });

  testWidgets('the dialog closes again', (WidgetTester tester) async {
    await pumpTile(tester);
    await tester.tap(find.byKey(const Key('settings-keyboard-shortcuts')));
    await tester.pumpAndSettle();

    final AppLocalizations l10n = AppLocalizations.of(
      tester.element(find.byType(AlertDialog)),
    );
    await tester.tap(find.text(l10n.actionClose));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsNothing);
  });
}
