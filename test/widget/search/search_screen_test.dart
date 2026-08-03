import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/filter_bar.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/domain/saved_search_filter.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/presentation/search_filter_bar.dart';
import 'package:forge/features/search/presentation/search_providers.dart';
import 'package:forge/features/search/presentation/search_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import 'search_widget_harness.dart';

/// Widget tests for global search (R-SEARCH-001, R-SEARCH-002, R-SEARCH-003,
/// R-SEARCH-006, NFR-A11Y-001) migrated to the Forge Foundry composed anatomy
/// (`UXR-SCR-004`, `UXR-STA-001`, `UXR-SAFE-003`).
void main() {
  late SearchWidgetHarness harness;

  setUp(() async {
    harness = await SearchWidgetHarness.open();
  });

  tearDown(() async {
    await harness.close();
  });

  Future<void> type(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField).first, query);
    await tester.pumpAndSettle();
  }

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(SearchScreen)));

  group('states (UXR-STA-001)', () {
    testWidgets('given_empty_query_when_opened_then_shows_state_view_prompt', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester);
      // Empty prompt is now a composed StateView, not ad-hoc centered text.
      expect(find.byType(StateView), findsOneWidget);
      expect(find.textContaining('Start typing to search'), findsOneWidget);
    });

    testWidgets('given_unmatched_query_when_typed_then_shows_no_match_state', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester);
      await type(tester, 'zzz');
      expect(find.byType(StateView), findsOneWidget);
      expect(find.textContaining('No matches'), findsOneWidget);
    });

    testWidgets('given_unconfigured_stack_when_opened_then_shows_unavailable', (
      WidgetTester tester,
    ) async {
      // Not overriding the search service leaves the stack unconfigured.
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ForgeTheme.light(),
            home: const Scaffold(body: SearchScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(StateView), findsOneWidget);
      expect(find.textContaining("isn't available"), findsOneWidget);
    });
  });

  group('composed results (UXR-SCR-004)', () {
    testWidgets('given_query_when_typed_then_groups_use_section_anatomy', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester);
      await type(tester, 'milk');
      // One Section per matching entity-type group.
      expect(find.byType(Section), findsNWidgets(2));
      expect(find.text('Buy milk'), findsOneWidget);
      expect(find.text('Milk alternatives'), findsOneWidget);
    });

    testWidgets('given_type_filter_when_notes_selected_then_scopes_results', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester);
      await type(tester, 'milk');
      await tester.tap(find.widgetWithText(FilterChip, 'Notes'));
      await tester.pumpAndSettle();
      expect(find.text('Milk alternatives'), findsOneWidget);
      expect(find.text('Buy milk'), findsNothing);
    });

    testWidgets(
      'given_result_when_rendered_then_exposes_open_accessible_name',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();
        await harness.pumpApp(tester);
        await type(tester, 'milk');
        expect(find.bySemanticsLabel('Open Buy milk'), findsOneWidget);
        handle.dispose();
      },
    );

    testWidgets('given_operator_query_when_typed_then_passed_literally', (
      WidgetTester tester,
    ) async {
      // No NLP: the query is forwarded verbatim, not parsed into operators.
      await harness.pumpApp(tester);
      await type(tester, 'milk OR bread');
      expect(harness.search.lastQuery, 'milk OR bread');
    });
  });

  group('filter dimensions (UXR-SCR-004)', () {
    testWidgets('given_filters_available_then_filter_panel_composed', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester, withFilters: true);
      // The composed filter panel exposes the dimension entry points.
      expect(find.byType(SearchFilterBar), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Tags'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Goal'), findsOneWidget);
      expect(find.widgetWithText(FilterChip, 'Date'), findsOneWidget);
    });

    testWidgets('given_tags_and_goal_when_applied_then_dimensions_forwarded', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester, withFilters: true);
      final ProviderContainer container = containerOf(tester);
      // Tag-OR within the tag dimension: two tags selected together.
      container.read(searchTagFilterProvider.notifier).set(<String>{
        't1',
        't2',
      });
      // Dimension-AND across dimensions: also constrain by goal.
      container.read(searchGoalFilterProvider.notifier).set('g1');
      await type(tester, 'milk');

      final SearchFilters? forwarded = harness.filterEngine.lastFilters;
      expect(forwarded, isNotNull);
      expect(forwarded!.tagIds, <String>{'t1', 't2'});
      expect(forwarded.goalId, 'g1');
      // The active FilterBar reflects the applied dimensions as chips.
      expect(find.byType(FilterBar), findsOneWidget);
    });

    testWidgets('given_inclusive_date_range_when_applied_then_forwarded', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester, withFilters: true);
      final ProviderContainer container = containerOf(tester);
      final SearchDateRange range = SearchDateRange(
        start: DateTime.utc(2024, 1, 1),
        end: DateTime.utc(2024, 1, 31),
      );
      container.read(searchDateFilterProvider.notifier).set(range);
      await type(tester, 'milk');

      final SearchFilters? forwarded = harness.filterEngine.lastFilters;
      expect(forwarded?.dateRange, range);
      expect(range.isValid, isTrue);
    });
  });

  group('error preservation (UXR-SAFE-003)', () {
    testWidgets('given_invalid_range_then_retains_prior_results_and_flags', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester, withFilters: true);
      final ProviderContainer container = containerOf(tester);

      // First, a valid query establishes results that must be retained.
      await type(tester, 'milk');
      expect(find.text('Buy milk'), findsOneWidget);

      // Now apply an invalid (start-after-end) range.
      container
          .read(searchDateFilterProvider.notifier)
          .set(
            SearchDateRange(
              start: DateTime.utc(2024, 2, 1),
              end: DateTime.utc(2024, 1, 1),
            ),
          );
      await tester.pumpAndSettle();

      // Prior valid results remain visible.
      expect(find.text('Buy milk'), findsOneWidget);
      // The FilterBar reports the invalid state.
      expect(find.byType(FilterBar), findsOneWidget);
      expect(
        find.textContaining('start date must be on or before'),
        findsOneWidget,
      );
    });

    testWidgets('given_deleted_reference_then_removed_with_notice', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester, withFilters: true);
      final ProviderContainer container = containerOf(tester);

      // A goal id that is not in the available options (deleted/archived).
      container.read(searchGoalFilterProvider.notifier).set('deleted-goal');
      await type(tester, 'milk');

      // The search still runs and results are shown.
      expect(find.text('Buy milk'), findsOneWidget);
      // The FilterBar surfaces the missing-reference notice.
      expect(find.byType(FilterBar), findsOneWidget);
      expect(find.textContaining('no longer available'), findsOneWidget);
      // The deleted reference was forwarded and dropped by the engine.
      expect(harness.filterEngine.lastFilters?.goalId, 'deleted-goal');
    });
  });

  group('saved filters (R-SEARCH-002)', () {
    testWidgets('given_query_when_saved_then_chip_appears_and_persists', (
      WidgetTester tester,
    ) async {
      await harness.pumpApp(tester);
      await type(tester, 'milk');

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
    });

    testWidgets('given_saved_filter_when_applied_then_query_recalled', (
      WidgetTester tester,
    ) async {
      await harness.savedFilters.save(harness.profileId, <SavedSearchFilter>[
        const SavedSearchFilter(
          id: 'f1',
          name: 'Milk run',
          query: 'milk',
          types: <String>{'note'},
        ),
      ]);
      await harness.pumpApp(tester);

      await tester.tap(find.widgetWithText(InputChip, 'Milk run'));
      await tester.pumpAndSettle();

      expect(find.text('Milk alternatives'), findsOneWidget);
      expect(find.text('Buy milk'), findsNothing);
    });
  });
}
