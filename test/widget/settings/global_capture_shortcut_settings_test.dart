import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/global_capture_shortcut_settings.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget coverage for the Settings surface that views and reassigns the
/// global Quick Capture shortcut (`UXR-CAP-011`).
///
/// **Validates: Requirements UXR-CAP-011**
void main() {
  Future<AppLocalizations> pumpTile(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          home: const Scaffold(body: GlobalCaptureShortcutSettingTile()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.of(
      tester.element(find.byType(GlobalCaptureShortcutSettingTile)),
    );
  }

  testWidgets('shows the resolved chord label and a Reassign action', (
    WidgetTester tester,
  ) async {
    final AppLocalizations l10n = await pumpTile(tester);
    expect(find.text(l10n.captureShortcutSettingsTitle), findsOneWidget);
    expect(find.text(l10n.captureShortcutReassign), findsOneWidget);
    // The default chord label (Ctrl+N or Cmd+N) is shown in the subtitle.
    expect(find.textContaining('+N'), findsOneWidget);
  });

  testWidgets('reassign captures a chord and binds it', (
    WidgetTester tester,
  ) async {
    final AppLocalizations l10n = await pumpTile(tester);
    await tester.tap(find.text(l10n.captureShortcutReassign));
    await tester.pumpAndSettle();

    // Capture Alt+J inside the reassign dialog.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyJ);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyJ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();

    // The captured chord is previewed, then saved via the confirm button.
    expect(find.text('Alt+J'), findsOneWidget);
    await tester.tap(
      find.widgetWithText(FilledButton, l10n.captureShortcutReassign),
    );
    await tester.pumpAndSettle();

    // The subtitle now reflects the new binding.
    expect(find.textContaining('Alt+J'), findsOneWidget);
  });

  testWidgets('reassigning onto a duplicate chord is rejected with a named '
      'message', (WidgetTester tester) async {
    final AppLocalizations l10n = await pumpTile(tester);
    await tester.tap(find.text(l10n.captureShortcutReassign));
    await tester.pumpAndSettle();

    // Ctrl+K is the built-in Search binding — a duplicate.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyK);
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    await tester.tap(
      find.widgetWithText(FilledButton, l10n.captureShortcutReassign),
    );
    await tester.pumpAndSettle();

    // A SnackBar names the conflicting command; the binding is unchanged.
    expect(find.textContaining('Search'), findsWidgets);
    expect(find.textContaining('+N'), findsOneWidget);
  });
}
