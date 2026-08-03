/// Wave 13 completion property suite — note link / backlink integrity.
///
/// A generative property test over the real Drift-backed note command service
/// and the note→entity link read facade (R-NOTE-002, R-GEN-002). Across random
/// sequences of link / unlink / trash / restore operations between notes and
/// target entities, the following invariants hold:
///
/// * **Backlink = reverse of the live link set.** An entity's backlinks are
///   exactly the live notes that currently link to it — trashing a linking note
///   hides the backlink (the row is preserved for lossless restore) and
///   restoring brings it back.
/// * **No duplicates / idempotent linking.** Re-linking the same tuple never
///   produces a duplicate backlink row.
/// * **Cross-profile isolation.** Querying the same target id under a foreign
///   profile never surfaces another profile's notes (R-GEN-002).
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/infrastructure/note_link_read_repository.dart';

import '../../helpers/evidence.dart';
import 'note_test_support.dart';

EvidenceMetadata _evidence(int seed) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-NOTE-LINK-SEED$seed'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

bool _ok(Result<CommittedCommandResult> r) =>
    r is Success<CommittedCommandResult>;

void main() {
  for (final int seed in <int>[3, 17, 71, 2024, 90125]) {
    testWithEvidence(
      _evidence(seed),
      'backlinks track the live link set across random link/unlink/trash/'
      'restore sequences (seed=$seed)',
      () async {
        final NoteHarness h = await NoteHarness.open();
        addTearDown(h.close);
        final NoteLinkReadRepository reads = NoteLinkReadRepository(h.db);
        final Random rng = Random(seed);

        // Seed notes and target tasks.
        const int noteCount = 4;
        const int taskCount = 3;
        final List<String> notes = <String>[
          for (int i = 0; i < noteCount; i += 1)
            await h.createNote(title: 'Note $i', seed: 'n$i'),
        ];
        final List<String> tasks = <String>[
          for (int i = 0; i < taskCount; i += 1)
            await h.insertRawTask(id: 'task-$i'),
        ];

        // Model state.
        final Set<String> links = <String>{}; // "note|task"
        final Set<String> live = notes.toSet();
        int cmdSeed = 0;

        String key(String note, String task) => '$note|$task';

        Future<void> assertInvariants(String ctx) async {
          for (final String task in tasks) {
            final List<NoteBacklink> backlinks = await reads.backlinks(
              h.profileId,
              NoteEntityTargetType.task,
              task,
            );
            final List<String> ids = backlinks
                .map((NoteBacklink b) => b.noteId.value)
                .toList();
            // No duplicate backlink rows.
            expect(
              ids.toSet().length,
              ids.length,
              reason: '$ctx duplicate backlink for task=$task: $ids',
            );
            final Set<String> expected = <String>{
              for (final String note in notes)
                if (links.contains(key(note, task)) && live.contains(note))
                  note,
            };
            expect(
              ids.toSet(),
              expected,
              reason: '$ctx backlinks(task=$task) != live link set',
            );
          }
        }

        await assertInvariants('initial');

        final int steps = 12 + rng.nextInt(12);
        for (int step = 0; step < steps; step += 1) {
          final String tag = 's${seed}_${step}_${cmdSeed++}';
          switch (rng.nextInt(4)) {
            case 0:
              // Link a live note to a task.
              final List<String> liveNotes = notes
                  .where(live.contains)
                  .toList();
              if (liveNotes.isEmpty) {
                break;
              }
              final String note = liveNotes[rng.nextInt(liveNotes.length)];
              final String task = tasks[rng.nextInt(tasks.length)];
              final Result<CommittedCommandResult> r = await h.linkEntity(
                note,
                NoteEntityTargetType.task,
                task,
                seed: tag,
              );
              expect(_ok(r), isTrue, reason: 'link failed at $tag');
              links.add(key(note, task));
            case 1:
              // Unlink a (possibly non-existent) tuple — must be safe.
              final String note = notes[rng.nextInt(notes.length)];
              final String task = tasks[rng.nextInt(tasks.length)];
              if (!live.contains(note)) {
                break;
              }
              final Result<CommittedCommandResult> r = await h.unlinkEntity(
                note,
                NoteEntityTargetType.task,
                task,
                seed: tag,
              );
              expect(_ok(r), isTrue, reason: 'unlink failed at $tag');
              links.remove(key(note, task));
            case 2:
              // Trash a live note (links preserved for lossless restore).
              final List<String> liveNotes = notes
                  .where(live.contains)
                  .toList();
              if (liveNotes.isEmpty) {
                break;
              }
              final String note = liveNotes[rng.nextInt(liveNotes.length)];
              expect(_ok(await h.softDelete(note)), isTrue);
              live.remove(note);
            case 3:
              // Restore a trashed note.
              final List<String> trashed = notes
                  .where((String n) => !live.contains(n))
                  .toList();
              if (trashed.isEmpty) {
                break;
              }
              final String note = trashed[rng.nextInt(trashed.length)];
              expect(_ok(await h.restore(note)), isTrue);
              live.add(note);
          }
          await assertInvariants('after step $step ($tag)');
        }

        // Cross-profile isolation: a foreign profile sees none of these
        // backlinks (R-GEN-002).
        final String foreign = await h.insertForeignProfile();
        for (final String task in tasks) {
          final List<NoteBacklink> backlinks = await reads.backlinks(
            ProfileId(foreign),
            NoteEntityTargetType.task,
            task,
          );
          expect(
            backlinks,
            isEmpty,
            reason: 'seed=$seed cross-profile backlink leak for task=$task',
          );
        }
      },
    );
  }
}
