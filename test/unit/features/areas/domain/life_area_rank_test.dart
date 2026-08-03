import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/areas/domain/life_area_rank.dart';

/// [LifeAreaRank] is a fractional lexicographic rank (R-GEN-002): it validates,
/// seeds, inserts strictly between neighbours, and appends without rewriting.
void main() {
  test('initial seeds the middle of the space', () {
    expect(LifeAreaRank.initial, 'n');
  });

  group('parse', () {
    test('accepts a well-formed lowercase rank', () {
      expect(LifeAreaRank.parse('abc'), 'abc');
    });

    test('rejects an empty rank', () {
      expect(() => LifeAreaRank.parse(''), throwsFormatException);
    });

    test('rejects a rank with invalid characters', () {
      expect(() => LifeAreaRank.parse('A1'), throwsFormatException);
      expect(() => LifeAreaRank.parse('a-b'), throwsFormatException);
    });
  });

  group('between', () {
    test('produces a rank strictly between two neighbours', () {
      final LifeAreaRank mid = LifeAreaRank.between(
        const LifeAreaRank('a'),
        const LifeAreaRank('c'),
      );
      expect(mid.compareTo('a'), greaterThan(0));
      expect(mid.compareTo('c'), lessThan(0));
    });

    test('a null lower bound ranks before the first', () {
      final LifeAreaRank r = LifeAreaRank.between(
        null,
        const LifeAreaRank('b'),
      );
      expect(r.compareTo('b'), lessThan(0));
    });

    test('a null upper bound ranks after the last', () {
      final LifeAreaRank r = LifeAreaRank.between(
        const LifeAreaRank('y'),
        null,
      );
      expect(r.compareTo('y'), greaterThan(0));
    });

    test('extends the prefix when neighbours are adjacent', () {
      final LifeAreaRank r = LifeAreaRank.between(
        const LifeAreaRank('a'),
        const LifeAreaRank('b'),
      );
      expect(r.compareTo('a'), greaterThan(0));
      expect(r.compareTo('b'), lessThan(0));
    });

    test('rejects out-of-order neighbours', () {
      expect(
        () => LifeAreaRank.between(
          const LifeAreaRank('c'),
          const LifeAreaRank('a'),
        ),
        throwsArgumentError,
      );
      expect(
        () => LifeAreaRank.between(
          const LifeAreaRank('a'),
          const LifeAreaRank('a'),
        ),
        throwsArgumentError,
      );
    });
  });

  group('append', () {
    test('seeds the initial rank for an empty ordering', () {
      expect(LifeAreaRank.append(null), LifeAreaRank.initial);
    });

    test('ranks after the last entry', () {
      final LifeAreaRank r = LifeAreaRank.append(const LifeAreaRank('n'));
      expect(r.compareTo('n'), greaterThan(0));
    });
  });
}
