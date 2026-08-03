import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/redesign/presentation/quick_capture_bottom_sheet.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget tests for the Quick Capture cancel/dirty handling in a real host
/// (the compact bottom sheet). A clean capture closes immediately; a dirty
/// draft prompts Keep editing / Discard and is never silently discarded
/// (`UXR-CAP-006`).
///
/// **Validates: Requirements UXR-CAP-006**
Future<void> _openSheet(WidgetTester tester) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: ElevatedButton(
                onPressed: () => showQuickCaptureBottomSheet(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  expect(find.byType(TextField), findsOneWidget);
}

void main() {
  testWidgets('a clean capture closes immediately on Cancel (UXR-CAP-006)', (
    WidgetTester tester,
  ) async {
    await _openSheet(tester);

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    // The sheet closed and no discard confirmation was ever shown.
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Keep editing'), findsNothing);
    expect(find.text('Discard'), findsNothing);
  });

  testWidgets('a dirty capture prompts Keep editing / Discard (UXR-CAP-006)', (
    WidgetTester tester,
  ) async {
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), 'Unsaved draft');
    await tester.pump();

    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    // The confirmation is shown; the sheet has not been discarded.
    expect(find.text('Keep editing'), findsOneWidget);
    expect(find.text('Discard'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('Keep editing retains the dirty draft (UXR-CAP-006)', (
    WidgetTester tester,
  ) async {
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), 'Unsaved draft');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();

    // The sheet stayed open and the input was retained.
    expect(find.byType(TextField), findsOneWidget);
    final TextField field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, 'Unsaved draft');
  });

  testWidgets('Discard closes the sheet, dropping the draft (UXR-CAP-006)', (
    WidgetTester tester,
  ) async {
    await _openSheet(tester);

    await tester.enterText(find.byType(TextField), 'Unsaved draft');
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();

    // The sheet closed after an explicit discard.
    expect(find.byType(TextField), findsNothing);
  });
}
