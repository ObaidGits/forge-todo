import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/domain/search_date_range.dart';

/// Active search-filter value tests (R-SEARCH-006).
///
/// **Validates: Requirements R-SEARCH-006**
void main() {
  final SearchDateRange range = SearchDateRange(
    start: DateTime.utc(2024, 1, 1),
    end: DateTime.utc(2024, 1, 31),
  );

  group('SearchFilters.isEmpty / isNotEmpty', () {
    test('the none value applies no dimension', () {
      expect(SearchFilters.none.isEmpty, isTrue);
      expect(SearchFilters.none.isNotEmpty, isFalse);
    });

    test('any single applied dimension makes the filter non-empty', () {
      expect(const SearchFilters(tagIds: <String>{'t1'}).isNotEmpty, isTrue);
      expect(const SearchFilters(goalId: 'g1').isNotEmpty, isTrue);
      expect(const SearchFilters(courseId: 'c1').isNotEmpty, isTrue);
      expect(SearchFilters(dateRange: range).isNotEmpty, isTrue);
    });
  });

  group('SearchFilters.copyWith', () {
    final SearchFilters base = SearchFilters(
      tagIds: const <String>{'t1'},
      goalId: 'g1',
      courseId: 'c1',
      dateRange: range,
    );

    test('omitting arguments preserves every dimension', () {
      final SearchFilters copy = base.copyWith();
      expect(copy.tagIds, const <String>{'t1'});
      expect(copy.goalId, 'g1');
      expect(copy.courseId, 'c1');
      expect(copy.dateRange, range);
    });

    test('replacing dimensions through the sentinel branch', () {
      final SearchDateRange other = SearchDateRange(
        start: DateTime.utc(2025, 1, 1),
        end: DateTime.utc(2025, 1, 31),
      );
      final SearchFilters copy = base.copyWith(
        tagIds: const <String>{'t2'},
        goalId: 'g2',
        courseId: 'c2',
        dateRange: other,
      );
      expect(copy.tagIds, const <String>{'t2'});
      expect(copy.goalId, 'g2');
      expect(copy.courseId, 'c2');
      expect(copy.dateRange, other);
    });

    test('passing null clears a dimension', () {
      final SearchFilters cleared = base.copyWith(
        goalId: null,
        courseId: null,
        dateRange: null,
      );
      expect(cleared.goalId, isNull);
      expect(cleared.courseId, isNull);
      expect(cleared.dateRange, isNull);
      // tagIds retained because it was not passed.
      expect(cleared.tagIds, const <String>{'t1'});
    });
  });

  group('FilteredSearchResults', () {
    test('the invalidRange singleton reports a rejected range', () {
      expect(FilteredSearchResults.invalidRange.rejectedDateRange, isTrue);
      expect(FilteredSearchResults.invalidRange.anyDropped, isFalse);
    });
  });
}
