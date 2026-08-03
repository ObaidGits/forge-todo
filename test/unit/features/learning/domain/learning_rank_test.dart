import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/learning/domain/learning_rank.dart';

/// [LearningRank] is a fractional lexicographic rank for learning items: it
/// seeds, inserts strictly between neighbours, and appends without rewriting.
void main() {
  test('initial seeds the middle of the space', () {
    expect(LearningRank.initial, 'n');
  });

  group('between', () {
    test('produces a rank strictly between two neighbours', () {
      final String mid = LearningRank.between('a', 'c');
      expect(mid.compareTo('a'), greaterThan(0));
      expect(mid.compareTo('c'), lessThan(0));
    });

    test('a null lower bound ranks before the first', () {
      expect(LearningRank.between(null, 'b').compareTo('b'), lessThan(0));
    });

    test('a null upper bound ranks after the last', () {
      expect(LearningRank.between('y', null).compareTo('y'), greaterThan(0));
    });

    test('extends the prefix when neighbours are adjacent', () {
      final String r = LearningRank.between('a', 'b');
      expect(r.compareTo('a'), greaterThan(0));
      expect(r.compareTo('b'), lessThan(0));
    });

    test('rejects out-of-order neighbours', () {
      expect(() => LearningRank.between('c', 'a'), throwsArgumentError);
      expect(() => LearningRank.between('a', 'a'), throwsArgumentError);
    });
  });

  group('append', () {
    test('seeds the initial rank for an empty ordering', () {
      expect(LearningRank.append(null), LearningRank.initial);
    });

    test('ranks after the last entry', () {
      expect(LearningRank.append('n').compareTo('n'), greaterThan(0));
    });
  });
}
