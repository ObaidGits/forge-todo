/// Horizon brand motif (`UXR-MTF-002`, `UXR-MTF-005`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/motifs/forge_motif_tokens.dart';

/// The Horizon motif: a 1 dp full-content horizontal line with a 2 dp current
/// marker and a **required** label (`UXR-MTF-002`).
///
/// Horizon marks a "now"/boundary — an agenda "now" line, a planning boundary,
/// or focus progress. The [label] is mandatory so the boundary is never a
/// color-only time cue (`UXR-MTF-002`, `UXR-FND-001`); it carries the real
/// semantics while the line + marker are decorative and hidden from assistive
/// technology (`UXR-MTF-005`). Horizon SHALL NOT be used for every divider or a
/// decorative header.
///
/// The line uses `outlineVariant`; the marker uses `primary`. In high contrast
/// both collapse to `onSurface` at 2 dp. When [markerPosition] changes the
/// marker slides over the `content` motion duration, which reduced motion
/// removes so the marker snaps instead (`UXR-MTF-005`).
final class ForgeHorizon extends StatelessWidget {
  ForgeHorizon({required this.label, this.markerPosition = 0.5, super.key})
    : assert(
        label.trim().isNotEmpty,
        'Horizon requires a non-empty label; it is never a color-only time '
        'cue (UXR-MTF-002).',
      ),
      assert(
        markerPosition >= 0.0 && markerPosition <= 1.0,
        'markerPosition is a 0..1 fraction across the line.',
      );

  /// The mandatory boundary label (e.g. "Now", "Today"). Carries semantics.
  final String label;

  /// Where the current marker sits across the line, as a 0..1 fraction.
  final double markerPosition;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);

    final ForgeMotifStroke line = ForgeMotifTokens.horizonLineStroke(
      colors,
      highContrast: highContrast,
    );
    final ForgeMotifStroke marker = ForgeMotifTokens.horizonMarkerStroke(
      colors,
      highContrast: highContrast,
    );
    final Duration move = ForgeMotifTokens.movementDuration(context);

    // Line + marker are decorative; the label below carries the meaning.
    final Widget band = ExcludeSemantics(
      child: SizedBox(
        height: ForgeMotifTokens.horizonBandHeight,
        child: Stack(
          alignment: Alignment.center,
          children: <Widget>[
            Positioned.fill(
              child: Center(
                child: SizedBox(
                  height: line.width,
                  child: ColoredBox(color: line.color),
                ),
              ),
            ),
            AnimatedAlign(
              duration: move,
              alignment: Alignment(markerPosition * 2 - 1, 0),
              child: SizedBox(
                width: marker.width,
                height: ForgeMotifTokens.horizonBandHeight,
                child: ColoredBox(color: marker.color),
              ),
            ),
          ],
        ),
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        band,
        const SizedBox(height: ForgeMotifTokens.horizonLineWidth),
        Text(label, style: Theme.of(context).textTheme.labelMedium),
      ],
    );
  }
}
