import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/desktop_providers.dart';
import 'package:forge/app/desktop/desktop_settings_store.dart';
import 'package:forge/app/desktop/desktop_widget_controller.dart';
import 'package:forge/app/desktop/desktop_widget_preferences.dart';
import 'package:forge/app/desktop/desktop_window_manager.dart';
import 'package:forge/app/desktop/presentation/desktop_widget_view.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget tests for the compact desktop sticky widget. It renders with the
/// default (unwired) providers, so the Today/Notes tabs show calm empty states,
/// both quick-entry fields are present and keyboard-focusable, and the
/// always-on Roadmap Progress / Focus Timer tabs show honest unavailable states
/// (R-WIDGET-005, R-WIDGET-002).
void main() {
  Future<DesktopWidgetController> pump(WidgetTester tester) async {
    final NoopDesktopWindowManager window = NoopDesktopWindowManager();
    late DesktopWidgetController controller;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          desktopWindowManagerProvider.overrideWithValue(window),
          desktopSettingsStoreProvider.overrideWithValue(
            InMemoryDesktopSettingsStore(),
          ),
          desktopWidgetInitialPreferencesProvider.overrideWithValue(
            const DesktopWidgetPreferences(enabled: true),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (BuildContext context, WidgetRef ref, _) {
              controller = ref.read(desktopWidgetControllerProvider.notifier);
              return const Scaffold(body: DesktopWidgetView());
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  testWidgets('given_both_tabs_when_shown_then_all_four_tabs_present', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Notes'), findsOneWidget);
    // Roadmap Progress and Focus Timer are always offered (R-WIDGET-005).
    expect(find.text('Roadmap'), findsOneWidget);
    expect(find.text('Focus'), findsOneWidget);
    // Default (unwired) providers show the calm Today empty hint + add field.
    expect(find.text('Add a task\u2026'), findsOneWidget);
  });

  testWidgets('given_roadmap_tab_when_unwired_then_shows_unavailable', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Roadmap'));
    await tester.pumpAndSettle();
    // Reads run through the goals providers; unwired means an honest
    // unavailable state, never an attempt to open the encrypted DB.
    expect(
      find.text('Roadmap progress is unavailable right now.'),
      findsOneWidget,
    );
  });

  testWidgets('given_focus_tab_when_unwired_then_shows_unavailable', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Focus'));
    await tester.pumpAndSettle();
    expect(find.text('Focus is unavailable right now.'), findsOneWidget);
  });

  testWidgets('given_notes_tab_selected_then_shows_jot_field', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();
    expect(find.text('Jot a note\u2026'), findsOneWidget);
  });

  testWidgets('given_notes_only_pref_then_today_hidden_roadmap_focus_remain', (
    WidgetTester tester,
  ) async {
    final DesktopWidgetController controller = await pump(tester);
    await controller.updatePreferences(
      const DesktopWidgetPreferences(enabled: true, tabs: WidgetTabs.notes),
    );
    await tester.pumpAndSettle();
    // Today is gated off, but the companion still offers its Roadmap/Focus
    // tabs and the active Notes surface (R-WIDGET-005).
    expect(find.text('Jot a note\u2026'), findsOneWidget);
    expect(find.text('Today'), findsNothing);
    expect(find.text('Roadmap'), findsOneWidget);
    expect(find.text('Focus'), findsOneWidget);
  });

  testWidgets('given_header_when_shown_then_has_controls', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    expect(find.byTooltip('Open full app'), findsOneWidget);
    expect(find.byTooltip('Hide widget'), findsOneWidget);
  });
}
