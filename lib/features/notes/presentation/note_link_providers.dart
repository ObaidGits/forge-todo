import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_command_service.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';

// ---------------------------------------------------------------------------
// Composition seams for the note→entity linking surface (R-NOTE-002).
//
// The notes feature depends only on its own domain/application contracts and a
// small candidate-search seam, never another feature's infrastructure
// (design.md §4). Defaults keep the app honest before wiring: the read service
// is null and the target search yields nothing, so the UI shows an honest
// unavailable/empty state rather than pretending.
// ---------------------------------------------------------------------------

/// The additive read facade for a note's outgoing links and an entity's
/// backlinks (R-NOTE-002). Null until wired by the composition root.
final Provider<NoteLinkReadService?> noteLinkReadServiceProvider =
    Provider<NoteLinkReadService?>((Ref ref) => null);

/// A concrete link target offered by the picker: a same-profile entity of one
/// of the six [NoteEntityTargetType] values, with a display title.
final class NoteLinkTargetCandidate {
  const NoteLinkTargetCandidate({
    required this.targetType,
    required this.targetId,
    required this.title,
  });

  final String targetType;
  final String targetId;
  final String title;
}

/// A request for candidate targets of one [targetType] matching free-text
/// [query]. An empty query means "recent/any" and MAY still return candidates.
final class NoteLinkTargetQuery {
  const NoteLinkTargetQuery({required this.targetType, required this.query});

  final String targetType;
  final String query;
}

/// Resolves candidate link targets for the picker. Kept a function seam (like
/// `notesLinkLauncherProvider`) so the notes feature never reaches into another
/// feature's read model directly; the composition root wires it to the unified
/// search index. Returns candidates already scoped to the active profile.
typedef NoteLinkTargetSearch =
    Future<List<NoteLinkTargetCandidate>> Function(NoteLinkTargetQuery request);

/// The candidate-target search seam. Default returns nothing, so the picker
/// shows an honest "no matches" state until the app wires real search.
final Provider<NoteLinkTargetSearch?> noteLinkTargetSearchProvider =
    Provider<NoteLinkTargetSearch?>((Ref ref) => null);

/// The links a note owns (its referenced entities), keyed by note id
/// (R-NOTE-002). Auto-disposes with the editor route.
final noteEntityLinksProvider = FutureProvider.autoDispose
    .family<List<NoteEntityLink>, String>((Ref ref, String noteId) async {
      final ProfileId? profile = ref.watch(notesProfileProvider);
      final NoteLinkReadService? reads = ref.watch(noteLinkReadServiceProvider);
      if (profile == null || reads == null) {
        return const <NoteEntityLink>[];
      }
      return reads.linksOf(profile, NoteId(noteId));
    });

/// A `(targetType, targetId)` pair identifying the entity whose backlinks are
/// requested. A value type so the family key has stable equality.
final class BacklinkTarget {
  const BacklinkTarget({required this.targetType, required this.targetId});

  final String targetType;
  final String targetId;

  @override
  bool operator ==(Object other) =>
      other is BacklinkTarget &&
      other.targetType == targetType &&
      other.targetId == targetId;

  @override
  int get hashCode => Object.hash(targetType, targetId);
}

/// The live notes that reference a given entity — the backlinks shown on that
/// entity's detail screen (R-NOTE-002). Empty when none link to it.
final backlinksProvider = FutureProvider.autoDispose
    .family<List<NoteBacklink>, BacklinkTarget>((
      Ref ref,
      BacklinkTarget target,
    ) async {
      final ProfileId? profile = ref.watch(notesProfileProvider);
      final NoteLinkReadService? reads = ref.watch(noteLinkReadServiceProvider);
      if (profile == null || reads == null) {
        return const <NoteBacklink>[];
      }
      return reads.backlinks(profile, target.targetType, target.targetId);
    });

/// Transient feedback from the most recent link/unlink action.
sealed class NoteLinkFeedback {
  const NoteLinkFeedback();
}

final class NoteLinkFeedbackNone extends NoteLinkFeedback {
  const NoteLinkFeedbackNone();
}

final class NoteLinkFeedbackLinked extends NoteLinkFeedback {
  const NoteLinkFeedbackLinked();
}

final class NoteLinkFeedbackUnlinked extends NoteLinkFeedback {
  const NoteLinkFeedbackUnlinked();
}

final class NoteLinkFeedbackError extends NoteLinkFeedback {
  const NoteLinkFeedbackError(this.failure);
  final Failure failure;
}

const Failure _unavailableFailure = Failure(
  kind: FailureKind.unavailableCapability,
  code: 'notes.unavailable',
  safeMessageKey: 'error.capability',
  retryable: false,
);

/// Orchestrates note→entity link/unlink over the durable command contract with
/// committed-result discipline (R-GEN-005): success is emitted only on a
/// committed `Success`, and a `Failure` — including the cross-profile
/// `note.entity_target_not_found` outcome (R-GEN-002) — leaves the link list
/// unchanged and surfaces a localized recoverable message. The controller holds
/// no business rules; rejection happens in the writing transaction.
final class NoteLinkActionsController extends Notifier<NoteLinkFeedback> {
  @override
  NoteLinkFeedback build() => const NoteLinkFeedbackNone();

  void dismiss() => state = const NoteLinkFeedbackNone();

  CommandId _id() => ref.read(notesCommandIdFactoryProvider)();
  ProfileId? get _profile => ref.read(notesProfileProvider);
  NoteCommandService? get _commands => ref.read(notesCommandServiceProvider);

  /// Links [noteId] to `(targetType, targetId)` and refreshes the note's link
  /// list on success. Returns the committed result so callers can react.
  Future<Result<CommittedCommandResult>> link({
    required String noteId,
    required String targetType,
    required String targetId,
  }) async {
    final NoteCommandService? commands = _commands;
    final ProfileId? profile = _profile;
    if (commands == null || profile == null) {
      state = const NoteLinkFeedbackError(_unavailableFailure);
      return const Failed<CommittedCommandResult>(_unavailableFailure);
    }
    final Result<CommittedCommandResult> result = await commands.linkEntity(
      commandId: _id(),
      profileId: profile,
      noteId: NoteId(noteId),
      targetType: targetType,
      targetId: targetId,
    );
    switch (result) {
      case Success<CommittedCommandResult>():
        ref.invalidate(noteEntityLinksProvider(noteId));
        ref.invalidate(
          backlinksProvider(
            BacklinkTarget(targetType: targetType, targetId: targetId),
          ),
        );
        state = const NoteLinkFeedbackLinked();
      case Failed<CommittedCommandResult>(failure: final Failure f):
        // The link list is left unchanged; the caller keeps its state.
        state = NoteLinkFeedbackError(f);
    }
    return result;
  }

  /// Removes the link from [noteId] to `(targetType, targetId)`.
  Future<Result<CommittedCommandResult>> unlink({
    required String noteId,
    required String targetType,
    required String targetId,
  }) async {
    final NoteCommandService? commands = _commands;
    final ProfileId? profile = _profile;
    if (commands == null || profile == null) {
      state = const NoteLinkFeedbackError(_unavailableFailure);
      return const Failed<CommittedCommandResult>(_unavailableFailure);
    }
    final Result<CommittedCommandResult> result = await commands.unlinkEntity(
      commandId: _id(),
      profileId: profile,
      noteId: NoteId(noteId),
      targetType: targetType,
      targetId: targetId,
    );
    switch (result) {
      case Success<CommittedCommandResult>():
        ref.invalidate(noteEntityLinksProvider(noteId));
        ref.invalidate(
          backlinksProvider(
            BacklinkTarget(targetType: targetType, targetId: targetId),
          ),
        );
        state = const NoteLinkFeedbackUnlinked();
      case Failed<CommittedCommandResult>(failure: final Failure f):
        state = NoteLinkFeedbackError(f);
    }
    return result;
  }
}

final NotifierProvider<NoteLinkActionsController, NoteLinkFeedback>
noteLinkActionsProvider =
    NotifierProvider<NoteLinkActionsController, NoteLinkFeedback>(
      NoteLinkActionsController.new,
    );
