/// The shared `ActionRow` component (`UXR-CMP-001`, `UXR-CMP-002`,
/// `UXR-CMP-003`, `UXR-CMP-004`, `UXR-CMP-005`).
///
/// `ActionRow` is the canonical list item used by every list/tree surface
/// (tasks, search results, subitems, …). It shows a leading **heat spine**, a
/// leading completion control, a title, wrapping metadata, an optional relation
/// summary, and a trailing menu. It is presentation-only: it receives an
/// immutable [ActionRowViewState] and emits typed [ActionRowIntents], and it
/// never touches database tables, network adapters, secure storage, or platform
/// plugins (`UXR-CMP-001`). The controller owns focus nodes, controllers, and
/// repositories.
///
/// The row reads as worked metal: a thin heat spine on the leading edge carries
/// the row's urgency on the same cold→white-hot ramp every other progress
/// signal uses ([ForgeHeat]), the completion control is the biggest target in
/// the row and fills with ember once struck, and metadata is typeset as
/// blueprint micro-labels rather than body prose. Heat is never the only
/// carrier: a warm or hot spine is always paired with an icon and a text label
/// (`UXR-CMP-004`).
///
/// Behavior contract (from the design "Shared component contracts" table):
///  * States default, hover, focus, selected, committed, overdue, conflict,
///    and disabled are all supported; none rely on color alone — overdue and
///    conflict pair a semantic icon **and** a text label with the row shape
///    (`UXR-CMP-004`).
///  * Keyboard: Arrow Up/Down move focus along the list, Space performs the
///    safe completion toggle, and Enter opens the row (`UXR-CMP-002`).
///  * The row is a list item exposing an explicit selected/toggled state, has a
///    48 dp minimum height, and wraps its metadata below the title at large
///    text scales (200%).
///  * [ActionRowIntents.toggleRequested] returns a single-flight
///    [CommitResult]: while a toggle is in flight the row disables further
///    toggles and shows a committing affordance, and it ignores a completion
///    that resolves after the row is disposed (`UXR-CMP-002`).
///  * Completing a row throws one ember flare ([ForgeFlare]); the flare is
///    skipped entirely under reduced motion (`UXR-TKN-007`).
///  * Composed entirely from existing primitives and tokens (`UXR-CMP-005`).
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/core/ui/components/forge_flare.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';

/// The semantic/visual state of an [ActionRow] (design: default, hover, focus,
/// selected, committed, overdue, conflict, disabled).
///
/// `hover` and `focus` are also detected live by the widget from pointer and
/// focus, but they remain in the enum so a controller can force them (e.g. in
/// the component gallery) and so every contract state is representable.
enum RowVisualState {
  /// The resting row (the design "default").
  base,

  /// The pointer is over the row.
  hover,

  /// The row is focus-visible.
  focus,

  /// The row is selected (part of a multi-select or the inspected record).
  selected,

  /// The row's completion just committed.
  committed,

  /// The row is past due — always shown with an icon and a text label.
  overdue,

  /// The row has an unresolved sync conflict — icon and text label.
  conflict,

  /// The row is disabled and non-interactive.
  disabled,
}

/// How hot the row's leading spine burns — the row's urgency on the shared
/// cold→white-hot [ForgeHeat] ramp.
///
/// The spine is a reinforcement, never the message: every level above [cold]
/// also renders an icon and a text label (`UXR-CMP-004`,
/// [ForgeActionRowTokens.spineRequiresLabel]).
enum RowHeat {
  /// Cold steel — nothing pressing. The resting default.
  cold(intensity: 0, icon: null, fallbackLabel: null),

  /// Warming — due today / due soon.
  warming(
    intensity: 0.5,
    icon: Icons.local_fire_department_outlined,
    fallbackLabel: 'Due today',
  ),

  /// Hot — past due, the row that should be struck next.
  hot(intensity: 1, icon: Icons.whatshot_outlined, fallbackLabel: 'Overdue');

  const RowHeat({
    required this.intensity,
    required this.icon,
    required this.fallbackLabel,
  });

  /// Position on the [ForgeHeat] ramp (`0.0..1.0`).
  final double intensity;

  /// The icon paired with the spine so urgency is not colour-only. Null for
  /// [cold], which shows no chip at all.
  final IconData? icon;

  /// The English fallback label used when a caller sets a heat level without
  /// supplying [ActionRowViewState.heatLabel]. Matches the component's existing
  /// convention for `overdueLabel`/`committedLabel` defaults.
  final String? fallbackLabel;
}

/// Immutable view state for an [ActionRow] (`UXR-CMP-001`). Matches the design
/// `ActionRowViewState` (id, title, metadata, state, canToggle, canOpen) plus
/// the presentation-only completion flag, relation summary, spine heat, and
/// localized state labels the row needs to render text (never color) for every
/// state.
@immutable
final class ActionRowViewState {
  const ActionRowViewState({
    required this.id,
    required this.title,
    this.metadata = const <String>[],
    this.relation,
    this.state = RowVisualState.base,
    this.isCompleted = false,
    this.canToggle = true,
    this.canOpen = true,
    this.hasMenu = true,
    this.heat,
    this.heatLabel,
    this.overdueLabel,
    this.conflictLabel,
    this.committedLabel = 'Done',
    this.savingLabel = 'Saving',
    this.menuTooltip = 'More actions',
  });

  /// The opaque row identity round-tripped through the intents.
  final OpaqueRouteId id;

  /// The already-localized row title.
  final String title;

  /// Already-localized metadata segments (due text, area, tags, …) that wrap
  /// below the title at large text scales.
  final List<String> metadata;

  /// Optional already-localized relation summary (e.g. "3 of 5 subtasks").
  final String? relation;

  /// The semantic/visual state of the row.
  final RowVisualState state;

  /// Whether the completion control is currently checked.
  final bool isCompleted;

  /// Whether the completion toggle is available.
  final bool canToggle;

  /// Whether the row can be opened.
  final bool canOpen;

  /// Whether the trailing overflow menu is shown.
  final bool hasMenu;

  /// Optional spine intensity. When omitted the row derives it from [state] —
  /// an overdue row burns [RowHeat.hot], everything else stays [RowHeat.cold] —
  /// so existing callers keep working unchanged.
  final RowHeat? heat;

  /// Already-localized label for the spine's heat level (paired with
  /// [RowHeat.icon]). Defaults to [RowHeat.fallbackLabel] when omitted.
  final String? heatLabel;

  /// Already-localized label for the overdue state (icon + this text).
  final String? overdueLabel;

  /// Already-localized label for the conflict state (icon + this text).
  final String? conflictLabel;

  /// Already-localized label for the just-committed state chip.
  final String committedLabel;

  /// Already-localized accessible label announced while a toggle is in flight.
  final String savingLabel;

  /// Already-localized tooltip for the trailing overflow-menu button.
  final String menuTooltip;

  /// Whether the row is interactable at all.
  bool get isEnabled => state != RowVisualState.disabled;

  /// The spine heat actually rendered: the explicit [heat] when a controller
  /// sets one, otherwise derived from [state].
  RowHeat get effectiveHeat =>
      heat ?? (state == RowVisualState.overdue ? RowHeat.hot : RowHeat.cold);
}

/// Typed intents an [ActionRow] emits (`UXR-CMP-001`). Matches the design
/// `ActionRowIntents`.
abstract interface class ActionRowIntents {
  /// Toggle the completion of the row. Single-flight: the returned future
  /// resolves after the local commit/failure (`UXR-CMP-002`).
  Future<CommitResult<OpaqueRouteId>> toggleRequested(OpaqueRouteId id);

  /// Open the row.
  void openRequested(OpaqueRouteId id);

  /// Open the row's overflow menu.
  void menuRequested(OpaqueRouteId id);

  /// Move the row by [delta] positions (keyboard reorder alternative to drag).
  void moveRequested(OpaqueRouteId id, int delta);
}

/// The shared list-item row. Stateful to enforce single-flight completion and
/// track live hover/focus without owning any externally-shared focus node.
final class ActionRow extends StatefulWidget {
  const ActionRow({
    required this.state,
    required this.intents,
    this.autofocus = false,
    super.key,
  });

  /// The immutable state to render.
  final ActionRowViewState state;

  /// Sink for typed intents.
  final ActionRowIntents intents;

  /// Whether the row should request focus on first build.
  final bool autofocus;

  @override
  State<ActionRow> createState() => _ActionRowState();
}

class _ActionRowState extends State<ActionRow> {
  bool _hovered = false;
  bool _focused = false;
  bool _pressed = false;

  /// Guards the single-flight completion toggle (`UXR-CMP-002`).
  bool _committing = false;

  /// Monotonic count of committed completions; each increment throws one ember
  /// flare around the completion control.
  int _flares = 0;

  @override
  void dispose() {
    // Mark disposed so a completion that resolves later is ignored for
    // ephemeral UI (`UXR-CMP-002`); durable state is owned by the controller.
    _committing = false;
    super.dispose();
  }

  Future<void> _toggle() async {
    final ActionRowViewState s = widget.state;
    if (!s.isEnabled || !s.canToggle || _committing) {
      return;
    }
    // Only *completing* a row is a milestone; un-completing one is not.
    final bool completing = !s.isCompleted;
    setState(() => _committing = true);
    bool flare = false;
    try {
      final CommitResult<OpaqueRouteId> result = await widget.intents
          .toggleRequested(s.id);
      flare = completing && result.isCommitted;
    } finally {
      // Ignore completion after disposal for ephemeral state (`UXR-CMP-002`).
      if (mounted) {
        setState(() {
          _committing = false;
          if (flare) {
            _flares++;
          }
        });
      }
    }
  }

  void _open() {
    final ActionRowViewState s = widget.state;
    if (s.isEnabled && s.canOpen) {
      widget.intents.openRequested(s.id);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        node.focusInDirection(TraversalDirection.down);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        node.focusInDirection(TraversalDirection.up);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.space:
        unawaited(_toggle());
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
        _open();
        return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final ForgeHeat heatRamp = ForgeHeat.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final ActionRowViewState s = widget.state;

    final bool selected = s.state == RowVisualState.selected;
    final bool disabled = !s.isEnabled;
    final bool overdue = s.state == RowVisualState.overdue;
    final bool conflict = s.state == RowVisualState.conflict;
    final bool committed = s.state == RowVisualState.committed;

    // Resolve the container/foreground/edge from tokens. Hover, pressed and
    // selected are restrained ember washes over whatever the row sits on, and
    // selection also gets an ember edge so it is a shape change too (`B8`).
    // The state field can still force hover.
    final bool showHover = _hovered || s.state == RowVisualState.hover;
    final ForgeRowStateColors rowColors = ForgeActionRowTokens.stateColors(
      colors,
      semantic,
      highContrast: highContrast,
      hovered: showHover && !disabled,
      pressed: _pressed && !disabled,
      selected: selected,
    );
    final Color background = rowColors.container;
    final Color foreground = rowColors.foreground;

    // Focus ring: primary (or onSurface in high contrast), 2 dp.
    final bool showFocus = _focused || s.state == RowVisualState.focus;
    final Color ringColor = ForgeStateTokens.focused(
      colors,
      highContrast: highContrast,
    ).ringColor!;

    // --- The heat spine ---------------------------------------------------
    // Colour comes from the shared ramp, so a row's urgency reads the same way
    // as a streak, a focus hour, or a goal. A completed row cools off.
    final RowHeat heat = s.isCompleted ? RowHeat.cold : s.effectiveHeat;
    Color spineColor = ForgeHeatSpine.colorFor(heatRamp, heat);
    if (disabled) {
      spineColor = spineColor.withValues(
        alpha: ForgeStateOverlays.disabledForeground,
      );
    }
    // The mandatory text pairing for a warm/hot spine. Overdue and conflict
    // rows already carry their own chip, so the heat chip stands down to avoid
    // saying the same thing twice.
    final String? heatLabel = s.heatLabel ?? heat.fallbackLabel;
    final bool showHeatChip =
        heat != RowHeat.cold &&
        heat.icon != null &&
        heatLabel != null &&
        !overdue &&
        !conflict;

    // Completing a row throws one spark; the flare skips itself entirely under
    // reduced motion (`UXR-TKN-007`).
    final Widget leading = ForgeFlare(
      trigger: _flares,
      child: _CompletionControl(
        isCompleted: s.isCompleted,
        committing: _committing,
        enabled: s.isEnabled && s.canToggle,
        highContrast: highContrast,
        onChanged: (_) => unawaited(_toggle()),
      ),
    );

    // Metadata + state chips render text (never color alone) for overdue and
    // conflict (`UXR-CMP-004`).
    final List<Widget> metaChips = <Widget>[
      if (overdue)
        _StateChip(
          icon: Icons.schedule_outlined,
          label: s.overdueLabel ?? 'Overdue',
          foreground: highContrast
              ? colors.onSurface
              : ForgeActionRowTokens.overdueForeground(semantic),
        ),
      if (conflict)
        _StateChip(
          icon: Icons.merge_type_outlined,
          label: s.conflictLabel ?? 'Conflict',
          foreground: highContrast ? colors.onSurface : semantic.warning,
        ),
      if (committed)
        _StateChip(
          icon: Icons.check_circle_outline,
          label: s.committedLabel,
          foreground: highContrast ? colors.onSurface : semantic.success,
        ),
      if (showHeatChip)
        _StateChip(
          icon: heat.icon!,
          label: heatLabel,
          foreground: highContrast ? colors.onSurface : spineColor,
        ),
    ];

    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          s.title,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: disabled
                ? foreground.withValues(
                    alpha: ForgeStateOverlays.disabledForeground,
                  )
                : foreground,
            decoration: s.isCompleted ? TextDecoration.lineThrough : null,
            // Forge's body roles carry generous line height (bodyLarge is
            // 16/24 = 1.5). Under the default *proportional* leading, that extra
            // space is distributed around the glyphs while the strike is placed
            // from the line box, which drags the rule up towards the ascenders
            // and reads as a border above the text rather than a strike through
            // it. Even leading centres the glyphs in the line box, so the rule
            // lands on the text's optical centre. Layout is unchanged: the line
            // height is identical, only the glyphs' position within it moves.
            leadingDistribution: s.isCompleted
                ? TextLeadingDistribution.even
                : null,
          ),
        ),
        if (metaChips.isNotEmpty || s.metadata.isNotEmpty || s.relation != null)
          Padding(
            padding: const EdgeInsets.only(top: ForgeSpacing.xxs),
            // Wrap so metadata flows below the title at 200% text scale.
            child: Wrap(
              spacing: ForgeSpacing.sm,
              runSpacing: ForgeSpacing.xxs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                ...metaChips,
                for (final String meta in s.metadata) _MicroMeta(text: meta),
                if (s.relation != null)
                  Text(
                    s.relation!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );

    final Widget trailing = s.hasMenu
        ? IconButton(
            icon: const Icon(Icons.more_vert),
            tooltip: s.menuTooltip,
            constraints: const BoxConstraints(
              minWidth: ForgeActionRowTokens.minHeight,
              minHeight: ForgeActionRowTokens.minHeight,
            ),
            onPressed: disabled
                ? null
                : () => widget.intents.menuRequested(s.id),
          )
        : const SizedBox.shrink();

    final ForgeHighContrastOutline? hcOutline = highContrast
        ? ForgeHighContrastOutline.of(colors)
        : null;

    final Widget row = DecoratedBox(
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(ForgeActionRowTokens.radius),
        border: showFocus
            ? Border.all(
                color: ringColor,
                width: ForgeStateTokens.focusRingWidth,
              )
            : rowColors.edgeColor != null
            ? Border.all(
                color: rowColors.edgeColor!,
                width: rowColors.edgeWidth,
              )
            : hcOutline == null
            ? null
            : Border.all(color: hcOutline.color, width: hcOutline.width),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ForgeActionRowTokens.minHeight,
        ),
        // The spine is stretched to the row's full height by the Stack rather
        // than by an intrinsic-height pass, so a long wrapped row still gets a
        // full-height spine at 200% text scale.
        child: Stack(
          children: <Widget>[
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start:
                    ForgeActionRowTokens.spineWidth +
                    ForgeActionRowTokens.horizontalPadding,
                end: ForgeActionRowTokens.horizontalPadding,
                top: ForgeSpacing.xs,
                bottom: ForgeSpacing.xs,
              ),
              child: Row(
                children: <Widget>[
                  leading,
                  const SizedBox(width: ForgeActionRowTokens.gap),
                  Expanded(child: body),
                  const SizedBox(width: ForgeActionRowTokens.gap),
                  trailing,
                ],
              ),
            ),
            PositionedDirectional(
              start: 0,
              top: 0,
              bottom: 0,
              width: ForgeActionRowTokens.spineWidth,
              // Decorative: the heat chip and the row value carry the meaning.
              child: ExcludeSemantics(child: ForgeHeatSpine(color: spineColor)),
            ),
          ],
        ),
      ),
    );

    // Build the accessible value string covering the state without color.
    final List<String> valueParts = <String>[
      if (overdue) s.overdueLabel ?? 'Overdue',
      if (conflict) s.conflictLabel ?? 'Conflict',
      if (committed) s.committedLabel,
      if (showHeatChip) heatLabel,
      if (_committing) s.savingLabel,
    ];

    return Semantics(
      container: true,
      selected: selected,
      enabled: !disabled,
      toggled: s.isCompleted,
      button: s.canOpen,
      label: s.title,
      value: valueParts.isEmpty ? null : valueParts.join(', '),
      onTap: s.canOpen && !disabled ? _open : null,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Focus(
          autofocus: widget.autofocus,
          onKeyEvent: _onKey,
          onFocusChange: (bool value) => setState(() => _focused = value),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _open,
            // Pressed is a pure colour swap (no transition), so there is nothing
            // for reduced motion to suppress (`UXR-TKN-007`).
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            child: row,
          ),
        ),
      ),
    );
  }
}

/// The leading heat spine: a thin, rounded, full-height bar whose colour comes
/// from the shared [ForgeHeat] ramp. Always paired with a text label by the row
/// ([ForgeActionRowTokens.spineRequiresLabel]).
///
/// Public so a feature row that is not built on [ActionRow] — Today's
/// `TaskActionRow` is one — can carry the same spine instead of inventing its
/// own urgency signal (`B7`). Stretch it to the row's full height and keep it
/// decorative; the row's chips and text carry the meaning.
final class ForgeHeatSpine extends StatelessWidget {
  const ForgeHeatSpine({required this.color, super.key});

  /// The spine colour, normally resolved with [colorFor].
  final Color color;

  /// The spine colour for [heat] on [ramp].
  ///
  /// A resting row takes [ForgeHeat.coldEdge] rather than [ForgeHeat.cold]: the
  /// ramp's cold stop measures 1.7:1 against the metal panel Today's rows now
  /// sit on, so the spine was simply not there (`B7`). Warm and hot keep the
  /// ordinary ramp, so overdue reads hot, due-today reads warm, and an undated
  /// row reads cold — all three visibly.
  static Color colorFor(ForgeHeat ramp, RowHeat heat) =>
      heat == RowHeat.cold ? ramp.coldEdge : ramp.forFraction(heat.intensity);

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(ForgeActionRowTokens.spineRadius),
    ),
  );
}

/// A metadata segment typeset as a blueprint micro-label: small, bold, widely
/// tracked, uppercased. The natural-case string is kept for assistive
/// technology so a screen reader never spells out the shouted form.
class _MicroMeta extends StatelessWidget {
  const _MicroMeta({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Semantics(
      label: text,
      child: ExcludeSemantics(
        child: Text(
          ForgeTypography.microLabelText(text),
          style: ForgeTypography.microLabel(
            theme.textTheme,
          ).copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
      ),
    );
  }
}

/// The leading completion control — the biggest, easiest target in the row,
/// because striking a task off is the row's primary act. Once checked it fills
/// with the ember accent (`ForgeSemanticColors.ember`, collapsing to `primary`
/// in high contrast via [ForgeCaptureTokens]). Shows a small progress spinner
/// while a toggle is in flight so the single-flight commit is visible
/// (`UXR-CMP-002`).
class _CompletionControl extends StatelessWidget {
  const _CompletionControl({
    required this.isCompleted,
    required this.committing,
    required this.enabled,
    required this.highContrast,
    required this.onChanged,
  });

  final bool isCompleted;
  final bool committing;
  final bool enabled;
  final bool highContrast;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (committing) {
      return const SizedBox(
        width: ForgeSizes.minimumInteractiveDimension,
        height: ForgeSizes.minimumInteractiveDimension,
        child: Center(
          child: SizedBox(
            width: ForgeSpacing.lg,
            height: ForgeSpacing.lg,
            child: CircularProgressIndicator(strokeWidth: ForgeBorders.focus),
          ),
        ),
      );
    }
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    // Ember when struck; `primary` under high contrast, with the mandatory
    // 2 dp outline, via the shared capture-accent resolution (`UXR-TKN-009`).
    final ForgeCaptureColors ember = ForgeCaptureTokens.colors(
      colors,
      semantic,
      highContrast: highContrast,
    );
    return SizedBox(
      width: ForgeSizes.minimumInteractiveDimension,
      height: ForgeSizes.minimumInteractiveDimension,
      child: Center(
        // Scaled up visually; the 48 dp hit box above is unchanged.
        child: Transform.scale(
          scale: ForgeActionRowTokens.completionControlScale,
          child: Checkbox(
            value: isCompleted,
            onChanged: enabled ? onChanged : null,
            fillColor: WidgetStateProperty.resolveWith<Color>((
              Set<WidgetState> states,
            ) {
              if (states.contains(WidgetState.selected)) {
                return ember.background;
              }
              return Colors.transparent;
            }),
            checkColor: ember.foreground,
            side: BorderSide(
              color: enabled
                  ? colors.outline
                  : colors.outline.withValues(
                      alpha: ForgeStateOverlays.disabledForeground,
                    ),
              width: ForgeBorders.focus,
            ),
          ),
        ),
      ),
    );
  }
}

/// A text+icon+shape chip used for the overdue/conflict/committed/heat states
/// so meaning is never color-only (`UXR-CMP-004`).
class _StateChip extends StatelessWidget {
  const _StateChip({
    required this.icon,
    required this.label,
    required this.foreground,
  });

  final IconData icon;
  final String label;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        ExcludeSemantics(
          child: Icon(icon, size: ForgeSpacing.md, color: foreground),
        ),
        const SizedBox(width: ForgeSpacing.xxs),
        Text(
          label,
          style: ForgeTypography.microLabel(
            theme.textTheme,
          ).copyWith(color: foreground),
        ),
      ],
    );
  }
}
