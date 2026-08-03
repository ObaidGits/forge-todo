/// The shared `PaneHost` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-SHL-005`, `UXR-SHL-006`).
///
/// `PaneHost` composes a route's resizable regions — an optional leading
/// context sidebar, the mandatory main operational content, and an optional
/// trailing inspector — under the deterministic pane constants in design.md's
/// "Pane constants" table. It is presentation-only: it receives an immutable
/// [PaneHostViewState] and emits typed [PaneHostIntents], and it never touches
/// database tables, network adapters, secure storage, or platform plugins
/// (`UXR-CMP-001`). Width preferences are owned by a controller (a device-local
/// non-synced store) and passed in as [PaneWidths]; the widget itself neither
/// persists nor imports that store.
///
/// Behavior contract (design "Shared component contracts" table + the adaptive
/// shell algorithm):
///  * **Minimum-driven appearance** (`UXR-SHL-005`): a secondary/context or
///    inspector pane appears only when its own width minimum *and* the 480 dp
///    main minimum are simultaneously satisfied. See [resolvePanes].
///  * **Collapse order** (`UXR-SHL-006`): under crowding the panes are given up
///    in the fixed order inspector → context sidebar → extended rail labels →
///    single-pane route.
///  * **Clamped resize**: widths are clamped on every resize; the main pane
///    never drops below its 480 dp minimum (it shrinks the adjustable panes
///    first).
///  * **Reset / restore**: a keyboard reset and a double-click on a divider
///    both restore the default widths (`resetWidths`).
///  * **Divider stepping**: a focused divider steps ±16 dp per arrow key
///    ([ForgePaneDividerTokens.keyboardStep]); the divider is a 12 dp hit
///    target with a 1 dp visible line and a 2 dp focus line.
///  * **Landmark labels**: each pane region carries a semantic landmark label
///    and collapse/focus transfer is deterministic.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';

/// The four deterministic shell layout classes as seen by presentation
/// (matches the design `ShellLayout`).
///
/// This mirrors the shell-selection classes but lives on the presentation side
/// so the component stays boundary-safe (it never imports the app/navigation
/// layer). The controller maps its shell class onto this value.
enum ShellLayout {
  /// `< 600` logical px: one pane, no persistent secondary/inspector.
  compact,

  /// `600–839` logical px: one pane; overlay detail only.
  medium,

  /// `840–1199` logical px: main + at most one secondary pane.
  expanded,

  /// `≥ 1200` logical px: context/main plus an optional inspector.
  large,
}

/// The three pane regions a [PaneHost] can compose.
enum PaneKind {
  /// The leading context sidebar (the "secondary" pane).
  contextSidebar,

  /// The mandatory main operational content.
  main,

  /// The trailing inspector.
  inspector,
}

/// The user-adjustable pane widths, in logical pixels (`UXR-SHL-006`).
///
/// Only the context sidebar and inspector are adjustable; the main pane is
/// derived from the remaining space (and is guaranteed to stay at or above its
/// 480 dp minimum by the renderer). Every constructor and mutator clamps to the
/// pane-constant bounds, so a [PaneWidths] can never hold an out-of-range value
/// — "widths clamp on every resize" is an invariant of the value itself.
@immutable
final class PaneWidths {
  const PaneWidths._(this.contextSidebar, this.inspector);

  /// Builds a clamped [PaneWidths] from raw logical-pixel widths.
  factory PaneWidths({
    double contextSidebar = ForgePaneTokens.contextSidebarDefault,
    double inspector = ForgePaneTokens.inspectorDefault,
  }) => PaneWidths._(
    contextSidebar.clamp(
      ForgePaneTokens.contextSidebarMin,
      ForgePaneTokens.contextSidebarMax,
    ),
    inspector.clamp(ForgePaneTokens.inspectorMin, ForgePaneTokens.inspectorMax),
  );

  /// The clamped context-sidebar width.
  final double contextSidebar;

  /// The clamped inspector width.
  final double inspector;

  /// The default widths (context sidebar 240 dp, inspector 320 dp).
  static const PaneWidths defaults = PaneWidths._(
    ForgePaneTokens.contextSidebarDefault,
    ForgePaneTokens.inspectorDefault,
  );

  /// The current width of an adjustable [pane]. The main pane has no stored
  /// width (it is derived), so this throws for [PaneKind.main].
  double widthOf(PaneKind pane) => switch (pane) {
    PaneKind.contextSidebar => contextSidebar,
    PaneKind.inspector => inspector,
    PaneKind.main => throw ArgumentError.value(
      pane,
      'pane',
      'The main pane width is derived, not stored.',
    ),
  };

  /// Clamps [value] to the valid range for [pane].
  static double clampFor(PaneKind pane, double value) => switch (pane) {
    PaneKind.contextSidebar => value.clamp(
      ForgePaneTokens.contextSidebarMin,
      ForgePaneTokens.contextSidebarMax,
    ),
    PaneKind.inspector => value.clamp(
      ForgePaneTokens.inspectorMin,
      ForgePaneTokens.inspectorMax,
    ),
    PaneKind.main => value,
  };

  /// Returns a copy with [pane] set to the clamped [value].
  PaneWidths withWidth(PaneKind pane, double value) => switch (pane) {
    PaneKind.contextSidebar => PaneWidths(
      contextSidebar: value,
      inspector: inspector,
    ),
    PaneKind.inspector => PaneWidths(
      contextSidebar: contextSidebar,
      inspector: value,
    ),
    PaneKind.main => this,
  };

  /// Returns a copy with [pane] stepped by [steps] increments of the ±16 dp
  /// keyboard step ([ForgePaneDividerTokens.keyboardStep]), clamped.
  PaneWidths stepped(PaneKind pane, int steps) {
    if (pane == PaneKind.main) {
      return this;
    }
    final double next =
        widthOf(pane) + steps * ForgePaneDividerTokens.keyboardStep;
    return withWidth(pane, next);
  }

  /// Whether these are exactly the [defaults].
  bool get isDefault =>
      contextSidebar == ForgePaneTokens.contextSidebarDefault &&
      inspector == ForgePaneTokens.inspectorDefault;

  /// Restores the [defaults] (the keyboard-reset / double-click behavior).
  PaneWidths reset() => defaults;

  @override
  bool operator ==(Object other) =>
      other is PaneWidths &&
      other.contextSidebar == contextSidebar &&
      other.inspector == inspector;

  @override
  int get hashCode => Object.hash(contextSidebar, inspector);

  @override
  String toString() =>
      'PaneWidths(contextSidebar: $contextSidebar, inspector: $inspector)';
}

/// The resolved, minimum-driven visibility of a [PaneHost]'s panes
/// (`UXR-SHL-005`, `UXR-SHL-006`). Produced by [resolvePanes].
@immutable
final class PaneResolution {
  const PaneResolution({
    required this.showContextSidebar,
    required this.showInspector,
    required this.railLabelsCollapsed,
    required this.railWidth,
  });

  /// Whether the leading context sidebar is shown.
  final bool showContextSidebar;

  /// Whether the trailing inspector is shown.
  final bool showInspector;

  /// Whether the extended rail's labels were collapsed (large only) as the
  /// third collapse step before falling back to a single-pane route.
  final bool railLabelsCollapsed;

  /// The resolved navigation-rail width the resolution assumes.
  final double railWidth;

  /// Whether only the main pane remains — the single-pane route (the final
  /// collapse step).
  bool get isSinglePane => !showContextSidebar && !showInspector;

  /// The number of secondary panes shown alongside main (0, 1, or 2).
  int get secondaryPaneCount =>
      (showContextSidebar ? 1 : 0) + (showInspector ? 1 : 0);

  @override
  bool operator ==(Object other) =>
      other is PaneResolution &&
      other.showContextSidebar == showContextSidebar &&
      other.showInspector == showInspector &&
      other.railLabelsCollapsed == railLabelsCollapsed &&
      other.railWidth == railWidth;

  @override
  int get hashCode => Object.hash(
    showContextSidebar,
    showInspector,
    railLabelsCollapsed,
    railWidth,
  );

  @override
  String toString() =>
      'PaneResolution(context: $showContextSidebar, inspector: $showInspector, '
      'railLabelsCollapsed: $railLabelsCollapsed, railWidth: $railWidth)';
}

/// Resolves which panes may appear for [availableWidth] under the pane
/// constants and the fixed collapse order (`UXR-SHL-005`, `UXR-SHL-006`).
///
/// A pane appears only when its own minimum *and* the 480 dp main minimum (plus
/// the divider hit targets and any navigation rail) all fit simultaneously. As
/// width shrinks the panes are given up in the exact design order — inspector,
/// then context sidebar, then the extended rail labels (large only), then the
/// single-pane route. The layout also caps the persistent secondary panes:
/// compact/medium show none, expanded shows at most one, large shows up to two.
///
/// [railWidth] is the width the navigation rail currently occupies (pass `0`
/// when the caller has already excluded the rail from [availableWidth], as the
/// [PaneHost] widget does for its own content region). When
/// [railLabelsCollapsible] is true and the layout is [ShellLayout.large], the
/// third collapse step reclaims space by shrinking the rail from [railWidth]
/// to [railCollapsedWidth].
PaneResolution resolvePanes({
  required double availableWidth,
  required ShellLayout layout,
  required bool wantsContextSidebar,
  required bool wantsInspector,
  double railWidth = 0,
  bool railLabelsCollapsible = false,
  double railCollapsedWidth = ForgePaneTokens.railCompact,
}) {
  const double divider = ForgePaneDividerTokens.hitWidth;
  const double mainMin = ForgePaneTokens.mainMin;
  const double contextMin = ForgePaneTokens.contextSidebarMin;
  const double inspectorMin = ForgePaneTokens.inspectorMin;

  // Layout ceiling on persistent secondary panes.
  final int maxSecondary = switch (layout) {
    ShellLayout.compact => 0,
    ShellLayout.medium => 0,
    ShellLayout.expanded => 1,
    ShellLayout.large => 2,
  };

  bool ctx = wantsContextSidebar;
  bool inspector = wantsInspector;

  // Compact/medium never host a persistent secondary/inspector pane.
  if (maxSecondary == 0) {
    ctx = false;
    inspector = false;
  } else if (maxSecondary == 1 && ctx && inspector) {
    // Expanded hosts a single secondary pane; the inspector is dropped first
    // (it is first in the collapse order), keeping the context sidebar.
    inspector = false;
  }

  double rail = railWidth;
  bool railLabelsCollapsed = false;

  bool fits() {
    final double used =
        rail +
        mainMin +
        (ctx ? contextMin + divider : 0) +
        (inspector ? inspectorMin + divider : 0);
    return used <= availableWidth;
  }

  // Collapse in the fixed order until everything fits.
  // 1. Drop the inspector.
  if (!fits() && inspector) {
    inspector = false;
  }
  // 2. Drop the context sidebar.
  if (!fits() && ctx) {
    ctx = false;
  }
  // 3. Collapse the extended rail labels (large only).
  if (!fits() && layout == ShellLayout.large && railLabelsCollapsible) {
    rail = railCollapsedWidth;
    railLabelsCollapsed = true;
  }
  // 4. Single-pane route — main only, already the state when ctx/inspector are
  //    both false.

  return PaneResolution(
    showContextSidebar: ctx,
    showInspector: inspector,
    railLabelsCollapsed: railLabelsCollapsed,
    railWidth: rail,
  );
}

/// Already-localized landmark and control labels for a [PaneHost].
///
/// Defaults are English so a caller can render without wiring localization;
/// production callers pass localized strings.
@immutable
final class PaneHostLabels {
  const PaneHostLabels({
    this.contextSidebar = 'Context',
    this.main = 'Main content',
    this.inspector = 'Inspector',
    this.contextDivider = 'Resize context pane',
    this.inspectorDivider = 'Resize inspector pane',
  });

  /// Landmark label for the context-sidebar region.
  final String contextSidebar;

  /// Landmark label for the main region.
  final String main;

  /// Landmark label for the inspector region.
  final String inspector;

  /// Accessible label for the context-sidebar divider handle.
  final String contextDivider;

  /// Accessible label for the inspector divider handle.
  final String inspectorDivider;
}

/// Immutable view state for a [PaneHost] (`UXR-CMP-001`).
@immutable
final class PaneHostViewState<T> {
  const PaneHostViewState({
    required this.primary,
    required this.layout,
    this.secondary,
    this.inspector,
    this.selectedId,
    this.widths = PaneWidths.defaults,
  });

  /// The mandatory main-pane content descriptor.
  final T primary;

  /// The optional context-sidebar (secondary) content descriptor. When null,
  /// no context sidebar is requested.
  final T? secondary;

  /// The optional inspector content descriptor. When null, no inspector is
  /// requested (e.g. before an explicit selection).
  final T? inspector;

  /// The opaque id of the current selection, round-tripped verbatim.
  final OpaqueRouteId? selectedId;

  /// The user-adjustable pane widths.
  final PaneWidths widths;

  /// The presentation shell layout class.
  final ShellLayout layout;

  /// Whether a context sidebar was requested (content provided).
  bool get wantsContextSidebar => secondary != null;

  /// Whether an inspector was requested (content provided).
  bool get wantsInspector => inspector != null;
}

/// Typed intents a [PaneHost] emits (`UXR-CMP-001`).
abstract interface class PaneHostIntents {
  /// The selection changed to [opaqueId] (or cleared when null).
  void selectionChanged(OpaqueRouteId? opaqueId);

  /// The user resized [pane] to [logicalPixels] (already clamped to the pane's
  /// valid range by the component).
  void resizeRequested(PaneKind pane, double logicalPixels);

  /// The user requested the default widths (keyboard reset or double-click).
  void resetWidths();

  /// The component collapsed [pane] because its minimums no longer hold.
  void collapsed(PaneKind pane);
}

/// The shared pane host. See the library doc comment for the contract.
final class PaneHost<T> extends StatefulWidget {
  const PaneHost({
    required this.state,
    required this.intents,
    required this.paneBuilder,
    this.labels = const PaneHostLabels(),
    super.key,
  });

  /// The immutable state to render.
  final PaneHostViewState<T> state;

  /// Sink for typed intents.
  final PaneHostIntents intents;

  /// Builds the widget for a pane's content descriptor.
  final Widget Function(BuildContext context, T content) paneBuilder;

  /// Landmark/control labels.
  final PaneHostLabels labels;

  @override
  State<PaneHost<T>> createState() => _PaneHostState<T>();
}

class _PaneHostState<T> extends State<PaneHost<T>> {
  PaneResolution? _lastResolution;

  @override
  Widget build(BuildContext context) {
    final PaneHostViewState<T> state = widget.state;
    final bool highContrast = MediaQuery.highContrastOf(context);

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        // The PaneHost region already excludes the navigation rail (the shell
        // owns the rail), so rail width is 0 here; the resolver still enforces
        // the minimum-driven appearance and the inspector→context collapse
        // order within the content region.
        final PaneResolution resolution = resolvePanes(
          availableWidth: constraints.maxWidth,
          layout: state.layout,
          wantsContextSidebar: state.wantsContextSidebar,
          wantsInspector: state.wantsInspector,
        );

        _notifyCollapses(resolution);

        // Compute effective widths, shrinking adjustable panes so the main
        // pane never drops below its minimum ("clamp on every resize").
        final _EffectiveWidths effective = _effectiveWidths(
          available: constraints.maxWidth,
          resolution: resolution,
          widths: state.widths,
        );

        final List<Widget> children = <Widget>[];

        if (resolution.showContextSidebar) {
          children.add(
            _paneRegion(
              width: effective.contextSidebar,
              label: widget.labels.contextSidebar,
              child: widget.paneBuilder(context, state.secondary as T),
            ),
          );
          children.add(
            _PaneDivider(
              pane: PaneKind.contextSidebar,
              // Dragging the context divider right grows the context sidebar.
              sign: 1,
              currentWidth: state.widths.contextSidebar,
              label: widget.labels.contextDivider,
              highContrast: highContrast,
              onResize: _emitResize,
              onReset: _emitReset,
            ),
          );
        }

        children.add(
          Expanded(
            child: _paneRegionChild(
              label: widget.labels.main,
              child: widget.paneBuilder(context, state.primary),
            ),
          ),
        );

        if (resolution.showInspector) {
          children.add(
            _PaneDivider(
              pane: PaneKind.inspector,
              // Dragging the inspector divider right shrinks the inspector.
              sign: -1,
              currentWidth: state.widths.inspector,
              label: widget.labels.inspectorDivider,
              highContrast: highContrast,
              onResize: _emitResize,
              onReset: _emitReset,
            ),
          );
          children.add(
            _paneRegion(
              width: effective.inspector,
              label: widget.labels.inspector,
              child: widget.paneBuilder(context, state.inspector as T),
            ),
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        );
      },
    );
  }

  void _emitResize(PaneKind pane, double logicalPixels) {
    // Clamp at the boundary so every emitted resize is already in range.
    widget.intents.resizeRequested(
      pane,
      PaneWidths.clampFor(pane, logicalPixels),
    );
  }

  void _emitReset() => widget.intents.resetWidths();

  /// Emits a `collapsed` intent for each pane that transitioned from shown to
  /// hidden since the last layout, so the controller can transfer focus/route
  /// deterministically.
  void _notifyCollapses(PaneResolution resolution) {
    final PaneResolution? previous = _lastResolution;
    _lastResolution = resolution;
    if (previous == null) {
      return;
    }
    final List<PaneKind> collapsed = <PaneKind>[];
    if (previous.showInspector && !resolution.showInspector) {
      collapsed.add(PaneKind.inspector);
    }
    if (previous.showContextSidebar && !resolution.showContextSidebar) {
      collapsed.add(PaneKind.contextSidebar);
    }
    if (collapsed.isEmpty) {
      return;
    }
    // Defer so we never emit an intent synchronously during build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      for (final PaneKind pane in collapsed) {
        widget.intents.collapsed(pane);
      }
    });
  }

  _EffectiveWidths _effectiveWidths({
    required double available,
    required PaneResolution resolution,
    required PaneWidths widths,
  }) {
    const double divider = ForgePaneDividerTokens.hitWidth;
    double ctx = resolution.showContextSidebar ? widths.contextSidebar : 0;
    double inspector = resolution.showInspector ? widths.inspector : 0;
    final double dividers =
        (resolution.showContextSidebar ? divider : 0) +
        (resolution.showInspector ? divider : 0);

    final double mainRemaining = available - ctx - inspector - dividers;
    if (mainRemaining < ForgePaneTokens.mainMin) {
      double deficit = ForgePaneTokens.mainMin - mainRemaining;
      // Shrink the inspector first, then the context sidebar, each only down to
      // its own minimum (the resolver guarantees the minimums fit).
      if (resolution.showInspector && deficit > 0) {
        final double shrink = deficit.clamp(
          0,
          inspector - ForgePaneTokens.inspectorMin,
        );
        inspector -= shrink;
        deficit -= shrink;
      }
      if (resolution.showContextSidebar && deficit > 0) {
        final double shrink = deficit.clamp(
          0,
          ctx - ForgePaneTokens.contextSidebarMin,
        );
        ctx -= shrink;
        deficit -= shrink;
      }
    }
    return _EffectiveWidths(contextSidebar: ctx, inspector: inspector);
  }

  Widget _paneRegion({
    required double width,
    required String label,
    required Widget child,
  }) => SizedBox(
    width: width,
    child: _paneRegionChild(label: label, child: child),
  );

  Widget _paneRegionChild({required String label, required Widget child}) =>
      Semantics(container: true, label: label, child: child);
}

@immutable
class _EffectiveWidths {
  const _EffectiveWidths({
    required this.contextSidebar,
    required this.inspector,
  });
  final double contextSidebar;
  final double inspector;
}

/// A focusable, draggable pane divider: a 12 dp hit target with a 1 dp visible
/// line and a 2 dp focus line. Arrow keys step ±16 dp; Home/Enter reset;
/// double-click restores defaults (`UXR-SHL-006`).
class _PaneDivider extends StatefulWidget {
  const _PaneDivider({
    required this.pane,
    required this.sign,
    required this.currentWidth,
    required this.label,
    required this.highContrast,
    required this.onResize,
    required this.onReset,
  });

  final PaneKind pane;

  /// Maps a rightward movement to a width delta: +1 grows the pane (context
  /// sidebar), -1 shrinks it (inspector).
  final int sign;

  /// The pane's current width, used as the base for keyboard/drag deltas.
  final double currentWidth;

  final String label;
  final bool highContrast;
  final void Function(PaneKind pane, double logicalPixels) onResize;
  final VoidCallback onReset;

  @override
  State<_PaneDivider> createState() => _PaneDividerState();
}

class _PaneDividerState extends State<_PaneDivider> {
  bool _focused = false;

  void _stepScreen(int screenDirection) {
    final double next =
        widget.currentWidth +
        widget.sign * screenDirection * ForgePaneDividerTokens.keyboardStep;
    widget.onResize(widget.pane, next);
  }

  void _dragBy(double primaryDelta) {
    final double next = widget.currentWidth + widget.sign * primaryDelta;
    widget.onResize(widget.pane, next);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Color lineColor = _focused
        ? ForgePaneDividerTokens.focusLineColor(
            colors,
            highContrast: widget.highContrast,
          )
        : ForgePaneDividerTokens.lineColor(colors);
    final double lineWidth = _focused
        ? ForgePaneDividerTokens.focusLineWidth
        : ForgePaneDividerTokens.lineWidth;

    final double step = ForgePaneDividerTokens.keyboardStep;
    return Semantics(
      label: widget.label,
      slider: true,
      value: widget.currentWidth.round().toString(),
      increasedValue: PaneWidths.clampFor(
        widget.pane,
        widget.currentWidth + step,
      ).round().toString(),
      decreasedValue: PaneWidths.clampFor(
        widget.pane,
        widget.currentWidth - step,
      ).round().toString(),
      // "increase" grows the pane and "decrease" shrinks it, regardless of
      // which side the divider sits on.
      onIncrease: () => _stepScreen(widget.sign),
      onDecrease: () => _stepScreen(-widget.sign),
      child: FocusableActionDetector(
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.arrowRight): _StepIntent(1),
          SingleActivator(LogicalKeyboardKey.arrowLeft): _StepIntent(-1),
          SingleActivator(LogicalKeyboardKey.home): _ResetIntent(),
          SingleActivator(LogicalKeyboardKey.enter): _ResetIntent(),
          SingleActivator(LogicalKeyboardKey.numpadEnter): _ResetIntent(),
        },
        actions: <Type, Action<Intent>>{
          _StepIntent: CallbackAction<_StepIntent>(
            onInvoke: (_StepIntent intent) {
              _stepScreen(intent.screenDirection);
              return null;
            },
          ),
          _ResetIntent: CallbackAction<_ResetIntent>(
            onInvoke: (_ResetIntent intent) {
              widget.onReset();
              return null;
            },
          ),
        },
        onShowFocusHighlight: (bool value) {
          if (value != _focused) {
            setState(() => _focused = value);
          }
        },
        mouseCursor: SystemMouseCursors.resizeLeftRight,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onHorizontalDragUpdate: (DragUpdateDetails details) =>
              _dragBy(details.primaryDelta ?? 0),
          onDoubleTap: widget.onReset,
          child: SizedBox(
            width: ForgePaneDividerTokens.hitWidth,
            child: Center(
              child: SizedBox(
                width: lineWidth,
                child: ColoredBox(color: lineColor),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

@immutable
class _StepIntent extends Intent {
  const _StepIntent(this.screenDirection);

  /// +1 for a rightward step, -1 for a leftward step.
  final int screenDirection;
}

@immutable
class _ResetIntent extends Intent {
  const _ResetIntent();
}
