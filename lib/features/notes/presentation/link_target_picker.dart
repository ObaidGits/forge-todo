import 'dart:async';

import 'package:flutter/material.dart';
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
  static const List<String> _types = <String>[
    NoteEntityTargetType.task,
    NoteEntityTargetType.goal,
    NoteEntityTargetType.roadmap,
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

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  void _onQueryChanged(String _) {
    _debounce?.cancel();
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
    });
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
            TextField(
              controller: _search,
              autofocus: true,
              enabled: searchWired,
              decoration: InputDecoration(
                labelText: l10n.noteLinkPickerSearchLabel,
                hintText: l10n.noteLinkPickerSearchHint,
                prefixIcon: const Icon(Icons.search),
              ),
              onChanged: _onQueryChanged,
              onSubmitted: (_) => unawaited(_runSearch()),
            ),
            const SizedBox(height: ForgeSpacing.sm),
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
      return _Message(text: l10n.noteLinkPickerNoMatches);
    }
    return Semantics(
      label: l10n.noteLinkPickerTitle,
      explicitChildNodes: true,
      child: ListView.builder(
        shrinkWrap: true,
        itemCount: _results.length,
        itemBuilder: (BuildContext context, int index) {
          final NoteLinkTargetCandidate candidate = _results[index];
          return ListTile(
            key: ValueKey<String>('link-candidate-${candidate.targetId}'),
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
