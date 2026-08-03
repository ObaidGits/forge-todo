import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Maps stable note failure codes to localized, presentation-safe strings so a
/// technical code never leaks to the UI (ux-design §12).
abstract final class NoteLabels {
  static String failure(AppLocalizations l10n, String code) => switch (code) {
    'note.not_found' => l10n.errorNoteNotFound,
    'notes.unavailable' => l10n.notesUnavailable,
    _ when code.startsWith('note.') => l10n.errorNoteInvalid,
    _ => l10n.errorUnexpected,
  };

  /// The localized display label for a note→entity link target type
  /// (R-NOTE-002). The internal `course` wire value surfaces as the user-facing
  /// "Learning resource" (R-LEARN-001).
  static String targetType(AppLocalizations l10n, String type) =>
      switch (type) {
        NoteEntityTargetType.task => l10n.noteLinkTypeTask,
        NoteEntityTargetType.goal => l10n.noteLinkTypeGoal,
        NoteEntityTargetType.roadmap => l10n.noteLinkTypeRoadmap,
        NoteEntityTargetType.learningResource =>
          l10n.noteLinkTypeLearningResource,
        NoteEntityTargetType.habit => l10n.noteLinkTypeHabit,
        NoteEntityTargetType.workout => l10n.noteLinkTypeWorkout,
        _ => type,
      };

  /// Maps a link/unlink failure code to a localized, recoverable message. A
  /// target that does not resolve under the active profile — including a
  /// cross-profile id (R-GEN-002) or a target type whose feature is not present
  /// yet — is reported as "not available in this profile" rather than an error
  /// code; the link list is left unchanged by the caller.
  static String linkFailure(AppLocalizations l10n, String code) =>
      switch (code) {
        'note.entity_target_not_found' => l10n.noteLinkTargetUnavailable,
        'note.entity_target_type_unavailable' => l10n.noteLinkTargetUnavailable,
        'note.entity_target_type_unknown' => l10n.noteLinkTargetUnavailable,
        'note.not_found' => l10n.errorNoteNotFound,
        'notes.unavailable' => l10n.notesUnavailable,
        _ => l10n.noteLinkFailed,
      };
}
