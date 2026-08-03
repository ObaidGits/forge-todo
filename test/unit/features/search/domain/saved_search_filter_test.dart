import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/search/domain/saved_search_filter.dart';
import 'package:forge/features/search/domain/search_date_range.dart';

/// Persisted search-filter value tests (R-SEARCH-002, R-SEARCH-006).
///
/// **Validates: Requirements R-SEARCH-002, R-SEARCH-006**
void main() {
  SavedSearchFilter build({
    String id = 'f1',
    String name = 'My filter',
    String query = 'spec',
    Set<String> types = const <String>{'task'},
    Set<String> tagIds = const <String>{'tag-1'},
    String? goalId = 'g1',
    String? courseId = 'c1',
    SearchDateRange? dateRange,
  }) => SavedSearchFilter(
    id: id,
    name: name,
    query: query,
    types: types,
    tagIds: tagIds,
    goalId: goalId,
    courseId: courseId,
    dateRange: dateRange,
  );

  final SearchDateRange range = SearchDateRange(
    start: DateTime.utc(2024, 1, 1),
    end: DateTime.utc(2024, 1, 31),
  );

  group('construction defaults', () {
    test('optional dimensions default to unapplied', () {
      const SavedSearchFilter filter = SavedSearchFilter(
        id: 'f1',
        name: 'n',
        query: 'q',
        types: <String>{'task'},
      );
      expect(filter.tagIds, isEmpty);
      expect(filter.goalId, isNull);
      expect(filter.courseId, isNull);
      expect(filter.dateRange, isNull);
    });
  });

  group('copyWith', () {
    test('preserves the id and unspecified fields', () {
      final SavedSearchFilter original = build(dateRange: range);
      final SavedSearchFilter copy = original.copyWith();
      expect(copy, original);
      expect(copy.id, 'f1');
    });

    test('replaces each provided field', () {
      final SavedSearchFilter copy = build().copyWith(
        name: 'Renamed',
        query: 'todo',
        types: const <String>{'note'},
        tagIds: const <String>{'tag-2'},
        goalId: 'g2',
        courseId: 'c2',
        dateRange: range,
      );
      expect(copy.name, 'Renamed');
      expect(copy.query, 'todo');
      expect(copy.types, const <String>{'note'});
      expect(copy.tagIds, const <String>{'tag-2'});
      expect(copy.goalId, 'g2');
      expect(copy.courseId, 'c2');
      expect(copy.dateRange, range);
    });
  });

  group('equality and hashCode', () {
    test('filters with identical fields are equal', () {
      expect(build(dateRange: range), build(dateRange: range));
      expect(
        build(dateRange: range).hashCode,
        build(dateRange: range).hashCode,
      );
    });

    test('tag-set order does not affect equality', () {
      expect(
        build(tagIds: const <String>{'a', 'b'}),
        build(tagIds: const <String>{'b', 'a'}),
      );
    });

    test('each field participates in equality', () {
      expect(build(), isNot(build(id: 'f2')));
      expect(build(), isNot(build(name: 'Other')));
      expect(build(), isNot(build(query: 'other')));
      expect(build(), isNot(build(types: const <String>{'note'})));
      expect(build(), isNot(build(tagIds: const <String>{'tag-9'})));
      expect(build(), isNot(build(goalId: 'g9')));
      expect(build(), isNot(build(courseId: 'c9')));
      expect(build(), isNot(build(dateRange: range)));
    });

    test('is not equal to a non-filter object', () {
      expect(build(), isNot('f1'));
    });
  });
}
