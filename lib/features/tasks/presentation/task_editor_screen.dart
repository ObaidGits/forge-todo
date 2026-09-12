import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/date_time_field.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/components/recurrence_editor.dart' as rce;
import 'package:forge/core/ui/components/save_sync_status.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/status_indicator.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/tasks/application/recurrence_commands.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_commands.dart';
import 'package:forge/features/tasks/application/task_detail.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_end.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_engine.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_frequency.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_rule.dart';
import 'package:forge/features/tasks/domain/recurrence/recurrence_weekday.dart';
import 'package:forge/features/tasks/domain/task_due.dart';
import 'package:forge/features/tasks/domain/task_priority.dart';
import 'package:forge/features/tasks/domain/task_relation.dart';
import 'package:forge/features/tasks/presentation/task_labels.dart';
import 'package:forge/features/tasks/presentation/task_providers.dart';
import 'package:forge/features/tasks/presentation/task_relation_picker.dart';
import 'package:forge/features/tasks/presentation/widgets/task_relation_row.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Progressive-disclosure task editor migrated to the Forge Foundry composed
/// anatomy (`UXR-SCR-003`, `UXR-SAFE-003`).
///
/// Title comes first (fast path); every other field lives behind "More
/// options" so quick capture stays one field. Once expanded the form is
/// composed from the ordered shared [Section]s the task detail/form contract
/// prescribes: schedule → recurrence → organization → hierarchy/relations →
/// notes. The mutually-exclusive due modes (date-only vs exact instant) are
/// presented by the shared [DateTimeField], which structurally can never hold
/// both due forms and never fabricates an instant from a floating date
/// (`UXR-CMP-002`); recurrence uses the shared [RecurrenceEditor] with a
/// plain-language summary and an occurrence-impact preview before commit.
///
/// This is a presentation migration: no domain, repository, or command logic
/// changed. On a storage/validation failure the entered text is retained
/// (`UXR-SAFE-003`), and all controls are keyboard reachable with text labels
/// and non-color-only validation (`NFR-A11Y-001`/`002`).
final class TaskEditorScreen extends ConsumerStatefulWidget {
  const TaskEditorScreen({this.initial, super.key});

  /// The task being edited, or null when creating a new task.
  final TaskDetail? initial;

  bool get isEditing => initial != null;

  @override
  ConsumerState<TaskEditorScreen> createState() => _TaskEditorScreenState();
}

class _TaskEditorScreenState extends ConsumerState<TaskEditorScreen> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  late final TextEditingController _title;
  late final TextEditingController _scheduled;
  late final TextEditingController _estimate;
  late final TextEditingController _estimateDays;
  late final TextEditingController _estimateHours;
  late final TextEditingController _estimateMinutes;
  late final TextEditingController _estimateSeconds;

  /// The chosen linked-note id, or null for no link.
  ///
  /// Held as an id rather than a text controller because the user picks by title
  /// and never types an identifier — so there is nothing to mistype and nothing to
  /// silently discard at submit.
  String? _noteRelationId;

  /// The chosen parent-task id, or null for a top-level task.
  String? _parentTaskId;

  /// The tag ids selected from the offered vocabulary.
  final Set<String> _selectedTagIds = <String>{};

  LifeAreaId? _areaId;
  String _priority = 'none';
  bool _expanded = false;
  bool _saving = false;
  // Quiet local save-status tracking, aligned with the Notes editor pattern
  // (`UXR-FBK-001`): the editor surfaces a quiet `saved → dirty → saving`
  // chip that never announces on routine edits, and only the non-routine
  // `failed` state breaks the silence. This is presentation-only — it changes
  // nothing about when or how the task is persisted (`UXR-CMP-001`).
  bool _dirty = false;
  bool _saveFailed = false;

  // Mutually-exclusive due state. The single source of truth is [_dueDay] +
  // [_dueTimeOfDay] + [_dueExactTime]; the [DueIntent] passed to the shared
  // field is derived from them so a date-only value and an instant can never
  // coexist (`UXR-CMP-002`).
  bool _dueExactTime = false;
  LocalDate? _dueDay;
  LocalTime? _dueTimeOfDay;
  DateTimeFieldKind _dueKind = DateTimeFieldKind.empty;
  String? _dueError;

  // Recurrence state (create flow only, matching the baseline: recurrence is
  // attached to a freshly created task; editing scope lives on the detail).
  bool _repeats = false;
  String _recurrenceChoice = 'none';
  rce.RecurrenceFrequency _recFrequency = rce.RecurrenceFrequency.daily;
  int _recInterval = 1;
  final Set<int> _recWeekdays = <int>{};
  int? _recMonthDay;
  rce.RecurrenceEndMode _recEndMode = rce.RecurrenceEndMode.never;

  /// The inclusive end date for `RecurrenceEndMode.onDate`, or null when the user
  /// has not chosen one yet.
  ///
  /// "On date" used to be offered with nowhere to record the date, and the rule
  /// builder mapped it to `RecurrenceEnd.never` — so choosing it silently
  /// produced an unbounded series.
  String? _recEndDateIso;

  /// The occurrence count for `RecurrenceEndMode.afterCount`. This was a fixed
  /// hard-coded 10 with no way to change it.
  int _recEndCount = _defaultRecEndCount;

  static const int _defaultRecEndCount = 10;

  /// One-tap estimate values, in minutes.
  static const List<int> _estimatePresets = <int>[15, 30, 60, 90];

  /// Applies a preset, or clears it when the same value is tapped again.
  void _estimatePresetChosen(int minutes) {
    _markDirty();
    setState(() {
      final int seconds = _durationSeconds() == minutes * 60 ? 0 : minutes * 60;
      _setDurationSeconds(seconds);
    });
  }

  int _durationSeconds() =>
      (_intOrNull(_estimateDays.text) ?? 0) * 86400 +
      (_intOrNull(_estimateHours.text) ?? 0) * 3600 +
      (_intOrNull(_estimateMinutes.text) ?? 0) * 60 +
      (_intOrNull(_estimateSeconds.text) ?? 0);

  void _setDurationSeconds(int seconds) {
    _estimateDays.text = seconds == 0 ? '' : (seconds ~/ 86400).toString();
    _estimateHours.text = seconds == 0
        ? ''
        : ((seconds % 86400) ~/ 3600).toString();
    _estimateMinutes.text = seconds == 0
        ? ''
        : ((seconds % 3600) ~/ 60).toString();
    _estimateSeconds.text = seconds == 0 ? '' : (seconds % 60).toString();
    _syncEstimateMinutes();
  }

  void _syncEstimateMinutes() {
    _estimate.text = _durationSeconds() == 0
        ? ''
        : (_durationSeconds() ~/ 60).toString();
  }

  @override
  void initState() {
    super.initState();
    final TaskDetail? initial = widget.initial;
    _title = TextEditingController(text: initial?.title ?? '');
    _scheduled = TextEditingController(text: initial?.scheduledDate ?? '');
    _estimate = TextEditingController(
      text: initial?.estimateMinutes?.toString() ?? '',
    );
    final int totalSeconds =
        initial?.estimateSeconds ?? (initial?.estimateMinutes ?? 0) * 60;
    _estimateDays = TextEditingController(
      text: totalSeconds == 0 ? '' : (totalSeconds ~/ 86400).toString(),
    );
    _estimateHours = TextEditingController(
      text: totalSeconds == 0
          ? ''
          : ((totalSeconds % 86400) ~/ 3600).toString(),
    );
    _estimateMinutes = TextEditingController(
      text: totalSeconds == 0 ? '' : ((totalSeconds % 3600) ~/ 60).toString(),
    );
    _estimateSeconds = TextEditingController(
      text: totalSeconds == 0 ? '' : (totalSeconds % 60).toString(),
    );
    _selectedTagIds.addAll(initial?.tagIds ?? const <String>[]);
    _noteRelationId = initial?.noteId;
    _parentTaskId = initial?.parentTaskId;
    _priority = initial?.priorityWire ?? 'none';
    _areaId = initial == null ? null : LifeAreaId(initial.lifeAreaId);
    if (initial != null) {
      _expanded = true;
      _loadInitialDue(initial);
    }
  }

  void _loadInitialDue(TaskDetail initial) {
    if (initial.dueDate != null) {
      try {
        _dueDay = LocalDate.parse(initial.dueDate!);
        _dueExactTime = false;
        _dueKind = DateTimeFieldKind.valid;
      } on FormatException {
        _dueKind = DateTimeFieldKind.empty;
      }
      return;
    }
    if (initial.dueAtUtc != null) {
      final DateTime instant = DateTime.fromMicrosecondsSinceEpoch(
        initial.dueAtUtc!,
        isUtc: true,
      );
      _dueDay = LocalDate(instant.year, instant.month, instant.day);
      _dueTimeOfDay = LocalTime(instant.hour, instant.minute, instant.second);
      _dueExactTime = true;
      _dueKind = DateTimeFieldKind.valid;
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _scheduled.dispose();
    _estimate.dispose();
    _estimateDays.dispose();
    _estimateHours.dispose();
    _estimateMinutes.dispose();
    _estimateSeconds.dispose();

    super.dispose();
  }

  /// The quiet local save state the editor surfaces (`UXR-FBK-001`).
  LocalSaveState get _localSaveState {
    if (_saveFailed) {
      return LocalSaveState.failed;
    }
    if (_saving) {
      return LocalSaveState.saving;
    }
    if (_dirty) {
      return LocalSaveState.dirty;
    }
    return LocalSaveState.saved;
  }

  /// The quiet local save-status chip, aligned with the Notes editor
  /// (`UXR-FBK-001`). Routine states (saved / unsaved / saving) render through
  /// the shared save/sync contract as silent [StatusIndicator] chips; only the
  /// non-routine `failed` state announces and offers Retry. For a brand-new,
  /// untouched task there is nothing to report yet, so the chip is omitted
  /// until the form is dirty (or a save is in flight / failed).
  Widget _saveStatusChip(AppLocalizations l10n) {
    final LocalSaveState state = _localSaveState;
    final bool show =
        widget.isEditing ||
        _dirty ||
        _saving ||
        _saveFailed ||
        state != LocalSaveState.saved;
    if (!show) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: ForgeSpacing.xs),
      child: Align(
        alignment: Alignment.centerLeft,
        child: StatusIndicator(
          state: localSaveStatusViewState(
            state,
            LocalSaveStatusStrings(
              saved: l10n.taskEditorSaved,
              dirty: l10n.taskEditorStatusUnsaved,
              saving: l10n.taskEditorStatusSaving,
              conflict: l10n.taskEditorStatusUnsaved,
              failed: l10n.taskEditorStatusFailed,
              retryAction: l10n.actionRetry,
            ),
          ),
          intents: CallbackStatusIndicatorIntents(onRetry: (_) => _save()),
        ),
      ),
    );
  }

  /// Marks the form dirty on any edit so the quiet status chip reflects
  /// uncommitted changes. Clears a prior failure so a fresh edit can retry.
  void _markDirty() {
    if (_dirty && !_saveFailed) {
      return;
    }
    setState(() {
      _dirty = true;
      _saveFailed = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final List<TaskAreaOption> areas =
        ref.watch(tasksAreaOptionsProvider).value ?? const <TaskAreaOption>[];
    _areaId ??= ref.watch(tasksDefaultAreaProvider);

    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.isEditing ? l10n.taskEditorEditTitle : l10n.taskEditorNewTitle,
        ),
        actions: <Widget>[
          TextButton(
            onPressed: _saving ? null : _save,
            child: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(l10n.taskEditorSave),
          ),
        ],
      ),
      body: Form(
        key: _formKey,
        // Any field edit marks the form dirty so the quiet save-status chip
        // reflects uncommitted local changes (`UXR-FBK-001`). Routine edits
        // never announce; the chip is silent until a save fails.
        onChanged: _markDirty,
        child: ListView(
          restorationId: 'content-task-editor',
          padding: const EdgeInsets.all(ForgeSpacing.lg),
          children: <Widget>[
            ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: ForgeSizes.formMaxWidth,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  // Section 1 — title/completion. Title is the fast path and is
                  // always visible; completion is managed from the detail.
                  TextFormField(
                    controller: _title,
                    autofocus: !widget.isEditing,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: l10n.taskEditorTitleLabel,
                      hintText: l10n.taskEditorTitleHint,
                    ),
                    validator: (String? value) =>
                        (value == null || value.trim().isEmpty)
                        ? l10n.taskEditorTitleRequired
                        : null,
                  ),
                  _saveStatusChip(l10n),
                  const SizedBox(height: ForgeSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: () => setState(() => _expanded = !_expanded),
                      icon: Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                      ),
                      label: Text(
                        _expanded
                            ? l10n.taskEditorFewerOptions
                            : l10n.taskEditorMoreOptions,
                      ),
                    ),
                  ),
                  if (_expanded) ..._orderedSections(context, l10n, areas),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The ordered task-form sections (`UXR-SCR-003`): schedule → recurrence →
  /// organization → hierarchy/relations → notes. Reminders are managed on the
  /// task detail via the injected capability-aware slot, not in the form.
  List<Widget> _orderedSections(
    BuildContext context,
    AppLocalizations l10n,
    List<TaskAreaOption> areas,
  ) {
    return <Widget>[
      const SizedBox(height: ForgeSpacing.md),
      _section(l10n.taskSectionSchedule, _scheduleContent(context, l10n)),
      const SizedBox(height: ForgeSpacing.lg),
      _section(l10n.taskSectionRecurrence, _recurrenceContent(context, l10n)),
      const SizedBox(height: ForgeSpacing.lg),
      _section(
        l10n.taskSectionOrganization,
        _organizationContent(context, l10n, areas),
      ),
      const SizedBox(height: ForgeSpacing.lg),
      _section(l10n.taskSectionRelations, _relationsContent(l10n)),
      const SizedBox(height: ForgeSpacing.lg),
      _section(l10n.taskSectionNotes, _notesContent(l10n)),
    ];
  }

  Widget _section(String title, Widget child) {
    return Section(
      state: SectionViewState(title: title),
      intents: const _StaticSectionIntents(),
      child: child,
    );
  }

  Widget _scheduleContent(BuildContext context, AppLocalizations l10n) {
    final String tz = ref.read(tasksClockProvider).timezoneId();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DateTimeField(
          state: DateTimeFieldViewState(
            due: _currentDue(tz),
            exactTime: _dueExactTime,
            kind: _dueKind,
            label: l10n.taskEditorDue,
            displayText: _dueDisplay(l10n),
            timezoneLabel: _dueExactTime ? l10n.taskDueTimezone(tz) : null,
            errorMessage: _dueError,
            dateModeLabel: l10n.dateFieldModeDate,
            dateTimeModeLabel: l10n.dateFieldModeDateTime,
            noValueText: l10n.dateFieldNoValue,
            pickerTooltip: l10n.dateFieldPickerTooltip,
            clearTooltip: l10n.dateFieldClearTooltip,
            typedEntryDateLabel: l10n.dateFieldTypedEntryDate,
            typedEntryDateTimeLabel: l10n.dateFieldTypedEntryDateTime,
          ),
          intents: _DueIntentsAdapter(this),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        // Changing mode explains the stored interpretation/timezone
        // (`UXR-SCR-003`).
        Text(
          _dueExactTime
              ? l10n.taskDueModeExplainInstant
              : l10n.taskDueModeExplainDate,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: ForgeSpacing.sm),
        TextFormField(
          controller: _scheduled,
          decoration: InputDecoration(labelText: l10n.taskEditorScheduledDate),
          validator: _validateOptionalDate,
        ),
      ],
    );
  }

  Widget _recurrenceContent(BuildContext context, AppLocalizations l10n) {
    if (widget.isEditing) {
      // Editing scope for an existing series is offered on the task detail
      // (this occurrence / this and future), preserving the baseline flow.
      return Text(
        l10n.taskDetailRepeatsSummary,
        style: Theme.of(context).textTheme.bodyMedium,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        DropdownButtonFormField<String>(
          initialValue: _recurrenceChoice,
          decoration: InputDecoration(labelText: l10n.taskEditorRecurrence),
          items: <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: 'none',
              child: Text(l10n.recurrenceNone),
            ),
            DropdownMenuItem<String>(
              value: 'daily',
              child: Text(l10n.recurrenceDaily),
            ),
            DropdownMenuItem<String>(
              value: 'weekly',
              child: Text(l10n.recurrenceWeekly),
            ),
            DropdownMenuItem<String>(
              value: 'monthly',
              child: Text(l10n.recurrenceMonthly),
            ),
            DropdownMenuItem<String>(
              value: 'yearly',
              child: Text(l10n.recurrenceYearly),
            ),
            DropdownMenuItem<String>(
              value: 'custom',
              child: Text(l10n.taskEditorMoreOptions),
            ),
          ],
          onChanged: (String? value) {
            if (value == null) {
              return;
            }
            _markDirty();
            setState(() {
              _recurrenceChoice = value;
              _repeats = value != 'none';
              _recInterval = 1;
              _recWeekdays.clear();
              _recMonthDay = null;
              _recEndMode = rce.RecurrenceEndMode.never;
              _recEndDateIso = null;
              if (value != 'custom') {
                _recFrequency = switch (value) {
                  'daily' => rce.RecurrenceFrequency.daily,
                  'weekly' => rce.RecurrenceFrequency.weekly,
                  'monthly' => rce.RecurrenceFrequency.monthly,
                  'yearly' => rce.RecurrenceFrequency.yearly,
                  _ => _recFrequency,
                };
              }
            });
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.taskEditorMoreOptions),
          value: _recurrenceChoice == 'custom',
          onChanged: (bool enabled) {
            _markDirty();
            setState(() {
              _recurrenceChoice = enabled ? 'custom' : 'none';
              _repeats = enabled;
            });
          },
        ),
        if (_repeats && _recurrenceChoice == 'custom')
          rce.RecurrenceEditor(
            state: _recurrenceViewState(l10n),
            intents: _RecurrenceIntentsAdapter(this),
          ),
      ],
    );
  }

  rce.RecurrenceEditorViewState _recurrenceViewState(AppLocalizations l10n) {
    final Clock clock = ref.read(tasksClockProvider);
    final RecurrenceRule? rule = _buildRule(clock, _buildDue(clock));
    final List<String> preview = _recurrencePreview(rule);
    return rce.RecurrenceEditorViewState(
      frequency: _recFrequency,
      interval: _recInterval,
      // Valid so the shared editor's own commit affordance mirrors Save.
      kind: rce.RecurrenceEditorKind.valid,
      weekdays: _recWeekdays,
      monthDay: _recMonthDay,
      endMode: _recEndMode,
      endDateIso: _recEndDateIso,
      endCount: _recEndCount,
      endLabel: null,
      timezoneLabel: l10n.recurrenceTimezone(clock.timezoneId()),
      previewOccurrences: preview,
      summary: _recurrenceSummary(l10n),
      labels: rce.RecurrenceEditorLabels(
        semanticsLabel: l10n.taskSectionRecurrence,
        repeatsLabel: l10n.recurrenceEditorRepeats,
        dailyLabel: l10n.recurrenceDaily,
        weeklyLabel: l10n.recurrenceWeekly,
        monthlyLabel: l10n.recurrenceMonthly,
        yearlyLabel: l10n.recurrenceYearly,
        everyLabel: l10n.recurrenceInterval,
        onDaysLabel: l10n.recurrenceEditorOnDays,
        dayOfMonthLabel: l10n.recurrenceEditorDayOfMonth,
        endsLabel: l10n.recurrenceEndLabel,
        endNeverLabel: l10n.recurrenceEndNever,
        endOnDateLabel: l10n.recurrenceEditorEndOnDate,
        endAfterLabel: l10n.recurrenceEditorEndAfter,
        endDateLabel: l10n.recurrenceEditorEndDateLabel,
        endDatePickLabel: l10n.recurrenceEditorEndDatePick,
        endCountLabel: l10n.recurrenceEditorEndCountLabel,
        decreaseTooltip: l10n.recurrenceEditorDecrease,
        increaseTooltip: l10n.recurrenceEditorIncrease,
        nextOccurrencesLabel: l10n.recurrenceEditorNextOccurrences,
        editScopeThisLabel: l10n.recurrenceEditorScopeThis,
        editScopeThisAndFutureLabel: l10n.recurrenceEditThisAndFutureShort,
        editScopeAllLabel: l10n.recurrenceEditorScopeAll,
        saveLabel: l10n.recurrenceEditorSave,
        weekdayLabels: <String>[
          l10n.weekdayShortMon,
          l10n.weekdayShortTue,
          l10n.weekdayShortWed,
          l10n.weekdayShortThu,
          l10n.weekdayShortFri,
          l10n.weekdayShortSat,
          l10n.weekdayShortSun,
        ],
      ),
    );
  }

  Widget _organizationContent(
    BuildContext context,
    AppLocalizations l10n,
    List<TaskAreaOption> areas,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (areas.isNotEmpty) ...<Widget>[
          DropdownButtonFormField<String>(
            initialValue: _areaId?.value,
            decoration: InputDecoration(labelText: l10n.taskEditorArea),
            items: <DropdownMenuItem<String>>[
              for (final TaskAreaOption area in areas)
                DropdownMenuItem<String>(
                  value: area.id.value,
                  child: Text(area.name),
                ),
            ],
            onChanged: (String? value) => setState(
              () => _areaId = value == null ? _areaId : LifeAreaId(value),
            ),
          ),
          const SizedBox(height: ForgeSpacing.sm),
        ],
        DropdownButtonFormField<String>(
          initialValue: _priority,
          decoration: InputDecoration(labelText: l10n.taskEditorPriority),
          items: <DropdownMenuItem<String>>[
            for (final String wire in const <String>[
              'none',
              'low',
              'medium',
              'high',
              'urgent',
            ])
              DropdownMenuItem<String>(
                value: wire,
                child: Text(TaskLabels.priority(l10n, wire)),
              ),
          ],
          onChanged: (String? value) =>
              setState(() => _priority = value ?? 'none'),
        ),
        const SizedBox(height: ForgeSpacing.sm),
        // New Task stays focused on capture. Existing tag ids still round-trip
        // through the command contract, so hiding this control does not change
        // backend compatibility or older task data.
        if (widget.isEditing) ...<Widget>[
          _tagSelector(context, l10n),
          const SizedBox(height: ForgeSpacing.sm),
        ],
        Text(l10n.taskEditorEstimate),
        const SizedBox(height: ForgeSpacing.xs),
        Row(
          children: <Widget>[
            for (final (String label, TextEditingController controller)
                in <(String, TextEditingController)>[
                  ('Days', _estimateDays),
                  ('Hours', _estimateHours),
                  (l10n.taskEditorEstimate, _estimateMinutes),
                  ('Seconds', _estimateSeconds),
                ])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(right: ForgeSpacing.xs),
                  child: TextFormField(
                    controller: controller,
                    keyboardType: TextInputType.number,
                    inputFormatters: <TextInputFormatter>[
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(5),
                    ],
                    decoration: InputDecoration(labelText: label),
                    validator: (String? value) =>
                        _validateEstimate(l10n, value),
                    onChanged: (_) => _syncEstimateMinutes(),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: ForgeSpacing.xs),
        // Common durations as one tap each. Typing a number is still available;
        // these just remove the arithmetic for the four values people actually
        // use, and make the unit unambiguous.
        Wrap(
          spacing: ForgeSpacing.xs,
          children: <Widget>[
            for (final int minutes in _estimatePresets)
              ChoiceChip(
                key: ValueKey<String>('task-estimate-preset-$minutes'),
                label: Text(l10n.taskEditorEstimatePreset(minutes)),
                selected: _durationSeconds() == minutes * 60,
                onSelected: (_) => _estimatePresetChosen(minutes),
              ),
          ],
        ),
      ],
    );
  }

  /// Tags as selectable chips over the real tag vocabulary.
  ///
  /// Replaces a "Tags (comma separated)" text field whose typed values were
  /// persisted directly as tag *ids*. Because a tag id is a uuid, no name a user
  /// typed ever matched one, and the attach ran as `INSERT OR IGNORE`, so the tag
  /// silently disappeared on save. Selecting from the vocabulary means the id
  /// stored is an id that exists.
  Widget _tagSelector(BuildContext context, AppLocalizations l10n) {
    final List<TaskTagOption> options =
        ref.watch(tasksTagOptionsProvider).value ?? const <TaskTagOption>[];
    if (options.isEmpty) {
      // No vocabulary wired or no tags exist yet: say so instead of showing a
      // control that cannot store anything.
      return Text(
        l10n.taskEditorTagsUnavailable,
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          l10n.taskEditorTags,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: ForgeSpacing.xs),
        Wrap(
          spacing: ForgeSpacing.xs,
          runSpacing: ForgeSpacing.xs,
          children: <Widget>[
            for (final TaskTagOption option in options)
              FilterChip(
                key: ValueKey<String>('task-tag-${option.id}'),
                label: Text(option.name),
                selected: _selectedTagIds.contains(option.id),
                onSelected: (bool selected) {
                  _markDirty();
                  setState(() {
                    if (selected) {
                      _selectedTagIds.add(option.id);
                    } else {
                      _selectedTagIds.remove(option.id);
                    }
                  });
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _relationsContent(AppLocalizations l10n) {
    // Reparenting an existing task is not offered: `UpdateTaskInput` carries no
    // parentTaskId, and doing it properly has to honour area inheritance for
    // subtasks, the subtree-depth limit and cycle prevention — checks that belong
    // in the command, not the form. Stating that is honest; a control that
    // accepted the change and dropped it was not.
    if (widget.isEditing) {
      return TaskRelationRow(
        label: l10n.taskEditorParentLabel,
        kind: TaskRelationKind.parentTask,
        id: _parentTaskId,
        helperText: l10n.taskEditorParentFixed,
        onPick: null,
        onClear: null,
      );
    }
    return TaskRelationRow(
      label: l10n.taskEditorParentLabel,
      kind: TaskRelationKind.parentTask,
      id: _parentTaskId,
      onPick: () => _pickRelation(TaskRelationKind.parentTask),
      onClear: _parentTaskId == null
          ? null
          : () => setState(() {
              _markDirty();
              _parentTaskId = null;
            }),
    );
  }

  Widget _notesContent(AppLocalizations l10n) {
    return TaskRelationRow(
      label: l10n.taskEditorNoteLabel,
      kind: TaskRelationKind.linkedNote,
      id: _noteRelationId,
      onPick: () => _pickRelation(TaskRelationKind.linkedNote),
      onClear: _noteRelationId == null
          ? null
          : () => setState(() {
              _markDirty();
              _noteRelationId = null;
            }),
    );
  }

  /// Opens the title-based picker and stores the chosen id.
  ///
  /// The user searches by name; the identifier is carried internally and never
  /// rendered, so there is nothing to mistype and nothing to validate.
  Future<void> _pickRelation(TaskRelationKind kind) async {
    final TaskRelationCandidate? chosen = await showTaskRelationPicker(
      context,
      kind: kind,
      // A task can never be its own parent.
      excludeId: kind == TaskRelationKind.parentTask
          ? widget.initial?.id
          : null,
    );
    if (chosen == null || !mounted) {
      return;
    }
    setState(() {
      _markDirty();
      if (kind == TaskRelationKind.parentTask) {
        _parentTaskId = chosen.id;
      } else {
        _noteRelationId = chosen.id;
      }
    });
  }

  /// Reports a non-numeric or out-of-range estimate.
  ///
  /// The field had no validator and used `int.tryParse`, so "abc" or "-5" became
  /// null and the estimate silently vanished.
  String? _validateEstimate(AppLocalizations l10n, String? value) {
    final String trimmed = (value ?? '').trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final int? minutes = int.tryParse(trimmed);
    if (minutes == null) {
      return l10n.taskEditorEstimateInvalid;
    }
    if (minutes <= 0) {
      return l10n.taskEditorEstimatePositive;
    }
    return null;
  }

  // ---------------------------------------------------------------------------
  // Due (DateTimeField) intents and derivation.
  // ---------------------------------------------------------------------------

  DueIntent _currentDue(String tz) {
    final LocalDate? day = _dueDay;
    if (day == null) {
      return const NoDueIntent();
    }
    if (!_dueExactTime) {
      return FloatingDueDate(day);
    }
    final LocalTime? time = _dueTimeOfDay;
    if (time == null) {
      // Exact mode without a time yet: no instant is fabricated.
      return const NoDueIntent();
    }
    return ExactDueInstant(
      instantUtc: DateTime.utc(
        day.year,
        day.month,
        day.day,
        time.hour,
        time.minute,
        time.second,
      ),
      displayTimeZone: tz,
    );
  }

  String? _dueDisplay(AppLocalizations l10n) {
    final LocalDate? day = _dueDay;
    if (day == null) {
      return null;
    }
    if (!_dueExactTime) {
      return l10n.taskDueLabel(day.iso);
    }
    final LocalTime? time = _dueTimeOfDay;
    if (time == null) {
      return null;
    }
    return l10n.taskDueInstantLabel(
      day.iso,
      '${_pad2(time.hour)}:${_pad2(time.minute)}',
    );
  }

  void _dueModeChanged(bool exactTime) {
    _markDirty();
    setState(() {
      _dueExactTime = exactTime;
      if (!exactTime) {
        _dueTimeOfDay = null;
      }
      if (_dueDay == null) {
        _dueKind = DateTimeFieldKind.empty;
        _dueError = null;
      } else if (exactTime && _dueTimeOfDay == null) {
        _dueKind = DateTimeFieldKind.invalid;
        _dueError = context.l10n.taskEditorInvalidTime;
      } else {
        _dueKind = DateTimeFieldKind.valid;
        _dueError = null;
      }
    });
  }

  void _dueTyped(String raw) {
    _markDirty();
    final AppLocalizations l10n = context.l10n;
    final String text = raw.trim();
    if (text.isEmpty) {
      setState(() {
        _dueDay = null;
        _dueTimeOfDay = null;
        _dueKind = DateTimeFieldKind.empty;
        _dueError = null;
      });
      return;
    }
    if (!_dueExactTime) {
      try {
        final LocalDate day = LocalDate.parse(text);
        setState(() {
          _dueDay = day;
          _dueKind = DateTimeFieldKind.valid;
          _dueError = null;
        });
      } on FormatException {
        setState(() {
          _dueKind = DateTimeFieldKind.invalid;
          _dueError = l10n.taskEditorInvalidDate;
        });
      }
      return;
    }
    final List<String> parts = text.split(RegExp(r'[ T]'));
    try {
      final LocalDate day = LocalDate.parse(parts[0]);
      if (parts.length < 2) {
        throw const FormatException('time required');
      }
      final LocalTime time = LocalTime.parse(parts[1]);
      setState(() {
        _dueDay = day;
        _dueTimeOfDay = time;
        _dueKind = DateTimeFieldKind.valid;
        _dueError = null;
      });
    } on FormatException {
      setState(() {
        _dueKind = DateTimeFieldKind.invalid;
        _dueError = l10n.taskEditorInvalidDate;
      });
    }
  }

  Future<void> _duePicker() async {
    _markDirty();
    final AppLocalizations l10n = context.l10n;
    final DateTime seed = _dueDay == null
        ? DateTime.now()
        : DateTime(_dueDay!.year, _dueDay!.month, _dueDay!.day);
    final DateTime? pickedDate = await showDatePicker(
      context: context,
      initialDate: seed,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (pickedDate == null || !mounted) {
      return;
    }
    final LocalDate day = LocalDate(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
    );
    if (!_dueExactTime) {
      setState(() {
        _dueDay = day;
        _dueTimeOfDay = null;
        _dueKind = DateTimeFieldKind.valid;
        _dueError = null;
      });
      return;
    }
    final TimeOfDay? pickedTime = await showTimePicker(
      context: context,
      initialTime: _dueTimeOfDay == null
          ? TimeOfDay.now()
          : TimeOfDay(hour: _dueTimeOfDay!.hour, minute: _dueTimeOfDay!.minute),
    );
    if (!mounted) {
      return;
    }
    if (pickedTime == null) {
      setState(() {
        _dueDay = day;
        _dueKind = DateTimeFieldKind.invalid;
        _dueError = l10n.taskEditorInvalidTime;
      });
      return;
    }
    setState(() {
      _dueDay = day;
      _dueTimeOfDay = LocalTime(pickedTime.hour, pickedTime.minute);
      _dueKind = DateTimeFieldKind.valid;
      _dueError = null;
    });
  }

  void _dueClear() {
    _markDirty();
    setState(() {
      _dueDay = null;
      _dueTimeOfDay = null;
      _dueKind = DateTimeFieldKind.empty;
      _dueError = null;
    });
  }

  // ---------------------------------------------------------------------------
  // Recurrence (RecurrenceEditor) intents and derivation.
  // ---------------------------------------------------------------------------

  void _recFrequencyChanged(rce.RecurrenceFrequency frequency) {
    _markDirty();
    setState(() => _recFrequency = frequency);
  }

  void _recIntervalChanged(int interval) {
    _markDirty();
    setState(() => _recInterval = interval < 1 ? 1 : interval);
  }

  void _recWeekdayToggled(int weekday) {
    _markDirty();
    setState(() {
      if (!_recWeekdays.add(weekday)) {
        _recWeekdays.remove(weekday);
      }
    });
  }

  void _recMonthDayChanged(int day) {
    _markDirty();
    setState(() => _recMonthDay = day);
  }

  void _recEndModeChanged(rce.RecurrenceEndMode mode) {
    _markDirty();
    setState(() => _recEndMode = mode);
  }

  void _recEndDateChanged(String isoDate) {
    _markDirty();
    setState(() => _recEndDateIso = isoDate);
  }

  void _recEndCountChanged(int count) {
    _markDirty();
    setState(() => _recEndCount = count < 1 ? 1 : count);
  }

  String _recurrenceSummary(AppLocalizations l10n) {
    String base = switch (_recFrequency) {
      rce.RecurrenceFrequency.daily => l10n.recurrenceSummaryDaily(
        _recInterval,
      ),
      rce.RecurrenceFrequency.weekly => l10n.recurrenceSummaryWeekly(
        _recInterval,
      ),
      rce.RecurrenceFrequency.monthly => l10n.recurrenceSummaryMonthly(
        _recInterval,
      ),
      rce.RecurrenceFrequency.yearly => l10n.recurrenceSummaryYearly(
        _recInterval,
      ),
    };
    if (_recFrequency == rce.RecurrenceFrequency.weekly &&
        _recWeekdays.isNotEmpty) {
      final List<int> ordered = _recWeekdays.toList()..sort();
      final String days = ordered
          .map((int iso) => _weekdayShort(l10n, iso))
          .join(', ');
      base = '$base ${l10n.recurrenceSummaryOnDays(days)}';
    }
    if (_recEndMode == rce.RecurrenceEndMode.afterCount) {
      base = '$base${l10n.recurrenceSummaryEndCount(_recEndCount)}';
    }
    // The summary states the real bound. When "On date" is selected but no date
    // has been chosen yet it says so, rather than reading as an unbounded series
    // and quietly saving as one.
    if (_recEndMode == rce.RecurrenceEndMode.onDate) {
      final String? iso = _recEndDateIso;
      base = iso == null || iso.isEmpty
          ? '$base${l10n.recurrenceSummaryEndDateMissing}'
          : '$base${l10n.recurrenceSummaryEndDate(iso)}';
    }
    return base;
  }

  // ---------------------------------------------------------------------------
  // Save (unchanged command logic; presentation-only migration).
  // ---------------------------------------------------------------------------

  String? _validateOptionalDate(String? value) {
    if (value == null || value.trim().isEmpty) {
      return null;
    }
    try {
      LocalDate.parse(value.trim());
      return null;
    } on FormatException {
      return context.l10n.taskEditorInvalidDate;
    }
  }

  Future<void> _save() async {
    final AppLocalizations l10n = context.l10n;
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    final TaskCommandService? commands = ref.read(tasksCommandServiceProvider);
    final ProfileId? profile = ref.read(tasksProfileProvider);
    final Clock clock = ref.read(tasksClockProvider);
    if (commands == null || profile == null) {
      _showError(l10n, 'tasks.unavailable');
      return;
    }

    final TaskDue? due = _buildDue(clock);
    if (due == null) {
      // Exact mode selected without a valid time; surface the field error and
      // retain all input (`UXR-SAFE-003`).
      setState(() {
        _dueKind = DateTimeFieldKind.invalid;
        _dueError = l10n.taskEditorInvalidTime;
      });
      _showError(l10n, 'task.invalid_field');
      return;
    }

    setState(() => _saving = true);
    final CommandId Function() nextId = ref.read(tasksCommandIdFactoryProvider);

    Result<CommittedCommandResult> result;
    String? createdId;
    if (widget.isEditing) {
      result = await commands.update(
        commandId: nextId(),
        profileId: profile,
        taskId: TaskId(widget.initial!.id),
        input: UpdateTaskInput(
          title: _title.text.trim(),
          priority: TaskPriority.fromWire(_priority),
          due: due,
          scheduledDate: Opt<String?>(_trimOrNull(_scheduled.text)),
          estimateMinutes: Opt<int?>(
            _durationSeconds() == 0 ? null : (_durationSeconds() ~/ 60),
          ),
          estimateSeconds: Opt<int?>(
            _durationSeconds() == 0 ? null : _durationSeconds(),
          ),
          noteId: Opt<NoteId?>(_noteIdOrNull()),
          lifeAreaId: _areaId,
        ),
      );
    } else {
      final LifeAreaId? area = _areaId;
      if (area == null) {
        setState(() => _saving = false);
        _showError(l10n, 'tasks.unavailable');
        return;
      }
      result = await commands.create(
        commandId: nextId(),
        profileId: profile,
        input: CreateTaskInput(
          lifeAreaId: area,
          title: _title.text.trim(),
          priority: TaskPriority.fromWire(_priority),
          due: due,
          scheduledDate: _trimOrNull(_scheduled.text),
          estimateMinutes: _durationSeconds() == 0
              ? null
              : (_durationSeconds() ~/ 60),
          estimateSeconds: _durationSeconds() == 0 ? null : _durationSeconds(),
          noteId: _noteIdOrNull(),
          parentTaskId: _parentIdOrNull(),
          tagIds: _tagList(),
        ),
      );
      createdId = result.valueOrNull == null
          ? null
          : _idFromPayload(result.valueOrNull!.resultPayload);
    }

    // Attach recurrence for a freshly created task (R-TASK-005).
    if (!widget.isEditing &&
        _repeats &&
        createdId != null &&
        result is Success<CommittedCommandResult>) {
      final recurrence = ref.read(tasksRecurrenceServiceProvider);
      final RecurrenceRule? rule = _buildRule(clock, due);
      if (recurrence != null && rule != null) {
        await recurrence.setRecurrence(
          commandId: nextId(),
          profileId: profile,
          taskId: TaskId(createdId),
          input: SetRecurrenceInput(rule: rule),
        );
      }
    }

    if (!mounted) {
      return;
    }
    switch (result) {
      case Success<CommittedCommandResult>():
        // Committed locally: the quiet status settles to saved before the
        // editor closes (`UXR-FBK-001`).
        setState(() {
          _saving = false;
          _dirty = false;
          _saveFailed = false;
        });
        Navigator.of(context).pop(true);
      case Failed<CommittedCommandResult>(failure: final Failure failure):
        // A failure retains all entered text and surfaces the non-routine
        // "Couldn't save" status with Retry (`UXR-SAFE-003`, `UXR-FBK-001`).
        setState(() {
          _saving = false;
          _saveFailed = true;
        });
        _showError(l10n, failure.code);
    }
  }

  TaskDue? _buildDue(Clock clock) {
    final LocalDate? day = _dueDay;
    if (day == null) {
      return TaskDue.none;
    }
    if (!_dueExactTime) {
      return TaskDue.onDate(day.iso);
    }
    final LocalTime? time = _dueTimeOfDay;
    if (time == null) {
      return null;
    }
    final int micros = DateTime.utc(
      day.year,
      day.month,
      day.day,
      time.hour,
      time.minute,
      time.second,
    ).microsecondsSinceEpoch;
    return TaskDue.atInstant(utcMicros: micros, timezoneId: clock.timezoneId());
  }

  RecurrenceRule? _buildRule(Clock clock, TaskDue? due) {
    if (!_repeats) {
      return null;
    }
    final String startIso =
        due?.dueDate ??
        (_scheduled.text.trim().isNotEmpty ? _scheduled.text.trim() : null) ??
        _todayIso(clock);
    try {
      final LocalDate start = LocalDate.parse(startIso);
      final RecurrenceFrequency freq = _toDomainFrequency(_recFrequency);
      final RecurrenceEnd end = switch (_recEndMode) {
        rce.RecurrenceEndMode.never => RecurrenceEnd.never,
        rce.RecurrenceEndMode.afterCount => RecurrenceEnd.count(
          _recEndCount < 1 ? 1 : _recEndCount,
        ),
        // Honours the chosen date instead of discarding it. Until a date has been
        // picked the series is genuinely unbounded, and the summary/preview say
        // so, so the state is never misrepresented.
        rce.RecurrenceEndMode.onDate => switch (_recEndDateIso) {
          final String iso when iso.isNotEmpty => RecurrenceEnd.until(
            LocalDate.parse(iso),
          ),
          _ => RecurrenceEnd.never,
        },
      };
      return RecurrenceRule(
        frequency: freq,
        start: start,
        timezoneId: clock.timezoneId(),
        interval: _recInterval < 1 ? 1 : _recInterval,
        byWeekdays:
            freq == RecurrenceFrequency.weekly && _recWeekdays.isNotEmpty
            ? _recWeekdays.map(RecurrenceWeekday.fromIso).toSet()
            : null,
        byMonthDays: freq == RecurrenceFrequency.monthly && _recMonthDay != null
            ? <int>{_recMonthDay!}
            : null,
        end: end,
      );
    } on FormatException {
      return null;
    }
  }

  /// Blocking tier: a save failure retains every entered value, so the message
  /// stays until dismissed rather than vanishing while the user re-reads the form.
  void _showError(AppLocalizations l10n, String code) => showForgeMessage(
    context,
    TaskLabels.failure(l10n, code),
    tier: ForgeMessageTier.blocking,
  );

  /// The selected tag ids, in a stable order. Every value is an id taken from the
  /// offered vocabulary, so it always resolves to an existing tag row.
  List<String> _tagList() => _selectedTagIds.toList(growable: false)..sort();

  static RecurrenceFrequency _toDomainFrequency(rce.RecurrenceFrequency f) =>
      switch (f) {
        rce.RecurrenceFrequency.daily => RecurrenceFrequency.daily,
        rce.RecurrenceFrequency.weekly => RecurrenceFrequency.weekly,
        rce.RecurrenceFrequency.monthly => RecurrenceFrequency.monthly,
        rce.RecurrenceFrequency.yearly => RecurrenceFrequency.yearly,
      };

  static List<String> _recurrencePreview(RecurrenceRule? rule) {
    if (rule == null) {
      return const <String>[];
    }
    return RecurrenceEngine.take(
      rule,
      limit: 3,
    ).map((LocalDate d) => d.iso).toList(growable: false);
  }

  static String _weekdayShort(AppLocalizations l10n, int isoWeekday) =>
      switch (isoWeekday) {
        1 => l10n.weekdayShortMon,
        2 => l10n.weekdayShortTue,
        3 => l10n.weekdayShortWed,
        4 => l10n.weekdayShortThu,
        5 => l10n.weekdayShortFri,
        6 => l10n.weekdayShortSat,
        _ => l10n.weekdayShortSun,
      };

  static String _pad2(int value) => value.toString().padLeft(2, '0');

  static String? _trimOrNull(String value) =>
      value.trim().isEmpty ? null : value.trim();

  static int? _intOrNull(String value) => int.tryParse(value.trim());

  /// The chosen linked note, or null.
  ///
  /// The value came from the picker, so it is a real id by construction. The
  /// previous helpers parsed user-typed text inside
  /// `catch (FormatException) { return null; }`, which is exactly how a mistyped
  /// id turned into a successful save with no relation and no message.
  NoteId? _noteIdOrNull() {
    final String? id = _noteRelationId;
    return id == null || id.isEmpty ? null : NoteId(id);
  }

  /// The chosen parent task, or null for a top-level task.
  TaskId? _parentIdOrNull() {
    final String? id = _parentTaskId;
    return id == null || id.isEmpty ? null : TaskId(id);
  }

  static String _todayIso(Clock clock) {
    final DateTime now = clock.utcNow();
    return '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-'
        '${now.day.toString().padLeft(2, '0')}';
  }

  static String? _idFromPayload(String? payload) {
    if (payload == null) {
      return null;
    }
    final RegExp idPattern = RegExp(r'"id"\s*:\s*"([^"]+)"');
    return idPattern.firstMatch(payload)?.group(1);
  }
}

/// No-op [SectionIntents] for the editor's static (non-collapsible,
/// non-actionable) grouping sections.
final class _StaticSectionIntents implements SectionIntents {
  const _StaticSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

/// Routes [DateTimeField] intents into the editor state.
final class _DueIntentsAdapter implements DateTimeFieldIntents {
  _DueIntentsAdapter(this._state);

  final _TaskEditorScreenState _state;

  @override
  void modeChanged({required bool exactTime}) =>
      _state._dueModeChanged(exactTime);

  @override
  void typedEntrySubmitted(String raw) => _state._dueTyped(raw);

  @override
  void pickerRequested() => _state._duePicker();

  @override
  void clearRequested() => _state._dueClear();
}

/// Routes [RecurrenceEditor] intents into the editor state.
final class _RecurrenceIntentsAdapter implements rce.RecurrenceEditorIntents {
  _RecurrenceIntentsAdapter(this._state);

  final _TaskEditorScreenState _state;

  @override
  void frequencyChanged(rce.RecurrenceFrequency frequency) =>
      _state._recFrequencyChanged(frequency);

  @override
  void intervalChanged(int interval) => _state._recIntervalChanged(interval);

  @override
  void weekdayToggled(int weekday) => _state._recWeekdayToggled(weekday);

  @override
  void monthDayChanged(int day) => _state._recMonthDayChanged(day);

  @override
  void endModeChanged(rce.RecurrenceEndMode mode) =>
      _state._recEndModeChanged(mode);

  @override
  void endDateChanged(String isoDate) => _state._recEndDateChanged(isoDate);

  @override
  void endCountChanged(int count) => _state._recEndCountChanged(count);

  @override
  void editScopeChosen(rce.RecurrenceEditScope scope) {
    // Edit-scope only applies to an existing series (impact-choice state),
    // which the create flow never enters.
  }

  @override
  void commitRequested() => _state._save();
}
