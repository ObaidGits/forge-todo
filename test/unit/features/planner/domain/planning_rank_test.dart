import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/planner/domain/planning_rank.dart';

/// [PlanningRank] is a fractional lexicographic rank for planning entries: it
/// seeds, inserts strictly between neighbours, and appends without rewriting.
void main() {
  test('initial seeds the middle of the space', () {
    expect(PlanningRank.initial, 'n');
  });

  group('between', () {
    test('produces a rank strictly between two neighbours', () {
      final String mid = PlanningRank.between('a', 'c');
      expect(mid.compareTo('a'), greaterThan(0));
      expect(mid.compareTo('c'), lessThan(0));
    });

    test('a null lower bound ranks before the first', () {
      final String r = PlanningRank.between(null, 'b');
      expect(r.compareTo('b'), lessThan(0));
    });

    test('a null upper bound ranks after the last', () {
      final String r = PlanningRank.between('y', null);
      expect(r.compareTo('y'), greaterThan(0));
    });

    test('extends the prefix when neighbours are adjacent', () {
      final String r = PlanningRank.between('a', 'b');
      expect(r.compareTo('a'), greaterThan(0));
      expect(r.compareTo('b'), lessThan(0));
    });

    test('rejects out-of-order neighbours', () {
      expect(() => PlanningRank.between('c', 'a'), throwsArgumentError);
      expect(() => PlanningRank.between('a', 'a'), throwsArgumentError);
    });
  });

  group('append', () {
    test('seeds the initial rank for an empty ordering', () {
      expect(PlanningRank.append(null), PlanningRank.initial);
    });

    test('ranks after the last entry', () {
      expect(PlanningRank.append('n').compareTo('n'), greaterThan(0));
    });
  });
}
