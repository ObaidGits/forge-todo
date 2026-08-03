import 'package:flutter/material.dart';
import 'package:forge/core/ui/icons/forge_icon_set.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';

/// Renders a semantic [ForgeIconToken] through the Forge icon-delivery layer
/// (`UXR-TKN-010`).
///
/// Every unfamiliar icon SHALL carry an accessible name. There are two ways to
/// satisfy that, and each maps to a constructor:
///
///  * [ForgeIcon] (default) — the icon itself is the named element, so
///    [semanticLabel] is mandatory and, when [tooltip] is supplied, the glyph
///    also gains a visible hover / long-press label. Callers pass a localized
///    string so voice-control names match visible labels.
///  * [ForgeIcon.decorative] — the icon sits inside a control that already
///    carries the accessible name and tooltip (e.g. an [IconButton] with a
///    `tooltip`, or a labeled navigation destination). The glyph is excluded
///    from semantics to avoid a duplicated/echoed announcement.
///
/// The [selected] flag drives the outlined-unselected / filled-selected
/// distinction for navigation destinations and toggleable controls. On the
/// bundled Material Symbols path that distinction comes from the `FILL` axis;
/// on the Material Icons fallback path it comes from the token's outlined /
/// filled pair. Either way the two states stay visually distinct.
///
/// Pass [ForgeIconResolver.degraded] as the [resolver] to force the
/// Material Icons fallback for a subtree where the bundled family cannot be
/// relied on.
final class ForgeIcon extends StatelessWidget {
  const ForgeIcon(
    this.token, {
    required String this.semanticLabel,
    this.selected = false,
    this.size,
    this.color,
    this.tooltip,
    this.resolver = ForgeIconResolver.instance,
    super.key,
  }) : _decorative = false;

  /// A glyph whose accessible name is provided by an ancestor control.
  const ForgeIcon.decorative(
    this.token, {
    this.selected = false,
    this.size,
    this.color,
    this.resolver = ForgeIconResolver.instance,
    super.key,
  }) : semanticLabel = null,
       tooltip = null,
       _decorative = true;

  /// The semantic meaning to render.
  final ForgeIconToken token;

  /// Accessible name for assistive technology. Mandatory for the default
  /// constructor; `null` for [ForgeIcon.decorative].
  final String? semanticLabel;

  /// Whether the selected/filled variant is shown.
  final bool selected;

  /// Optional explicit size; defaults to the ambient [IconTheme] size.
  final double? size;

  /// Optional explicit color; defaults to the ambient [IconTheme] color.
  final Color? color;

  /// Optional visible tooltip. When set the icon also carries a hover /
  /// long-press label in addition to [semanticLabel].
  final String? tooltip;

  /// Injectable resolver (production uses [ForgeIconResolver.instance]).
  final ForgeIconResolver resolver;

  final bool _decorative;

  @override
  Widget build(BuildContext context) {
    final ForgeGlyph glyph = resolver.resolve(token, selected: selected);
    final Widget rendered = switch (glyph) {
      MaterialIconsGlyph(:final IconData icon) => Icon(
        icon,
        size: size,
        color: color,
        semanticLabel: _decorative ? null : semanticLabel,
      ),
      MaterialSymbolsGlyph() => _buildSymbol(glyph),
    };
    final Widget labeled = _decorative
        ? ExcludeSemantics(child: rendered)
        : rendered;
    if (tooltip == null) {
      return labeled;
    }
    return Tooltip(message: tooltip, child: labeled);
  }

  /// Renders a glyph from the bundled Material Symbols subset with the pinned
  /// variable-font axes.
  ///
  /// [Icon] applies `FILL`/`wght`/`GRAD`/`opsz` as font variations itself, so
  /// the bundled path inherits exactly the same sizing, colour, text-scaling,
  /// and semantics behaviour as the Material Icons fallback path.
  Widget _buildSymbol(MaterialSymbolsGlyph glyph) => Icon(
    glyph.iconData,
    size: size,
    fill: glyph.fill,
    weight: glyph.weight,
    grade: glyph.grade,
    opticalSize: glyph.opticalSize,
    color: color,
    semanticLabel: _decorative ? null : semanticLabel,
  );
}
