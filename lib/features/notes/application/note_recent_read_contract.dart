/// The exported notes contract for glanceable recent-note reads (R-WIDGET-001).
///
/// The Quick Note home-screen widget has to show the user's most recent note, but
/// a widget cannot open the encrypted database and the widgets feature may not
/// import the notes domain or its repositories — cross-feature reads must go
/// through an application contract (design.md §4).
///
/// This is that contract, and it is deliberately the narrowest thing that works:
/// an id and a short preview. No body, no tags, no links. A widget snapshot is
/// redacted or truncated downstream anyway, so handing over more would only widen
/// what a shared container could ever leak.
library;

import 'package:forge/core/domain/id.dart';

/// A single glanceable note for a widget surface.
final class RecentNoteView {
  const RecentNoteView({
    required this.noteId,
    required this.title,
    this.preview,
  });

  /// The note's opaque id, used to open `/notes/<id>` from a widget tap.
  final String noteId;

  /// The note's display title. Never empty — an untitled note is given a
  /// caller-side fallback rather than rendering a blank row.
  final String title;

  /// A short single-line excerpt of the body, or null when the note is empty.
  final String? preview;
}

/// Reads the most recently touched notes for a glanceable surface.
abstract interface class NoteRecentReadContract {
  /// The [limit] most recently updated, non-archived notes for [profileId],
  /// newest first. Returns an empty list when the profile has no notes.
  ///
  /// A pure read: surfacing a note never marks it seen or touches its
  /// `updated_at`, so a widget refresh cannot reorder the user's own list.
  Future<List<RecentNoteView>> recentNotes({
    required ProfileId profileId,
    int limit = 3,
  });
}
