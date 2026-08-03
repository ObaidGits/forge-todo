import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/relationship_inspector_scaffold.dart';

/// Composes a Progress-group detail route (goal detail, roadmap outline) with an
/// optional trailing **relationship inspector** through the shared Foundry
/// [RelationshipInspectorScaffold] (`UXR-SCR-006`, `UXR-SHL-005`,
/// `UXR-SHL-006`).
///
/// The inspector surfaces a route's relationships — a goal's roadmap and note
/// backlinks, a roadmap's parent goal and progress — beside the main content.
/// It obeys the minimum-driven appearance contract: the inspector is offered
/// only at the `large` shell class and only when its 288 dp minimum and the
/// 480 dp main minimum both fit, so it never crowds the operational content
/// (`UXR-SHL-005`). Below `large` the caller renders the same relationships
/// inline; the [content] builder is told whether the inspector is showing so
/// the relationships are never printed twice.
///
/// This is a thin, source-compatible wrapper over the shared
/// [RelationshipInspectorScaffold]; the same pattern now backs the note
/// editor's relationship inspector in Tranche B.
final class GoalInspectorScaffold extends StatelessWidget {
  const GoalInspectorScaffold({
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
  Widget build(BuildContext context) {
    return RelationshipInspectorScaffold(
      selectedId: selectedId,
      content: content,
      inspector: inspector,
      inspectorLabel: inspectorLabel,
    );
  }
}
