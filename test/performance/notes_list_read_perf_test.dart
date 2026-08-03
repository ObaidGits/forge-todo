import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_repository.dart';

import '../database/notes/note_test_support.dart';

/// In-process performance guard for the Notes list read (`UXR-PRF-001`
/// "local common queries SHALL render within their existing p95 budget";
/// preserves R-NOTE-002, NFR-PERF-003).
///
/// The authoritative common-query budget is measured by the external
/// reference-profile campaign (tool/probes/benchmark_profile +
/// docs/evidence/BENCHMARK-PROFILE.md) on ratified hardware with the reference
/// corpora. That campaign is external evidence and cannot run in a unit
/// harness.
///
/// This guard is the automated regression tripwire that complements it — the
/// Notes counterpart to `today_actionability_perf_test`,
/// `task_list_pagination_perf_test`, and `search_latency_test` — so the Notes
/// surface named by task 7.3 also has a fast-failing query tripwire. It builds
/// a realistic Notes corpus and asserts the default (pinned-first, most-recent)
/// list read stays comfortably inside the common-query budget, so a query-plan
/// or unbounded-materialization regression fails fast in CI. It never weakens
/// or substitutes for the reference-profile requirement.
///
/// **Validates: Requirements UXR-PRF-001**
void main() {
  late NoteHarness h;

  setUp(() async {
    h = await NoteHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  // A realistic Notes corpus: a mix of pinned and unpinned notes with bodies,
  // large enough to catch a scan/unbounded-materialization regression while
  // staying fast in CI.
  const int corpus = 2000;

  Future<void> seedCorpus() async {
    for (int i = 0; i < corpus; i++) {
      await h.createNote(
        seed: 'note-$i',
        title: 'Note $i',
        body: 'Body for note $i with a little searchable text.',
        pinned: i % 25 == 0,
      );
    }
  }

  Future<List<Note>> listAll() =>
      h.reads.view(h.profileId, NoteViewKind.all, lifeAreaId: h.lifeAreaId);

  test('the default Notes list read stays within the common-query budget at a '
      'representative local scale', () async {
    await seedCorpus();
    expect(await h.scalar('SELECT COUNT(*) FROM notes'), corpus);

    // Warm the page cache and prepared statements.
    for (int i = 0; i < 10; i++) {
      await listAll();
    }

    const int samples = 60;
    final List<double> millis = <double>[];
    for (int i = 0; i < samples; i++) {
      final Stopwatch sw = Stopwatch()..start();
      final List<Note> notes = await listAll();
      sw.stop();
      // The read is genuinely materialized (not a lazy handle) and ordered
      // pinned-first, so the guard exercises the real list path.
      expect(notes, isNotEmpty);
      expect(notes.first.pinned, isTrue);
      millis.add(sw.elapsedMicroseconds / 1000.0);
    }

    millis.sort();
    final double p95 =
        millis[(millis.length * 0.95).floor().clamp(0, millis.length - 1)];
    // Generous headroom over the 100 ms common-query budget; an indexed
    // profile-scoped ordered read over a few thousand rows is milliseconds, so
    // this only trips on a real scan / unbounded-materialization regression.
    expect(
      p95,
      lessThan(100.0),
      reason:
          'Notes list read p95 = ${p95.toStringAsFixed(2)} ms exceeds the '
          '100 ms common-query budget',
    );
  });
}
