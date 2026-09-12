import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/presentation/note_labels.dart';
import 'package:forge/features/notes/presentation/note_link_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Lets the user pick one of the six [NoteEntityTargetType] values and a
/// concrete same-profile target to link a note to (R-NOTE-002).
///
/// The picker is presentation-only: it resolves candidates through the
/// [noteLinkTargetSearchProvider] seam (wired to the unified search index) and
/// returns the chosen [NoteLinkTargetCandidate] to the caller, which performs
/// the durable link through [NoteLinkActionsController]. Because candidate
/// search is profile-scoped, a cross-profile target can never appear here — and
/// even if a stale id were submitted, the writing transaction rejects it
/// (R-GEN-002). Shows an honest empty/unavailable state when nothing matches.
final class LinkTargetPicker extends ConsumerStatefulWidget {
  const LinkTargetPicker({super.key});

  /// Opens the picker as a modal and resolves to the chosen candidate, or null
  /// when the user dismisses it.
  static Future<NoteLinkTargetCandidate?> show(BuildContext context) {
    return showDialog<NoteLinkTargetCandidate>(
      context: context,
      builder: (BuildContext context) => const LinkTargetPicker(),
    );
  }

  @override
  ConsumerState<LinkTargetPicker> createState() => _LinkTargetPickerState();
}

class _LinkTargetPickerState extends ConsumerState<LinkTargetPicker> {
  /// The offered target types.
  ///
  /// `roadmap` is deliberately absent: no search projector indexes roadmaps, so
  /// the candidate seam returns nothing for it no matter what is typed. Offering
  /// it produced a permanent "No matching items found" that read as a broken
  /// feature rather than an unsupported one. It returns here once roadmaps are
  /// indexed.
  static const List<String> _types = <String>[
    NoteEntityTargetType.task,
    NoteEntityTargetType.goal,
    NoteEntityTargetType.learningResource,
    NoteEntityTargetType.habit,
    NoteEntityTargetType.workout,
  ];

  final TextEditingController _search = TextEditingController();
  Timer? _debounce;

  String _type = NoteEntityTargetType.task;
  bool _loading = false;
  bool _searched = false;
  List<NoteLinkTargetCandidate> _results = const <NoteLinkTargetCandidate>[];

  /// The keyboard-highlighted result. Arrow keys move it and Enter picks it.
  int _activeIndex = 0;

  @override
  void initState() {
    super.initState();
    // Recents on open: the seam answers an empty query with recent items, so the
    // picker is useful before a single keystroke.
    unawaited(_runSearch());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    // Clearing the box goes back to the recents list rather than leaving "No
    // matching items found" on screen — which was a worse state than the one the
    // dialog opened in, and read as "this note has nothing to link to".
    _debounce = Timer(kNoteLinkSearchDebounce, _runSearch);
  }

  Future<void> _runSearch() async {
    final NoteLinkTargetSearch? search = ref.read(noteLinkTargetSearchProvider);
    if (search == null) {
      setState(() {
        _searched = true;
        _results = const <NoteLinkTargetCandidate>[];
      });
      return;
    }
    setState(() => _loading = true);
    final List<NoteLinkTargetCandidate> found = await search(
      NoteLinkTargetQuery(targetType: _type, query: _search.text.trim()),
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = false;
      _searched = true;
      _results = found;
      _activeIndex = 0;
    });
  }

  /// Moves the active result by [delta], clamped to the result list.
  void _moveActive(int delta) {
    if (_results.isEmpty) {
      return;
    }
    setState(
      () => _activeIndex = (_activeIndex + delta).clamp(0, _results.length - 1),
    );
  }

  /// Picks the active result, so a search can be completed without leaving the
  /// keyboard. The search field keeps focus throughout, so Enter previously only
  /// re-ran the search and there was no way to choose a hit by keyboard at all.
  void _submitActive() {
    if (_results.isEmpty || !mounted) {
      return;
    }
    Navigator.of(context).pop(_results[_activeIndex]);
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final bool searchWired = ref.watch(noteLinkTargetSearchProvider) != null;
    return AlertDialog(
      title: Text(l10n.noteLinkPickerTitle),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            DropdownButtonFormField<String>(
              initialValue: _type,
              decoration: InputDecoration(
                labelText: l10n.noteLinkPickerTypeLabel,
              ),
              items: <DropdownMenuItem<String>>[
                for (final String type in _types)
                  DropdownMenuItem<String>(
                    value: type,
                    child: Text(NoteLabels.targetType(l10n, type)),
                  ),
              ],
              onChanged: (String? value) {
                if (value == null || value == _type) {
                  return;
                }
                setState(() {
                  _type = value;
                  _searched = false;
                  _results = const <NoteLinkTargetCandidate>[];
                });
                if (_search.text.trim().isNotEmpty) {
                  unawaited(_runSearch());
                }
              },
            ),
            const SizedBox(height: ForgeSpacing.sm),
            // Arrow keys move the highlight and Enter picks it, so the whole
            // dialog is operable from the keyboard while the search field keeps
            // focus — the pattern the command palette already uses.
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
                enabled: searchWired,
                decoration: InputDecoration(
                  labelText: l10n.noteLinkPickerSearchLabel,
                  hintText: l10n.noteLinkPickerSearchHint,
                  prefixIcon: const Icon(Icons.search),
                ),
                onChanged: _onQueryChanged,
                // Enter picks the highlighted result when there is one, and
                // otherwise runs the search.
                onSubmitted: (_) {
                  if (_results.isEmpty) {
                    unawaited(_runSearch());
                  } else {
                    _submitActive();
                  }
                },
              ),
            ),
            const SizedBox(height: ForgeSpacing.sm),
            if (_search.text.trim().isEmpty && _results.isNotEmpty) ...<Widget>[
              Text(
                l10n.noteLinkPickerRecentHeading,
                style: Theme.of(context).textTheme.labelLarge,
              ),
              const SizedBox(height: ForgeSpacing.xxs),
            ],
            SizedBox(
              height: 220,
              child: _buildResults(context, l10n, searchWired),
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

  Widget _buildResults(
    BuildContext context,
    AppLocalizations l10n,
    bool searchWired,
  ) {
    if (!searchWired) {
      return _Message(text: l10n.noteLinkPickerUnavailable);
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (!_searched) {
      return _Message(text: l10n.noteLinkPickerPrompt);
    }
    if (_results.isEmpty) {
      // Distinguish "nothing of this kind exists yet" from "your query matched
      // nothing" — they call for different next actions.
      return _Message(
        text: _search.text.trim().isEmpty
            ? l10n.noteLinkPickerNoneYet
            : l10n.noteLinkPickerNoMatches,
      );
    }
    return Semantics(
      label: l10n.noteLinkPickerTitle,
      explicitChildNodes: true,
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: _results.length,
        itemBuilder: (BuildContext context, int index) {
          final NoteLinkTargetCandidate candidate = _results[index];
          final bool active = index == _activeIndex;
          return ListTile(
            key: ValueKey<String>('link-candidate-${candidate.targetId}'),
            // The highlight is carried by the selected state, not colour alone:
            // `selected` also sets the accessible selected flag (NFR-A11Y-003).
            selected: active,
            selectedTileColor: Theme.of(
              context,
            ).colorScheme.primary.withValues(alpha: 0.12),
            leading: const Icon(Icons.link),
            title: Text(candidate.title),
            subtitle: Text(NoteLabels.targetType(l10n, candidate.targetType)),
            onTap: () => Navigator.of(context).pop(candidate),
          );
        },
      ),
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
