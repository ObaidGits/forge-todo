import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_repository.dart';
import 'package:forge/features/notes/presentation/note_labels.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The accessible, adaptive notes list migrated to the Forge Foundry composed
/// anatomy (`UXR-SCR-005`, `UXR-STA-001`).
///
/// The list composes a semantic heading with a live count, the title-first
/// capture control, the All/Pinned/Archived/Trash view chips, and a virtualized
/// row list — falling back to the shared [StateView] for the populated-absent
/// states (empty, loading, command failure, capability-unavailable). Because
/// every read is reconstructed from the local generation, cached rows stay
/// visible offline and are never replaced by an empty error screen
/// (`UXR-STA-002`). Rows show the title (or "Untitled note"), the last-edited
/// time, an excerpt, the Life Area, and the pinned/archived/trash lifecycle
/// state with the existing pin/archive/delete controls preserved unchanged
/// (Tranche A foundation; their visual migration is Tranche B).
final class NoteListScreen extends ConsumerWidget {
  const NoteListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final AsyncValue<List<Note>> notes = ref.watch(noteListProvider);
    final NoteViewKind view = ref.watch(noteViewProvider);
    final bool configured = ref.watch(notesConfiguredProvider);

    ref.listen<NoteFeedback>(noteActionsProvider, (_, NoteFeedback next) {
      _handleFeedback(context, ref, next);
    });

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _NotesHeader(
          count: notes.maybeWhen(
            data: (List<Note> list) => configured ? list.length : null,
            orElse: () => null,
          ),
          onCreate: configured ? () => _createNote(context, ref) : null,
        ),
        const SizedBox(height: ForgeSpacing.xs),
        _ViewChips(view: view),
        const Divider(height: 1),
        Expanded(
          child: notes.when(
            loading: () => StateView(
              autofocus: false,
              state: StateViewState(
                kind: StateViewKind.loading,
                title: l10n.notesTitle,
                explanation: l10n.notesListLabel,
              ),
              intents: const _NoopStateIntents(),
            ),
            error: (Object error, _) => StateView(
              autofocus: false,
              state: StateViewState(
                kind: StateViewKind.error,
                title: l10n.errorTitle,
                explanation: l10n.errorUnexpected,
                primaryActionLabel: l10n.actionRetry,
              ),
              intents: _StateIntents(
                onPrimary: () => ref.read(noteListProvider.notifier).reload(),
              ),
            ),
            data: (List<Note> list) =>
                _buildData(context, ref, view, list, configured: configured),
          ),
        ),
      ],
    );
  }

  Widget _buildData(
    BuildContext context,
    WidgetRef ref,
    NoteViewKind view,
    List<Note> list, {
    required bool configured,
  }) {
    final AppLocalizations l10n = context.l10n;
    if (!configured) {
      // The notes stack is not wired: an honest capability-unavailable state
      // (`UXR-STA-001`, `UXR-STA-004`), never a bare empty list.
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.permission,
          title: l10n.notesTitle,
          explanation: l10n.notesUnavailable,
        ),
        intents: const _NoopStateIntents(),
      );
    }
    if (list.isEmpty) {
      // Empty view as a prompt to act (`E3`, `UXR-STA-003`): a forge-voice
      // title, one line saying what the view is *for*, and — where a create
      // path exists — that create path as the single primary action.
      final bool canCreate = view != NoteViewKind.trash;
      return StateView(
        autofocus: false,
        state: StateViewState(
          kind: StateViewKind.empty,
          title: _emptyMessage(l10n, view),
          explanation: _emptyBody(l10n, view),
          primaryActionLabel: canCreate ? l10n.noteEmptyCreateAction : null,
        ),
        intents: _StateIntents(
          onPrimary: canCreate ? () => _createNote(context, ref) : null,
        ),
      );
    }
    return _NoteList(view: view, notes: list);
  }

  Future<void> _createNote(BuildContext context, WidgetRef ref) async {
    final AppLocalizations l10n = context.l10n;
    final String? title = await _promptTitle(context, l10n);
    if (title == null || title.trim().isEmpty) {
      return;
    }
    final String? id = await ref
        .read(noteActionsProvider.notifier)
        .create(title: title.trim());
    if (id != null && context.mounted) {
      unawaited(context.push('/notes/$id'));
    }
  }

  Future<String?> _promptTitle(BuildContext context, AppLocalizations l10n) =>
      showDialog<String>(
        context: context,
        builder: (BuildContext context) => const _TitlePromptDialog(),
      );

  String _emptyMessage(AppLocalizations l10n, NoteViewKind view) =>
      switch (view) {
        NoteViewKind.all => l10n.notesEmptyAll,
        NoteViewKind.pinned => l10n.notesEmptyPinned,
        NoteViewKind.archived => l10n.notesEmptyArchived,
        NoteViewKind.trash => l10n.notesEmptyTrash,
      };

  /// The one line explaining what each view is for (`E3`).
  String _emptyBody(AppLocalizations l10n, NoteViewKind view) => switch (view) {
    NoteViewKind.all => l10n.notesEmptyAllBody,
    NoteViewKind.pinned => l10n.notesEmptyPinnedBody,
    NoteViewKind.archived => l10n.notesEmptyArchivedBody,
    NoteViewKind.trash => l10n.notesEmptyTrashBody,
  };

  void _handleFeedback(
    BuildContext context,
    WidgetRef ref,
    NoteFeedback feedback,
  ) {
    final AppLocalizations l10n = context.l10n;
    final ScaffoldMessengerState messenger = ScaffoldMessenger.of(context);
    switch (feedback) {
      case NoteFeedbackNone():
        return;
      case NoteFeedbackUndo(offer: final NoteUndo offer):
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(l10n.noteUndoDeleted),
            action: SnackBarAction(
              label: l10n.actionUndo,
              onPressed: () => unawaited(offer.undo()),
            ),
          ),
        );
      case NoteFeedbackError(failure: final failure):
        messenger.showSnackBar(
          SnackBar(content: Text(NoteLabels.failure(l10n, failure.code))),
        );
    }
    ref.read(noteActionsProvider.notifier).dismiss();
  }
}

/// The composed heading: a semantic title with a live count and the title-first
/// capture control (`UXR-SCR-005`).
final class _NotesHeader extends StatelessWidget {
  const _NotesHeader({required this.count, required this.onCreate});

  final int? count;
  final VoidCallback? onCreate;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.sm,
        ForgeSpacing.md,
        0,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: <Widget>[
          Expanded(
            // Opening the route moves focus to its heading before its content
            // (`UXR-A11Y-003`, `UXR-SCR-001` (a)).
            child: ForgeHeadingFocus(
              debugLabel: 'notes-heading',
              child: Text(
                count == null
                    ? l10n.notesListHeading
                    : '${l10n.notesListHeading} ($count)',
                style: theme.textTheme.titleLarge,
              ),
            ),
          ),
          const SizedBox(width: ForgeSpacing.sm),
          FilledButton.icon(
            onPressed: onCreate,
            icon: const Icon(Icons.add),
            label: Text(l10n.noteNew),
          ),
        ],
      ),
    );
  }
}

final class _NoteList extends StatelessWidget {
  const _NoteList({required this.view, required this.notes});

  final NoteViewKind view;
  final List<Note> notes;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return FocusTraversalGroup(
      child: Semantics(
        label: l10n.notesListLabel,
        child: ListView.separated(
          restorationId: 'content-notes-${view.name}',
          padding: const EdgeInsets.symmetric(
            horizontal: ForgeSpacing.xs,
            vertical: ForgeSpacing.xs,
          ),
          itemCount: notes.length,
          separatorBuilder: (_, _) => const SizedBox(height: ForgeSpacing.xxs),
          itemBuilder: (BuildContext context, int index) {
            final Note note = notes[index];
            return ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: ForgeSizes.readableContentMaxWidth,
              ),
              child: _NoteTile(
                key: ValueKey<String>('note-${note.id.value}'),
                note: note,
                trashed: view == NoteViewKind.trash,
              ),
            );
          },
        ),
      ),
    );
  }
}

final class _ViewChips extends ConsumerWidget {
  const _ViewChips({required this.view});

  final NoteViewKind view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.md),
      child: Row(
        children: <Widget>[
          for (final (NoteViewKind kind, String label)
              in <(NoteViewKind, String)>[
                (NoteViewKind.all, l10n.noteViewAll),
                (NoteViewKind.pinned, l10n.noteViewPinned),
                (NoteViewKind.archived, l10n.noteViewArchived),
                (NoteViewKind.trash, l10n.noteViewTrash),
              ])
            Padding(
              padding: const EdgeInsetsDirectional.only(end: ForgeSpacing.xs),
              child: ChoiceChip(
                label: Text(label),
                selected: view == kind,
                onSelected: (_) =>
                    ref.read(noteViewProvider.notifier).set(kind),
              ),
            ),
        ],
      ),
    );
  }
}

final class _NoteTile extends ConsumerWidget {
  const _NoteTile({required this.note, required this.trashed, super.key});

  final Note note;
  final bool trashed;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final NoteActionsController actions = ref.read(
      noteActionsProvider.notifier,
    );
    final String? areaName = _areaName(ref);
    final String title = note.title.trim().isEmpty
        ? l10n.noteUntitled
        : note.title;

    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        isThreeLine: _excerpt(note.body) != null,
        title: Text(title),
        subtitle: _subtitle(context, l10n, theme, areaName),
        onTap: trashed ? null : () => context.push('/notes/${note.id.value}'),
        trailing: trashed
            ? IconButton(
                icon: const Icon(Icons.restore_from_trash),
                tooltip: l10n.noteRestore,
                onPressed: () => unawaited(actions.restore(note.id.value)),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  IconButton(
                    icon: Icon(
                      note.pinned ? Icons.push_pin : Icons.push_pin_outlined,
                    ),
                    tooltip: note.pinned ? l10n.noteUnpin : l10n.notePin,
                    onPressed: () => unawaited(
                      actions.setPinned(note.id.value, pinned: !note.pinned),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      note.isArchived
                          ? Icons.unarchive_outlined
                          : Icons.archive_outlined,
                    ),
                    tooltip: note.isArchived
                        ? l10n.noteUnarchive
                        : l10n.noteArchive,
                    onPressed: () => unawaited(
                      actions.setArchived(
                        note.id.value,
                        archived: !note.isArchived,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: l10n.noteDelete,
                    onPressed: () =>
                        unawaited(actions.softDelete(note.id.value)),
                  ),
                ],
              ),
      ),
    );
  }

  Widget? _subtitle(
    BuildContext context,
    AppLocalizations l10n,
    ThemeData theme,
    String? areaName,
  ) {
    final String? excerpt = _excerpt(note.body);
    final List<String> meta = <String>[
      l10n.noteRowModified(_formatModified(context)),
      if (areaName != null) l10n.noteRowArea(areaName),
    ];
    final List<String> badges = <String>[
      if (note.pinned) l10n.notePinnedBadge,
      if (note.isArchived) l10n.noteArchivedBadge,
      if (note.isDeleted) l10n.noteDeletedBadge,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (excerpt != null)
          Text(
            excerpt,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        Text(
          meta.join(' · '),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (badges.isNotEmpty)
          Text(
            badges.join(' · '),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }

  // Reads the Life Area display name for this note from the wired area options,
  // if any. The name is decorative metadata; the opaque area id stays canonical.
  String? _areaName(WidgetRef ref) {
    final List<NoteAreaOption> options = ref.read(notesAreaOptionsProvider);
    for (final NoteAreaOption option in options) {
      if (option.id == note.lifeAreaId) {
        return option.name;
      }
    }
    return null;
  }

  String _formatModified(BuildContext context) {
    final DateTime local = DateTime.fromMicrosecondsSinceEpoch(
      note.updatedAtUtc,
      isUtc: true,
    ).toLocal();
    return context.materialL10n.formatMediumDate(local);
  }

  static String? _excerpt(String body) {
    for (final String line in body.split('\n')) {
      final String trimmed = line.trim();
      if (trimmed.isNotEmpty) {
        return trimmed.length > 100 ? '${trimmed.substring(0, 100)}…' : trimmed;
      }
    }
    return null;
  }
}

/// A small stateful dialog that owns its title controller so the controller is
/// only disposed after the dialog route is fully gone (avoids using a disposed
/// controller during the pop animation).
final class _TitlePromptDialog extends StatefulWidget {
  const _TitlePromptDialog();

  @override
  State<_TitlePromptDialog> createState() => _TitlePromptDialogState();
}

class _TitlePromptDialogState extends State<_TitlePromptDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.noteCreateTitle),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(
          labelText: l10n.noteCreateTitleLabel,
          hintText: l10n.noteCreateTitleHint,
        ),
        onSubmitted: (String value) => Navigator.of(context).pop(value),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.noteCreate),
        ),
      ],
    );
  }
}

/// A [StateViewIntents] adapter over optional callbacks.
final class _StateIntents implements StateViewIntents {
  const _StateIntents({this.onPrimary});

  final VoidCallback? onPrimary;

  @override
  void primaryActionInvoked() => onPrimary?.call();

  @override
  void secondaryActionInvoked() {}
}

/// An inert [StateViewIntents] for states that offer no action.
final class _NoopStateIntents implements StateViewIntents {
  const _NoopStateIntents();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}
