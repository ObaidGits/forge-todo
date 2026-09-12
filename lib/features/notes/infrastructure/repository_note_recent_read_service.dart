/// Adapts the notes repository to the exported recent-note contract
/// (R-WIDGET-001).
///
/// Lives in infrastructure because it touches [NoteRepository]. The widgets
/// feature composes only [NoteRecentReadContract], so it never learns that notes
/// have bodies, tags, ranks or a trash state.
library;

import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/application/note_recent_read_contract.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_repository.dart';

final class RepositoryNoteRecentReadService implements NoteRecentReadContract {
  const RepositoryNoteRecentReadService({
    required this.notes,
    this.untitledFallback = 'Untitled note',
  });

  final NoteRepository notes;

  /// Shown when a note has no title. A widget row with an empty title reads as a
  /// rendering bug, so the absence is named instead of left blank.
  final String untitledFallback;

  @override
  Future<List<RecentNoteView>> recentNotes({
    required ProfileId profileId,
    int limit = 3,
  }) async {
    if (limit <= 0) {
      return const <RecentNoteView>[];
    }
    // `NoteViewKind.all` is already "non-archived, non-deleted, pinned first
    // then by recency" — the same order the notes list shows, so the widget and
    // the app agree about what "most recent" means.
    final List<Note> found = await notes.view(profileId, NoteViewKind.all);
    return found
        .take(limit)
        .map(
          (Note note) => RecentNoteView(
            noteId: note.id.value,
            title: note.title.trim().isEmpty
                ? untitledFallback
                : note.title.trim(),
            preview: _preview(note.body),
          ),
        )
        .toList(growable: false);
  }

  /// A single-line excerpt: the first non-empty line, with Markdown heading and
  /// list markers dropped so a glance shows words rather than punctuation.
  static String? _preview(String body) {
    for (final String raw in body.split('\n')) {
      final String line = raw
          .replaceFirst(RegExp(r'^\s*#{1,6}\s+'), '')
          .replaceFirst(RegExp(r'^\s*[-*+]\s+(\[[ xX]\]\s*)?'), '')
          .replaceFirst(RegExp(r'^\s*>\s+'), '')
          .trim();
      if (line.isNotEmpty) {
        return line;
      }
    }
    return null;
  }
}
