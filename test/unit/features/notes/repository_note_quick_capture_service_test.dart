/// Tests for [RepositoryNoteQuickCaptureService] (R-WIDGET-001, R-NOTE-001).
///
/// The design decision under test is "one destination note, appended to":
///
///   * the first capture CREATES the note, so nobody gets a note they never
///     asked for;
///   * later captures APPEND, so a week of one-line thoughts is one note rather
///     than forty untitled ones;
///   * the note is found by folded title, and when the user has duplicated it the
///     OLDEST wins — that is where their earlier captures are.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_command_service.dart';
import 'package:forge/features/notes/application/note_commands.dart';
import 'package:forge/features/notes/application/note_quick_capture_contract.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_link.dart';
import 'package:forge/features/notes/domain/note_rank.dart';
import 'package:forge/features/notes/domain/note_repository.dart';
import 'package:forge/features/notes/infrastructure/repository_note_quick_capture_service.dart';

Note _note({
  required String id,
  required String title,
  required String body,
  int createdAtUtc = 1000,
}) => Note(
  id: NoteId(id),
  profileId: ProfileId('p-1'),
  lifeAreaId: LifeAreaId('area-1'),
  title: title,
  body: body,
  contentHash: 'hash-$id',
  rank: NoteRank('m'),
  createdAtUtc: createdAtUtc,
  updatedAtUtc: createdAtUtc,
);

final class _FakeNoteRepository implements NoteRepository {
  _FakeNoteRepository(this._byNormalizedTitle);

  final Map<String, List<Note>> _byNormalizedTitle;
  String? lastQueriedTitle;

  @override
  Future<List<Note>> findByNormalizedTitle(
    ProfileId profileId,
    String normalizedTitle,
  ) async {
    lastQueriedTitle = normalizedTitle;
    return _byNormalizedTitle[normalizedTitle] ?? const <Note>[];
  }

  @override
  Future<Note?> findById(ProfileId profileId, NoteId noteId) =>
      throw UnimplementedError();

  @override
  Future<List<Note>> query(ProfileId profileId, NoteQuery filter) =>
      throw UnimplementedError();

  @override
  Future<List<Note>> view(
    ProfileId profileId,
    NoteViewKind kind, {
    LifeAreaId? lifeAreaId,
  }) => throw UnimplementedError();

  @override
  Future<String?> lastRank(ProfileId profileId) => throw UnimplementedError();

  @override
  Future<List<String>> tagIdsFor(ProfileId profileId, NoteId noteId) =>
      throw UnimplementedError();
}

final class _FakeNoteCommands implements NoteCommandService {
  CreateNoteInput? created;
  UpdateNoteInput? updated;
  NoteId? updatedId;

  Result<CommittedCommandResult> _ok(CommandId commandId, String code) =>
      Success<CommittedCommandResult>(
        CommittedCommandResult(
          commandId: commandId,
          resultCode: code,
          payloadVersion: 1,
          commitSeq: 1,
          replayed: false,
        ),
      );

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateNoteInput input,
  }) async {
    created = input;
    return _ok(commandId, 'created');
  }

  @override
  Future<Result<CommittedCommandResult>> update({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required UpdateNoteInput input,
  }) async {
    updatedId = noteId;
    updated = input;
    return _ok(commandId, 'updated');
  }

  @override
  Future<Result<CommittedCommandResult>> setPinned({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required bool pinned,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> setArchived({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required bool archived,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> resolveLink({
    required CommandId commandId,
    required ProfileId profileId,
    required String linkId,
    required NoteId chosenNoteId,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> linkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> unlinkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) => throw UnimplementedError();
}

RepositoryNoteQuickCaptureService _service(
  _FakeNoteRepository notes,
  _FakeNoteCommands commands,
) => RepositoryNoteQuickCaptureService(
  notes: notes,
  commands: commands,
  defaultLifeAreaId: LifeAreaId('area-1'),
);

void main() {
  test('the first capture creates the Quick Note', () async {
    final _FakeNoteRepository notes = _FakeNoteRepository(
      <String, List<Note>>{},
    );
    final _FakeNoteCommands commands = _FakeNoteCommands();

    final Result<CommittedCommandResult> result =
        await _service(notes, commands).appendToQuickNote(
          commandId: CommandId('c-1'),
          profileId: ProfileId('p-1'),
          text: 'first thought',
        );

    expect(result, isA<Success<CommittedCommandResult>>());
    expect(commands.created!.title, NoteQuickCaptureContract.quickNoteTitle);
    expect(commands.created!.body, 'first thought');
    expect(commands.updated, isNull);
  });

  test('a later capture appends, separated by a blank line', () async {
    final _FakeNoteRepository notes = _FakeNoteRepository(<String, List<Note>>{
      normalizeNoteTitle(NoteQuickCaptureContract.quickNoteTitle): <Note>[
        _note(id: 'n-1', title: 'Quick Note', body: 'first thought'),
      ],
    });
    final _FakeNoteCommands commands = _FakeNoteCommands();

    await _service(notes, commands).appendToQuickNote(
      commandId: CommandId('c-2'),
      profileId: ProfileId('p-1'),
      text: 'second thought',
    );

    expect(commands.created, isNull);
    expect(commands.updatedId!.value, 'n-1');
    expect(commands.updated!.body, 'first thought\n\nsecond thought');
    // The title is never rewritten: the user may have renamed the note.
    expect(commands.updated!.title, isNull);
  });

  test('the title is matched folded, not literally', () async {
    final _FakeNoteRepository notes = _FakeNoteRepository(<String, List<Note>>{
      'quick note': <Note>[
        _note(id: 'n-1', title: 'quick   NOTE', body: 'kept'),
      ],
    });
    final _FakeNoteCommands commands = _FakeNoteCommands();

    await _service(notes, commands).appendToQuickNote(
      commandId: CommandId('c-3'),
      profileId: ProfileId('p-1'),
      text: 'added',
    );

    expect(notes.lastQueriedTitle, 'quick note');
    expect(commands.updatedId!.value, 'n-1');
  });

  test('with duplicates, the oldest note wins', () async {
    final _FakeNoteRepository notes = _FakeNoteRepository(<String, List<Note>>{
      'quick note': <Note>[
        _note(
          id: 'newer',
          title: 'Quick Note',
          body: 'newer',
          createdAtUtc: 9000,
        ),
        _note(
          id: 'oldest',
          title: 'Quick Note',
          body: 'oldest',
          createdAtUtc: 10,
        ),
      ],
    });
    final _FakeNoteCommands commands = _FakeNoteCommands();

    await _service(notes, commands).appendToQuickNote(
      commandId: CommandId('c-4'),
      profileId: ProfileId('p-1'),
      text: 'added',
    );

    expect(commands.updatedId!.value, 'oldest');
  });

  test('a blank capture is refused rather than reported as saved', () async {
    final _FakeNoteRepository notes = _FakeNoteRepository(
      <String, List<Note>>{},
    );
    final _FakeNoteCommands commands = _FakeNoteCommands();

    final Result<CommittedCommandResult> result =
        await _service(notes, commands).appendToQuickNote(
          commandId: CommandId('c-5'),
          profileId: ProfileId('p-1'),
          text: '   \n\t ',
        );

    expect(result, isA<Failed<CommittedCommandResult>>());
    expect(result.failureOrNull!.kind, FailureKind.validation);
    expect(commands.created, isNull);
    expect(commands.updated, isNull);
  });

  test('an empty existing body is replaced, not padded', () async {
    final _FakeNoteRepository notes = _FakeNoteRepository(<String, List<Note>>{
      'quick note': <Note>[_note(id: 'n-1', title: 'Quick Note', body: '  ')],
    });
    final _FakeNoteCommands commands = _FakeNoteCommands();

    await _service(notes, commands).appendToQuickNote(
      commandId: CommandId('c-6'),
      profileId: ProfileId('p-1'),
      text: 'only line',
    );

    expect(commands.updated!.body, 'only line');
  });
}
