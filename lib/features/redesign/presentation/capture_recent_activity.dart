/// The persistent **Undo creation** surface (`UXR-CAP-008`).
///
/// Because the transient capture notice times out after 8 s, each committed
/// capture also leaves a persistent, session-scoped Undo-creation entry that
/// stays reachable in Recent Activity (and the created task's overflow) until
/// the entry is undone or a later command changes/deletes that task. Every
/// entry names the task and invokes the *same* canonical superseding command
/// the notice used, so reversal never depends on reaching the timed notice.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/capture_undo_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/redesign/presentation/capture_undo_controller.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Opens the persistent Recent Activity sheet listing reversible captures
/// (`UXR-CAP-008`).
Future<void> showCaptureRecentActivitySheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (BuildContext sheetContext) => const CaptureRecentActivitySheet(),
  );
}

/// Lists the session's persistent Undo-creation entries, newest first, each
/// with a ≥48 dp **Undo creation of {name}** action (`UXR-CAP-008`).
final class CaptureRecentActivitySheet extends ConsumerWidget {
  const CaptureRecentActivitySheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final CaptureUndoController controller = ref.watch(
      captureUndoControllerProvider,
    );

    return SafeArea(
      child: ListenableBuilder(
        listenable: controller,
        builder: (BuildContext context, _) {
          final List<PersistentUndoEntry> entries = controller.entries;
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  ForgeSpacing.md,
                  ForgeSpacing.sm,
                  ForgeSpacing.md,
                  ForgeSpacing.xs,
                ),
                child: Semantics(
                  header: true,
                  child: Text(
                    l10n.captureRecentActivityTitle,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
              ),
              if (entries.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(ForgeSpacing.md),
                  child: Text(l10n.captureRecentActivityEmpty),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    itemCount: entries.length,
                    itemBuilder: (BuildContext context, int index) {
                      final PersistentUndoEntry entry = entries[index];
                      return _RecentActivityRow(
                        entry: entry,
                        controller: controller,
                      );
                    },
                  ),
                ),
              const SizedBox(height: ForgeSpacing.sm),
            ],
          );
        },
      ),
    );
  }
}

class _RecentActivityRow extends StatelessWidget {
  const _RecentActivityRow({required this.entry, required this.controller});

  final PersistentUndoEntry entry;
  final CaptureUndoController controller;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final String undoLabel = l10n.captureUndoCreation(entry.name);
    return ListTile(
      title: Text(entry.name),
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(
          minWidth: ForgeSizes.minimumInteractiveDimension,
          minHeight: ForgeSizes.minimumInteractiveDimension,
        ),
        child: TextButton(
          onPressed: () => unawaited(_undo(context)),
          child: Text(l10n.actionUndo),
        ),
      ),
      // The full accessible action names the task (`UXR-CAP-008`).
      subtitle: ExcludeSemantics(child: Text(undoLabel)),
    );
  }

  Future<void> _undo(BuildContext context) async {
    // Reversal refreshes the list via the controller's notifications; the
    // entry disappears on success (`UXR-CAP-008`).
    await controller.undoEntry(entry.taskId);
  }
}

/// A persistent **Undo creation** action for a single task's overflow menu
/// (`UXR-CAP-008`). Returns null when the task has no reachable entry (already
/// undone or superseded by a later command).
PopupMenuItem<VoidCallback>? captureUndoCreationMenuItem(
  BuildContext context,
  WidgetRef ref,
  TaskId taskId,
) {
  final CaptureUndoController controller = ref.read(
    captureUndoControllerProvider,
  );
  if (!controller.hasEntry(taskId)) {
    return null;
  }
  final PersistentUndoEntry entry = controller.entries.firstWhere(
    (PersistentUndoEntry e) => e.taskId == taskId,
  );
  final String label = context.l10n.captureUndoCreation(entry.name);
  return PopupMenuItem<VoidCallback>(
    value: () => unawaited(controller.undoEntry(taskId)),
    child: Text(label),
  );
}
