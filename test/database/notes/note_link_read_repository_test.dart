import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/infrastructure/note_link_read_repository.dart';

import 'note_test_support.dart';

/// Real Drift-backed tests for the additive note→entity link read facade
/// (R-NOTE-002): a note's outgoing links and an entity's backlinks, with
/// profile-scoped cross-profile isolation (R-GEN-002).
///
/// **Validates: Requirements R-NOTE-002, R-GEN-002**
void main() {
  late NoteHarness h;
  late NoteLinkReadRepository reads;

  setUp(() async {
    h = await NoteHarness.open();
    reads = NoteLinkReadRepository(h.db);
  });

  tearDown(() async {
    await h.close();
  });

  test('linksOf returns a note\'s committed entity links', () async {
    final String note = await h.createNote(title: 'Design', seed: 'n');
    final String task = await h.insertRawTask(id: 'task-1');
    await h.linkEntity(note, NoteEntityTargetType.task, task, seed: 'a');

    final List<NoteEntityLink> links = await reads.linksOf(
      h.profileId,
      NoteId(note),
    );
    expect(links, hasLength(1));
    expect(links.single.targetType, NoteEntityTargetType.task);
    expect(links.single.targetId, task);
  });

  test(
    'backlinks returns exactly the live notes linking to an entity',
    () async {
      final String task = await h.insertRawTask(id: 'task-1');
      final String noteA = await h.createNote(title: 'Alpha', seed: 'a');
      final String noteB = await h.createNote(title: 'Bravo', seed: 'b');
      await h.linkEntity(noteA, NoteEntityTargetType.task, task, seed: 'la');
      await h.linkEntity(noteB, NoteEntityTargetType.task, task, seed: 'lb');

      final List<NoteBacklink> backlinks = await reads.backlinks(
        h.profileId,
        NoteEntityTargetType.task,
        task,
      );
      expect(
        backlinks.map((NoteBacklink b) => b.noteId.value).toSet(),
        <String>{noteA, noteB},
      );
      expect(backlinks.map((NoteBacklink b) => b.title).toSet(), <String>{
        'Alpha',
        'Bravo',
      });
    },
  );

  test('backlinks is empty when nothing links to the entity', () async {
    final String task = await h.insertRawTask(id: 'task-1');
    final List<NoteBacklink> backlinks = await reads.backlinks(
      h.profileId,
      NoteEntityTargetType.task,
      task,
    );
    expect(backlinks, isEmpty);
  });

  test('a trashed note is not shown as a live backlink', () async {
    final String task = await h.insertRawTask(id: 'task-1');
    final String note = await h.createNote(title: 'Alpha', seed: 'a');
    await h.linkEntity(note, NoteEntityTargetType.task, task, seed: 'l');
    await h.softDelete(note);

    final List<NoteBacklink> backlinks = await reads.backlinks(
      h.profileId,
      NoteEntityTargetType.task,
      task,
    );
    expect(backlinks, isEmpty);

    // Restoring the note brings the backlink back (the link row was preserved).
    await h.restore(note);
    final List<NoteBacklink> restored = await reads.backlinks(
      h.profileId,
      NoteEntityTargetType.task,
      task,
    );
    expect(restored, hasLength(1));
    expect(restored.single.noteId.value, note);
  });

  test('backlinks are profile-scoped (cross-profile isolation)', () async {
    // A note links to a task in this profile. Querying the same target id under
    // a foreign profile returns nothing — cross-profile references never
    // surface (R-GEN-002).
    final String task = await h.insertRawTask(id: 'task-1');
    final String note = await h.createNote(title: 'Alpha', seed: 'a');
    await h.linkEntity(note, NoteEntityTargetType.task, task, seed: 'l');

    final String foreign = await h.insertForeignProfile();
    final List<NoteBacklink> backlinks = await reads.backlinks(
      ProfileId(foreign),
      NoteEntityTargetType.task,
      task,
    );
    expect(backlinks, isEmpty);
  });
}
