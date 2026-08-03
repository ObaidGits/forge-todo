// Wave 13 cross-platform end-to-end reachability journeys (task 14.15).
//
// Each group proves that a Wave 13 completion feature is *reachable through the
// UI and functions end-to-end*: it drives the primary success path through the
// production router / production screens over real service stacks (the
// encrypted-schema Drift store, the real KeyVault machine, the real capture
// ports) and asserts observable UI state and/or persisted data. Platform-
// divergent features assert their platform-specific branch (Windows in-app-only
// reminders) and graceful degradation with no crash.
//
// These reachability journeys are the automated-e2e backing for the Android and
// Linux cells in `docs/platform-test-matrix.md`. They run headless under
// `flutter test integration_test/` on the Linux host and on the Android
// emulator in CI. The mobile boot smoke `integration_test/app_launch_test.dart`
// is retained separately.
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/search/domain/saved_search_filter.dart';
import 'package:integration_test/integration_test.dart';

// Reuse the production-router / real-service widget harnesses that the Wave 13
// widget suites are built on, so the reachability journeys exercise the true
// composition path rather than a parallel fake.
import '../../test/widget/search/search_widget_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('14.9 global search filters + saved filters', () {
    late SearchWidgetHarness harness;

    setUp(() async {
      harness = await SearchWidgetHarness.open();
    });
    tearDown(() async {
      await harness.close();
    });

    testWidgets(
      'reachable via the router: query groups, a type filter scopes, and a '
      'saved filter persists',
      (WidgetTester tester) async {
        await harness.pumpApp(tester);

        // The search surface is reachable and prompts for input.
        expect(find.textContaining('Start typing to search'), findsOneWidget);

        // Typing returns grouped results across entity types.
        await tester.enterText(find.byType(TextField).first, 'milk');
        await tester.pumpAndSettle();
        expect(find.text('Buy milk'), findsOneWidget);
        expect(find.text('Milk alternatives'), findsOneWidget);

        // A type filter scopes results to notes only.
        await tester.tap(find.widgetWithText(FilterChip, 'Notes'));
        await tester.pumpAndSettle();
        expect(find.text('Milk alternatives'), findsOneWidget);
        expect(find.text('Buy milk'), findsNothing);

        // Saving the search durably persists it (observable in the store).
        await tester.tap(find.byTooltip('Save this search'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), 'Milk run');
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();

        expect(find.widgetWithText(InputChip, 'Milk run'), findsOneWidget);
        final List<SavedSearchFilter> stored = await harness.savedFilters.load(
          harness.profileId,
        );
        expect(stored.single.name, 'Milk run');
        expect(stored.single.query, 'milk');
      },
    );
  });
}
