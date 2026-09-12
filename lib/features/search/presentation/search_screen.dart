import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/routing/canonical_route.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/domain/saved_search_filter.dart';
import 'package:forge/features/search/domain/search_document.dart';
import 'package:forge/features/search/presentation/search_entity_types.dart';
import 'package:forge/features/search/presentation/search_filter_bar.dart';
import 'package:forge/features/search/presentation/search_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Global search across every release-present entity type (R-SEARCH-001).
///
/// Migrated to the Forge Foundry composed anatomy (`UXR-SCR-004`): the query
/// field, type filters, the shared [FilterBar] (via [SearchFilterBar]), the
/// saved-filter action, and grouped virtualized results composed with
/// [Section] and a prior-valid-results region. All "no content" states —
/// unavailable, empty prompt, loading, no-match, and command failure — are
/// rendered through the shared [StateView] instead of ad-hoc centered text
/// (`UXR-STA-001`).
///
/// Results are grouped by type with safe highlighting and open each record's
/// local canonical projection (R-SEARCH-002). The index is fully local, so
/// results are available offline (R-SEARCH-003). Type filters and saved
/// searches let a scope be recalled. The surface is keyboard operable with
/// accessible names throughout (NFR-A11Y-001). This redesign adds no NLP: the
/// query is matched literally against the local index (`UXR-SCR-004`).
final class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  late final TextEditingController _controller;

  /// The last successfully-displayed results, retained so an invalid
  /// (start-after-end) date range keeps the prior valid results on screen
  /// rather than blanking them (`UXR-SCR-004`, `UXR-SAFE-003`).
  SearchResults _lastGood = SearchResults.empty;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: ref.read(searchQueryProvider));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;

    // Keep the field text in sync when a saved filter is applied elsewhere.
    ref.listen<String>(searchQueryProvider, (_, String next) {
      if (_controller.text != next) {
        _controller.value = TextEditingValue(
          text: next,
          selection: TextSelection.collapsed(offset: next.length),
        );
      }
    });

    if (!ref.watch(searchConfiguredProvider)) {
      // Unavailable: the local search stack is not wired for this profile.
      return StateView(
        state: StateViewState(
          kind: StateViewKind.empty,
          title: l10n.searchUnavailable,
          explanation: l10n.searchFieldHint,
        ),
        intents: const _NoStateActions(),
      );
    }

    return FocusTraversalGroup(
      policy: OrderedTraversalPolicy(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(
              ForgeSpacing.md,
              ForgeSpacing.md,
              ForgeSpacing.md,
              ForgeSpacing.xs,
            ),
            child: _buildSearchField(context, l10n),
          ),
          _buildTypeFilters(context, l10n),
          if (ref.watch(searchFiltersAvailableProvider))
            const SearchFilterBar(),
          _buildSavedFilters(context, l10n),
          const Divider(height: 1),
          Expanded(child: _buildResults(context, l10n)),
        ],
      ),
    );
  }

  Widget _buildSearchField(BuildContext context, AppLocalizations l10n) {
    final String query = ref.watch(searchQueryProvider);
    return FocusTraversalOrder(
      order: const NumericFocusOrder(1),
      child: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          labelText: l10n.searchFieldLabel,
          hintText: l10n.searchFieldHint,
          prefixIcon: const Icon(Icons.search),
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  tooltip: l10n.searchClear,
                  icon: const Icon(Icons.clear),
                  onPressed: () {
                    ref.read(searchQueryProvider.notifier).clear();
                  },
                ),
          border: const OutlineInputBorder(),
        ),
        onChanged: (String value) =>
            ref.read(searchQueryProvider.notifier).set(value),
      ),
    );
  }

  Widget _buildTypeFilters(BuildContext context, AppLocalizations l10n) {
    final Set<String> selected = ref.watch(searchTypesProvider);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.md),
      child: Semantics(
        label: l10n.searchFilters,
        container: true,
        child: Wrap(
          spacing: ForgeSpacing.xs,
          children: <Widget>[
            for (final String type in mvpSearchTypes)
              FilterChip(
                label: Text(searchTypeLabel(l10n, type)),
                selected: selected.contains(type),
                onSelected: (_) =>
                    ref.read(searchTypesProvider.notifier).toggle(type),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSavedFilters(BuildContext context, AppLocalizations l10n) {
    final AsyncValue<List<SavedSearchFilter>> saved = ref.watch(
      savedFiltersProvider,
    );
    final List<SavedSearchFilter> filters =
        saved.asData?.value ?? const <SavedSearchFilter>[];
    final String query = ref.watch(searchQueryProvider).trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        ForgeSpacing.xs,
        ForgeSpacing.md,
        ForgeSpacing.xs,
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: filters.isEmpty
                ? const SizedBox.shrink()
                : Semantics(
                    label: l10n.searchSavedFilters,
                    container: true,
                    child: Wrap(
                      spacing: ForgeSpacing.xs,
                      children: <Widget>[
                        for (final SavedSearchFilter filter in filters)
                          InputChip(
                            label: Text(filter.name),
                            tooltip: l10n.searchSavedFilterApply(filter.name),
                            onPressed: () => ref
                                .read(savedFiltersProvider.notifier)
                                .apply(filter),
                            onDeleted: () => ref
                                .read(savedFiltersProvider.notifier)
                                .delete(filter.id),
                            deleteButtonTooltipMessage: l10n
                                .searchSavedFilterDelete(filter.name),
                          ),
                      ],
                    ),
                  ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              minWidth: ForgeSizes.minimumInteractiveDimension,
              minHeight: ForgeSizes.minimumInteractiveDimension,
            ),
            child: IconButton(
              tooltip: l10n.searchSaveFilter,
              icon: const Icon(Icons.bookmark_add_outlined),
              onPressed: query.isEmpty
                  ? null
                  : () => _openSaveDialog(context, l10n),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildResults(BuildContext context, AppLocalizations l10n) {
    final String query = ref.watch(searchQueryProvider).trim();
    if (query.isEmpty) {
      return StateView(
        state: StateViewState(
          kind: StateViewKind.empty,
          title: l10n.searchEmptyPrompt,
          explanation: l10n.searchFieldHint,
        ),
        intents: const _NoStateActions(),
      );
    }

    final AsyncValue<FilteredSearchResults> results = ref.watch(
      searchResultsProvider,
    );
    return results.when(
      loading: () {
        // Cached prior results keep showing; only skeleton when none exist.
        return StateView(
          state: StateViewState(
            kind: StateViewKind.loading,
            title: l10n.searchFieldLabel,
            explanation: l10n.searchFieldHint,
            hasLocalProjection: !_lastGood.isEmpty,
          ),
          intents: const _NoStateActions(),
        );
      },
      error: (Object error, _) => StateView(
        state: StateViewState(
          kind: StateViewKind.error,
          title: l10n.errorUnexpected,
          explanation: l10n.searchFieldHint,
        ),
        intents: const _NoStateActions(),
      ),
      data: (FilteredSearchResults data) {
        // Invalid range: keep the last good results on screen unchanged; the
        // invalid state is announced by the FilterBar (`UXR-SAFE-003`). A valid
        // result is remembered as the retained region for a later invalid one.
        if (!data.rejectedDateRange) {
          _lastGood = data.results;
        }
        final SearchResults shown = data.rejectedDateRange
            ? _lastGood
            : data.results;
        if (shown.isEmpty) {
          return StateView(
            state: StateViewState(
              kind: StateViewKind.empty,
              title: l10n.searchNoResults(query),
              explanation: l10n.searchFieldHint,
            ),
            intents: const _NoStateActions(),
          );
        }
        return _ResultsList(results: shown);
      },
    );
  }

  Future<void> _openSaveDialog(
    BuildContext context,
    AppLocalizations l10n,
  ) async {
    final String query = ref.read(searchQueryProvider).trim();
    final Set<String> types = ref.read(searchTypesProvider);
    final SearchFilters filters = ref.read(searchFiltersProvider);
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext dialogContext) => const _SaveSearchDialog(),
    );
    if (name == null || name.isEmpty || !context.mounted) {
      return;
    }
    final bool ok = await ref
        .read(savedFiltersProvider.notifier)
        .saveCurrent(name: name, query: query, types: types, filters: filters);
    if (!context.mounted) {
      return;
    }
    // A name clash is something the user must act on, so it does not
    // auto-dismiss; a successful save is a plain confirmation.
    showForgeMessage(
      context,
      ok ? l10n.searchFilterSaved : l10n.searchFilterExists,
      tier: ok ? ForgeMessageTier.transient : ForgeMessageTier.blocking,
    );
  }
}

/// A no-op [StateViewIntents] for the search states that offer no action; the
/// route/controller owns any side effects when actions are present.
final class _NoStateActions implements StateViewIntents {
  const _NoStateActions();

  @override
  void primaryActionInvoked() {}

  @override
  void secondaryActionInvoked() {}
}

/// A name-entry dialog that owns its controller so it is disposed only after
/// the dialog's exit transition completes.
final class _SaveSearchDialog extends StatefulWidget {
  const _SaveSearchDialog();

  @override
  State<_SaveSearchDialog> createState() => _SaveSearchDialogState();
}

class _SaveSearchDialogState extends State<_SaveSearchDialog> {
  final TextEditingController _controller = TextEditingController();
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (_formKey.currentState?.validate() ?? false) {
      Navigator.of(context).pop(_controller.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.searchSaveFilterTitle),
      content: Form(
        key: _formKey,
        child: TextFormField(
          controller: _controller,
          autofocus: true,
          maxLength: 60,
          decoration: InputDecoration(
            labelText: l10n.searchSaveFilterNameLabel,
            hintText: l10n.searchSaveFilterNameHint,
          ),
          validator: (String? value) => (value == null || value.trim().isEmpty)
              ? l10n.areaNameRequired
              : null,
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(l10n.searchSaveFilterConfirm),
        ),
      ],
    );
  }
}

/// The grouped virtualized results region. Each entity-type group is composed
/// with the shared [Section] (heading + count); rows preserve the FTS-safe
/// highlighting (R-SEARCH-002).
final class _ResultsList extends StatelessWidget {
  const _ResultsList({required this.results});

  final SearchResults results;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return Semantics(
      label: l10n.searchResultsLabel,
      container: true,
      child: ListView.builder(
        restorationId: 'content-search-results',
        padding: const EdgeInsets.all(ForgeSpacing.sm),
        itemCount: results.groups.length,
        itemBuilder: (BuildContext context, int index) {
          final SearchResultGroup group = results.groups[index];
          return Padding(
            padding: const EdgeInsets.only(bottom: ForgeSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                // The group heading composes the shared Section anatomy. The
                // interactive result rows are siblings of the heading so each
                // keeps its own accessible "Open …" name rather than being
                // absorbed into the section's labelled container.
                Section(
                  state: SectionViewState(
                    title: searchTypeLabel(l10n, group.entityType),
                    count: group.hits.length,
                  ),
                  intents: const _NoSectionActions(),
                ),
                for (final SearchHit hit in group.hits)
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: ForgeSizes.readableContentMaxWidth,
                    ),
                    child: _HitTile(hit: hit),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// A no-op [SectionIntents] for the result group sections (headings are not
/// actionable; grouping is purely structural).
final class _NoSectionActions implements SectionIntents {
  const _NoSectionActions();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

final class _HitTile extends StatelessWidget {
  const _HitTile({required this.hit});

  final SearchHit hit;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final String? route = CanonicalRoute.forEntity(
      hit.entityType,
      hit.entityId,
    );
    final bool openable = route != null;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: Semantics(
        button: openable,
        label: openable ? l10n.searchOpenResult(hit.title) : hit.title,
        child: ListTile(
          title: Text.rich(
            _highlightedSpans(
              hit.titleHighlighted.isEmpty ? hit.title : hit.titleHighlighted,
              theme.textTheme.bodyLarge,
              theme,
            ),
          ),
          subtitle: hit.bodySnippet.isEmpty
              ? null
              : Text.rich(
                  _highlightedSpans(
                    hit.bodySnippet,
                    theme.textTheme.bodySmall,
                    theme,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
          onTap: openable ? () => context.go(route) : null,
        ),
      ),
    );
  }
}

/// Builds text spans from FTS-highlighted text, bolding the ranges the index
/// marked with the safe control-character sentinels. The markers are control
/// bytes that cannot appear in user content, so highlighting can never be
/// forged by query text (R-SEARCH-002 "highlight safely").
TextSpan _highlightedSpans(String marked, TextStyle? base, ThemeData theme) {
  final TextStyle highlight = (base ?? const TextStyle()).copyWith(
    fontWeight: FontWeight.bold,
    color: theme.colorScheme.primary,
  );
  final List<TextSpan> spans = <TextSpan>[];
  final StringBuffer buffer = StringBuffer();
  bool emphasized = false;
  void flush() {
    if (buffer.isEmpty) {
      return;
    }
    spans.add(
      TextSpan(text: buffer.toString(), style: emphasized ? highlight : base),
    );
    buffer.clear();
  }

  for (final int unit in marked.runes) {
    if (unit == 0x0002) {
      flush();
      emphasized = true;
    } else if (unit == 0x0003) {
      flush();
      emphasized = false;
    } else {
      buffer.writeCharCode(unit);
    }
  }
  flush();
  return TextSpan(children: spans);
}
