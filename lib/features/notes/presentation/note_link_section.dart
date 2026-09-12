import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/routing/canonical_route.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/presentation/link_target_picker.dart';
import 'package:forge/features/notes/presentation/note_labels.dart';
import 'package:forge/features/notes/presentation/note_link_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The note-side surface for managing a note's links to other entities
/// (task/goal/roadmap/Learning Resource/habit/workout) (R-NOTE-002).
///
/// It lists the note's committed links (empty-state when none), lets the user
/// add one through the [LinkTargetPicker], and remove one. Every mutation flows
/// through [NoteLinkActionsController] with committed-result discipline: the
/// list refreshes only on a committed change, and a failure — including the
/// cross-profile `note.entity_target_not_found` rejection (R-GEN-002) — leaves
/// the list unchanged and shows a localized recoverable message. All copy is
/// localized (context.l10n).
final class NoteLinkSection extends ConsumerWidget {
  const NoteLinkSection({required this.noteId, super.key});

  final String noteId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    ref.listen<NoteLinkFeedback>(noteLinkActionsProvider, (
      _,
      NoteLinkFeedback next,
    ) {
      switch (next) {
        case NoteLinkFeedbackLinked():
          showForgeMessage(context, l10n.noteLinkAdded);
        case NoteLinkFeedbackUnlinked():
          showForgeMessage(context, l10n.noteLinkRemoved);
        case NoteLinkFeedbackError(failure: final failure):
          // Blocking: a failed link must not vanish before it is read.
          showForgeMessage(
            context,
            NoteLabels.linkFailure(l10n, failure.code),
            tier: ForgeMessageTier.blocking,
          );
        case NoteLinkFeedbackNone():
          break;
      }
      ref.read(noteLinkActionsProvider.notifier).dismiss();
    });

    final AsyncValue<List<NoteEntityLink>> links = ref.watch(
      noteEntityLinksProvider(noteId),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  l10n.noteLinksHeading,
                  style: theme.textTheme.titleMedium,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: () => unawaited(_addLink(context, ref)),
              icon: const Icon(Icons.add_link),
              label: Text(l10n.noteLinkAdd),
            ),
          ],
        ),
        const SizedBox(height: ForgeSpacing.xs),
        links.when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: ForgeSpacing.sm),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (Object error, _) => Text(l10n.errorUnexpected),
          data: (List<NoteEntityLink> items) {
            if (items.isEmpty) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.xs),
                child: Text(
                  l10n.noteLinksEmpty,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              );
            }
            return Column(
              children: <Widget>[
                for (final NoteEntityLink link in items)
                  _LinkTile(
                    key: ValueKey<String>('note-link-${link.id}'),
                    noteId: noteId,
                    link: link,
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Future<void> _addLink(BuildContext context, WidgetRef ref) async {
    final NoteLinkTargetCandidate? candidate = await LinkTargetPicker.show(
      context,
    );
    if (candidate == null) {
      return;
    }
    await ref
        .read(noteLinkActionsProvider.notifier)
        .link(
          noteId: noteId,
          targetType: candidate.targetType,
          targetId: candidate.targetId,
        );
  }
}

final class _LinkTile extends ConsumerWidget {
  const _LinkTile({required this.noteId, required this.link, super.key});

  final String noteId;
  final NoteEntityLink link;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final String typeLabel = NoteLabels.targetType(l10n, link.targetType);
    final String? route = CanonicalRoute.forEntity(
      link.targetType,
      link.targetId,
    );
    // The subtitle used to be the raw target uuid, which told the user nothing
    // about what the note was linked to and made every row look identical. The
    // type is the meaningful label, so it leads; the id is not shown at all.
    // Resolving each target's *title* here needs a by-id read the link read
    // service does not expose yet, so the row states the type and navigates to
    // the target rather than printing an identifier at the user.
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.link),
      title: Text(typeLabel),
      subtitle: Text(
        route == null
            ? l10n.noteLinkTargetUnavailable
            : l10n.noteLinkOpenTarget(typeLabel),
      ),
      onTap: route == null ? null : () => context.push(route),
      trailing: IconButton(
        icon: const Icon(Icons.link_off),
        tooltip: l10n.noteLinkRemove,
        onPressed: () => unawaited(
          ref
              .read(noteLinkActionsProvider.notifier)
              .unlink(
                noteId: noteId,
                targetType: link.targetType,
                targetId: link.targetId,
              ),
        ),
      ),
    );
  }
}
