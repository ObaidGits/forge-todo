import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_rank.dart';
import 'package:forge/features/notes/presentation/wiki_disambiguation_picker.dart';

/// Unit tests for the deterministic wiki-link disambiguation ordering and
/// descriptor logic (R-NOTE-003, Requirement 4.2/4.3).
void main() {
  Note note({
    required String id,
    required String title,
    String body = '',
    int updatedAtUtc = 0,
  }) {
    return Note(
      id: NoteId(id),
      profileId: ProfileId('p1'),
      lifeAreaId: LifeAreaId('a1'),
      title: title,
      body: body,
      contentHash: 'h-$id',
      rank: NoteRank.initial,
      createdAtUtc: 0,
      updatedAtUtc: updatedAtUtc,
    );
  }

  group('WikiDisambiguation.order', () {
    test('orders by normalized title, then updatedAtUtc, then id', () {
      final List<Note> ordered = WikiDisambiguation.order(<Note>[
        note(id: 'z', title: 'Alpha', updatedAtUtc: 200),
        note(id: 'a', title: 'Alpha', updatedAtUtc: 100),
        note(id: 'b', title: 'Alpha', updatedAtUtc: 100),
      ]);

      expect(ordered.map((Note n) => n.id.value).toList(), <String>[
        'a',
        'b',
        'z',
      ]);
    });

    test('is a deterministic total order stable across repeated calls', () {
      final List<Note> input = <Note>[
        note(id: 'c', title: 'Note', updatedAtUtc: 5),
        note(id: 'a', title: 'note', updatedAtUtc: 5),
        note(id: 'b', title: '  NOTE ', updatedAtUtc: 5),
      ];

      final List<String> first = WikiDisambiguation.order(
        input,
      ).map((Note n) => n.id.value).toList();
      final List<String> second = WikiDisambiguation.order(
        input.reversed,
      ).map((Note n) => n.id.value).toList();

      // Same candidate set (in any input order) yields the same result.
      expect(first, second);
      expect(first, <String>['a', 'b', 'c']);
    });
  });

  group('WikiDisambiguation.describe', () {
    test('gives each candidate a distinct detail line', () {
      final List<WikiLinkCandidate> rows = WikiDisambiguation.describe(<Note>[
        note(id: 'a', title: 'Ledger', body: 'Grocery budget'),
        note(id: 'b', title: 'Ledger', body: 'Travel notes'),
      ]);

      final Set<String> details = rows.map((c) => c.detail).toSet();
      expect(details.length, rows.length);
      expect(rows.first.detail, 'Grocery budget');
    });

    test('falls back to a last-modified date when the body is empty', () {
      final List<WikiLinkCandidate> rows = WikiDisambiguation.describe(<Note>[
        note(id: 'a', title: 'Ledger', updatedAtUtc: 1704067200000000),
      ]);

      expect(rows.single.detail, '2024-01-01');
    });

    test('disambiguates identical detail lines with a stable id suffix', () {
      final List<WikiLinkCandidate> rows = WikiDisambiguation.describe(<Note>[
        note(id: 'note-000001', title: 'Ledger', body: 'same body'),
        note(id: 'note-000002', title: 'Ledger', body: 'same body'),
      ]);

      // Both share the same excerpt, so a short id suffix keeps rows distinct.
      expect(rows[0].detail, isNot(rows[1].detail));
      expect(rows.every((c) => c.detail.startsWith('same body')), isTrue);
      expect(rows.map((c) => c.detail).toSet().length, 2);
    });
  });
}
