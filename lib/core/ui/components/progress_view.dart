/// The shared `ProgressView` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-CMP-005`, `UXR-FND-007`).
///
/// `ProgressView` presents a single explainable metric: a value with its label,
/// numerator/denominator, computation policy, and a reachable detail that names
/// the metric's range, active filters, formula, exclusions, and no-data
/// behavior. It is presentation-only: it receives an immutable
/// [ProgressViewState] and emits typed [ProgressViewIntents], and it never
/// touches database tables, network adapters, secure storage, or platform
/// plugins (`UXR-CMP-001`).
///
/// Behavior contract (design "Shared component contracts" table + `UXR-FND-007`):
///  * States determinate, no data, and not computable are all supported; each
///    pairs text with an icon and shape, never color alone (`UXR-CMP-004`).
///  * The visual is a **forge gauge**: a thick heated arc on a cold track with
///    the value typeset in the middle as a hero tabular numeral, drawn on the
///    shared cold→white-hot [ForgeHeat] ramp so a metric reads like every other
///    progress signal in the app. A gauge with no data stays cold and shows
///    [ForgeGaugeTokens.emptyGlyph] — never a fabricated `0%` (`UXR-FND-007`).
///  * The visual gauge is always accompanied by a **text/table alternative** so
///    the metric is never chart-only (`UXR-FND-007`).
///  * The explanation exposes range, filters, formula/policy, numerator/
///    denominator, exclusions, and the no-data behavior (`UXR-FND-007`); there
///    is no opaque score.
///  * Progress semantics announce the value/range; the detail is reachable.
///  * Today shows at most [maxRingsOnToday] rings — enforced by the composing
///    surface; this constant is the shared source of truth.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';

/// The mutually-exclusive states a [ProgressView] can present.
enum ProgressViewKind {
  /// A determinate value is available.
  determinate,

  /// There is no data to compute the metric from.
  noData,

  /// The metric cannot be computed (e.g. an undefined denominator).
  notComputable,
}

/// A row in the text/table alternative to the ring (`UXR-FND-007`).
@immutable
final class ProgressTableRow {
  const ProgressTableRow({required this.label, required this.value});

  /// The already-localized row label.
  final String label;

  /// The already-localized row value.
  final String value;
}

/// Immutable view state for a [ProgressView] (`UXR-CMP-001`).
@immutable
final class ProgressViewState {
  const ProgressViewState({
    required this.label,
    this.kind = ProgressViewKind.determinate,
    this.value,
    this.numerator,
    this.denominator,
    this.valueLabel,
    this.rangeLabel,
    this.filtersLabel,
    this.formulaLabel,
    this.exclusionsLabel,
    this.noDataLabel,
    this.detailLabel,
    this.tableRows = const <ProgressTableRow>[],
  });

  /// The already-localized metric label.
  final String label;

  /// Which state is being presented.
  final ProgressViewKind kind;

  /// The determinate value in the range 0..1 (used to draw the ring).
  final double? value;

  /// The numerator of the metric (`UXR-FND-007`).
  final num? numerator;

  /// The denominator of the metric (`UXR-FND-007`).
  final num? denominator;

  /// Already-localized humanized value (e.g. "60%"); the controller formats it.
  final String? valueLabel;

  /// Already-localized range the metric covers (`UXR-FND-007`).
  final String? rangeLabel;

  /// Already-localized active filters (`UXR-FND-007`).
  final String? filtersLabel;

  /// Already-localized formula/policy (`UXR-FND-007`).
  final String? formulaLabel;

  /// Already-localized exclusions (`UXR-FND-007`).
  final String? exclusionsLabel;

  /// Already-localized no-data behavior description (`UXR-FND-007`).
  final String? noDataLabel;

  /// Already-localized label for the reachable detail action.
  final String? detailLabel;

  /// The text/table alternative rows (`UXR-FND-007`).
  final List<ProgressTableRow> tableRows;

  /// The already-localized "N of M" text alternative to the ring.
  String get fractionText {
    if (numerator == null || denominator == null) {
      return valueLabel ?? '';
    }
    return '$numerator of $denominator';
  }
}

/// The maximum number of progress rings Today may show (`UXR-TDY-006`,
/// `UXR-FND-007`). Enforced by the composing surface; kept here as the shared
/// source of truth.
const int maxRingsOnToday = 4;

/// Typed intents a [ProgressView] emits (`UXR-CMP-001`).
abstract interface class ProgressViewIntents {
  /// The user asked to see the metric's full explanation/detail.
  void detailRequested();
}

/// The shared progress view. See the library doc comment for the contract.
final class ProgressView extends StatelessWidget {
  const ProgressView({required this.state, required this.intents, super.key});

  /// The immutable state to render.
  final ProgressViewState state;

  /// Sink for typed intents.
  final ProgressViewIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;

    // The gauge. A determinate metric heats its arc; no-data and
    // not-computable metrics show the same gauge cold and empty, with the
    // em-dash glyph in the middle instead of a fabricated 0% (`UXR-FND-007`).
    final Widget visual = switch (state.kind) {
      ProgressViewKind.determinate => ForgeHeatGauge(
        value: state.value ?? 0,
        centerLabel: state.valueLabel ?? '',
      ),
      ProgressViewKind.noData => const ForgeHeatGauge(value: null),
      ProgressViewKind.notComputable => const ForgeHeatGauge(value: null),
    };

    // The mandatory icon + text pairing for the two empty states. It sits with
    // the facts (not inside the gauge) so the state is read as text, never as a
    // cold colour (`UXR-CMP-004`).
    final Widget? emptyStateNotice = switch (state.kind) {
      ProgressViewKind.determinate => null,
      ProgressViewKind.noData => _MetricPlaceholder(
        icon: Icons.data_usage_outlined,
        message: state.noDataLabel ?? 'No data yet',
        foreground: colors.onSurfaceVariant,
      ),
      ProgressViewKind.notComputable => _MetricPlaceholder(
        icon: Icons.help_outline,
        message: 'Not computable',
        foreground: colors.onSurfaceVariant,
      ),
    };

    // The text alternative that always accompanies the ring (`UXR-FND-007`).
    final String semanticValue = switch (state.kind) {
      ProgressViewKind.determinate =>
        state.fractionText.isNotEmpty
            ? state.fractionText
            : (state.valueLabel ?? ''),
      ProgressViewKind.noData => state.noDataLabel ?? 'No data',
      ProgressViewKind.notComputable => 'Not computable',
    };

    // Explainable-metric facts. Range/filters/formula/exclusions/no-data.
    final List<Widget> facts = <Widget>[
      if (emptyStateNotice != null)
        Padding(
          padding: const EdgeInsets.only(bottom: ForgeSpacing.xs),
          child: emptyStateNotice,
        ),
      if (state.kind == ProgressViewKind.determinate &&
          state.fractionText.isNotEmpty)
        _fact(theme, Icons.functions_outlined, state.fractionText),
      if (state.rangeLabel != null && state.rangeLabel!.isNotEmpty)
        _fact(theme, Icons.date_range_outlined, state.rangeLabel!),
      if (state.filtersLabel != null && state.filtersLabel!.isNotEmpty)
        _fact(theme, Icons.filter_alt_outlined, state.filtersLabel!),
      if (state.formulaLabel != null && state.formulaLabel!.isNotEmpty)
        _fact(theme, Icons.calculate_outlined, state.formulaLabel!),
      if (state.exclusionsLabel != null && state.exclusionsLabel!.isNotEmpty)
        _fact(theme, Icons.block_outlined, state.exclusionsLabel!),
      if (state.noDataLabel != null && state.noDataLabel!.isNotEmpty)
        _fact(theme, Icons.info_outline, state.noDataLabel!),
    ];

    return Semantics(
      container: true,
      label: state.label,
      value: semanticValue,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(state.label, style: theme.textTheme.titleSmall),
          const SizedBox(height: ForgeSpacing.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ExcludeSemantics(child: visual),
              const SizedBox(width: ForgeSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: facts,
                ),
              ),
            ],
          ),
          if (state.tableRows.isNotEmpty) ...<Widget>[
            const SizedBox(height: ForgeSpacing.sm),
            _MetricTable(rows: state.tableRows),
          ],
          if (state.detailLabel != null && state.detailLabel!.isNotEmpty)
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton.icon(
                onPressed: intents.detailRequested,
                icon: const Icon(Icons.info_outline),
                label: Text(state.detailLabel!),
                style: TextButton.styleFrom(
                  minimumSize: const Size(
                    ForgeSizes.minimumInteractiveDimension,
                    ForgeSizes.minimumInteractiveDimension,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _fact(ThemeData theme, IconData icon, String text) => Padding(
    padding: const EdgeInsets.only(bottom: ForgeSpacing.xxs),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        ExcludeSemantics(
          child: Icon(
            icon,
            size: 16,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: ForgeSpacing.xs),
        Expanded(child: Text(text, style: theme.textTheme.bodySmall)),
      ],
    ),
  );
}

/// The Forge **heat gauge**: a thick arc struck onto a cold track, with the
/// reading typeset in the middle as a hero tabular numeral.
///
/// A thin Material ring reads as a loading spinner; a thick heated arc reads as
/// worked metal, and it speaks the same cold→white-hot language ([ForgeHeat]) as
/// every other progress signal in Forge. Pass `null` for [value] to draw the
/// gauge cold and empty — a metric with no data shows
/// [ForgeGaugeTokens.emptyGlyph], never a fabricated `0%` (`UXR-FND-007`).
///
/// The gauge is decorative: the value, its numerator/denominator, and its
/// no-data behavior are always available as text next to it, and the composing
/// [ProgressView] exposes the reading through its own semantics.
final class ForgeHeatGauge extends StatelessWidget {
  const ForgeHeatGauge({
    required this.value,
    this.centerLabel,
    this.diameter = ForgeGaugeTokens.diameter,
    super.key,
  });

  /// The normalized reading `0.0..1.0`, or `null` when there is no data.
  final double? value;

  /// The already-localized reading rendered in the middle. Defaults to
  /// [ForgeGaugeTokens.emptyGlyph] when there is no data or no label.
  final String? centerLabel;

  /// Outer diameter of the gauge.
  final double diameter;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ForgeHeat heat = ForgeHeat.of(context);
    // In high contrast the ramp collapses its track onto `surface`, which would
    // make an empty gauge vanish; fall back to `outline` so the gauge shape
    // stays visible (`UXR-TKN-009`).
    final Color track = MediaQuery.highContrastOf(context)
        ? theme.colorScheme.outline
        : heat.track;
    final double? reading = value?.clamp(0.0, 1.0);
    final String label = reading == null
        ? ForgeGaugeTokens.emptyGlyph
        : (centerLabel?.isNotEmpty ?? false)
        ? centerLabel!
        : ForgeGaugeTokens.emptyGlyph;

    return SizedBox(
      width: diameter,
      height: diameter,
      child: CustomPaint(
        painter: _HeatGaugePainter(value: reading, heat: heat, track: track),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(ForgeGaugeTokens.strokeWidth),
            // Scale-down only: the numeral never grows past the arc, and it is
            // never the only copy of the value (the fraction/table alternative
            // always carries it, `UXR-FND-007`).
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                label,
                maxLines: 1,
                style: ForgeTypography.heroMetric(
                  theme.textTheme,
                  size: ForgeGaugeTokens.centerMetricSize,
                ).copyWith(color: theme.colorScheme.onSurface),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Paints the gauge: a cold track ring plus a heated sweep for the reading.
class _HeatGaugePainter extends CustomPainter {
  const _HeatGaugePainter({
    required this.value,
    required this.heat,
    required this.track,
  });

  /// The clamped reading, or `null` for an empty/cold gauge.
  final double? value;

  /// The ambient heat ramp.
  final ForgeHeat heat;

  /// The unfilled track colour behind the arc.
  final Color track;

  /// Twelve o'clock — the gauge starts where a dial starts.
  static const double _startAngle = -math.pi / 2;

  @override
  void paint(Canvas canvas, Size size) {
    final double stroke = ForgeGaugeTokens.strokeWidth;
    final Rect bounds = Rect.fromLTWH(
      0,
      0,
      size.width,
      size.height,
    ).deflate(stroke / 2);

    // The cold track is always drawn, so an empty gauge still reads as a gauge
    // rather than collapsing to nothing.
    final Paint trackPaint = Paint()
      ..color = track
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawArc(bounds, _startAngle, 2 * math.pi, false, trackPaint);

    final double? reading = value;
    if (reading == null || reading <= 0) {
      return;
    }
    final double sweep =
        2 * math.pi * math.max(reading, ForgeGaugeTokens.minimumVisibleSweep);
    // The arc heats up along its own length: the tail sits lower on the ramp
    // than the head, so a full gauge ends white-hot.
    final Paint arc = Paint()
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: sweep,
        colors: <Color>[
          heat.forFraction(reading * 0.35),
          heat.forFraction(reading),
        ],
        transform: GradientRotation(_startAngle),
      ).createShader(bounds)
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawArc(bounds, _startAngle, sweep, false, arc);
  }

  @override
  bool shouldRepaint(_HeatGaugePainter oldDelegate) =>
      oldDelegate.value != value ||
      oldDelegate.heat != heat ||
      oldDelegate.track != track;
}

class _MetricPlaceholder extends StatelessWidget {
  const _MetricPlaceholder({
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
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(ForgeRadii.card),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.sm),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, color: foreground),
            const SizedBox(width: ForgeSpacing.xs),
            Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(color: foreground),
            ),
          ],
        ),
      ),
    );
  }
}

/// The text/table alternative to the chart/ring (`UXR-FND-007`).
class _MetricTable extends StatelessWidget {
  const _MetricTable({required this.rows});

  final List<ProgressTableRow> rows;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Semantics(
      container: true,
      label: 'Metric breakdown',
      child: Table(
        columnWidths: const <int, TableColumnWidth>{
          0: FlexColumnWidth(),
          1: IntrinsicColumnWidth(),
        },
        children: <TableRow>[
          for (final ProgressTableRow row in rows)
            TableRow(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: ForgeSpacing.xxs,
                  ),
                  child: Text(row.label, style: theme.textTheme.bodySmall),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: ForgeSpacing.xxs,
                  ),
                  child: Text(
                    row.value,
                    style: theme.textTheme.bodySmall,
                    textAlign: TextAlign.end,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
