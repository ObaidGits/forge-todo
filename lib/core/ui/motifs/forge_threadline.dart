/// Threadline brand motif (`UXR-MTF-001`, `UXR-MTF-005`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/motifs/forge_motif_tokens.dart';

/// The Threadline motif: a 2 dp vertical connecting line with an 8 dp node,
/// laid 16 dp to the left of its content (`UXR-MTF-001`).
///
/// Threadline is a **decorative** relationship cue for roadmap hierarchy,
/// relationship history, and onboarding explanations. It is deliberately
/// hidden from assistive technology ([ExcludeSemantics]) while the underlying
/// relationship stays explicit in the [child]'s own labels/roles
/// (`UXR-MTF-005`); it SHALL NOT be the sole hierarchy cue, generic list
/// decoration, or a carrier of error/status meaning (`UXR-MTF-001`).
///
/// The connecting line uses `outlineVariant`; the current item's node uses
/// `primary`. In high contrast both collapse to `onSurface` at 2 dp. When the
/// current item changes the node re-colors over the `content` motion duration,
/// which reduced motion removes (`UXR-MTF-005`).
final class ForgeThreadline extends StatelessWidget {
  const ForgeThreadline({
    required this.child,
    this.isCurrent = false,
    this.isFirst = false,
    this.isLast = false,
    super.key,
  });

  /// The content the thread annotates. Carries the real semantics/hierarchy.
  final Widget child;

  /// Whether this entry is the current item (node rendered with `primary`).
  final bool isCurrent;

  /// Whether this is the first entry (no connecting line above the node).
  final bool isFirst;

  /// Whether this is the last entry (no connecting line below the node).
  final bool isLast;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);

    final ForgeMotifStroke line = ForgeMotifTokens.threadlineLineStroke(
      colors,
      highContrast: highContrast,
    );
    final Color nodeColor = ForgeMotifTokens.threadlineNodeColor(
      colors,
      isCurrent: isCurrent,
      highContrast: highContrast,
    );
    final Duration move = ForgeMotifTokens.movementDuration(context);

    // The thread visuals carry no meaning of their own and are hidden from
    // assistive technology; the child keeps its semantics (`UXR-MTF-005`).
    final Widget thread = ExcludeSemantics(
      child: SizedBox(
        width: ForgeMotifTokens.threadlineNodeSize,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Expanded(
              child: _ThreadSegment(
                visible: !isFirst,
                color: line.color,
                width: line.width,
              ),
            ),
            AnimatedContainer(
              duration: move,
              width: ForgeMotifTokens.threadlineNodeSize,
              height: ForgeMotifTokens.threadlineNodeSize,
              decoration: BoxDecoration(
                color: nodeColor,
                shape: BoxShape.circle,
              ),
            ),
            Expanded(
              child: _ThreadSegment(
                visible: !isLast,
                color: line.color,
                width: line.width,
              ),
            ),
          ],
        ),
      ),
    );

    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          thread,
          const SizedBox(width: ForgeMotifTokens.threadlineNodeContentGap),
          Expanded(
            child: Align(alignment: Alignment.centerLeft, child: child),
          ),
        ],
      ),
    );
  }
}

/// A single vertical connecting segment above or below a Threadline node.
class _ThreadSegment extends StatelessWidget {
  const _ThreadSegment({
    required this.visible,
    required this.color,
    required this.width,
  });

  final bool visible;
  final Color color;
  final double width;

  @override
  Widget build(BuildContext context) {
    if (!visible) {
      return const SizedBox.shrink();
    }
    return Center(
      child: SizedBox(
        width: width,
        child: ColoredBox(color: color),
      ),
    );
  }
}
