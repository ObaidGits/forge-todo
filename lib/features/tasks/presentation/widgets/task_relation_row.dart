/// One relation row in the task editor: a label, the target's **title** (or
/// "None"), and the Choose/Clear affordances.
///
/// This replaces a `TextFormField` labelled "Parent task ID" / "Linked note ID".
/// Those asked a person to type a uuid — which nobody can do from memory — and a
/// malformed value was swallowed at submit, so the task saved successfully with
/// the relation quietly missing.
///
/// The title is resolved through the title seam, so an existing relation reads as
/// the thing it points at. When it cannot be resolved (the target was deleted, or
/// the seam is unwired) the row says the item is unavailable rather than falling
/// back to printing the identifier: an id on screen is never the useful answer.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/tasks/domain/task_relation.dart';
import 'package:forge/features/tasks/presentation/task_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A single optional-relation row.
final class TaskRelationRow extends ConsumerWidget {
  const TaskRelationRow({
    required this.label,
    required this.kind,
    required this.id,
    required this.onPick,
    required this.onClear,
    this.helperText,
    super.key,
  });

  /// The already-localized field label.
  final String label;

  /// Which relation this row edits.
  final TaskRelationKind kind;

  /// The currently-set target id, or null when unset. Never rendered.
  final String? id;

  /// Opens the picker. Null when the relation cannot be changed here.
  final VoidCallback? onPick;

  /// Clears the relation. Null when there is nothing to clear.
  final VoidCallback? onClear;

  /// Optional explanatory text below the row.
  final String? helperText;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String? current = id;
    final String value;
    if (current == null || current.isEmpty) {
      value = l10n.taskRelationNone;
    } else {
      final AsyncValue<String?> title = ref.watch(
        taskRelationTitleFamily('${kind.wire}|$current'),
      );
      value = switch (title) {
        AsyncData<String?>(value: final String? resolved) =>
          resolved ?? l10n.taskRelationUnresolved,
        AsyncError<String?>() => l10n.taskRelationUnresolved,
        _ => l10n.taskRelationResolving,
      };
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: theme.textTheme.labelLarge),
        const SizedBox(height: ForgeSpacing.xxs),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                value,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: current == null
                      ? theme.colorScheme.onSurfaceVariant
                      : theme.colorScheme.onSurface,
                ),
              ),
            ),
            if (onClear != null)
              IconButton(
                tooltip: l10n.taskRelationClear,
                icon: const Icon(Icons.clear),
                constraints: const BoxConstraints(
                  minWidth: ForgeSizes.minimumInteractiveDimension,
                  minHeight: ForgeSizes.minimumInteractiveDimension,
                ),
                onPressed: onClear,
              ),
            if (onPick != null)
              TextButton(
                onPressed: onPick,
                child: Text(
                  current == null
                      ? l10n.taskRelationChoose
                      : l10n.taskRelationChange,
                ),
              ),
          ],
        ),
        if (helperText != null)
          Text(
            helperText!,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}
