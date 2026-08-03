import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';

/// One day of the heat streak strip, ready to render.
///
/// The cell carries its honest [forged] count and an already-localized
/// [semanticsLabel] that states the date **and** that count, so the day's
/// progress is always recoverable as a number and never only as a colour
/// (`UXR-FND-007`, `NFR-A11Y-003`).
@immutable
final class ForgeHeatStreakDay {
  const ForgeHeatStreakDay({
    required this.forged,
    required this.semanticsLabel,
  });

  /// Units forged on this day. Zero is a real, recorded zero.
  final int forged;

  /// The screen-reader label, e.g. "12 March, 4 forged". Already localized.
  final String semanticsLabel;

  /// True when nothing was forged: cold steel, drawn distinctly from a
  /// low-but-nonzero day.
  bool get isCold => forged == 0;
}

/// The heat streak strip: a compact trailing window of daily forged volume.
///
/// One small cell per day, oldest first, coloured through the heat ramp. The
/// strip is **self-relative**: each day's heat is its own count over the
/// window's busiest day, so it never implies a target the user never set. A day
/// with nothing forged is drawn as cold, empty steel — visually distinct from a
/// low-but-nonzero day rather than a slightly darker shade of the same thing.
///
/// Explainability is structural, not decorative (`UXR-FND-007`): the strip
/// carries an accessible [summaryLabel] naming the total and the busiest day
/// that normalizes it, and every cell states its date and actual count. Colour
/// is never the sole signal (`NFR-A11Y-003`) — a cell also encodes its level as
/// the filled **area** of the cell plus a heavier outline, both of which survive
/// the high-contrast collapse of the ramp.
///
/// The strip is entirely static: no animation runs here, so it can never hold a
/// `pumpAndSettle` open, and reduced motion has nothing to suppress. Cells [Wrap]
/// onto further runs when the pane is narrower than the whole window, so the
/// strip never overflows, and they follow the ambient [Directionality] so an RTL
/// locale reads oldest-first from the right.
final class ForgeHeatStrip extends StatelessWidget {
  const ForgeHeatStrip({
    required this.title,
    required this.rangeLabel,
    required this.summaryLabel,
    required this.days,
    super.key,
  });

  /// The strip's localized micro-label heading.
  final String title;

  /// The localized range this strip covers, e.g. "Last 30 days". Named because
  /// a metric must state its range (`UXR-FND-007`).
  final String rangeLabel;

  /// The localized accessible summary of the whole strip: the total forged and
  /// the busiest day that normalizes every cell.
  final String summaryLabel;

  /// The window's days, oldest first. Rendering preserves this order exactly.
  final List<ForgeHeatStreakDay> days;

  /// The busiest day's count — the normalization denominator. Zero when every
  /// day in the window is cold.
  int get busiest => days.fold(
    0,
    (int a, ForgeHeatStreakDay d) => d.forged > a ? d.forged : a,
  );

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeHeat heat = ForgeHeat.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final int max = busiest;
    // The strip's micro-label heading takes the ember accent rather than grey,
    // through the same non-dominant resolution the section headings use — ember
    // normally, `onSurface` under high contrast (`UXR-MTF-003`, `UXR-TKN-009`).
    // Measured against the panel base: 6.91:1 (dark), 4.58:1 (light).
    final Color headingAccent = ForgeSectionTokens.accent(
      colors,
      theme.extension<ForgeSemanticColors>(),
      highContrast: highContrast,
    );
    // Every cell's outline is a boundary on a metal panel, so it resolves
    // through `boundaryOn` instead of the ramp. A ramp colour cannot carry a
    // boundary: the cold stop measures 1.62:1 against the panel's lit top edge
    // on the dark canvas and the `warming` stop only 2.02:1, so a quiet day's
    // cell had no visible edge at all. The **level** is still carried by the
    // filled area, the outline weight, and the fill's ramp colour
    // (`NFR-A11Y-003`).
    final Color cellBoundary = ForgeMetalTokens.boundaryOn(
      colors,
      highContrast: highContrast,
    );

    // The strip used to float on the bare canvas; it now sits on its own metal
    // panel so it reads as an instrument face rather than loose marks. The panel
    // is a single level — the cells inside stay flat (`UXR-MTF-004`).
    return ForgeMetalSurface(
      padding: const EdgeInsets.all(ForgeSpacing.md),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: summaryLabel,
        // `stretch` so the panel spans the pane like every sibling panel.
        // With `start` the column sized itself to the widest `Wrap` run, so the
        // metal surface shrink-wrapped to roughly the width of the cells and the
        // strip read as a stray fragment next to full-width panels (`A4`).
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // A Wrap rather than a Row so the heading and its range flow onto a
            // second line at 200% text scale instead of being squeezed or
            // clipped (`UXR-TKN-005`): labels wrap, never shrink to fit.
            Wrap(
              spacing: ForgeSpacing.xs,
              runSpacing: ForgeSpacing.xxs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(
                  ForgeTypography.microLabelText(title),
                  style: ForgeTypography.microLabel(
                    theme.textTheme,
                  ).copyWith(color: headingAccent),
                ),
                Text(
                  rangeLabel,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: ForgeSpacing.xs),
            Wrap(
              spacing: ForgeHeatStripTokens.cellGap,
              runSpacing: ForgeHeatStripTokens.cellGap,
              children: <Widget>[
                for (int i = 0; i < days.length; i += 1)
                  _HeatCell(
                    key: ValueKey<int>(i),
                    day: days[i],
                    fraction: max == 0 ? 0 : days[i].forged / max,
                    heat: heat,
                    boundary: cellBoundary,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A single day cell. The count lives in the semantics label; the fill area and
/// outline weight carry the level visually, and the ramp colour reinforces it.
final class _HeatCell extends StatelessWidget {
  const _HeatCell({
    required this.day,
    required this.fraction,
    required this.heat,
    required this.boundary,
    super.key,
  });

  final ForgeHeatStreakDay day;

  /// This day's count over the window's busiest day, in `0..1`.
  final double fraction;

  final ForgeHeat heat;

  /// The cell's outline colour — a boundary guaranteed visible on the panel,
  /// resolved by the caller through [ForgeMetalTokens.boundaryOn].
  final Color boundary;

  @override
  Widget build(BuildContext context) {
    final bool hasActivity = !day.isCold;
    final double fill = ForgeHeatStripTokens.fillFor(
      fraction,
      hasActivity: hasActivity,
    );
    // A worked day is filled in its ramp colour; a cold day has no fill at all,
    // so the two never rely on hue alone (`NFR-A11Y-003`). The *outline* is the
    // cell's boundary and never carries level by colour — only by weight — so it
    // can be a tone that is actually visible on the panel.
    // A worked day's fill is floored at the `warming` ramp position for the same
    // reason the strength bars are: a day with one forged item is a real day of
    // work, and sampling the ramp at 1/30 of the busiest day painted it in cold
    // steel on a cold track, i.e. as nothing. The *area* still carries the honest
    // level (`ForgeHeat.startedMinimumRamp`).
    final Color level = hasActivity
        ? heat.forFraction(fraction.clamp(ForgeHeat.startedMinimumRamp, 1.0))
        : heat.cold;

    return Semantics(
      label: day.semanticsLabel,
      child: Container(
        width: ForgeHeatStripTokens.cellSize,
        height: ForgeHeatStripTokens.cellSize,
        decoration: BoxDecoration(
          color: heat.track,
          borderRadius: const BorderRadius.all(
            Radius.circular(ForgeHeatStripTokens.cellRadius),
          ),
          border: Border.all(
            color: boundary,
            width: hasActivity
                ? ForgeHeatStripTokens.activeOutlineWidth
                : ForgeHeatStripTokens.coldOutlineWidth,
          ),
        ),
        child: fill <= 0
            ? null
            : Align(
                alignment: Alignment.bottomCenter,
                child: FractionallySizedBox(
                  widthFactor: 1,
                  heightFactor: fill,
                  child: DecoratedBox(decoration: BoxDecoration(color: level)),
                ),
              ),
      ),
    );
  }
}
