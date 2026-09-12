/// Everything about a note that is not writing it (R-NOTE-001, UXR-SCR-005).
///
/// ## Why this exists
///
/// The note editor put its title row, save button, status chip, edit/preview
/// switch, an attachment-sync notice, the whole attachment section AND a
/// formatting toolbar above the text field. On a phone that left the writing area
/// in the bottom third of the screen — the one thing the screen is for got the
/// least space.
///
/// So the editor keeps writing, and everything else moves behind one gear icon.
/// This sheet holds it: linked items, files, and the toggle for formatting tools.
///
/// ## The formatting toggle is the important one
///
/// Off by default. A plain page is the right default for a note; someone who wants
/// bold, lists, links and code turns them on once and the preference follows them
/// to their other devices, because it rides on the already-replicated appearance
/// row rather than being device-local.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/presentation/attachment_section.dart';
import 'package:forge/features/notes/presentation/note_link_section.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Opens the note options sheet.
///
/// A bottom sheet rather than a dialog: it is a container of sections, some of
/// which (files, links) grow, and a phone-height dialog with a scrolling body is
/// a worse version of the same thing.
Future<void> showNoteOptionsSheet(
  BuildContext context, {
  required String noteId,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (BuildContext sheetContext) => _NoteOptionsSheet(noteId: noteId),
);

final class _NoteOptionsSheet extends ConsumerWidget {
  const _NoteOptionsSheet({required this.noteId});

  final String noteId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);

    return SafeArea(
      child: ConstrainedBox(
        // Capped so the sheet never becomes a full-screen takeover; the note stays
        // visible behind it, which is what makes this feel like options rather
        // than a separate screen.
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            ForgeSpacing.md,
            0,
            ForgeSpacing.md,
            ForgeSpacing.md,
          ),
          shrinkWrap: true,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      l10n.noteOptionsTitle,
                      style: theme.textTheme.titleLarge,
                    ),
                  ),
                ),
                TextButton(
                  key: const Key('note-options-done'),
                  onPressed: () => Navigator.of(context).pop(),
                  child: Text(l10n.noteOptionsDone),
                ),
              ],
            ),
            const SizedBox(height: ForgeSpacing.sm),

            // ---- Formatting tools -------------------------------------------
            Card(
              child: SwitchListTile(
                key: const Key('note-options-advanced'),
                value: ref.watch(advancedNoteFormattingProvider),
                onChanged: (bool enabled) => unawaited(
                  ref
                      .read(appearancePreferencesProvider.notifier)
                      .setAdvancedNoteFormatting(enabled),
                ),
                title: Text(l10n.noteOptionsAdvancedTitle),
                subtitle: Text(l10n.noteOptionsAdvancedBody),
                secondary: const Icon(Icons.text_format),
              ),
            ),
            const SizedBox(height: ForgeSpacing.md),

            // ---- Linked items -----------------------------------------------
            Semantics(
              header: true,
              child: Text(
                l10n.noteOptionsLinksTitle,
                style: theme.textTheme.titleSmall,
              ),
            ),
            const SizedBox(height: ForgeSpacing.xs),
            NoteLinkSection(noteId: noteId),
            const SizedBox(height: ForgeSpacing.md),

            // ---- Files ------------------------------------------------------
            Semantics(
              header: true,
              child: Text(
                l10n.noteOptionsFilesTitle,
                style: theme.textTheme.titleSmall,
              ),
            ),
            const SizedBox(height: ForgeSpacing.xs),
            AttachmentSection(noteId: noteId),
          ],
        ),
      ),
    );
  }
}
