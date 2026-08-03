import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/domain/note_rank.dart';

/// Stable fractional ordering ranks for notes (data-model §1).
void main() {
  test('initial is the mid-space seed rank', () {
    expect(NoteRank.initial.value, 'n');
  });

  group('parse', () {
    test('accepts a well-formed lowercase rank', () {
      expect(NoteRank.parse('abc').value, 'abc');
    });

    test('rejects an empty rank', () {
      expect(() => NoteRank.parse(''), throwsFormatException);
    });

    test('rejects a rank with non a-z characters', () {
      expect(() => NoteRank.parse('A1'), throwsFormatException);
      expect(() => NoteRank.parse('a-b'), throwsFormatException);
    });
  });

  group('between', () {
    test('produces a rank strictly between two neighbours', () {
      final NoteRank mid = NoteRank.between(
        const NoteRank('a'),
        const NoteRank('c'),
      );
      expect(mid.value.compareTo('a') > 0, isTrue);
      expect(mid.value.compareTo('c') < 0, isTrue);
    });

    test('descends a level when there is no room at a position', () {
      final NoteRank mid = NoteRank.between(
        const NoteRank('a'),
        const NoteRank('b'),
      );
      expect(mid.value.compareTo('a') > 0, isTrue);
      expect(mid.value.compareTo('b') < 0, isTrue);
    });

    test('a null before means before the first item', () {
      final NoteRank mid = NoteRank.between(null, const NoteRank('b'));
      expect(mid.value.compareTo('b') < 0, isTrue);
    });

    test('a null after means after the last item', () {
      final NoteRank mid = NoteRank.between(const NoteRank('y'), null);
      expect(mid.value.compareTo('y') > 0, isTrue);
    });

    test('rejects out-of-order neighbours', () {
      expect(
        () => NoteRank.between(const NoteRank('c'), const NoteRank('a')),
        throwsArgumentError,
      );
    });

    test('rejects equal neighbours', () {
      expect(
        () => NoteRank.between(const NoteRank('b'), const NoteRank('b')),
        throwsArgumentError,
      );
    });
  });

  group('append', () {
    test('returns the initial rank for an empty ordering', () {
      expect(NoteRank.append(null).value, 'n');
    });

    test('returns a rank after the last item', () {
      final NoteRank appended = NoteRank.append(const NoteRank('n'));
      expect(appended.value.compareTo('n') > 0, isTrue);
    });
  });
}
