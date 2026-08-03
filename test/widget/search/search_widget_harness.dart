import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/search/application/saved_filters_store.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/application/search_filter_options.dart';
import 'package:forge/features/search/application/search_service.dart';
import 'package:forge/features/search/domain/search_document.dart';
import 'package:forge/features/search/infrastructure/settings_saved_filters_store.dart';
import 'package:forge/features/search/presentation/search_providers.dart';
import 'package:forge/features/search/presentation/search_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

import '../../database/schema/schema_test_database.dart';

const List<SearchHit> _catalog = <SearchHit>[
  SearchHit(
    entityType: 'task',
    entityId: '018f0000-0000-7000-8000-000000000001',
    title: 'Buy milk',
    titleHighlighted: 'Buy \u0002milk\u0003',
    bodySnippet: 'from the store',
    score: 1,
  ),
  SearchHit(
    entityType: 'note',
    entityId: '018f0000-0000-7000-8000-000000000002',
    title: 'Milk alternatives',
    titleHighlighted: '\u0002Milk\u0003 alternatives',
    bodySnippet: 'oat, soy',
    score: 2,
  ),
];

SearchResults _group(List<SearchHit> hits) {
  if (hits.isEmpty) {
    return SearchResults.empty;
  }
  final Map<String, List<SearchHit>> byType = <String, List<SearchHit>>{};
  final List<String> order = <String>[];
  for (final SearchHit hit in hits) {
    byType
        .putIfAbsent(hit.entityType, () {
          order.add(hit.entityType);
          return <SearchHit>[];
        })
        .add(hit);
  }
  return SearchResults(
    groups: order
        .map((String t) => SearchResultGroup(entityType: t, hits: byType[t]!))
        .toList(),
    totalHits: hits.length,
  );
}

List<SearchHit> _match(String query, Set<String>? types) {
  final String q = query.trim().toLowerCase();
  if (q.isEmpty) {
    return const <SearchHit>[];
  }
  return _catalog
      .where(
        (SearchHit h) =>
            h.title.toLowerCase().contains(q) &&
            (types == null || types.contains(h.entityType)),
      )
      .toList();
}

/// A canned [SearchService] used to exercise the search UI's grouping,
/// filtering, and highlighting without depending on the FTS index internals
/// (those are covered by the search infrastructure tests). Returns hits whose
/// title contains the query, scoped by the requested types. Records the raw
/// query it received so tests can assert the query is matched literally with no
/// natural-language parsing (`UXR-SCR-004` "no NLP").
final class FakeSearchService implements SearchService {
  String? lastQuery;

  @override
  Future<SearchResults> search(
    ProfileId profileId,
    String query, {
    Set<String>? types,
    bool prefix = true,
    int limit = 50,
  }) async {
    lastQuery = query;
    return _group(_match(query, types));
  }
}

/// A canned [SearchFilterEngine] that records the composed [SearchFilters] it
/// receives and reports the two non-fatal conditions honestly: an invalid
/// (start-after-end) date range and any goal/course/tag reference that is no
/// longer available (`UXR-SCR-004`, `UXR-SAFE-003`). The actual filtering
/// semantics (tag-OR / dimension-AND, inclusive dates) are covered by the
/// engine's own unit/property tests; here it verifies the presentation wires
/// the dimensions through and surfaces the reported conditions.
final class FakeSearchFilterEngine implements SearchFilterEngine {
  FakeSearchFilterEngine({
    this.availableTags = const <String>{'t1', 't2'},
    this.availableGoals = const <String>{'g1'},
    this.availableCourses = const <String>{'c1'},
  });

  final Set<String> availableTags;
  final Set<String> availableGoals;
  final Set<String> availableCourses;

  SearchFilters? lastFilters;
  String? lastQuery;

  @override
  Future<FilteredSearchResults> searchFiltered(
    ProfileId profileId,
    String query, {
    Set<String>? types,
    SearchFilters filters = SearchFilters.none,
    bool prefix = true,
    int limit = 50,
  }) async {
    lastFilters = filters;
    lastQuery = query;

    if (filters.dateRange != null && !filters.dateRange!.isValid) {
      return FilteredSearchResults.invalidRange;
    }

    final Set<String> droppedTags = filters.tagIds
        .where((String id) => !availableTags.contains(id))
        .toSet();
    final bool droppedGoal =
        filters.goalId != null && !availableGoals.contains(filters.goalId);
    final bool droppedCourse =
        filters.courseId != null &&
        !availableCourses.contains(filters.courseId);

    return FilteredSearchResults(
      results: _group(_match(query, types)),
      droppedGoal: droppedGoal,
      droppedCourse: droppedCourse,
      droppedTagIds: droppedTags,
    );
  }
}

/// A canned [SearchFilterOptionsSource] returning only currently-available
/// items so the pickers never offer a dimension the engine would drop.
final class FakeFilterOptionsSource implements SearchFilterOptionsSource {
  const FakeFilterOptionsSource();

  @override
  Future<List<SearchFilterOption>> tags(ProfileId profileId) async =>
      const <SearchFilterOption>[
        SearchFilterOption(id: 't1', label: 'Home'),
        SearchFilterOption(id: 't2', label: 'Work'),
      ];

  @override
  Future<List<SearchFilterOption>> goals(ProfileId profileId) async =>
      const <SearchFilterOption>[
        SearchFilterOption(id: 'g1', label: 'Ship v1'),
      ];

  @override
  Future<List<SearchFilterOption>> courses(ProfileId profileId) async =>
      const <SearchFilterOption>[
        SearchFilterOption(id: 'c1', label: 'Dart basics'),
      ];
}

/// Composes the search presentation stack: a canned search service plus a real
/// settings-backed saved-filters store over an in-memory database. When
/// [withFilters] is set on [pumpApp] the fake filter engine and options source
/// are wired so the R-SEARCH-006 filter dimensions are available.
final class SearchWidgetHarness {
  SearchWidgetHarness._({
    required this.db,
    required this.profileId,
    required this.savedFilters,
  });

  static Future<SearchWidgetHarness> open() async {
    final ForgeSchemaDatabase db = openSchemaDatabase();
    final String id = await insertProfile(db);
    return SearchWidgetHarness._(
      db: db,
      profileId: ProfileId(id),
      savedFilters: SettingsSavedFiltersStore(db, const _FixedClock()),
    );
  }

  final ForgeSchemaDatabase db;
  final ProfileId profileId;
  final SavedFiltersStore savedFilters;
  final FakeSearchService search = FakeSearchService();
  final FakeSearchFilterEngine filterEngine = FakeSearchFilterEngine();

  Future<void> close() => db.close();

  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = const Size(1100, 1800),
    bool withFilters = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // A minimal router hosting the Search screen. Decoupled from the full app
    // router so the search presentation can be verified independently of other
    // in-progress feature routes; onward navigation targets resolve to a stub.
    final GoRouter router = GoRouter(
      initialLocation: '/search',
      routes: <RouteBase>[
        GoRoute(
          path: '/search',
          builder: (BuildContext context, GoRouterState state) =>
              const Scaffold(body: SearchScreen()),
        ),
        GoRoute(
          path: '/:rest(.*)',
          builder: (BuildContext context, GoRouterState state) =>
              const Scaffold(body: SizedBox.shrink()),
        ),
      ],
    );
    addTearDown(router.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          searchProfileProvider.overrideWithValue(profileId),
          searchServiceProvider.overrideWithValue(search),
          savedFiltersStoreProvider.overrideWithValue(savedFilters),
          if (withFilters)
            searchFilterEngineProvider.overrideWithValue(filterEngine),
          if (withFilters)
            searchFilterOptionsProvider.overrideWithValue(
              const FakeFilterOptionsSource(),
            ),
        ],
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }
}

final class _FixedClock implements Clock {
  const _FixedClock();
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 15, 9);
  @override
  String timezoneId() => 'UTC';
}
