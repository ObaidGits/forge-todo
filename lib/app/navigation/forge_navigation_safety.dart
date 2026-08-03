/// Navigation behaviour and safety contracts (`UXR-IA-006`, `UXR-IA-007`,
/// `[preserves: R-SEC-005]`).
///
/// This module gathers the reusable, mostly-pure navigation-safety pieces that
/// the shell, the (future) `PaneHost` (task 4.3), and the Tranche A editor
/// surfaces (tasks 6.x) all consume, so the behaviour is defined once and
/// tested in isolation rather than re-implemented per surface:
///
///  * [ForgeEscapeAction] / [resolveForgeEscape] — the pure Escape-key
///    resolution: close the top transient surface, then clear selection where
///    appropriate, and never exit the app or discard edits.
///  * [ForgePaneRoutes] — the pane-collapse/expand *route transfer contract*:
///    when a detail pane collapses the detail becomes the active route, and
///    when it expands the selected item returns to the pane. This is the
///    contract task 4.3's `PaneHost` consumes; this module owns only the
///    routing/selection value semantics, not the pane widget.
///  * [forgeResolveReturnTarget] — the focus return target on close/delete:
///    the invoking control, or the nearest surviving row when the invoker is
///    gone.
///  * [ForgeDirtyDraftGuard] — the back/pop guard that never *silently*
///    discards a dirty draft: it intercepts back and offers Keep editing /
///    Discard, popping only on an explicit discard.
///  * [ForgeHeadingFocus] — moves focus to an opened page/pane heading so
///    assistive technology announces the destination.
///  * [forgeNavigationLabel] — a navigation label that stays visible and wraps
///    (at most two lines) rather than truncating a primary label into
///    ambiguity (`UXR-IA-007`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/localization.dart';

// ---------------------------------------------------------------------------
// Escape semantics (`UXR-IA-006`).
// ---------------------------------------------------------------------------

/// What pressing Escape should do, resolved from the current surface state
/// (`UXR-IA-006`).
///
/// Escape is strictly non-destructive: it closes the top transient surface
/// first, then clears a clearable selection, and otherwise does nothing. It
/// never exits the app and never discards edits (dirty drafts are guarded by
/// [ForgeDirtyDraftGuard], which runs its own confirm flow).
enum ForgeEscapeAction {
  /// Close the top transient surface (dialog, sheet, switcher, overlay).
  closeTransientSurface,

  /// No transient surface is open, but a selection can be cleared.
  clearSelection,

  /// Nothing to do — Escape is ignored (it must not exit the app).
  ignore,
}

/// Resolves the [ForgeEscapeAction] for the current surface state
/// (`UXR-IA-006`).
///
/// A transient surface always wins: while one is open Escape closes it and
/// never reaches the selection. Only when no transient surface is open and a
/// selection is clearable does Escape clear the selection. Otherwise Escape is
/// ignored so it can never exit the app or discard edits.
ForgeEscapeAction resolveForgeEscape({
  required bool hasTransientSurface,
  required bool hasClearableSelection,
}) {
  if (hasTransientSurface) {
    return ForgeEscapeAction.closeTransientSurface;
  }
  if (hasClearableSelection) {
    return ForgeEscapeAction.clearSelection;
  }
  return ForgeEscapeAction.ignore;
}

// ---------------------------------------------------------------------------
// Pane-collapse route transfer contract (`UXR-IA-006`).
// ---------------------------------------------------------------------------

/// The list+detail routing state of a route that can present a detail pane
/// beside its list, and the pure collapse/expand *route transfer contract*
/// (`UXR-IA-006`).
///
/// A route such as Tasks or Notes shows a list ([listRoute], e.g. `/notes`) and
/// may have a selected record open in a detail pane ([selectedDetailRoute],
/// e.g. `/notes/<id>`). The shell class decides whether both fit side by side.
/// This value defines what happens to the *active route* and the *selection*
/// when the pane count changes, so no surface loses the user's place:
///
///  * [collapsedActiveRoute] — when the detail pane collapses (the layout drops
///    to a single pane), the detail becomes the active route if a record is
///    selected, otherwise the list stays active.
///  * [expanded] — when the pane re-expands, the selected item (recovered from
///    the active detail route) returns to the pane beside the list.
///
/// The contract round-trips: collapsing a two-pane state and expanding the
/// result restores the original state. Task 4.3's `PaneHost` drives real pane
/// widgets from this contract; this type owns only the opaque-route/selection
/// value semantics (no content, only route shapes), so it is exercised by pure
/// unit tests.
@immutable
final class ForgePaneRoutes {
  const ForgePaneRoutes({required this.listRoute, this.selectedDetailRoute});

  /// The route of the list/primary pane (e.g. `/notes`). Never null.
  final String listRoute;

  /// The route of the selected record shown in the detail pane (e.g.
  /// `/notes/<id>`), or null when nothing is selected.
  final String? selectedDetailRoute;

  /// Whether a record is currently selected in the detail pane.
  bool get hasSelection => selectedDetailRoute != null;

  /// The route that becomes active when the detail pane collapses to a single
  /// pane (`UXR-IA-006`): the selected detail route when a record is selected,
  /// otherwise the list route. Collapsing never drops the user onto a blank or
  /// unrelated surface.
  String get collapsedActiveRoute => selectedDetailRoute ?? listRoute;

  /// Reconstructs the two-pane state when the layout re-expands (`UXR-IA-006`).
  ///
  /// [activeRoute] is the single-pane route that was active while collapsed.
  /// When it is a detail route beneath [listRoute] the selected item returns to
  /// the detail pane; when it is the list route itself (or any route not
  /// beneath the list) the expanded state has no selection.
  static ForgePaneRoutes expanded({
    required String activeRoute,
    required String listRoute,
  }) {
    final bool isDetail =
        activeRoute != listRoute && activeRoute.startsWith('$listRoute/');
    return ForgePaneRoutes(
      listRoute: listRoute,
      selectedDetailRoute: isDetail ? activeRoute : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ForgePaneRoutes &&
      other.listRoute == listRoute &&
      other.selectedDetailRoute == selectedDetailRoute;

  @override
  int get hashCode => Object.hash(listRoute, selectedDetailRoute);

  @override
  String toString() =>
      'ForgePaneRoutes(list: $listRoute, detail: $selectedDetailRoute)';
}

// ---------------------------------------------------------------------------
// Focus return target on close/delete (`UXR-IA-006`).
// ---------------------------------------------------------------------------

/// Resolves where focus returns when a page/pane closes or a row is deleted
/// (`UXR-IA-006`).
///
/// Focus returns to the [invoker] (the control that opened the surface) when it
/// is still mounted; if the invoker no longer exists — for example the row that
/// opened a detail was itself deleted — focus falls back to
/// [nearestSurvivingRow]. Returns null only when neither target survives, in
/// which case the caller should fall back to a stable heading.
///
/// A [FocusNode] is considered a live target when it is still attached to the
/// tree (`context != null`); a disposed or detached node is skipped so focus is
/// never sent into a gap.
FocusNode? forgeResolveReturnTarget({
  required FocusNode? invoker,
  FocusNode? nearestSurvivingRow,
}) {
  if (_isLiveFocusTarget(invoker)) {
    return invoker;
  }
  if (_isLiveFocusTarget(nearestSurvivingRow)) {
    return nearestSurvivingRow;
  }
  return null;
}

bool _isLiveFocusTarget(FocusNode? node) =>
    node != null && node.context != null;

// ---------------------------------------------------------------------------
// Dirty-draft back/pop guard (`UXR-IA-006`).
// ---------------------------------------------------------------------------

/// Guards back/pop so a dirty draft is never *silently* discarded
/// (`UXR-IA-006`, `[preserves: R-SEC-005]`).
///
/// Wrap a surface that owns unsaved edits with this widget and drive [isDirty]
/// from its draft state. While [isDirty] is true a back/pop gesture (system
/// back, `Navigator.maybePop`, predictive back) is intercepted and the user is
/// asked to Keep editing or Discard through [confirmDiscardDraft]. The route is
/// popped only when the user explicitly discards; Keep editing leaves the draft
/// and the route untouched. When [isDirty] is false the guard is transparent
/// and back behaves normally.
///
/// The guard only mediates *navigation*; it never itself mutates or deletes the
/// draft. Persisting or clearing the draft on discard is the owning surface's
/// responsibility via [onDiscard].
final class ForgeDirtyDraftGuard extends StatelessWidget {
  const ForgeDirtyDraftGuard({
    required this.isDirty,
    required this.child,
    this.onDiscard,
    super.key,
  });

  /// Whether the wrapped surface currently holds unsaved edits.
  final bool isDirty;

  /// Invoked after the user explicitly chooses to discard, before the route
  /// pops. Lets the owning surface clear its transient draft.
  final VoidCallback? onDiscard;

  /// The guarded surface.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: !isDirty,
      onPopInvokedWithResult: (bool didPop, Object? result) async {
        if (didPop || !isDirty) {
          return;
        }
        final bool discard = await confirmDiscardDraft(context);
        if (!discard) {
          return;
        }
        onDiscard?.call();
        if (context.mounted) {
          Navigator.of(context).pop(result);
        }
      },
      child: child,
    );
  }
}

/// Asks the user whether to discard a dirty draft, returning true only on an
/// explicit Discard (`UXR-IA-006`).
///
/// The dialog defaults to the safe choice: dismissing it (barrier tap, Escape)
/// resolves to *Keep editing* (false), so an accidental dismissal never
/// discards work. Only the explicit Discard action returns true.
Future<bool> confirmDiscardDraft(BuildContext context) async {
  final bool? discard = await showDialog<bool>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(dialogContext.l10n.dirtyDraftDiscardTitle),
      content: Text(dialogContext.l10n.dirtyDraftDiscardBody),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(dialogContext.l10n.dirtyDraftKeepEditing),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(dialogContext.l10n.dirtyDraftDiscard),
        ),
      ],
    ),
  );
  return discard ?? false;
}

// ---------------------------------------------------------------------------
// Heading focus on open (`UXR-IA-006`).
// ---------------------------------------------------------------------------

/// Moves focus to the heading of a freshly opened page or pane so assistive
/// technology announces the destination before its content (`UXR-IA-006`).
///
/// Wrap the destination's heading text/label with this widget. On first build
/// it requests focus after the frame is laid out; the wrapped subtree is marked
/// as a semantic header. The wrapped widget does not add visible chrome.
final class ForgeHeadingFocus extends StatefulWidget {
  const ForgeHeadingFocus({
    required this.child,
    this.autofocus = true,
    this.debugLabel,
    super.key,
  });

  /// The heading widget (typically a `Text`) to announce and focus.
  final Widget child;

  /// Whether to request focus on the first frame. Defaults to true.
  final bool autofocus;

  /// An optional debug label for the created focus node (used in tests).
  final String? debugLabel;

  @override
  State<ForgeHeadingFocus> createState() => _ForgeHeadingFocusState();
}

class _ForgeHeadingFocusState extends State<ForgeHeadingFocus> {
  late final FocusNode _focusNode = FocusNode(
    debugLabel: widget.debugLabel ?? 'ForgeHeadingFocus',
  );

  @override
  void initState() {
    super.initState();
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focusNode.requestFocus();
        }
      });
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _focusNode,
      child: Semantics(header: true, child: widget.child),
    );
  }
}

// ---------------------------------------------------------------------------
// Label integrity (`UXR-IA-007`).
// ---------------------------------------------------------------------------

/// A navigation label that stays visible and wraps rather than truncating a
/// primary label into ambiguity (`UXR-IA-007`).
///
/// Localization may wrap the label onto a second line, but it is never faded,
/// ellipsized, or shrunk into an unreadable form: the text uses
/// [TextOverflow.visible] with at most two lines and no `FittedBox`. This is the
/// label the shell renders inside the navigation rail, where the label widget
/// is under our control.
Widget forgeNavigationLabel(
  String label, {
  TextAlign textAlign = TextAlign.center,
}) {
  return Text(
    label,
    textAlign: textAlign,
    softWrap: true,
    maxLines: 2,
    overflow: TextOverflow.visible,
    semanticsLabel: label,
  );
}

/// The maximum number of lines a primary navigation label may occupy before it
/// would be considered truncated into ambiguity (`UXR-IA-007`). Localization
/// may wrap once (two lines); a third line indicates a label that no longer
/// fits its geometry and must grow the surface instead of truncating.
const int forgeNavigationLabelMaxLines = 2;
