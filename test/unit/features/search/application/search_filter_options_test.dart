import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/search/application/search_filter_options.dart';

/// Search filter-option value tests (R-SEARCH-006).
///
/// **Validates: Requirements R-SEARCH-006**
void main() {
  group('SearchFilterOption', () {
    test('exposes its id and label', () {
      const SearchFilterOption option = SearchFilterOption(
        id: 'tag-1',
        label: 'Work',
      );
      expect(option.id, 'tag-1');
      expect(option.label, 'Work');
    });

    test('options with identical fields are equal with equal hashCodes', () {
      const SearchFilterOption a = SearchFilterOption(id: 'g1', label: 'Goal');
      const SearchFilterOption b = SearchFilterOption(id: 'g1', label: 'Goal');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a different id or label breaks equality', () {
      const SearchFilterOption base = SearchFilterOption(
        id: 'g1',
        label: 'Goal',
      );
      expect(base, isNot(const SearchFilterOption(id: 'g2', label: 'Goal')));
      expect(base, isNot(const SearchFilterOption(id: 'g1', label: 'Other')));
    });

    test('is not equal to a non-option object', () {
      expect(const SearchFilterOption(id: 'g1', label: 'Goal'), isNot('g1'));
    });
  });
}
