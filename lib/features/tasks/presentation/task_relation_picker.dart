/// Pickers for the task editor's two relations — parent task and linked note
/// (R-TASK-003, R-NOTE-002).
///
/// These replace two bare `TextFormField`s labelled "Parent task ID" and "Linked
/// note ID". Those asked a person to type or paste a uuid, which is not something
/// anyone can produce from memory, and a malformed value was swallowed at submit
/// so the task saved successfully with the relation quietly missing.
///
/// The picker searches by *title* and returns the id internally, so an identifier
/// never reaches the screen. An empty query lists recent items, because opening a
/// picker onto a blank box gives the user nothing to act on and no way to tell
/// whether the feature is broken or simply has no data.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/tasks/domain/task_relation.dart';
import 'package:forge/features/tasks/presentation/task_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A concrete relation target offered by the picker: the id that is persisted
/// plus the title the user actually recognises.
final class TaskRelationCandidate {
  const TaskRelationCandidate({required this.id, required this.title});

  final String id;
  final String title;
}

/// Opens the picker for [kind] and resolves to the chosen candidate, or null when
/// the user dismisses it.
Future<TaskRelationCandidate?> showTaskRelationPicker(
  BuildContext context, {
  required TaskRelationKind kind,
  String? excludeId,
}) {
  return showDialog<TaskRelationCandidate>(
    context: context,
    builder: (BuildContext context) =>
        _TaskRelationPicker(kind: kind, excludeId: excludeId),
  );
}

final class _TaskRelationPicker extends ConsumerStatefulWidget {
  const _TaskRelationPicker({required this.kind, this.excludeId});

  final TaskRelationKind kind;

  /// A candidate to hide — a task can never be its own parent.
  final String? excludeId;

  @override
  ConsumerState<_TaskRelationPicker> createState() =>
      _TaskRelationPickerState();
}

class _TaskRelationPickerState extends ConsumerState<_TaskRelationPicker> {
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;
  bool _loading = false;
  List<TaskRelationCandidate> _results = const <TaskRelationCandidate>[];
  int _activeIndex = 0;

  @override
  void initState() {
    super.initState();
    // Recents on open, so the picker is immediately useful.
    unawaited(_run());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(kTaskRelationSearchDebounce, _run);
  }

  Future<void> _run() async {
    final TaskRelationSearch? search = ref.read(taskRelationSearchProvider);
    if (search == null) {
      setState(() {
        _loading = false;
        _results = const <TaskRelationCandidate>[];
      });
      return;
    }
    setState(() => _loading = true);
    final List<TaskRelationCandidate> found = await search(
      TaskRelationQuery(kind: widget.kind, query: _search.text.trim()),
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = false;
      _results = found
          .where((TaskRelationCandidate c) => c.id != widget.excludeId)
          .toList(growable: false);
      _activeIndex = 0;
    });
  }

  void _moveActive(int delta) {
    if (_results.isEmpty) {
      return;
    }
    setState(
      () => _activeIndex = (_activeIndex + delta).clamp(0, _results.length - 1),
    );
  }

  void _submitActive() {
    if (_results.isEmpty) {
      return;
    }
    Navigator.of(context).pop(_results[_activeIndex]);
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final bool wired = ref.watch(taskRelationSearchProvider) != null;
    final bool browsing = _search.text.trim().isEmpty;
    return AlertDialog(
      title: Text(
        widget.kind == TaskRelationKind.parentTask
            ? l10n.taskRelationPickParent
            : l10n.taskRelationPickNote,
      ),
      content: SizedBox(
        width: ForgeSizes.formMaxWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            CallbackShortcuts(
              bindings: <ShortcutActivator, VoidCallback>{
                const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
                    _moveActive(1),
                const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
                    _moveActive(-1),
              },
              child: TextField(
                controller: _search,
                autofocus: true,
                enabled: wired,
                decoration: InputDecoration(
                  labelText: l10n.taskRelationSearchLabel,
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: _onChanged,
                onSubmitted: (_) =>
                    _results.isEmpty ? unawaited(_run()) : _submitActive(),
              ),
            ),
            const SizedBox(height: ForgeSpacing.sm),
            if (browsing && _results.isNotEmpty) ...<Widget>[
              Text(
                l10n.taskRelationRecentHeading,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: ForgeSpacing.xxs),
            ],
            SizedBox(
              height: ForgeDialogTokens.pickerListHeight,
              child: _results0(context, l10n, wired),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
      ],
    );
  }

  Widget _results0(BuildContext context, AppLocalizations l10n, bool wired) {
    if (!wired) {
      return _Message(text: l10n.taskRelationUnavailable);
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_results.isEmpty) {
      return _Message(
        text: _search.text.trim().isEmpty
            ? l10n.taskRelationNoneYet
            : l10n.taskRelationNoMatches,
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      itemCount: _results.length,
      itemBuilder: (BuildContext context, int index) {
        final TaskRelationCandidate candidate = _results[index];
        return ListTile(
          key: ValueKey<String>('task-relation-${candidate.id}'),
          selected: index == _activeIndex,
          selectedTileColor: Theme.of(
            context,
          ).colorScheme.primary.withValues(alpha: 0.12),
          leading: Icon(
            widget.kind == TaskRelationKind.parentTask
                ? Icons.account_tree_outlined
                : Icons.description_outlined,
          ),
          // Title only. The id travels in the candidate, never on screen.
          title: Text(candidate.title),
          onTap: () => Navigator.of(context).pop(candidate),
        );
      },
    );
  }
}

final class _Message extends StatelessWidget {
  const _Message({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Text(
          text,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
