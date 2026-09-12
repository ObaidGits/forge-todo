/// The Forge Foundry **component review gallery** (`UXR-FND-001`,
/// `UXR-CMP-004`, `UXR-A11Y-001`, `UXR-A11Y-006`, `UXR-QA-001`).
///
/// This is the dev/evidence-only surface that renders **every** shared Forge
/// Foundry component in **every** state its `design.md` contract marks required,
/// plus the four brand motifs. It is the visual + accessibility evidence
/// surface the automated evidence matrix (`UXR-QA-001`) drives across the
/// review axes: light / dark / high-contrast themes, 100/130/200% text scale,
/// 40% localization expansion, RTL, and reduced motion.
///
/// It is **not** wired into production navigation. It consumes only theme and
/// tokens (`UXR-TKN-001`) — the component instances receive immutable view
/// state and inert (no-op) intent sinks, so the gallery performs no side
/// effects and touches no tables, network, secure storage, or plugins.
///
/// The gallery is intentionally exhaustive and data-driven: [galleryEntries]
/// enumerates a labelled catalog of every component/state and every motif so a
/// golden test can render the whole matrix deterministically and a reviewer can
/// eyeball each required state. Because every entry is constructed on build,
/// the gallery also proves — at every axis combination — that no component
/// throws while laying out under high contrast, large text, expansion, RTL, or
/// reduced motion.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/ui/components/forge_components.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/motifs/motifs.dart';

/// A single labelled catalog entry: a component or motif in one required state.
@immutable
final class GalleryEntry {
  const GalleryEntry({required this.label, required this.build});

  /// The already-human-readable label naming the component and state.
  final String label;

  /// Builds the entry's widget. Receives whether text should be pseudo-expanded
  /// for the 40%-localization-expansion axis so labels can lengthen in place.
  final Widget Function(BuildContext context, bool expandText) build;
}

/// A labelled group of related entries (all states of one component/motif).
@immutable
final class GallerySection {
  const GallerySection({required this.title, required this.entries});

  /// The component/motif name.
  final String title;

  /// Every required-state entry for this component/motif.
  final List<GalleryEntry> entries;
}

/// Pseudo-expands [text] by ~40% for the localization-expansion review axis
/// (`UXR-LOC-003`, `UXR-A11Y-006`). Latin filler is appended so layout must
/// tolerate longer strings without clipping or overlap; when [enabled] is false
/// the original string is returned unchanged so the baseline goldens stay
/// stable.
String pseudoExpand(String text, {required bool enabled}) {
  if (!enabled || text.isEmpty) {
    return text;
  }
  // Append filler whose length is ~40% of the source, rounded up, so the
  // expansion is deterministic and proportional to the original string.
  final int extra = (text.runes.length * 0.4).ceil().clamp(1, 40);
  return '$text ${'•' * extra}';
}

// ---------------------------------------------------------------------------
// Inert intent sinks.
//
// The gallery renders static evidence, so every component receives an intent
// implementation that does nothing (the completion futures resolve to a
// committed no-op). These keep the components presentation-only and free of any
// controller/side-effect wiring.
// ---------------------------------------------------------------------------

class _NoopStateViewIntents implements StateViewIntents {
  const _NoopStateViewIntents();
  @override
  void primaryActionInvoked() {}
  @override
  void secondaryActionInvoked() {}
}

class _NoopStatusIntents implements StatusIndicatorIntents {
  const _NoopStatusIntents();
  @override
  void detailsRequested(StatusKind kind) {}
  @override
  void retryRequested(StatusKind kind) {}
}

class _NoopUndoIntents implements UndoNoticeIntents {
  const _NoopUndoIntents();
  @override
  void undoRequested() {}
  @override
  void openRequested() {}
}

class _NoopCapabilityIntents implements CapabilityBannerIntents {
  const _NoopCapabilityIntents();
  @override
  void settingsRequested() {}
}

class _NoopActionRowIntents implements ActionRowIntents {
  const _NoopActionRowIntents();
  @override
  Future<CommitResult<OpaqueRouteId>> toggleRequested(OpaqueRouteId id) async =>
      CommitCommitted<OpaqueRouteId>(id);
  @override
  void openRequested(OpaqueRouteId id) {}
  @override
  void menuRequested(OpaqueRouteId id) {}
  @override
  void moveRequested(OpaqueRouteId id, int delta) {}
}

class _NoopSectionIntents implements SectionIntents {
  const _NoopSectionIntents();
  @override
  void actionInvoked() {}
  @override
  void collapseToggled() {}
  @override
  void retryRequested() {}
}

class _NoopFilterBarIntents implements FilterBarIntents {
  const _NoopFilterBarIntents();
  @override
  void clearDimension(String id) {}
  @override
  void clearAll() {}
  @override
  void dimensionActivated(String id) {}
  @override
  void panelDismissed() {}
}

class _NoopDateTimeIntents implements DateTimeFieldIntents {
  const _NoopDateTimeIntents();
  @override
  void modeChanged({required bool exactTime}) {}
  @override
  void typedEntrySubmitted(String raw) {}
  @override
  void pickerRequested() {}
  @override
  void clearRequested() {}
}

class _NoopRecurrenceIntents implements RecurrenceEditorIntents {
  const _NoopRecurrenceIntents();
  @override
  void frequencyChanged(RecurrenceFrequency frequency) {}
  @override
  void intervalChanged(int interval) {}
  @override
  void weekdayToggled(int weekday) {}
  @override
  void monthDayChanged(int day) {}
  @override
  void endModeChanged(RecurrenceEndMode mode) {}
  @override
  void endDateChanged(String isoDate) {}
  @override
  void endCountChanged(int count) {}
  @override
  void editScopeChosen(RecurrenceEditScope scope) {}
  @override
  void commitRequested() {}
}

class _NoopProgressIntents implements ProgressViewIntents {
  const _NoopProgressIntents();
  @override
  void detailRequested() {}
}

class _NoopDestructiveIntents implements DestructivePreviewIntents {
  const _NoopDestructiveIntents();
  @override
  void cancelRequested() {}
  @override
  void confirmRequested() {}
  @override
  void confirmationTextChanged(String value) {}
}

// Shared const inert sinks reused by every catalog entry.
const StateViewIntents _stateViewIntents = _NoopStateViewIntents();
const StatusIndicatorIntents _statusIntents = _NoopStatusIntents();
const UndoNoticeIntents _undoIntents = _NoopUndoIntents();
const CapabilityBannerIntents _capabilityIntents = _NoopCapabilityIntents();
const ActionRowIntents _actionRowIntents = _NoopActionRowIntents();
const SectionIntents _sectionIntents = _NoopSectionIntents();
const FilterBarIntents _filterBarIntents = _NoopFilterBarIntents();
const DateTimeFieldIntents _dateTimeIntents = _NoopDateTimeIntents();
const RecurrenceEditorIntents _recurrenceIntents = _NoopRecurrenceIntents();
const ProgressViewIntents _progressIntents = _NoopProgressIntents();
const DestructivePreviewIntents _destructiveIntents = _NoopDestructiveIntents();

// ---------------------------------------------------------------------------
// Catalog.
//
// Every required state from the design "Shared component contracts" table is
// enumerated below, plus the four brand motifs. Display strings are localized/
// prepared here (the components perform no string assembly) and pass through
// [pseudoExpand] so the 40%-expansion axis lengthens them in place.
// ---------------------------------------------------------------------------

OpaqueRouteId _rid(String v) => OpaqueRouteId(v);

/// The full labelled catalog rendered by the gallery.
List<GallerySection> galleryEntries() => <GallerySection>[
  GallerySection(
    title: 'StateView',
    entries: <GalleryEntry>[
      for (final _StateViewCase c in <_StateViewCase>[
        _StateViewCase(
          StateViewKind.empty,
          'No tasks yet',
          'Create your first task to get started.',
          'New task',
        ),
        _StateViewCase(
          StateViewKind.loading,
          'Loading',
          'One moment…',
          null,
          hasLocalProjection: false,
        ),
        _StateViewCase(
          StateViewKind.loading,
          'Refreshing',
          'Updating…',
          null,
          hasLocalProjection: true,
        ),
        _StateViewCase(
          StateViewKind.permission,
          'Notifications off',
          'Grant permission to receive reminders.',
          'Open settings',
        ),
        _StateViewCase(
          StateViewKind.offline,
          'You are offline',
          'Local work is safe; sync will resume later.',
          null,
        ),
        _StateViewCase(
          StateViewKind.error,
          'Could not load',
          'Something went wrong. Try again.',
          'Retry',
        ),
        _StateViewCase(
          StateViewKind.noData,
          'No data',
          'There is nothing to chart for this range.',
          null,
        ),
      ])
        GalleryEntry(
          label:
              'StateView · ${c.kind.name}'
              '${c.hasLocalProjection ? ' (cached)' : ''}',
          build: (BuildContext context, bool expand) => StateView(
            autofocus: false,
            intents: _stateViewIntents,
            state: StateViewState(
              kind: c.kind,
              title: pseudoExpand(c.title, enabled: expand),
              explanation: pseudoExpand(c.explanation, enabled: expand),
              primaryActionLabel: c.action == null
                  ? null
                  : pseudoExpand(c.action!, enabled: expand),
              hasLocalProjection: c.hasLocalProjection,
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'StatusIndicator',
    entries: <GalleryEntry>[
      for (final _StatusCase c in <_StatusCase>[
        _StatusCase(StatusKind.localSaved, 'Saved', timeLabel: '2 min ago'),
        _StatusCase(StatusKind.pending, 'Pending', count: 3),
        _StatusCase(StatusKind.syncError, 'Sync error', detail: 'Retry'),
        _StatusCase(
          StatusKind.conflict,
          'Conflict',
          count: 1,
          detail: 'Resolve',
        ),
        _StatusCase(StatusKind.unavailable, 'Sync unavailable'),
      ])
        GalleryEntry(
          label: 'StatusIndicator · ${c.kind.name}',
          build: (BuildContext context, bool expand) => StatusIndicator(
            intents: _statusIntents,
            state: StatusIndicatorViewState(
              kind: c.kind,
              label: pseudoExpand(c.label, enabled: expand),
              detailActionLabel: c.detail == null
                  ? null
                  : pseudoExpand(c.detail!, enabled: expand),
              count: c.count,
              timeLabel: c.timeLabel,
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'UndoNotice',
    entries: <GalleryEntry>[
      for (final UndoNoticePhase phase in UndoNoticePhase.values)
        GalleryEntry(
          label: 'UndoNotice · ${phase.name}',
          build: (BuildContext context, bool expand) => UndoNotice(
            intents: _undoIntents,
            state: UndoNoticeState(
              phase: phase,
              actionSummary: pseudoExpand('Task created', enabled: expand),
              undoLabel: pseudoExpand('Undo', enabled: expand),
              openLabel: pseudoExpand('Open', enabled: expand),
              shortcutHint: 'Press Control+Z to undo',
              progress: phase == UndoNoticePhase.acting ? 0.6 : null,
              errorMessage: phase == UndoNoticePhase.failed
                  ? pseudoExpand('Undo failed. Try again.', enabled: expand)
                  : null,
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'CapabilityBanner',
    entries: <GalleryEntry>[
      for (final CapabilityBannerKind kind in CapabilityBannerKind.values)
        GalleryEntry(
          label: 'CapabilityBanner · ${kind.name}',
          build: (BuildContext context, bool expand) => CapabilityBanner(
            intents: _capabilityIntents,
            state: CapabilityBannerState(
              kind: kind,
              capability: pseudoExpand('Notifications', enabled: expand),
              reason: pseudoExpand(
                'This capability is ${kind.name} on this device.',
                enabled: expand,
              ),
              alternative: pseudoExpand(
                'You can still see reminders in the app.',
                enabled: expand,
              ),
              settingsActionLabel: pseudoExpand(
                'Open settings',
                enabled: expand,
              ),
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'ActionRow',
    entries: <GalleryEntry>[
      for (final RowVisualState s in RowVisualState.values)
        GalleryEntry(
          label: 'ActionRow · ${s.name}',
          build: (BuildContext context, bool expand) => ActionRow(
            intents: _actionRowIntents,
            state: ActionRowViewState(
              id: _rid('row-${s.name}'),
              title: pseudoExpand('Prepare standup notes', enabled: expand),
              metadata: <String>[
                pseudoExpand('Today', enabled: expand),
                pseudoExpand('Career', enabled: expand),
              ],
              relation: pseudoExpand('2 of 5 subtasks', enabled: expand),
              state: s,
              isCompleted: s == RowVisualState.committed,
              overdueLabel: pseudoExpand('Overdue', enabled: expand),
              conflictLabel: pseudoExpand('Conflict', enabled: expand),
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'Section',
    entries: <GalleryEntry>[
      for (final SectionKind kind in SectionKind.values)
        GalleryEntry(
          label: 'Section · ${kind.name}',
          build: (BuildContext context, bool expand) => Section(
            intents: _sectionIntents,
            state: SectionViewState(
              title: pseudoExpand('Today', enabled: expand),
              kind: kind,
              count: kind == SectionKind.normal ? 3 : null,
              actionLabel: pseudoExpand('Show all', enabled: expand),
              collapsible: kind == SectionKind.collapsed,
              emptyLabel: pseudoExpand(
                'Nothing scheduled today',
                enabled: expand,
              ),
              errorLabel: pseudoExpand(
                'Could not load this section',
                enabled: expand,
              ),
            ),
            child: kind == SectionKind.normal
                ? Text(pseudoExpand('Section content', enabled: expand))
                : null,
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'FilterBar',
    entries: <GalleryEntry>[
      for (final FilterBarKind kind in FilterBarKind.values)
        GalleryEntry(
          label: 'FilterBar · ${kind.name}',
          build: (BuildContext context, bool expand) => FilterBar(
            intents: _filterBarIntents,
            state: FilterBarViewState(
              kind: kind,
              summary: kind == FilterBarKind.idle
                  ? null
                  : pseudoExpand('2 filters', enabled: expand),
              dimensions: kind == FilterBarKind.idle
                  ? const <FilterChipData>[]
                  : <FilterChipData>[
                      FilterChipData(
                        id: 'area',
                        label: pseudoExpand('Area: Work', enabled: expand),
                      ),
                      FilterChipData(
                        id: 'tag',
                        label: pseudoExpand('Tag: Urgent', enabled: expand),
                      ),
                    ],
              invalidMessage: pseudoExpand(
                'End date is before start date.',
                enabled: expand,
              ),
              missingReferenceMessage: pseudoExpand(
                'A filtered tag no longer exists.',
                enabled: expand,
              ),
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'DateTimeField',
    entries: <GalleryEntry>[
      GalleryEntry(
        label: 'DateTimeField · empty',
        build: (BuildContext context, bool expand) => DateTimeField(
          intents: _dateTimeIntents,
          state: DateTimeFieldViewState(
            due: const NoDueIntent(),
            exactTime: false,
            label: pseudoExpand('Due', enabled: expand),
          ),
        ),
      ),
      GalleryEntry(
        label: 'DateTimeField · valid (date)',
        build: (BuildContext context, bool expand) => DateTimeField(
          intents: _dateTimeIntents,
          state: DateTimeFieldViewState(
            due: FloatingDueDate(LocalDate(2024, 6, 10)),
            exactTime: false,
            kind: DateTimeFieldKind.valid,
            label: pseudoExpand('Due', enabled: expand),
            displayText: 'Jun 10, 2024',
          ),
        ),
      ),
      GalleryEntry(
        label: 'DateTimeField · valid (exact)',
        build: (BuildContext context, bool expand) => DateTimeField(
          intents: _dateTimeIntents,
          state: DateTimeFieldViewState(
            due: ExactDueInstant(
              instantUtc: DateTime.utc(2024, 6, 10, 14),
              displayTimeZone: 'America/New_York',
            ),
            exactTime: true,
            kind: DateTimeFieldKind.valid,
            label: pseudoExpand('Due', enabled: expand),
            displayText: 'Jun 10, 2024 10:00 AM',
            timezoneLabel: 'America/New_York',
          ),
        ),
      ),
      GalleryEntry(
        label: 'DateTimeField · invalid',
        build: (BuildContext context, bool expand) => DateTimeField(
          intents: _dateTimeIntents,
          state: DateTimeFieldViewState(
            due: FloatingDueDate(LocalDate(2024, 6, 10)),
            exactTime: false,
            kind: DateTimeFieldKind.invalid,
            label: pseudoExpand('Due', enabled: expand),
            displayText: 'Jun 10, 2024',
            errorMessage: pseudoExpand(
              'That date is not valid.',
              enabled: expand,
            ),
          ),
        ),
      ),
      GalleryEntry(
        label: 'DateTimeField · dstAmbiguity',
        build: (BuildContext context, bool expand) => DateTimeField(
          intents: _dateTimeIntents,
          state: DateTimeFieldViewState(
            due: ExactDueInstant(
              instantUtc: DateTime.utc(2024, 11, 3, 6, 30),
              displayTimeZone: 'America/New_York',
            ),
            exactTime: true,
            kind: DateTimeFieldKind.dstAmbiguity,
            label: pseudoExpand('Due', enabled: expand),
            displayText: 'Nov 3, 2024 1:30 AM',
            timezoneLabel: 'America/New_York',
            dstMessage: pseudoExpand(
              'This time occurs twice due to a clock change.',
              enabled: expand,
            ),
          ),
        ),
      ),
    ],
  ),
  GallerySection(
    title: 'RecurrenceEditor',
    entries: <GalleryEntry>[
      for (final RecurrenceEditorKind kind in RecurrenceEditorKind.values)
        GalleryEntry(
          label: 'RecurrenceEditor · ${kind.name}',
          build: (BuildContext context, bool expand) => RecurrenceEditor(
            intents: _recurrenceIntents,
            state: RecurrenceEditorViewState(
              frequency: RecurrenceFrequency.weekly,
              interval: 1,
              kind: kind,
              weekdays: const <int>{1, 3, 5},
              summary: pseudoExpand(
                'Every week on Mon, Wed, Fri',
                enabled: expand,
              ),
              endMode: RecurrenceEndMode.never,
              timezoneLabel: 'America/New_York',
              previewOccurrences: <String>[
                'Mon, Jun 10',
                'Wed, Jun 12',
                'Fri, Jun 14',
              ],
              impactMessage: pseudoExpand(
                'This changes 12 future occurrences.',
                enabled: expand,
              ),
              errorMessage: pseudoExpand(
                'Pick at least one weekday.',
                enabled: expand,
              ),
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'ProgressView',
    entries: <GalleryEntry>[
      GalleryEntry(
        label: 'ProgressView · determinate',
        build: (BuildContext context, bool expand) => ProgressView(
          intents: _progressIntents,
          state: ProgressViewState(
            label: pseudoExpand('Weekly tasks', enabled: expand),
            value: 0.6,
            numerator: 6,
            denominator: 10,
            valueLabel: '60%',
            rangeLabel: pseudoExpand('This week', enabled: expand),
            filtersLabel: pseudoExpand('All areas', enabled: expand),
            formulaLabel: pseudoExpand('Completed ÷ total', enabled: expand),
            exclusionsLabel: pseudoExpand('Excludes archived', enabled: expand),
            noDataLabel: pseudoExpand(
              'Shows 0% with no tasks',
              enabled: expand,
            ),
            detailLabel: pseudoExpand('How is this measured?', enabled: expand),
            tableRows: <ProgressTableRow>[
              ProgressTableRow(
                label: pseudoExpand('Completed', enabled: expand),
                value: '6',
              ),
              ProgressTableRow(
                label: pseudoExpand('Remaining', enabled: expand),
                value: '4',
              ),
            ],
          ),
        ),
      ),
      GalleryEntry(
        label: 'ProgressView · noData',
        build: (BuildContext context, bool expand) => ProgressView(
          intents: _progressIntents,
          state: ProgressViewState(
            label: pseudoExpand('Weekly tasks', enabled: expand),
            kind: ProgressViewKind.noData,
            noDataLabel: pseudoExpand(
              'No tasks in this range',
              enabled: expand,
            ),
            detailLabel: pseudoExpand('How is this measured?', enabled: expand),
          ),
        ),
      ),
      GalleryEntry(
        label: 'ProgressView · notComputable',
        build: (BuildContext context, bool expand) => ProgressView(
          intents: _progressIntents,
          state: ProgressViewState(
            label: pseudoExpand('Completion rate', enabled: expand),
            kind: ProgressViewKind.notComputable,
            detailLabel: pseudoExpand('How is this measured?', enabled: expand),
          ),
        ),
      ),
    ],
  ),
  GallerySection(
    title: 'DestructivePreview',
    entries: <GalleryEntry>[
      for (final DestructivePreviewKind kind in DestructivePreviewKind.values)
        GalleryEntry(
          label: 'DestructivePreview · ${kind.name}',
          build: (BuildContext context, bool expand) => DestructivePreview(
            intents: _destructiveIntents,
            state: DestructivePreviewState(
              actionLabel: pseudoExpand('Delete permanently', enabled: expand),
              kind: kind,
              title: pseudoExpand('Delete 3 tasks?', enabled: expand),
              affectedCounts: <AffectedCount>[
                AffectedCount(
                  label: pseudoExpand('Tasks', enabled: expand),
                  count: 3,
                ),
                AffectedCount(
                  label: pseudoExpand('Subtasks', enabled: expand),
                  count: 5,
                ),
              ],
              consequences: <String>[
                pseudoExpand('Attachments will be removed.', enabled: expand),
              ],
              blockers: kind == DestructivePreviewKind.blocked
                  ? <String>[
                      pseudoExpand('A sync is in progress.', enabled: expand),
                    ]
                  : const <String>[],
              confirmationMode: ConfirmationMode.typedPhrase,
              requiredConfirmationText: 'DELETE',
              errorMessage: kind == DestructivePreviewKind.failed
                  ? pseudoExpand(
                      'Delete failed. Nothing changed.',
                      enabled: expand,
                    )
                  : null,
            ),
          ),
        ),
    ],
  ),
  GallerySection(
    title: 'Motifs',
    entries: <GalleryEntry>[
      GalleryEntry(
        label: 'ForgeThreadline',
        build: (BuildContext context, bool expand) => Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            ForgeThreadline(
              isFirst: true,
              child: Text(pseudoExpand('Roadmap goal', enabled: expand)),
            ),
            ForgeThreadline(
              isCurrent: true,
              child: Text(pseudoExpand('Current topic', enabled: expand)),
            ),
            ForgeThreadline(
              isLast: true,
              child: Text(pseudoExpand('Later topic', enabled: expand)),
            ),
          ],
        ),
      ),
      GalleryEntry(
        label: 'ForgeHorizon',
        build: (BuildContext context, bool expand) => ForgeHorizon(
          label: pseudoExpand('Now', enabled: expand),
          markerPosition: 0.4,
        ),
      ),
      GalleryEntry(
        label: 'ForgeEmberAccent',
        build: (BuildContext context, bool expand) => ForgeEmberScope(
          child: ForgeEmberAccent(
            purpose: ForgeEmberPurpose.globalCapture,
            builder:
                (BuildContext context, Color background, Color foreground) =>
                    DecoratedBox(
                      decoration: BoxDecoration(
                        color: background,
                        borderRadius: BorderRadius.circular(ForgeRadii.control),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(ForgeSpacing.md),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(Icons.add, color: foreground),
                            const SizedBox(width: ForgeSpacing.xs),
                            Text(
                              pseudoExpand('Quick capture', enabled: expand),
                              style: TextStyle(color: foreground),
                            ),
                          ],
                        ),
                      ),
                    ),
          ),
        ),
      ),
      GalleryEntry(
        label: 'ForgeLayeredClarity',
        build: (BuildContext context, bool expand) => ForgeLayeredClarity(
          showBorder: true,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(pseudoExpand('Outer group', enabled: expand)),
              const SizedBox(height: ForgeSpacing.xs),
              ForgeLayeredClarity(
                child: Text(pseudoExpand('Nested group', enabled: expand)),
              ),
            ],
          ),
        ),
      ),
    ],
  ),
];

@immutable
class _StateViewCase {
  const _StateViewCase(
    this.kind,
    this.title,
    this.explanation,
    this.action, {
    this.hasLocalProjection = false,
  });
  final StateViewKind kind;
  final String title;
  final String explanation;
  final String? action;
  final bool hasLocalProjection;
}

@immutable
class _StatusCase {
  const _StatusCase(
    this.kind,
    this.label, {
    this.detail,
    this.count,
    this.timeLabel,
  });
  final StatusKind kind;
  final String label;
  final String? detail;
  final int? count;
  final String? timeLabel;
}

// ---------------------------------------------------------------------------
// The gallery widget.
// ---------------------------------------------------------------------------

/// Renders the full [galleryEntries] catalog as a scrollable, labelled column.
///
/// Every component and motif is built for its every required state, so the
/// gallery is both the reviewer-facing evidence surface and a build-time proof
/// that no component throws while laying out under the current theme, text
/// scale, expansion, RTL, or reduced-motion configuration.
final class ComponentGallery extends StatelessWidget {
  const ComponentGallery({this.expandText = false, super.key});

  /// Whether display strings are pseudo-expanded by ~40% for the
  /// localization-expansion review axis (`UXR-LOC-003`, `UXR-A11Y-006`).
  final bool expandText;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final List<GallerySection> sections = galleryEntries();
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(ForgeSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Semantics(
                header: true,
                child: Text(
                  'Forge Foundry component gallery',
                  style: theme.textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: ForgeSpacing.md),
              for (final GallerySection section in sections) ...<Widget>[
                Semantics(
                  header: true,
                  child: Text(section.title, style: theme.textTheme.titleLarge),
                ),
                const SizedBox(height: ForgeSpacing.sm),
                for (final GalleryEntry entry in section.entries)
                  _GalleryTile(
                    label: entry.label,
                    child: entry.build(context, expandText),
                  ),
                const SizedBox(height: ForgeSpacing.lg),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A single labelled tile wrapping one catalog entry so reviewers can identify
/// each component/state in the rendered gallery.
class _GalleryTile extends StatelessWidget {
  const _GalleryTile({required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: ForgeSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: ForgeSpacing.xxs),
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: theme.colorScheme.outlineVariant),
              borderRadius: BorderRadius.circular(ForgeRadii.card),
            ),
            child: Padding(
              padding: const EdgeInsets.all(ForgeSpacing.sm),
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}
