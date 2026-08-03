/// The shared `DateTimeField` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-CMP-005`).
///
/// `DateTimeField` edits a task/record due value that is either a date-only
/// [FloatingDueDate] or an absolute [ExactDueInstant], selected by an explicit
/// mode toggle. It is presentation-only: it receives an immutable
/// [DateTimeFieldViewState] and emits typed [DateTimeFieldIntents], and it
/// never touches database tables, network adapters, secure storage, or platform
/// plugins (`UXR-CMP-001`).
///
/// Behavior contract (design "Shared component contracts" table):
///  * Modes: date-only and exact-time; a clear affordance sets [NoDueIntent].
///  * States empty, valid, invalid, and DST ambiguity are all supported; the
///    invalid and DST-ambiguity states pair an icon with a text message and the
///    field shape, never color alone (`UXR-CMP-004`).
///  * Entry: both typed entry and a picker request are exposed.
///  * The accessible value announces the resolved intent and, in exact-time
///    mode, the timezone.
///  * **Never stores both due forms.** The state carries a single [DueIntent]
///    from the sealed hierarchy, so a date-only value and an instant can never
///    coexist, and a [FloatingDueDate] is never silently converted to an
///    instant — switching mode is always an explicit user intent surfaced
///    through [DateTimeFieldIntents.modeChanged] (`UXR-CMP-002`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The mutually-exclusive states a [DateTimeField] can present.
enum DateTimeFieldKind {
  /// No due value is set.
  empty,

  /// The current value is valid.
  valid,

  /// The typed/selected value is invalid.
  invalid,

  /// The selected wall-clock time is ambiguous or skipped due to a DST change.
  dstAmbiguity,
}

/// Immutable view state for a [DateTimeField] (`UXR-CMP-001`).
///
/// [due] is the single source of truth for the value; the [exactTime] flag only
/// selects which editor is shown and must stay consistent with [due]
/// (guaranteed by [dueIntentMatchesMode]).
@immutable
final class DateTimeFieldViewState {
  const DateTimeFieldViewState({
    required this.due,
    required this.exactTime,
    this.kind = DateTimeFieldKind.empty,
    this.label = 'Due',
    this.displayText,
    this.timezoneLabel,
    this.errorMessage,
    this.dstMessage,
    this.dateModeLabel = 'Date',
    this.dateTimeModeLabel = 'Date & time',
    this.noValueText = 'No due date',
    this.pickerTooltip = 'Pick a date',
    this.clearTooltip = 'Clear due date',
    this.typedEntryDateLabel = 'Type a date',
    this.typedEntryDateTimeLabel = 'Type a date and time',
  }) : assert(
         (due is NoDueIntent) ||
             (exactTime ? due is ExactDueInstant : due is FloatingDueDate),
         'due must match the current mode (never both forms)',
       );

  /// The single due intent (date-only, instant, or none).
  final DueIntent due;

  /// Whether the exact-time editor is shown (else date-only).
  final bool exactTime;

  /// Which state is being presented.
  final DateTimeFieldKind kind;

  /// The already-localized field label (persistent).
  final String label;

  /// The already-localized rendering of the current value.
  final String? displayText;

  /// The already-localized timezone label (shown in exact-time mode).
  final String? timezoneLabel;

  /// Already-localized invalid message.
  final String? errorMessage;

  /// Already-localized DST-ambiguity message.
  final String? dstMessage;

  /// Already-localized label for the date-only mode segment.
  final String dateModeLabel;

  /// Already-localized label for the exact date-and-time mode segment.
  final String dateTimeModeLabel;

  /// Already-localized placeholder shown when no due value is set.
  final String noValueText;

  /// Already-localized tooltip for the picker affordance.
  final String pickerTooltip;

  /// Already-localized tooltip for the clear affordance.
  final String clearTooltip;

  /// Already-localized label for the typed date-only entry field.
  final String typedEntryDateLabel;

  /// Already-localized label for the typed date-and-time entry field.
  final String typedEntryDateTimeLabel;

  /// Whether a value is set.
  bool get hasValue => due is! NoDueIntent;
}

/// Typed intents a [DateTimeField] emits (`UXR-CMP-001`).
abstract interface class DateTimeFieldIntents {
  /// The user switched between date-only and exact-time mode. The controller
  /// decides how to map the value; the component never fabricates an instant
  /// from a floating date.
  void modeChanged({required bool exactTime});

  /// The user submitted a typed value; the controller parses it and returns a
  /// new [DueIntent] in view state.
  void typedEntrySubmitted(String raw);

  /// The user requested the date/time picker.
  void pickerRequested();

  /// The user cleared the value (sets [NoDueIntent]).
  void clearRequested();
}

/// The shared date/time field. See the library doc comment for the contract.
final class DateTimeField extends StatelessWidget {
  const DateTimeField({required this.state, required this.intents, super.key});

  /// The immutable state to render.
  final DateTimeFieldViewState state;

  /// Sink for typed intents.
  final DateTimeFieldIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final bool highContrast = MediaQuery.highContrastOf(context);

    final bool invalid = state.kind == DateTimeFieldKind.invalid;
    final bool dst = state.kind == DateTimeFieldKind.dstAmbiguity;

    // Persistent label + value/error/help (accessibility matrix: Forms).
    final Widget modeToggle = SegmentedButton<bool>(
      segments: <ButtonSegment<bool>>[
        ButtonSegment<bool>(
          value: false,
          icon: const Icon(Icons.event_outlined),
          label: Text(state.dateModeLabel),
        ),
        ButtonSegment<bool>(
          value: true,
          icon: const Icon(Icons.schedule_outlined),
          label: Text(state.dateTimeModeLabel),
        ),
      ],
      selected: <bool>{state.exactTime},
      onSelectionChanged: (Set<bool> value) =>
          intents.modeChanged(exactTime: value.first),
    );

    final Color borderColor = invalid
        ? ForgeInputTokens.errorColor(colors)
        : ForgeInputTokens.borderColor(colors);
    final double borderWidth = invalid
        ? ForgeInputTokens.focusBorderWidth
        : ForgeInputTokens.borderWidth;

    final ForgeHighContrastOutline? hcOutline = highContrast
        ? ForgeHighContrastOutline.of(colors)
        : null;

    final Widget valueRow = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(ForgeInputTokens.radius),
        border: Border.all(
          color: hcOutline?.color ?? borderColor,
          width: hcOutline?.width ?? borderWidth,
        ),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ForgeInputTokens.minHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: ForgeInputTokens.horizontalPadding,
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  state.hasValue
                      ? (state.displayText ?? '')
                      : state.noValueText,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    color: state.hasValue
                        ? colors.onSurface
                        : colors.onSurfaceVariant,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.edit_calendar_outlined),
                tooltip: state.pickerTooltip,
                onPressed: intents.pickerRequested,
              ),
              if (state.hasValue)
                IconButton(
                  icon: const Icon(Icons.clear),
                  tooltip: state.clearTooltip,
                  onPressed: intents.clearRequested,
                ),
            ],
          ),
        ),
      ),
    );

    // Typed entry alternative to the picker (accessibility matrix: Forms).
    final Widget typedEntry = TextField(
      decoration: InputDecoration(
        labelText: state.exactTime
            ? state.typedEntryDateTimeLabel
            : state.typedEntryDateLabel,
        border: const OutlineInputBorder(),
      ),
      onSubmitted: intents.typedEntrySubmitted,
    );

    // Announce the resolved intent and (in exact-time mode) the timezone.
    final String announcement = _announcement(state);

    final List<Widget> messages = <Widget>[
      if (invalid && state.errorMessage != null)
        _FieldMessage(
          icon: Icons.error_outline,
          message: state.errorMessage!,
          foreground: ForgeInputTokens.errorColor(colors),
        ),
      if (dst && state.dstMessage != null)
        _FieldMessage(
          icon: Icons.warning_amber_outlined,
          message: state.dstMessage!,
          foreground: highContrast ? colors.onSurface : semantic.warning,
        ),
      if (state.exactTime &&
          state.timezoneLabel != null &&
          state.timezoneLabel!.isNotEmpty)
        _FieldMessage(
          icon: Icons.public_outlined,
          message: state.timezoneLabel!,
          foreground: colors.onSurfaceVariant,
        ),
    ];

    return Semantics(
      container: true,
      label: state.label,
      value: announcement,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(state.label, style: theme.textTheme.labelLarge),
          const SizedBox(height: ForgeInputTokens.helperGap),
          modeToggle,
          const SizedBox(height: ForgeSpacing.xs),
          valueRow,
          const SizedBox(height: ForgeSpacing.xs),
          typedEntry,
          for (final Widget message in messages) ...<Widget>[
            const SizedBox(height: ForgeInputTokens.helperGap),
            message,
          ],
        ],
      ),
    );
  }

  String _announcement(DateTimeFieldViewState s) {
    return switch (s.due) {
      NoDueIntent() => s.noValueText,
      FloatingDueDate() => s.displayText ?? s.noValueText,
      ExactDueInstant(:final String displayTimeZone) =>
        '${s.displayText ?? s.noValueText} ($displayTimeZone)',
    };
  }
}

class _FieldMessage extends StatelessWidget {
  const _FieldMessage({
    required this.icon,
    required this.message,
    required this.foreground,
  });

  final IconData icon;
  final String message;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(child: Icon(icon, size: 18, color: foreground)),
        const SizedBox(width: ForgeSpacing.xs),
        Expanded(
          child: Text(
            message,
            style: theme.textTheme.bodySmall?.copyWith(color: foreground),
          ),
        ),
      ],
    );
  }
}
