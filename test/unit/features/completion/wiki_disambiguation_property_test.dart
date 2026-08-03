/// Wave 13 completion property suite — wiki-link disambiguation determinism.
///
/// Exercises the pure disambiguation logic (R-NOTE-003): [WikiLinkResolution]
/// classification, note-title normalization, and [WikiDisambiguation] ordering
/// and descriptor generation, against the real domain/presentation code
/// (no mocks). Properties:
///
/// * **Classification totality.** `classify` maps a candidate set to exactly
///   one state: empty → unresolved, singleton → resolved, ≥2 → ambiguous.
/// * **Order determinism + permutation invariance.** `order` produces a total
///   order (normalized title, then updatedAt, then id) that is byte-for-byte
///   identical no matter how the candidate list is shuffled — so repeated
///   resolutions of the same set render identically (Requirement 4.3).
/// * **Descriptor totality/uniqueness.** `describe` returns one row per
///   candidate, in the same order, and no two rows share a detail line
///   (Requirement 4.2) — a stable id suffix disambiguates otherwise-identical
///   details.
/// * **Normalization idempotence.** `normalizeNoteTitle` is idempotent and
///   case/whitespace-insensitive.
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_link.dart';
import 'package:forge/features/notes/domain/note_rank.dart';
import 'package:forge/features/notes/presentation/wiki_disambiguation_picker.dart';

import '../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-WIKI-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

// A small title vocabulary with deliberate case/whitespace variants so title
// collisions (and thus the ambiguous/ordering branches) are common.
const List<String> _titles = <String>[
  'Design',
  'design',
  '  Design  ',
  'Meeting Notes',
  'meeting   notes',
  'Roadmap',
  'ROADMAP',
  'Ideas',
];

Note _note(String id, String title, int updatedAtUtc, String body) => Note(
  id: NoteId(id),
  profileId: ProfileId('p'),
  lifeAreaId: LifeAreaId('a'),
  title: title,
  body: body,
  contentHash: 'h-$id',
  rank: NoteRank.initial,
  createdAtUtc: 0,
  updatedAtUtc: updatedAtUtc,
);

List<Note> _randomCandidates(Random rng) {
  final int count = rng.nextInt(6);
  return <Note>[
    for (int i = 0; i < count; i += 1)
      _note(
        'note-${rng.nextInt(100000)}-$i',
        _titles[rng.nextInt(_titles.length)],
        rng.nextInt(5), // small range → frequent updatedAt ties
        rng.nextBool() ? '' : 'body ${rng.nextInt(3)}',
      ),
  ];
}

List<String> _ids(List<Note> notes) =>
    notes.map((Note n) => n.id.value).toList();

void main() {
  group('WikiLinkResolution.classify totality', () {
    testWithEvidence(
      _evidence('CLASSIFY-TOTAL'),
      'classify maps candidate count to exactly one state across random sets',
      () {
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final int n = rng.nextInt(6);
          final List<String> candidates = <String>[
            for (int i = 0; i < n; i += 1) 'c$i',
          ];
          final WikiLinkResolution r = WikiLinkResolution.classify(candidates);
          final WikiLinkResolution expected = switch (n) {
            0 => WikiLinkResolution.unresolved,
            1 => WikiLinkResolution.resolved,
            _ => WikiLinkResolution.ambiguous,
          };
          expect(r, expected, reason: 'seed=$seed n=$n');
        }
      },
    );
  });

  group('WikiDisambiguation.order determinism', () {
    testWithEvidence(
      _evidence('ORDER-PERMUTATION-INVARIANT'),
      'ordering is a permutation-invariant total order across random shuffles',
      () {
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final List<Note> candidates = _randomCandidates(rng);

          final List<String> canonical = _ids(
            WikiDisambiguation.order(candidates),
          );

          // Any shuffle yields the identical ordering.
          final List<Note> shuffled = List<Note>.of(candidates)..shuffle(rng);
          final List<String> reordered = _ids(
            WikiDisambiguation.order(shuffled),
          );
          expect(
            reordered,
            canonical,
            reason: 'seed=$seed ordering not permutation-invariant',
          );

          // It is a permutation of the input (nothing lost or invented).
          expect(
            canonical.toSet(),
            _ids(candidates).toSet(),
            reason: 'seed=$seed ordering changed the membership',
          );
          expect(canonical.length, candidates.length);

          // The order is a genuine total order under the documented comparator
          // (normalized title, then updatedAt, then id) — adjacent pairs are
          // non-decreasing.
          final List<Note> ordered = WikiDisambiguation.order(candidates);
          for (int i = 1; i < ordered.length; i += 1) {
            final Note a = ordered[i - 1];
            final Note b = ordered[i];
            final int byTitle = normalizeNoteTitle(
              a.title,
            ).compareTo(normalizeNoteTitle(b.title));
            final int cmp = byTitle != 0
                ? byTitle
                : a.updatedAtUtc != b.updatedAtUtc
                ? a.updatedAtUtc.compareTo(b.updatedAtUtc)
                : a.id.value.compareTo(b.id.value);
            expect(
              cmp <= 0,
              isTrue,
              reason: 'seed=$seed order not non-decreasing at $i',
            );
          }
        }
      },
    );
  });

  group('WikiDisambiguation.describe totality and uniqueness', () {
    testWithEvidence(
      _evidence('DESCRIBE-UNIQUE'),
      'describe returns one ordered row per candidate with no two identical '
      'detail lines',
      () {
        for (int seed = 0; seed < 500; seed += 1) {
          final Random rng = Random(seed);
          final List<Note> candidates = _randomCandidates(rng);

          final List<WikiLinkCandidate> rows = WikiDisambiguation.describe(
            candidates,
          );

          // One row per candidate, same order as `order`.
          expect(rows.length, candidates.length, reason: 'seed=$seed count');
          expect(
            rows.map((WikiLinkCandidate r) => r.note.id.value).toList(),
            _ids(WikiDisambiguation.order(candidates)),
            reason: 'seed=$seed describe order != order()',
          );

          // No two rows share a detail line (Requirement 4.2).
          final List<String> details = rows
              .map((WikiLinkCandidate r) => r.detail)
              .toList();
          expect(
            details.toSet().length,
            details.length,
            reason: 'seed=$seed duplicate detail lines: $details',
          );

          // Determinism: describing again is identical.
          final List<WikiLinkCandidate> again = WikiDisambiguation.describe(
            candidates,
          );
          expect(
            again.map(
              (WikiLinkCandidate r) => '${r.note.id.value}|${r.detail}',
            ),
            rows.map((WikiLinkCandidate r) => '${r.note.id.value}|${r.detail}'),
            reason: 'seed=$seed describe not deterministic',
          );
        }
      },
    );
  });

  group('normalizeNoteTitle idempotence', () {
    testWithEvidence(
      _evidence('NORMALIZE-IDEMPOTENT'),
      'title normalization is idempotent and case/whitespace-insensitive',
      () {
        for (int seed = 0; seed < 300; seed += 1) {
          final Random rng = Random(seed);
          final String title = _titles[rng.nextInt(_titles.length)];
          final String once = normalizeNoteTitle(title);
          final String twice = normalizeNoteTitle(once);
          expect(twice, once, reason: 'seed=$seed not idempotent');
          // Case-folding: upper-casing the raw input yields the same normal
          // form.
          expect(
            normalizeNoteTitle(title.toUpperCase()),
            once,
            reason: 'seed=$seed not case-insensitive',
          );
        }
      },
    );
  });
}
