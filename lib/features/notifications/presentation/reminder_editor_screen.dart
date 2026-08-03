import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/domain/local_date_time.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notifications/application/reminder_command_service.dart';
import 'package:forge/features/notifications/application/reminder_commands.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/presentation/reminder_labels.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Opens the reminder editor as a modal fullscreen dialog and returns true when
/// a reminder was committed (R-NOTIFY-001).
Future<bool> showReminderEditor(
  BuildContext context, {
  required ReminderOwnerRef owner,
  required List<ReminderCategory> allowedCategories,
}) async {
  final bool? created = await Navigator.of(context, rootNavigator: true)
      .push<bool>(
        MaterialPageRoute<bool>(
          fullscreenDialog: true,
          builder: (_) => ReminderEditorScreen(
            owner: owner,
            allowedCategories: allowedCategories,
          ),
        ),
      );
  return created ?? false;
}

/// The reminder creation editor (R-NOTIFY-001, R-NOTIFY-002, R-GEN-005).
///
/// A [SegmentedButton] selects the [ReminderTriggerKind]: absolute picks a
/// wall-clock date+time, offset picks a signed minutes-before-due value.
/// Confirm is enabled only when exactly one trigger input matching the selected
/// kind is present, and is disabled while the command future is in flight. On a
/// committed [Success] it shows success and pops; on [Failed] it retains every
/// entered value and offers retry reusing the same [CommandId] so a retry is an
/// idempotent replay, never a duplicate (R-GEN-005, R-NOTIFY-005).
final class ReminderEditorScreen extends ConsumerStatefulWidget {
  const ReminderEditorScreen({
    required this.owner,
    required this.allowedCategories,
    super.key,
  });

  final ReminderOwnerRef owner;
  final List<ReminderCategory> allowedCategories;

  @override
  ConsumerState<ReminderEditorScreen> createState() =>
      _ReminderEditorScreenState();
}

class _ReminderEditorScreenState extends ConsumerState<ReminderEditorScreen> {
  ReminderTriggerKind _kind = ReminderTriggerKind.absolute;
  late ReminderCategory _category;
  DateTime? _absoluteDate;
  TimeOfDay? _absoluteTime;
  final TextEditingController _offsetController = TextEditingController();

  bool _inFlight = false;
  Failure? _lastFailure;

  /// The stable command id for this editor session. Reused across retries so a
  /// retry after a transient failure is an idempotent replay (R-GEN-005).
  CommandId? _pendingCommandId;
  ReminderId? _pendingReminderId;

  @override
  void initState() {
    super.initState();
    _category = widget.allowedCategories.isEmpty
        ? ReminderCategory.forOwner(widget.owner.ownerType)
        : widget.allowedCategories.first;
    _offsetController.addListener(_onChanged);
  }

  @override
  void dispose() {
    _offsetController.dispose();
    super.dispose();
  }

  void _onChanged() => setState(() {});

  int? get _offsetMinutes {
    final int? value = int.tryParse(_offsetController.text.trim());
    if (value == null || value <= 0) {
      return null;
    }
    return value;
  }

  bool get _hasValidTrigger => switch (_kind) {
    ReminderTriggerKind.absolute =>
      _absoluteDate != null && _absoluteTime != null,
    ReminderTriggerKind.offset => _offsetMinutes != null,
  };

  bool get _canConfirm => _hasValidTrigger && !_inFlight;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final String timezone = ref.watch(reminderTimezoneProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.reminderEditorTitle),
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: l10n.reminderEditorCancel,
          onPressed: _inFlight ? null : () => Navigator.of(context).pop(false),
        ),
      ),
      body: ListView(
        restorationId: 'content-reminder-editor',
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        children: <Widget>[
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ForgeSizes.readableContentMaxWidth,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (widget.allowedCategories.length > 1) ...<Widget>[
                  _label(context, l10n.reminderEditorCategoryLabel),
                  const SizedBox(height: ForgeSpacing.xs),
                  _categorySelector(l10n),
                  const SizedBox(height: ForgeSpacing.md),
                ],
                _label(context, l10n.reminderEditorTriggerLabel),
                const SizedBox(height: ForgeSpacing.xs),
                _triggerSelector(l10n),
                const SizedBox(height: ForgeSpacing.md),
                if (_kind == ReminderTriggerKind.absolute)
                  _absoluteFields(context, l10n)
                else
                  _offsetField(l10n),
                const SizedBox(height: ForgeSpacing.md),
                Text(
                  l10n.reminderEditorTimezone(timezone),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: ForgeSpacing.sm),
                Text(
                  l10n.reminderPermissionExplanation,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                if (_lastFailure != null) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.md),
                  _failureBanner(context, l10n),
                ],
                const SizedBox(height: ForgeSpacing.lg),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: _canConfirm ? _submit : null,
                        icon: _inFlight
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.add_alert_outlined),
                        label: Text(
                          _lastFailure == null
                              ? l10n.reminderEditorConfirm
                              : l10n.reminderRetry,
                        ),
                      ),
                    ),
                  ],
                ),
                if (!_hasValidTrigger) ...<Widget>[
                  const SizedBox(height: ForgeSpacing.xs),
                  Text(
                    _kind == ReminderTriggerKind.absolute
                        ? l10n.reminderEditorSelectDateTime
                        : l10n.reminderEditorEnterOffset,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _label(BuildContext context, String text) =>
      Text(text, style: Theme.of(context).textTheme.labelLarge);

  Widget _categorySelector(AppLocalizations l10n) {
    return DropdownButtonFormField<ReminderCategory>(
      initialValue: _category,
      decoration: const InputDecoration(border: OutlineInputBorder()),
      items: <DropdownMenuItem<ReminderCategory>>[
        for (final ReminderCategory c in widget.allowedCategories)
          DropdownMenuItem<ReminderCategory>(
            value: c,
            child: Text(ReminderLabels.category(l10n, c)),
          ),
      ],
      onChanged: _inFlight
          ? null
          : (ReminderCategory? value) {
              if (value != null) {
                setState(() => _category = value);
              }
            },
    );
  }

  Widget _triggerSelector(AppLocalizations l10n) {
    return SegmentedButton<ReminderTriggerKind>(
      segments: <ButtonSegment<ReminderTriggerKind>>[
        ButtonSegment<ReminderTriggerKind>(
          value: ReminderTriggerKind.absolute,
          icon: const Icon(Icons.schedule),
          label: Text(l10n.reminderTriggerAbsolute),
        ),
        ButtonSegment<ReminderTriggerKind>(
          value: ReminderTriggerKind.offset,
          icon: const Icon(Icons.timelapse),
          label: Text(l10n.reminderTriggerOffset),
        ),
      ],
      selected: <ReminderTriggerKind>{_kind},
      onSelectionChanged: _inFlight
          ? null
          : (Set<ReminderTriggerKind> selection) {
              setState(() {
                _kind = selection.first;
                _lastFailure = null;
              });
            },
    );
  }

  Widget _absoluteFields(BuildContext context, AppLocalizations l10n) {
    final MaterialLocalizations material = MaterialLocalizations.of(context);
    final String dateText = _absoluteDate == null
        ? l10n.reminderEditorPickDate
        : material.formatMediumDate(_absoluteDate!);
    final String timeText = _absoluteTime == null
        ? l10n.reminderEditorPickTime
        : _absoluteTime!.format(context);
    return Wrap(
      spacing: ForgeSpacing.sm,
      runSpacing: ForgeSpacing.sm,
      children: <Widget>[
        OutlinedButton.icon(
          onPressed: _inFlight ? null : _pickDate,
          icon: const Icon(Icons.calendar_today),
          label: Text(dateText),
        ),
        OutlinedButton.icon(
          onPressed: _inFlight ? null : _pickTime,
          icon: const Icon(Icons.access_time),
          label: Text(timeText),
        ),
      ],
    );
  }

  Widget _offsetField(AppLocalizations l10n) {
    return TextField(
      controller: _offsetController,
      enabled: !_inFlight,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(
        border: const OutlineInputBorder(),
        labelText: l10n.reminderEditorOffsetLabel,
        hintText: l10n.reminderEditorOffsetHint,
        errorText:
            _offsetController.text.trim().isNotEmpty && _offsetMinutes == null
            ? l10n.reminderEditorOffsetInvalid
            : null,
      ),
    );
  }

  Widget _failureBanner(BuildContext context, AppLocalizations l10n) {
    final ThemeData theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(ForgeSpacing.sm),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(ForgeRadii.control),
      ),
      child: Row(
        children: <Widget>[
          Icon(Icons.error_outline, color: theme.colorScheme.onErrorContainer),
          const SizedBox(width: ForgeSpacing.xs),
          Expanded(
            child: Text(
              l10n.reminderSaveFailed,
              style: TextStyle(color: theme.colorScheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickDate() async {
    final DateTime now = DateTime.now();
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: _absoluteDate ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) {
      setState(() {
        _absoluteDate = picked;
        _lastFailure = null;
      });
    }
  }

  Future<void> _pickTime() async {
    final TimeOfDay? picked = await showTimePicker(
      context: context,
      initialTime: _absoluteTime ?? TimeOfDay.now(),
    );
    if (picked != null) {
      setState(() {
        _absoluteTime = picked;
        _lastFailure = null;
      });
    }
  }

  Future<void> _submit() async {
    final ReminderCommandService? commands = ref.read(
      reminderCommandServiceProvider,
    );
    final ProfileId? profile = ref.read(remindersProfileProvider);
    if (commands == null || profile == null || !_hasValidTrigger) {
      return;
    }
    final String timezone = ref.read(reminderTimezoneProvider);

    // Reuse the same command + reminder id across retries so a retry is an
    // idempotent replay of the exact same request, never a duplicate reminder
    // (R-GEN-005).
    _pendingCommandId ??= ref.read(reminderCommandIdFactoryProvider)();
    _pendingReminderId ??= ref.read(reminderIdFactoryProvider)();

    final CreateReminderInput input = CreateReminderInput(
      ownerType: widget.owner.ownerType,
      ownerId: widget.owner.ownerId,
      triggerKind: _kind,
      timezoneId: timezone,
      category: _category,
      absoluteLocal: _kind == ReminderTriggerKind.absolute
          ? _localDateTime()
          : null,
      offsetMinutes: _kind == ReminderTriggerKind.offset
          ? _offsetMinutes
          : null,
    );

    setState(() {
      _inFlight = true;
      _lastFailure = null;
    });

    final Result<CommittedCommandResult> result = await commands.create(
      commandId: _pendingCommandId!,
      profileId: profile,
      reminderId: _pendingReminderId!,
      input: input,
    );

    if (!mounted) {
      return;
    }

    switch (result) {
      case Success<CommittedCommandResult>():
        // Only after the committed result do we ask for permission and
        // reconcile the horizon (R-NOTIFY-002, R-NOTIFY-004).
        await ref.read(reminderServiceProvider)?.requestPermissionAfterEnable();
        reconcileAfterCommitWidget(ref);
        if (!mounted) {
          return;
        }
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(context.l10n.reminderCreatedConfirm)),
        );
        Navigator.of(context).pop(true);
      case Failed<CommittedCommandResult>(failure: final Failure failure):
        setState(() {
          _inFlight = false;
          _lastFailure = failure;
        });
    }
  }

  LocalDateTime _localDateTime() {
    final DateTime date = _absoluteDate!;
    final TimeOfDay time = _absoluteTime!;
    return LocalDateTime(
      LocalDate(date.year, date.month, date.day),
      LocalTime(time.hour, time.minute),
    );
  }
}
