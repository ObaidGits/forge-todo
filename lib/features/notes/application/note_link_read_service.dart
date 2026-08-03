import 'package:forge/core/domain/id.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';

/// A note that references a given entity, resolved to a display title for the
/// backlinks surface (R-NOTE-002).
///
/// Only *live* notes appear as backlinks — a trashed note keeps its stored
/// `entity_links` row (so restore is lossless) but is not shown as an inbound
/// reference until it is live again.
final class NoteBacklink {
  const NoteBacklink({
    required this.noteId,
    required this.title,
    required this.linkedAtUtc,
  });

  final NoteId noteId;
  final String title;
  final int linkedAtUtc;
}

/// Additive read facade for note→entity links and their reverse navigation
/// (R-NOTE-002).
///
/// This is a pure query surface layered over the active local generation (the
/// client source of truth, design.md §8); it performs no writes. Durable link
/// creation/removal flows only through `NoteCommandService.linkEntity` /
/// `unlinkEntity`. Backlink reads are profile-scoped, so a cross-profile target
/// can never surface another profile's notes (R-GEN-002).
abstract interface class NoteLinkReadService {
  /// The entity links a note owns — the tasks/goals/roadmaps/Learning
  /// Resources/habits/workouts it references — ordered deterministically.
  Future<List<NoteEntityLink>> linksOf(ProfileId profileId, NoteId noteId);

  /// The live notes that reference the entity `(targetType, targetId)` — the
  /// backlinks shown on that entity's detail screen. Returns the empty list
  /// when nothing links to it.
  Future<List<NoteBacklink>> backlinks(
    ProfileId profileId,
    String targetType,
    String targetId,
  );
}
