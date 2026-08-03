import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/application/search_service.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/domain/search_document.dart';
import 'package:forge/features/search/domain/search_query.dart';
import 'package:forge/features/search/infrastructure/search_fts.dart';

/// Drift-backed [SearchService] and [SearchFilterEngine] over the unified
/// search index (R-SEARCH-002, R-SEARCH-003, R-SEARCH-006).
///
/// Queries run against the active local generation, so results are available
/// offline. Free text is sanitized into a safe FTS5 MATCH expression that
/// cannot be broken by malicious query syntax; profile/type filters and the
/// tombstone flag are applied on `search_documents`. The R-SEARCH-006 filter
/// dimensions (tag/goal/course/date) are pushed down as SQL predicates joined
/// to `search_documents` and the owning fact tables — never unbounded in-memory
/// post-filtering — so the ≤150 ms p95 budget still holds. Results carry safe
/// highlight markers and are grouped by entity type, best match first.
final class SearchReadRepository implements SearchService, SearchFilterEngine {
  SearchReadRepository(this._db);

  final ForgeSchemaDatabase _db;

  /// Normalizes a `search_documents.entity_type` to the vocabulary used by the
  /// polymorphic `entity_links` table: a Learning Resource is `learning_resource`
  /// in the search index but `course` in `entity_links`/ownership (R-LEARN-001).
  static const String _normalizedLinkType =
      "CASE d.entity_type WHEN 'learning_resource' THEN 'course' "
      'ELSE d.entity_type END';

  @override
  Future<SearchResults> search(
    ProfileId profileId,
    String query, {
    Set<String>? types,
    bool prefix = true,
    int limit = 50,
  }) => _run(profileId, query, types: types, prefix: prefix, limit: limit);

  @override
  Future<FilteredSearchResults> searchFiltered(
    ProfileId profileId,
    String query, {
    Set<String>? types,
    SearchFilters filters = SearchFilters.none,
    bool prefix = true,
    int limit = 50,
  }) async {
    // An invalid (start-after-end) date range is rejected: the caller retains
    // its previous results rather than seeing a degenerate query
    // (R-SEARCH-006).
    final SearchDateRange? range = filters.dateRange;
    if (range != null && !range.isValid) {
      return FilteredSearchResults.invalidRange;
    }

    // Drop any referenced goal/course/tag that no longer exists (deleted or
    // archived) at query time, indicating it rather than failing the search
    // (R-SEARCH-006). Availability is checked before the predicate is built so
    // a dangling reference can never constrain — or break — the query.
    final bool droppedGoal =
        filters.goalId != null &&
        !await _goalAvailable(profileId, filters.goalId!);
    final bool droppedCourse =
        filters.courseId != null &&
        !await _courseAvailable(profileId, filters.courseId!);
    final Set<String> availableTags = <String>{};
    final Set<String> droppedTagIds = <String>{};
    for (final String tagId in filters.tagIds) {
      if (await _tagAvailable(profileId, tagId)) {
        availableTags.add(tagId);
      } else {
        droppedTagIds.add(tagId);
      }
    }

    final String? goalId = droppedGoal ? null : filters.goalId;
    final String? courseId = droppedCourse ? null : filters.courseId;

    final List<String> extraClauses = <String>[];
    final List<Variable<Object>> extraVars = <Variable<Object>>[];

    if (availableTags.isNotEmpty) {
      final String placeholders = List<String>.filled(
        availableTags.length,
        '?',
      ).join(', ');
      extraClauses.add(
        'EXISTS (SELECT 1 FROM entity_tags et '
        'WHERE et.profile_id = d.profile_id '
        'AND et.entity_type = d.entity_type '
        'AND et.entity_id = d.entity_id '
        'AND et.tag_id IN ($placeholders))',
      );
      for (final String tagId in availableTags) {
        extraVars.add(Variable<String>(tagId));
      }
    }

    if (goalId != null) {
      extraClauses.add(_linkClause('goal'));
      extraVars
        ..add(Variable<String>(goalId))
        ..add(Variable<String>(goalId))
        ..add(Variable<String>(goalId));
    }

    if (courseId != null) {
      extraClauses.add(_linkClause('course'));
      extraVars
        ..add(Variable<String>(courseId))
        ..add(Variable<String>(courseId))
        ..add(Variable<String>(courseId));
    }

    if (range != null) {
      extraClauses.add('($_relevantDateExpr) BETWEEN ? AND ?');
      extraVars
        ..add(Variable<int>(range.startMicrosInclusive))
        ..add(Variable<int>(range.endMicrosInclusive));
    }

    final SearchResults results = await _run(
      profileId,
      query,
      types: types,
      prefix: prefix,
      limit: limit,
      extraClauses: extraClauses,
      extraVars: extraVars,
    );

    return FilteredSearchResults(
      results: results,
      droppedGoal: droppedGoal,
      droppedCourse: droppedCourse,
      droppedTagIds: droppedTagIds,
    );
  }

  /// The membership predicate for a goal/course dimension ([linkType] is
  /// `'goal'` or `'course'`): a hit matches when it *is* the referenced entity
  /// or is linked to it in either direction through `entity_links`
  /// (R-SEARCH-006 "an entity_links/ownership join constrains hits to the
  /// selected goal / learning resource"). Consumes three bound parameters (the
  /// referenced id, thrice).
  static String _linkClause(String linkType) {
    final String selfType = linkType == 'course' ? 'learning_resource' : 'goal';
    return '('
        "(d.entity_type = '$selfType' AND d.entity_id = ?) "
        'OR EXISTS (SELECT 1 FROM entity_links el '
        'WHERE el.profile_id = d.profile_id AND ('
        '(el.from_type = ($_normalizedLinkType) AND el.from_id = d.entity_id '
        "AND el.to_type = '$linkType' AND el.to_id = ?) "
        'OR '
        '(el.to_type = ($_normalizedLinkType) AND el.to_id = d.entity_id '
        "AND el.from_type = '$linkType' AND el.from_id = ?)"
        ')))';
  }

  /// A hit's *relevant date* in UTC microseconds: its due date when it has one,
  /// else its creation date (R-SEARCH-006). Resolved per entity type through a
  /// correlated subquery against the owning fact table so the predicate is
  /// evaluated in SQL against the already FTS-narrowed candidate rows, not in
  /// memory. Date-only due dates are widened to their UTC midnight instant.
  static const String _relevantDateExpr =
      'CASE d.entity_type '
      "WHEN 'task' THEN (SELECT COALESCE(t.due_at_utc, "
      "CAST(strftime('%s', t.due_date) AS INTEGER) * 1000000, t.created_at_utc) "
      'FROM tasks t WHERE t.profile_id = d.profile_id AND t.id = d.entity_id) '
      "WHEN 'note' THEN (SELECT n.created_at_utc FROM notes n "
      'WHERE n.profile_id = d.profile_id AND n.id = d.entity_id) '
      "WHEN 'goal' THEN (SELECT COALESCE("
      "CAST(strftime('%s', g.target_date) AS INTEGER) * 1000000, "
      'g.created_at_utc) FROM goals g '
      'WHERE g.profile_id = d.profile_id AND g.id = d.entity_id) '
      "WHEN 'roadmap_topic' THEN (SELECT rt.created_at_utc FROM roadmap_topics "
      'rt WHERE rt.profile_id = d.profile_id AND rt.id = d.entity_id) '
      "WHEN 'learning_resource' THEN (SELECT c.created_at_utc FROM courses c "
      'WHERE c.profile_id = d.profile_id AND c.id = d.entity_id) '
      "WHEN 'habit' THEN (SELECT hb.created_at_utc FROM habits hb "
      'WHERE hb.profile_id = d.profile_id AND hb.id = d.entity_id) '
      "WHEN 'workout' THEN (SELECT ws.started_at_utc FROM workout_sessions ws "
      'WHERE ws.profile_id = d.profile_id AND ws.id = d.entity_id) '
      'ELSE d.updated_at_utc END';

  Future<bool> _goalAvailable(ProfileId profileId, String goalId) => _exists(
    'SELECT 1 FROM goals WHERE profile_id = ? AND id = ? '
    'AND deleted_at_utc IS NULL AND archived_at_utc IS NULL',
    <Variable<Object>>[
      Variable<String>(profileId.value),
      Variable<String>(goalId),
    ],
  );

  Future<bool> _courseAvailable(ProfileId profileId, String courseId) =>
      _exists(
        'SELECT 1 FROM courses WHERE profile_id = ? AND id = ? '
        "AND deleted_at_utc IS NULL AND status <> 'archived'",
        <Variable<Object>>[
          Variable<String>(profileId.value),
          Variable<String>(courseId),
        ],
      );

  Future<bool> _tagAvailable(ProfileId profileId, String tagId) => _exists(
    'SELECT 1 FROM tags WHERE profile_id = ? AND id = ? '
    'AND deleted_at_utc IS NULL AND archived_at_utc IS NULL',
    <Variable<Object>>[
      Variable<String>(profileId.value),
      Variable<String>(tagId),
    ],
  );

  Future<bool> _exists(String sql, List<Variable<Object>> vars) async {
    final List<QueryRow> rows = await _db
        .customSelect('$sql LIMIT 1', variables: vars)
        .get();
    return rows.isNotEmpty;
  }

  Future<SearchResults> _run(
    ProfileId profileId,
    String query, {
    Set<String>? types,
    required bool prefix,
    required int limit,
    List<String> extraClauses = const <String>[],
    List<Variable<Object>> extraVars = const <Variable<Object>>[],
  }) async {
    final String? match = SearchQuerySanitizer.toMatchExpression(
      query,
      prefix: prefix,
    );
    if (match == null) {
      return SearchResults.empty;
    }

    final List<String> clauses = <String>[
      '${SearchFts.table} MATCH ?',
      'd.profile_id = ?',
      'd.deleted = 0',
    ];
    final List<Variable<Object>> vars = <Variable<Object>>[
      Variable<String>(match),
      Variable<String>(profileId.value),
    ];

    if (types != null && types.isNotEmpty) {
      final String placeholders = List<String>.filled(
        types.length,
        '?',
      ).join(', ');
      clauses.add('d.entity_type IN ($placeholders)');
      for (final String type in types) {
        vars.add(Variable<String>(type));
      }
    }

    // R-SEARCH-006 filter predicates, pushed down as SQL joined to the owning
    // fact tables and combined with AND (they follow the type filter, so their
    // bound parameters are appended after the type parameters).
    clauses.addAll(extraClauses);
    vars.addAll(extraVars);

    // BM25 column weights apply the versioned `title > body` ranking (a lower
    // score is a better match). FTS5 requires literal weight arguments, so the
    // v1 weighting is expressed as constants; the per-document stored weights
    // record the version so a weighting change is a rebuildable migration.
    final String sql =
        'SELECT d.entity_type AS entity_type, d.entity_id AS entity_id, '
        'd.title AS title, '
        'highlight(${SearchFts.table}, ${SearchFts.titleColumn}, ?, ?) '
        'AS title_hl, '
        'snippet(${SearchFts.table}, ${SearchFts.bodyColumn}, ?, ?, ?, 32) '
        'AS body_snip, '
        'bm25(${SearchFts.table}, '
        '${SearchWeighting.v1.titleWeight}, ${SearchWeighting.v1.bodyWeight}) '
        'AS score '
        'FROM ${SearchFts.table} '
        'JOIN ${SearchFts.contentTable} d '
        'ON d.doc_rowid = ${SearchFts.table}.rowid '
        'WHERE ${clauses.join(' AND ')} '
        'ORDER BY score ASC, d.entity_type ASC, d.entity_id ASC '
        'LIMIT ?';

    final List<Variable<Object>> allVars = <Variable<Object>>[
      Variable<String>(SearchFts.highlightOpen),
      Variable<String>(SearchFts.highlightClose),
      Variable<String>(SearchFts.highlightOpen),
      Variable<String>(SearchFts.highlightClose),
      const Variable<String>('…'),
      ...vars,
      Variable<int>(limit),
    ];

    final List<QueryRow> rows = await _db
        .customSelect(sql, variables: allVars)
        .get();

    final List<SearchHit> hits = rows
        .map(
          (QueryRow r) => SearchHit(
            entityType: r.data['entity_type'] as String,
            entityId: r.data['entity_id'] as String,
            title: r.data['title'] as String,
            titleHighlighted: r.data['title_hl'] as String? ?? '',
            bodySnippet: r.data['body_snip'] as String? ?? '',
            score: (r.data['score'] as num).toDouble(),
          ),
        )
        .toList(growable: false);

    return _group(hits);
  }

  /// Groups [hits] by entity type, preserving best-match ordering within each
  /// group and ordering groups by their best hit (R-SEARCH-002).
  SearchResults _group(List<SearchHit> hits) {
    if (hits.isEmpty) {
      return SearchResults.empty;
    }
    final Map<String, List<SearchHit>> byType = <String, List<SearchHit>>{};
    final List<String> order = <String>[];
    for (final SearchHit hit in hits) {
      final List<SearchHit> bucket = byType.putIfAbsent(hit.entityType, () {
        order.add(hit.entityType);
        return <SearchHit>[];
      });
      bucket.add(hit);
    }
    final List<SearchResultGroup> groups = order
        .map(
          (String type) =>
              SearchResultGroup(entityType: type, hits: byType[type]!),
        )
        .toList(growable: false);
    return SearchResults(groups: groups, totalHits: hits.length);
  }
}
