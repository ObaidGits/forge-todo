import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/pane_host.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Composes a detail route with an optional trailing **relationship inspector**
/// through the shared Foundry [PaneHost] (`UXR-SHL-005`, `UXR-SHL-006`).
///
/// A relationship inspector surfaces a record's relationships — a goal's
/// roadmap and note backlinks, a roadmap's parent goal, a note's linked items
/// and attachments — beside the main content instead of inline or behind a
/// modal. It obeys the minimum-driven appearance contract: the inspector is
/// offered only at the `large` shell class and only when its 288 dp minimum and
/// the 480 dp main minimum both fit, so it never crowds the operational content
/// (`UXR-SHL-005`). Below `large` the caller renders the same relationships
/// inline; the [content] builder is told whether the inspector is showing so
/// the relationships are never printed twice.
///
/// Width is a device-local, session-scoped presentation preference: dragging or
/// keyboard-stepping the divider resizes the inspector and a keyboard reset /
/// double-click restores the default, matching [PaneHost]'s contract
/// (`UXR-SHL-006`). It is not synced and carries no user content.
///
/// This is the shared, feature-agnostic form of the relationship-inspector
/// pattern first established for Goal/Roadmap routes; Tranche B reuses it for
/// the note editor's linked-items/attachment relationships (`UXR-SCR-005`).
final class RelationshipInspectorScaffold extends StatefulWidget {
  const RelationshipInspectorScaffold({
    required this.selectedId,
    required this.content,
    required this.inspector,
    required this.inspectorLabel,
    super.key,
  });

  /// The opaque route id of the record the inspector describes.
  final String selectedId;

  /// Builds the main operational content. [inspectorVisible] is true when the
  /// trailing inspector is shown, so the builder can drop the inline
  /// relationship section to avoid duplication.
  final Widget Function(BuildContext context, bool inspectorVisible) content;

  /// Builds the relationship inspector content shown at `large`.
  final WidgetBuilder inspector;

  /// The already-localized landmark label for the inspector pane.
  final String inspectorLabel;

  @override
  State<RelationshipInspectorScaffold> createState() =>
      _RelationshipInspectorScaffoldState();
}

class _RelationshipInspectorScaffoldState
    extends State<RelationshipInspectorScaffold> {
  PaneWidths _widths = PaneWidths.defaults;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double width = constraints.maxWidth;
        final ShellLayout layout = _layoutFor(width);
        // The inspector is a large-only relationship surface; resolvePanes then
        // confirms the 288 dp/480 dp minima both hold before it actually
        // appears (`UXR-SHL-005`).
        final bool wantsInspector = layout == ShellLayout.large;
        final PaneResolution resolution = resolvePanes(
          availableWidth: width,
          layout: layout,
          wantsContextSidebar: false,
          wantsInspector: wantsInspector,
        );
        final bool showInspector = resolution.showInspector;
        final Widget main = widget.content(context, showInspector);
        if (!showInspector) {
          return main;
        }
        return PaneHost<Widget>(
          state: PaneHostViewState<Widget>(
            primary: main,
            inspector: SingleChildScrollView(
              padding: const EdgeInsets.all(ForgeSpacing.md),
              child: widget.inspector(context),
            ),
            layout: layout,
            selectedId: OpaqueRouteId(widget.selectedId),
            widths: _widths,
          ),
          intents: _InspectorPaneIntents(
            onResize: (PaneKind pane, double px) =>
                setState(() => _widths = _widths.withWidth(pane, px)),
            onReset: () => setState(() => _widths = _widths.reset()),
          ),
          paneBuilder: (BuildContext context, Widget pane) => pane,
          labels: PaneHostLabels(inspector: widget.inspectorLabel),
        );
      },
    );
  }

  ShellLayout _layoutFor(double width) {
    if (width >= ForgeBreakpoints.large) {
      return ShellLayout.large;
    }
    if (width >= ForgeBreakpoints.expanded) {
      return ShellLayout.expanded;
    }
    if (width >= ForgeBreakpoints.compact) {
      return ShellLayout.medium;
    }
    return ShellLayout.compact;
  }
}

/// A [PaneHostIntents] adapter for the read-only relationship inspector. The
/// inspector never changes a selection (the route already owns the record), so
/// [selectionChanged] and [collapsed] are inert; only the device-local resize
/// and reset are honored (`UXR-SHL-006`).
final class _InspectorPaneIntents implements PaneHostIntents {
  const _InspectorPaneIntents({required this.onResize, required this.onReset});

  final void Function(PaneKind pane, double logicalPixels) onResize;
  final VoidCallback onReset;

  @override
  void selectionChanged(OpaqueRouteId? opaqueId) {}

  @override
  void resizeRequested(PaneKind pane, double logicalPixels) =>
      onResize(pane, logicalPixels);

  @override
  void resetWidths() => onReset();

  @override
  void collapsed(PaneKind pane) {}
}
