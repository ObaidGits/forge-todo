import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';

/// One measurable dimension of the person being forged.
///
/// The four dimensions are the app's promise made visible: study, work, habits,
/// and fitness. Each carries a [value] in `0.0..1.0` and its honest
/// numerator/denominator so the heat is never an opaque score — the numbers are
/// always readable next to the bar.
@immutable
final class ForgeDimension {
  const ForgeDimension({
    required this.label,
    required this.reading,
    required this.done,
    required this.total,
    this.available = true,
    this.cooling = false,
    this.note,
  });

  /// A dimension with no wired data source yet. It renders cold and says so,
  /// rather than implying zero effort.
  const ForgeDimension.unavailable(this.label, {required this.reading})
    : done = 0,
      total = 0,
      available = false,
      cooling = false,
      note = null;

  /// The already-localized dimension name. The caller owns this copy so the
  /// widget stays free of English.
  final String label;

  /// The already-localized honest reading shown beside the bar: the
  /// numerator/denominator for a wired dimension with a real denominator, the
  /// "nothing scheduled" reading when the denominator is zero, or the "not
  /// tracked" reading when no source is wired. The numbers are never hidden and
  /// the three statements are never merged (`UXR-FND-007`).
  final String reading;

  final int done;
  final int total;
  final bool available;

  /// True when the dimension has had no activity for long enough to be going
  /// cold. The bar then resolves to the ramp's cold end regardless of what is
  /// scheduled today, because temperature is about recent work, not intent.
  final bool cooling;

  /// An already-localized micro-label stating *why* the dimension reads the way
  /// it does — "cooling down / cold for N days", or "no data yet" for a wired
  /// source that has never recorded anything. Null when there is nothing extra
  /// to say. The caller owns this copy so the widget stays free of English.
  final String? note;

  /// True when nothing was scheduled — cold, but not a failure.
  bool get hasData => available && total > 0;

  /// Normalized heat for this dimension.
  double get value => hasData ? (done / total).clamp(0.0, 1.0) : 0.0;
}

/// The Forge hero: the identity block at the top of the home surface.
///
/// It replaces a plain route title with the app's thesis — a heavy display
/// wordmark, the day as a blueprint micro-label, and one hero metric that
/// states how much of today has actually been forged. The metric is tabular and
/// large because it is the proof of work; the denominator is always shown so the
/// number can never be mistaken for a score.
///
/// ## The metric is a structure, not a sentence (`C12`)
///
/// The metric used to be a big numeral beside one localized caption, `"of
/// {planned} forged today"`. Styling the denominator then meant finding a number
/// inside a translated sentence and splitting the string around it, which breaks
/// the moment the sentence is translated — so it was correctly refused.
///
/// The metric is now built the way it reads: **numerator**, **separator**,
/// **denominator** as three distinct elements, plus a short micro-label
/// ([metricLabel]) that names what the metric counts and carries no numbers at
/// all. Each element takes its own colour with no string surgery — the numerator
/// keeps the readable heat ramp, the denominator takes the non-dominant ember
/// accent ([ForgeHeroMetricTokens]) — and the only localized copy is the label
/// and the accessible sentence.
///
/// The three elements sit in a [Wrap], so at 200% text scale the ratio flows
/// onto further lines rather than being shrunk to fit: labels wrap, never
/// `FittedBox` (`UXR-TKN-005`).
final class ForgeHeroHeader extends StatelessWidget {
  const ForgeHeroHeader({
    required this.dateLabel,
    required this.wordmark,
    required this.metricLabel,
    required this.metricSemanticsLabel,
    required this.nothingPlannedLabel,
    required this.forged,
    required this.planned,
    super.key,
  });

  /// The already-formatted, localized date for today.
  final String dateLabel;

  /// The product name in natural case. It is shouted for display and announced
  /// as given, so a screen reader never spells out the uppercase form.
  final String wordmark;

  /// The already-localized micro-label naming what the metric counts, e.g.
  /// "forged today". It contains **no numbers**: the numerator and denominator
  /// are separate elements, which is what lets each be styled independently
  /// without splitting a translated sentence. Natural case; shouted for display.
  final String metricLabel;

  /// The already-localized accessible sentence for the whole metric, e.g. "0 of
  /// 2 forged today". A screen reader announces this one sentence instead of
  /// reading the numerator, separator and denominator as three separate nodes.
  /// It always states the denominator (`UXR-FND-007`).
  final String metricSemanticsLabel;

  /// The already-localized honest statement used when nothing is scheduled — the
  /// zero-denominator case, which is cold but not a failure. It replaces the
  /// separator and denominator rather than rendering a meaningless `0 / 0`, and
  /// it stays a distinct statement from a real zero against a real denominator.
  /// It is also what the metric announces in that case.
  final String nothingPlannedLabel;

  /// Items completed within the planning day.
  final int forged;

  /// The eligible-today set size.
  final int planned;

  double get _fraction =>
      planned == 0 ? 0 : (forged / planned).clamp(0.0, 1.0).toDouble();

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeHeat heat = ForgeHeat.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final bool anyPlanned = planned > 0;
    // The denominator's ember accent, resolved through the token so the
    // high-contrast collapse to `onSurface` happens in one place. This is a
    // small text element: a **non-dominant** ember use that leaves the
    // one-dominant-ember-per-viewport budget untouched (`UXR-MTF-003`).
    final Color denominatorColor = ForgeHeroMetricTokens.denominator(
      colors,
      theme.extension<ForgeSemanticColors>(),
      highContrast: highContrast,
    );
    final TextStyle secondaryNumeral = ForgeTypography.heroMetric(
      theme.textTheme,
      size: ForgeHeroMetricTokens.denominatorSize,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          ForgeTypography.microLabelText(dateLabel),
          style: ForgeTypography.microLabel(
            theme.textTheme,
          ).copyWith(color: colors.onSurfaceVariant),
        ),
        const SizedBox(height: ForgeSpacing.xs),
        // The wordmark. Semantics keeps the natural name for screen readers
        // while the display shouts it, the same split `microLabelText` makes.
        Semantics(
          header: true,
          label: wordmark,
          child: ExcludeSemantics(
            child: Text(
              ForgeTypography.microLabelText(wordmark),
              style: theme.textTheme.displayLarge,
            ),
          ),
        ),
        const SizedBox(height: ForgeSpacing.md),
        // One semantics node for the whole metric: the visible form is three
        // elements, but a screen reader should hear one sentence, not "0",
        // "slash", "2", "FORGED TODAY".
        Semantics(
          label: anyPlanned ? metricSemanticsLabel : nothingPlannedLabel,
          child: ExcludeSemantics(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: ForgeHeroMetricTokens.elementGap,
                  runSpacing: ForgeHeroMetricTokens.labelGap,
                  // The numerals sit on a common bottom edge so the ratio reads
                  // as one figure at two sizes.
                  crossAxisAlignment: WrapCrossAlignment.end,
                  children: <Widget>[
                    // The metric is *text*, so it takes the readable ramp rather
                    // than the fill ramp: it still heats up as the day is
                    // forged, but it can never resolve to the cold stop and
                    // vanish into the canvas — which is exactly what happened at
                    // zero, i.e. every morning (`A1`).
                    Text(
                      '$forged',
                      style:
                          ForgeTypography.heroMetric(
                            theme.textTheme,
                            size: ForgeHeroMetricTokens.numeratorSize,
                          ).copyWith(
                            color: heat.readableForFraction(
                              colors,
                              anyPlanned ? _fraction : 0,
                            ),
                          ),
                    ),
                    if (anyPlanned) ...<Widget>[
                      Text(
                        ForgeHeroMetricTokens.separatorGlyph,
                        style: secondaryNumeral.copyWith(
                          color: ForgeHeroMetricTokens.separator(colors),
                        ),
                      ),
                      // The denominator is never hidden to tidy the layout: it
                      // is what stops the numerator being read as an opaque
                      // score (`UXR-FND-007`).
                      Text(
                        '$planned',
                        style: secondaryNumeral.copyWith(
                          color: denominatorColor,
                        ),
                      ),
                    ] else
                      // Nothing scheduled: an honest statement in place of a
                      // meaningless `0 / 0`, kept distinct from a real zero
                      // against a real denominator (`UXR-FND-007`).
                      Text(
                        nothingPlannedLabel,
                        style: theme.textTheme.titleMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                if (anyPlanned) ...<Widget>[
                  const SizedBox(height: ForgeHeroMetricTokens.labelGap),
                  Text(
                    ForgeTypography.microLabelText(metricLabel),
                    style: ForgeTypography.microLabel(
                      theme.textTheme,
                    ).copyWith(color: colors.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// The strength panel: four dimensions of the self, each as a heat bar.
///
/// This is the surface that makes Forge more than a task list — it answers
/// "which part of me is going cold?" at a glance. A dimension untouched for the
/// day renders on the cold end of the ramp with an explicit reading, never a
/// shaming message: temperature is information, not judgement.
final class ForgeStrengthPanel extends StatelessWidget {
  const ForgeStrengthPanel({
    required this.title,
    required this.dimensions,
    super.key,
  });

  /// The already-localized panel heading in natural case. It is shouted for
  /// display and announced as given.
  final String title;

  final List<ForgeDimension> dimensions;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);
    // The panel's micro-label heading takes the ember accent rather than grey.
    // The panels occupy most of the surface and every one of them headed itself
    // in `onSurfaceVariant`, which is why a screen full of instruments read as a
    // screen full of grey. This is the same **non-dominant** accent resolution
    // the section headings use — ember normally, `onSurface` under high contrast
    // — so the one-dominant-ember-per-viewport budget is untouched
    // (`UXR-MTF-003`, `UXR-TKN-009`). Measured: ember on the panel base is
    // 6.91:1 (dark) and 4.58:1 (light), both clear of 4.5:1.
    final Color headingAccent = ForgeSectionTokens.accent(
      colors,
      theme.extension<ForgeSemanticColors>(),
      highContrast: highContrast,
    );
    // Row grouping needs a boundary that is actually *on screen*. `outlineVariant`
    // measures 1.28:1 against the panel base and 1.19:1 against its lit top
    // edge, so the previous divider was structurally present and visually
    // absent. `boundaryOn` computes the quietest tone that still clears the 3:1
    // non-text minimum against every tone of the panel gradient (`A3`,
    // `NFR-A11Y-003`).
    final Color boundary = ForgeMetalTokens.boundaryOn(
      colors,
      highContrast: highContrast,
    );

    // The panel is worked metal, not a flat box with an invisible hairline: the
    // treatment supplies the vertical gradient and the 1 dp lit top edge, and
    // collapses to a flat fill with a 2 dp outline under high contrast. Going
    // through `ForgeMetalSurface` keeps that policy in `lib/core/ui` (`A4`,
    // `UXR-TKN-006`, `UXR-TKN-009`).
    return ForgeMetalSurface(
      padding: const EdgeInsets.all(ForgeSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            ForgeTypography.microLabelText(title),
            style: ForgeTypography.microLabel(
              theme.textTheme,
            ).copyWith(color: headingAccent),
          ),
          const SizedBox(height: ForgeSpacing.sm),
          // Each dimension is one unit, and the panel says so structurally
          // (`A2`): the space *inside* a row is 4 dp, the space *between* rows is
          // 12 dp of air, a hairline, and 12 dp more. Before this, rows were
          // separated by the same 12 dp that sat inside them, so a row's
          // micro-label ("NO DATA YET") read as the next dimension's heading.
          for (int i = 0; i < dimensions.length; i += 1) ...<Widget>[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: ForgeSpacing.sm),
                child: Divider(
                  height: ForgeBorders.normal,
                  thickness: ForgeBorders.normal,
                  color: boundary,
                ),
              ),
            _HeatBar(dimension: dimensions[i]),
          ],
        ],
      ),
    );
  }
}

/// A single labelled heat bar. The label and reading carry the meaning; the
/// heat colour reinforces it, so the bar is never colour-only.
///
/// A rising dimension **heats up** rather than jumping: the fill width and its
/// ramp colour animate together over the `content` motion token, so completing
/// something reads as steel warming instead of a bar teleporting. Under reduced
/// motion the transition collapses to zero duration and the bar shows its final
/// state immediately (`UXR-TKN-007`).
final class _HeatBar extends StatelessWidget {
  const _HeatBar({required this.dimension});

  final ForgeDimension dimension;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeHeat heat = ForgeHeat.of(context);
    // An empty dimension keeps a zero-width fill; anything with data keeps a
    // visible sliver so a just-started dimension is still readable. A cooling
    // dimension keeps that sliver too, but drawn in cold steel: the row still
    // reads as a measured dimension rather than an absent one.
    final bool cooling = dimension.cooling;
    final double target = cooling
        ? _coldSliver
        : (dimension.hasData ? dimension.value.clamp(_coldSliver, 1.0) : 0.0);
    final String? note = dimension.note;
    // The trough's boundary must survive the clip that shapes the fill, so it is
    // drawn on the box *outside* the clip (see `ForgeHeatBarTokens`).
    final Color boundary = heat.coldEdge;
    // A dimension that has *started* always paints at least `warming`. This
    // floors the ramp position only — the fill's width stays the honest reading
    // (`ForgeHeat.startedMinimumRamp`).
    final double minimumRamp = !cooling && dimension.hasData
        ? ForgeHeat.startedMinimumRamp
        : 0.0;

    return Semantics(
      label: note == null
          ? '${dimension.label}: ${dimension.reading}'
          : '${dimension.label}: ${dimension.reading}. $note',
      child: ExcludeSemantics(
        // `stretch` so the trough spans the row, independent of how much of it
        // is filled. With `start` every child got a **loose** horizontal
        // constraint, and the trough chain has no intrinsic width of its own:
        // the inner `Container` sized to its child, and that child is a
        // `FractionallySizedBox` whose width is `widthFactor × maxWidth`. So the
        // whole trough — border, track and all — shrink-wrapped to the width of
        // its own fill: a ~26 px fragment at the 4% cold sliver and, at
        // `heated == 0`, a ~2 px tick of nothing but the left and right border
        // strokes. `A3` promises every row shows a bounded trough, including a
        // row with no data and one that is not tracked at all; that promise
        // needs the trough to be full width whatever the fill says.
        //
        // This is the same shrink-wrap fix `ForgeHeatStrip` already carries. It
        // changes the trough's width only: `widthFactor` stays the honest
        // reading, `_coldSliver` stays the floor on width, and
        // `ForgeHeat.startedMinimumRamp` stays the floor on colour.
        //
        // The `Wrap` and the note `Text` are now laid out at the row's full
        // width too, but both align to the start by default, so the label, the
        // reading and the note stay exactly where they were.
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // The reading sits **next to** its label, not at the far panel
            // edge. With the label `Expanded` the two ends of the same fact were
            // ~730 px apart on a wide pane, far too far to associate. A `Wrap`
            // keeps them adjacent and still lets a long label or a 200% text
            // scale push the reading onto a second line rather than clipping
            // it (`UXR-TKN-005`).
            Wrap(
              spacing: ForgeSpacing.xs,
              runSpacing: ForgeSpacing.xxs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Text(dimension.label, style: theme.textTheme.titleSmall),
                Text(
                  dimension.reading,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: ForgeSpacing.xxs),
            // The bar: a bounded trough with a heated fill. Every row shows the
            // trough, including a dimension with no data and one that is not
            // tracked at all, so a row never collapses to nothing (`A3`).
            //
            // The boundary is on the **outer** box and the clip is *inside* it.
            // Previously the stroke was a `foregroundDecoration` on the same
            // `Container` the `ClipRRect` clipped, at the same radius, so the
            // 1 dp stroke landed exactly on the clip boundary and was
            // antialiased out of existence — the widget tree carried a border
            // and the screen showed none. Wrapping the clip means the stroke has
            // its own dp of room and cannot be clipped, and the clip's radius is
            // inset by the stroke width so the two never meet.
            //
            // The fill animates width AND colour from its previous reading, so
            // a change reads as heating up, not as an instant jump.
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(
                  color: boundary,
                  width: ForgeHeatBarTokens.boundaryWidth,
                ),
                borderRadius: const BorderRadius.all(
                  Radius.circular(ForgeHeatBarTokens.radius),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(ForgeHeatBarTokens.boundaryWidth),
                child: ClipRRect(
                  borderRadius: const BorderRadius.all(
                    Radius.circular(ForgeHeatBarTokens.innerRadius),
                  ),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(end: target),
                    duration: ForgeMotion.duration(
                      context,
                      ForgeMotionToken.content.spec.duration,
                    ),
                    curve: ForgeCurves.standard,
                    builder: (BuildContext context, double heated, Widget? _) =>
                        Container(
                          height: ForgeHeatBarTokens.innerHeight,
                          decoration: BoxDecoration(color: heat.track),
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: heated,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                // Cooling resolves to the ramp's cold end rather
                                // than a heated gradient, so the bar reads as
                                // steel left to cool.
                                color: cooling ? heat.cold : null,
                                gradient: cooling
                                    ? null
                                    : heat.gradientTo(
                                        heated,
                                        minimumRamp: minimumRamp,
                                      ),
                              ),
                            ),
                          ),
                        ),
                  ),
                ),
              ),
            ),
            // The honest "why": cooling down with its day count, or no data yet.
            // Never a reprimand — temperature is information.
            if (note != null) ...<Widget>[
              const SizedBox(height: ForgeSpacing.xxs),
              Text(
                ForgeTypography.microLabelText(note),
                style: ForgeTypography.microLabel(
                  theme.textTheme,
                ).copyWith(color: colors.onSurfaceVariant),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The minimum visible fill of a heat bar with any reading at all, so a
/// just-started or cooling dimension still shows a measurable sliver instead of
/// collapsing to nothing.
///
/// This is the floor on **width**, and it is deliberately tiny: the bar's length
/// is the honest reading and a 4% sliver is as close to "barely anything" as a
/// visible shape gets. The floor on **colour** is a separate token,
/// [ForgeHeat.startedMinimumRamp], because the two answer different questions —
/// how much has been done (width) versus whether anything has been done at all
/// (colour). Widening the bar to make it look warm would have been a lie.
const double _coldSliver = 0.04;

/// The Anvil: the single item that matters most right now.
///
/// A flat list gives every row equal weight, which is why a long day reads as
/// noise. The Anvil promotes exactly one item — the most overdue, else the next
/// due — into a large ember-edged card so there is always an obvious next
/// strike. It is presentation only; the item and its completion behave exactly
/// as they do in any other row.
final class ForgeAnvilCard extends StatelessWidget {
  const ForgeAnvilCard({
    required this.title,
    required this.meta,
    required this.eyebrow,
    required this.completeLabel,
    required this.isOverdue,
    required this.onOpen,
    required this.onComplete,
    super.key,
  });

  final String title;
  final String meta;

  /// The already-localized micro-label eyebrow naming the card, in natural
  /// case. It is shouted for display.
  final String eyebrow;

  /// The already-localized accessible label and tooltip of the completion
  /// control. It stays plain and conventional — a screen reader user needs
  /// "Mark complete", not a metaphor.
  final String completeLabel;

  final bool isOverdue;
  final VoidCallback onOpen;
  final VoidCallback onComplete;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeHeat heat = ForgeHeat.of(context);
    final Color edge = isOverdue ? heat.hot : colors.primary;

    // The Anvil keeps its ember edge — that is its signature — but the interior
    // is now worked metal rather than flat paint. The metal surface is the
    // outermost box so it owns the fill; the `Material` above it is
    // transparency-only so the ink splash still paints *over* the gradient
    // instead of underneath it, and the ember border stays the top layer.
    return Semantics(
      container: true,
      child: ForgeMetalSurface(
        base: colors.surfaceContainer,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onOpen,
            borderRadius: const BorderRadius.all(
              Radius.circular(ForgeRadii.card),
            ),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: const BorderRadius.all(
                  Radius.circular(ForgeRadii.card),
                ),
                border: Border.all(color: edge, width: ForgeBorders.focus),
              ),
              padding: const EdgeInsets.all(ForgeSpacing.md),
              child: Row(
                children: <Widget>[
                  // A generous completion target: striking the anvil is the
                  // primary act, so it is the largest control on the card.
                  IconButton(
                    onPressed: onComplete,
                    iconSize: ForgeSpacing.lg,
                    tooltip: completeLabel,
                    icon: Icon(Icons.radio_button_unchecked, color: edge),
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          ForgeTypography.microLabelText(eyebrow),
                          style: ForgeTypography.microLabel(
                            theme.textTheme,
                          ).copyWith(color: edge),
                        ),
                        const SizedBox(height: ForgeSpacing.xxs),
                        Text(title, style: theme.textTheme.headlineSmall),
                        if (meta.isNotEmpty) ...<Widget>[
                          const SizedBox(height: ForgeSpacing.xxs),
                          Text(
                            meta,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
