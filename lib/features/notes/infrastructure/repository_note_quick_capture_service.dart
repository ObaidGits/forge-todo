/// Appends widget-captured text to the profile's single Quick Note
/// (R-WIDGET-001, R-NOTE-001).
///
/// Lives in infrastructure because it reads [NoteRepository] directly. The
/// widgets feature only ever sees [NoteQuickCaptureContract], so it never learns
/// that notes have bodies, ranks, revisions, or a trash state.
///
/// ## Append, never overwrite
///
/// A capture reads the note's current body and writes body + separator + text.
/// The read and the write are two steps, so two captures racing each other could
/// both read the same body and the second could clobber the first. That is
/// prevented by the command bus, not here: appends are serialized behind the
/// writer lock, and each carries a caller-supplied [CommandId] so a retried
/// broadcast replays one committed receipt instead of appending twice.
///
/// ## Choosing the destination
///
/// The note is found by NORMALIZED title, the same folding `[[wiki-link]]`
/// resolution uses, so "quick note" and "Quick  Note" are the same note. When
/// several match (the user duplicated it), the oldest wins — that is the one
/// their earlier captures are in. When none matches, one is created in the
/// profile's default life area.
library;

import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_command_service.dart';
import 'package:forge/features/notes/application/note_commands.dart';
import 'package:forge/features/notes/application/note_quick_capture_contract.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_link.dart';
import 'package:forge/features/notes/domain/note_repository.dart';

final class RepositoryNoteQuickCaptureService
    implements NoteQuickCaptureContract {
  const RepositoryNoteQuickCaptureService({
    required this.notes,
    required this.commands,
    required this.defaultLifeAreaId,
  });

  final NoteRepository notes;
  final NoteCommandService commands;

  /// Where a newly created Quick Note lands. The same default every other
  /// capture path in Forge uses, so the note is not filed somewhere surprising.
  final LifeAreaId defaultLifeAreaId;

  @override
  Future<Result<CommittedCommandResult>> appendToQuickNote({
    required CommandId commandId,
    required ProfileId profileId,
    required String text,
  }) async {
    final String captured = text.trim();
    if (captured.isEmpty) {
      return const Failed<CommittedCommandResult>(
        Failure(
          kind: FailureKind.validation,
          code: 'quick_capture_empty',
          safeMessageKey: 'error.widget.capture_empty',
          retryable: false,
        ),
      );
    }

    final Note? existing = await _findQuickNote(profileId);
    if (existing == null) {
      return commands.create(
        commandId: commandId,
        profileId: profileId,
        input: CreateNoteInput(
          lifeAreaId: defaultLifeAreaId,
          title: NoteQuickCaptureContract.quickNoteTitle,
          body: captured,
        ),
      );
    }

    return commands.update(
      commandId: commandId,
      profileId: profileId,
      noteId: existing.id,
      input: UpdateNoteInput(body: _appended(existing.body, captured)),
    );
  }

  Future<Note?> _findQuickNote(ProfileId profileId) async {
    final List<Note> matches = await notes.findByNormalizedTitle(
      profileId,
      normalizeNoteTitle(NoteQuickCaptureContract.quickNoteTitle),
    );
    if (matches.isEmpty) {
      return null;
    }
    Note oldest = matches.first;
    for (final Note candidate in matches.skip(1)) {
      if (candidate.createdAtUtc < oldest.createdAtUtc) {
        oldest = candidate;
      }
    }
    return oldest;
  }

  /// Markdown-safe append: a blank line between entries so consecutive captures
  /// stay separate paragraphs instead of merging into one run-on line.
  static String _appended(String body, String captured) {
    final String existing = body.trimRight();
    if (existing.isEmpty) {
      return captured;
    }
    return '$existing\n\n$captured';
  }
}
