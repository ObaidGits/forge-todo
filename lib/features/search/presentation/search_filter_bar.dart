import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/components/filter_bar.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/application/search_filter_options.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/features/search/presentation/date_range_picker.dart';
import 'package:forge/features/search/presentation/search_entity_types.dart';
import 'package:forge/features/search/presentation/search_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The composed Search filter area (`UXR-SCR-004`, `UXR-SAFE-003`).
///
/// This is the Foundry composed anatomy for the R-SEARCH-006 filter dimensions:
/// tag (OR within the dimension), goal, Learning Resource (`course`), inclusive
/// date range, and entity type, combined with AND across dimensions and with
/// the free-text query (R-SEARCH-006).
///
/// It composes two pieces:
///  * a **filter panel** of dimension entry chips that open the per-dimension
///    pickers (add/edit), and
///  * the shared [FilterBar] component, which renders the active-filter summary
///    as removable chips plus clear-dimension/clear-all, and — honestly — the
///    invalid-range (`invalid`) and deleted-reference (`missingReference`)
///    states surfaced by the [SearchFilterEngine] (`UXR-SCR-004`,
///    `UXR-SAFE-003`).
///
/// The bar drives the filter-dimension providers, which feed
/// [searchFiltersProvider] and the engine. Clearing a dimension yields results
/// as if it were unapplied. Every control is keyboard-operable with a localized
/// accessible name and meets the minimum interactive size (NFR-A11Y-001).
final class SearchFilterBar extends ConsumerWidget {
  const SearchFilterBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final Set<String> tagIds = ref.watch(searchTagFilterProvider);
    final String? goalId = ref.watch(searchGoalFilterProvider);
    final String? courseId = ref.watch(searchCourseFilterProvider);
    final SearchDateRange? range = ref.watch(searchDateFilterProvider);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // The filter panel: dimension entry points (add/edit).
          Semantics(
            label: l10n.searchFilterBarLabel,
            container: true,
            child: Wrap(
              spacing: ForgeSpacing.xs,
              runSpacing: ForgeSpacing.xxs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                _TagFilterChip(tagIds: tagIds),
                _GoalFilterChip(goalId: goalId),
                _CourseFilterChip(courseId: courseId),
                _DateFilterChip(range: range),
              ],
            ),
          ),
          // The active-filter summary + honest invalid/missing-reference state.
          _ActiveFilterBar(
            tagIds: tagIds,
            goalId: goalId,
            courseId: courseId,
            range: range,
          ),
        ],
      ),
    );
  }
}

/// Bridges the active filter dimensions and the engine's non-fatal conditions
/// to the shared [FilterBar] component (`UXR-SCR-004`, `UXR-SAFE-003`).
class _ActiveFilterBar extends ConsumerWidget {
  const _ActiveFilterBar({
    required this.tagIds,
    required this.goalId,
    required this.courseId,
    required this.range,
  });

  final Set<String> tagIds;
  final String? goalId;
  final String? courseId;
  final SearchDateRange? range;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final Set<String> types = ref.watch(searchTypesProvider);
    final List<SearchFilterOption> goalOptions =
        ref.watch(searchGoalOptionsProvider).asData?.value ??
        const <SearchFilterOption>[];
    final List<SearchFilterOption> courseOptions =
        ref.watch(searchCourseOptionsProvider).asData?.value ??
        const <SearchFilterOption>[];

    // The engine reports a rejected (start-after-end) date range and any
    // deleted goal/course/tag reference it dropped; surface them honestly.
    final FilteredSearchResults? results = ref
        .watch(searchResultsProvider)
        .asData
        ?.value;
    final bool invalidRange = results?.rejectedDateRange ?? false;
    final bool anyDropped = results?.anyDropped ?? false;

    final List<FilterChipData> dimensions = <FilterChipData>[
      for (final String type in types)
        FilterChipData(id: 'type:$type', label: searchTypeLabel(l10n, type)),
      if (tagIds.isNotEmpty)
        FilterChipData(
          id: _dimTags,
          label: l10n.searchFilterTagCount(tagIds.length),
        ),
      if (goalId != null)
        FilterChipData(
          id: _dimGoal,
          label: _optionLabel(goalOptions, goalId) ?? l10n.searchFilterGoal,
        ),
      if (courseId != null)
        FilterChipData(
          id: _dimCourse,
          label:
              _optionLabel(courseOptions, courseId) ?? l10n.searchFilterCourse,
        ),
      if (range != null)
        FilterChipData(
          id: _dimDate,
          label: l10n.searchFilterDateRange(
            _fmtDate(context, range!.start),
            _fmtDate(context, range!.end),
          ),
        ),
    ];

    final FilterBarKind kind;
    if (invalidRange) {
      kind = FilterBarKind.invalid;
    } else if (anyDropped) {
      kind = FilterBarKind.missingReference;
    } else if (dimensions.isNotEmpty) {
      kind = FilterBarKind.active;
    } else {
      kind = FilterBarKind.idle;
    }

    // Nothing applied and no notice to show: render nothing.
    if (kind == FilterBarKind.idle) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: ForgeSpacing.xs),
      child: FilterBar(
        state: FilterBarViewState(
          kind: kind,
          dimensions: dimensions,
          clearAllLabel: l10n.searchFilterClearAll,
          invalidMessage: l10n.searchFilterInvalidRange,
          missingReferenceMessage: l10n.searchFilterDroppedNotice,
        ),
        intents: _SearchFilterBarIntents(context: context, ref: ref),
      ),
    );
  }
}

/// Typed intents adapter mapping [FilterBar] events onto the filter-dimension
/// providers and the per-dimension pickers.
final class _SearchFilterBarIntents implements FilterBarIntents {
  _SearchFilterBarIntents({required this.context, required this.ref});

  final BuildContext context;
  final WidgetRef ref;

  @override
  void clearDimension(String id) {
    if (id.startsWith('type:')) {
      ref
          .read(searchTypesProvider.notifier)
          .toggle(id.substring('type:'.length));
      return;
    }
    switch (id) {
      case _dimTags:
        ref.read(searchTagFilterProvider.notifier).clear();
      case _dimGoal:
        ref.read(searchGoalFilterProvider.notifier).clear();
      case _dimCourse:
        ref.read(searchCourseFilterProvider.notifier).clear();
      case _dimDate:
        ref.read(searchDateFilterProvider.notifier).clear();
    }
  }

  @override
  void clearAll() {
    clearAllSearchFilters(ref);
    ref.read(searchTypesProvider.notifier).clear();
  }

  @override
  void dimensionActivated(String id) {
    if (id.startsWith('type:')) {
      return; // Types are edited from the screen's type-filter chips.
    }
    switch (id) {
      case _dimTags:
        unawaited(openTagPicker(context, ref));
      case _dimGoal:
        unawaited(openGoalPicker(context, ref));
      case _dimCourse:
        unawaited(openCoursePicker(context, ref));
      case _dimDate:
        unawaited(openDatePicker(context, ref));
    }
  }

  @override
  void panelDismissed() {
    // The filter panel is inline (no modal to dismiss); nothing to do.
  }
}

// Opaque dimension ids round-tripped through the FilterBar intents.
const String _dimTags = 'tags';
const String _dimGoal = 'goal';
const String _dimCourse = 'course';
const String _dimDate = 'date';

class _TagFilterChip extends ConsumerWidget {
  const _TagFilterChip({required this.tagIds});

  final Set<String> tagIds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final String label = tagIds.isEmpty
        ? l10n.searchFilterTag
        : l10n.searchFilterTagCount(tagIds.length);
    return FilterChip(
      avatar: const Icon(Icons.label_outline, size: 18),
      label: Text(label),
      selected: tagIds.isNotEmpty,
      onSelected: (_) => openTagPicker(context, ref),
    );
  }
}

class _GoalFilterChip extends ConsumerWidget {
  const _GoalFilterChip({required this.goalId});

  final String? goalId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final List<SearchFilterOption> options =
        ref.watch(searchGoalOptionsProvider).asData?.value ??
        const <SearchFilterOption>[];
    final String label = _optionLabel(options, goalId) ?? l10n.searchFilterGoal;
    return FilterChip(
      avatar: const Icon(Icons.flag_outlined, size: 18),
      label: Text(label),
      selected: goalId != null,
      onSelected: (_) => openGoalPicker(context, ref),
    );
  }
}

class _CourseFilterChip extends ConsumerWidget {
  const _CourseFilterChip({required this.courseId});

  final String? courseId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final List<SearchFilterOption> options =
        ref.watch(searchCourseOptionsProvider).asData?.value ??
        const <SearchFilterOption>[];
    final String label =
        _optionLabel(options, courseId) ?? l10n.searchFilterCourse;
    return FilterChip(
      avatar: const Icon(Icons.menu_book_outlined, size: 18),
      label: Text(label),
      selected: courseId != null,
      onSelected: (_) => openCoursePicker(context, ref),
    );
  }
}

class _DateFilterChip extends ConsumerWidget {
  const _DateFilterChip({required this.range});

  final SearchDateRange? range;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final String label = range == null
        ? l10n.searchFilterDate
        : l10n.searchFilterDateRange(
            _fmtDate(context, range!.start),
            _fmtDate(context, range!.end),
          );
    return FilterChip(
      avatar: const Icon(Icons.date_range_outlined, size: 18),
      label: Text(label),
      selected: range != null,
      onSelected: (_) => openDatePicker(context, ref),
    );
  }
}

String _fmtDate(BuildContext context, DateTime day) => MaterialLocalizations.of(
  context,
).formatShortDate(DateTime(day.year, day.month, day.day));

// ---------------------------------------------------------------------------
// Per-dimension pickers (shared by the entry chips and the FilterBar intents).
// ---------------------------------------------------------------------------

/// Opens the multi-select tag picker (OR within the tag dimension).
Future<void> openTagPicker(BuildContext context, WidgetRef ref) async {
  final AppLocalizations l10n = context.l10n;
  final List<SearchFilterOption> options =
      ref.read(searchTagOptionsProvider).asData?.value ??
      const <SearchFilterOption>[];
  if (options.isEmpty) {
    _snack(context, l10n.searchFilterNoTags);
    return;
  }
  final Set<String> working = <String>{...ref.read(searchTagFilterProvider)};
  final bool? apply = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => StatefulBuilder(
      builder: (BuildContext context, StateSetter setState) => AlertDialog(
        title: Text(l10n.searchFilterTag),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView(
            shrinkWrap: true,
            children: <Widget>[
              for (final SearchFilterOption option in options)
                CheckboxListTile(
                  key: ValueKey<String>('search-tag-${option.id}'),
                  value: working.contains(option.id),
                  title: Text(option.label),
                  onChanged: (bool? checked) => setState(() {
                    if (checked ?? false) {
                      working.add(option.id);
                    } else {
                      working.remove(option.id);
                    }
                  }),
                ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n.dialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.searchFilterDateApply),
          ),
        ],
      ),
    ),
  );
  if (apply ?? false) {
    ref.read(searchTagFilterProvider.notifier).set(working);
  }
}

/// Opens the single-select goal picker.
Future<void> openGoalPicker(BuildContext context, WidgetRef ref) async {
  final AppLocalizations l10n = context.l10n;
  final List<SearchFilterOption> options =
      ref.read(searchGoalOptionsProvider).asData?.value ??
      const <SearchFilterOption>[];
  if (options.isEmpty) {
    _snack(context, l10n.searchFilterNoGoals);
    return;
  }
  final String? picked = await _pickSingle(
    context,
    title: l10n.searchFilterGoal,
    anyLabel: l10n.searchFilterAnyGoal,
    options: options,
    selected: ref.read(searchGoalFilterProvider),
    keyPrefix: 'search-goal',
  );
  if (picked == _cleared) {
    ref.read(searchGoalFilterProvider.notifier).clear();
  } else if (picked != null) {
    ref.read(searchGoalFilterProvider.notifier).set(picked);
  }
}

/// Opens the single-select Learning Resource (`course`) picker.
Future<void> openCoursePicker(BuildContext context, WidgetRef ref) async {
  final AppLocalizations l10n = context.l10n;
  final List<SearchFilterOption> options =
      ref.read(searchCourseOptionsProvider).asData?.value ??
      const <SearchFilterOption>[];
  if (options.isEmpty) {
    _snack(context, l10n.searchFilterNoCourses);
    return;
  }
  final String? picked = await _pickSingle(
    context,
    title: l10n.searchFilterCourse,
    anyLabel: l10n.searchFilterAnyCourse,
    options: options,
    selected: ref.read(searchCourseFilterProvider),
    keyPrefix: 'search-course',
  );
  if (picked == _cleared) {
    ref.read(searchCourseFilterProvider.notifier).clear();
  } else if (picked != null) {
    ref.read(searchCourseFilterProvider.notifier).set(picked);
  }
}

/// Opens the inclusive date-range picker.
Future<void> openDatePicker(BuildContext context, WidgetRef ref) async {
  final AppLocalizations l10n = context.l10n;
  await showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(l10n.searchFilterDate),
      content: SizedBox(
        width: double.maxFinite,
        child: DateRangePicker(
          value: ref.read(searchDateFilterProvider),
          onChanged: (SearchDateRange? next) =>
              ref.read(searchDateFilterProvider.notifier).set(next),
        ),
      ),
      actions: <Widget>[
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(l10n.dialogClose),
        ),
      ],
    ),
  );
}

/// Sentinel returned by [_pickSingle] to mean "clear this dimension".
const String _cleared = '\u0000cleared';

/// Shows a single-select dialog including an "any" (clear) option. Returns the
/// picked id, [_cleared] to clear, or null when dismissed.
Future<String?> _pickSingle(
  BuildContext context, {
  required String title,
  required String anyLabel,
  required List<SearchFilterOption> options,
  required String? selected,
  required String keyPrefix,
}) {
  return showDialog<String>(
    context: context,
    builder: (BuildContext dialogContext) => SimpleDialog(
      title: Text(title),
      children: <Widget>[
        SimpleDialogOption(
          onPressed: () => Navigator.of(dialogContext).pop(_cleared),
          child: Row(
            children: <Widget>[
              Icon(selected == null ? Icons.check : Icons.clear, size: 18),
              const SizedBox(width: ForgeSpacing.sm),
              Text(anyLabel),
            ],
          ),
        ),
        for (final SearchFilterOption option in options)
          SimpleDialogOption(
            key: ValueKey<String>('$keyPrefix-${option.id}'),
            onPressed: () => Navigator.of(dialogContext).pop(option.id),
            child: Row(
              children: <Widget>[
                Icon(
                  selected == option.id
                      ? Icons.check
                      : Icons.radio_button_unchecked,
                  size: 18,
                ),
                const SizedBox(width: ForgeSpacing.sm),
                Expanded(child: Text(option.label)),
              ],
            ),
          ),
      ],
    ),
  );
}

String? _optionLabel(List<SearchFilterOption> options, String? id) {
  if (id == null) {
    return null;
  }
  for (final SearchFilterOption option in options) {
    if (option.id == id) {
      return option.label;
    }
  }
  // The referenced item is not in the available set (deleted/archived); the
  // engine drops it and reports it. Show the generic dimension label.
  return null;
}

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(content: Text(message)));
}
