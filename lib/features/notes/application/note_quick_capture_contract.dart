/// The exported notes contract for capture that originates outside the app
/// (R-WIDGET-001, R-NOTE-001).
///
/// ## Why a single destination note
///
/// A home-screen capture has no editor, no title field, and no place to choose
/// where the text should land. Creating a brand-new note per capture would turn
/// a week of one-line thoughts into forty untitled notes, which is worse than
/// not capturing at all.
///
/// So every widget capture appends to **one** note, titled [quickNoteTitle].
/// It is created on the first capture rather than seeded for every user, because
/// a note nobody asked for is clutter, and a note that appears only once you use
/// the feature is a record of something you actually did. From then on it is an
/// ordinary note: rename it, move it, archive it, split it up. Forge re-creates
/// it only if a later capture finds none.
///
/// ## Why the widgets feature cannot do this itself
///
/// Appending needs the note's current body, a durable command, and title
/// normalization — all notes-feature concerns. A cross-feature caller may only
/// reach an application contract (design.md §4), so this is the seam, and it is
/// the narrowest one that works: hand over text, get back a committed result.
library;

import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';

/// Appends externally captured text to the profile's Quick Note.
abstract interface class NoteQuickCaptureContract {
  /// The title of the single note every widget capture appends to.
  ///
  /// Deliberately the same words the widget shows, so a user who captures from
  /// the home screen can find the result by looking for what they tapped.
  static const String quickNoteTitle = 'Quick Note';

  /// Appends [text] to the profile's Quick Note, creating that note when the
  /// profile has none.
  ///
  /// [commandId] makes the append idempotent: a re-delivered capture (the widget
  /// broadcast is retried by the OS work queue) commits once and replays the
  /// same receipt rather than duplicating the line.
  ///
  /// Returns a failure when [text] is blank after trimming — an empty capture is
  /// not a note, and silently committing nothing would report success for work
  /// that did not happen.
  Future<Result<CommittedCommandResult>> appendToQuickNote({
    required CommandId commandId,
    required ProfileId profileId,
    required String text,
  });
}
