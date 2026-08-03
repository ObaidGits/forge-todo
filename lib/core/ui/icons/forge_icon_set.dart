import 'package:flutter/widgets.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/icons/material_symbols_manifest.dart';

/// The concrete result of resolving a [ForgeIconToken] to a renderable glyph.
///
/// It is a sealed type so `ForgeIcon` can render each delivery path correctly
/// and tests can assert which path a token resolved through (proving the
/// absent-glyph fallback, `UXR-TKN-010`).
@immutable
sealed class ForgeGlyph {
  const ForgeGlyph();

  /// The [IconData] this glyph renders as. Every delivery path produces one, so
  /// resolution is total: no token can be left unrendered.
  IconData get iconData;
}

/// A glyph served from the deterministic repository-bundled Material Symbols
/// subset. The `FILL` axis carries the selected/unselected distinction.
@immutable
final class MaterialSymbolsGlyph extends ForgeGlyph {
  const MaterialSymbolsGlyph({
    required this.iconData,
    required this.fill,
    required this.weight,
    required this.grade,
    required this.opticalSize,
    required this.degradedFallback,
  });

  /// The bundled-subset glyph, a const [IconData] over the registered family
  /// (see [ForgeIconToken.symbolsIcon] for why it must be const).
  @override
  final IconData iconData;

  /// The registered family the glyph is served from.
  String get fontFamily => iconData.fontFamily!;

  /// The glyph's codepoint in the bundled subset.
  int get codepoint => iconData.codePoint;

  final double fill;
  final double weight;
  final double grade;
  final double opticalSize;

  /// The Material Icons glyph this token renders as when the bundled family is
  /// switched off (see [ForgeIconResolver.degraded]).
  ///
  /// Carried here — rather than wired into [IconData.fontFamilyFallback] — on
  /// purpose. Material Symbols and Flutter's Material Icons assign *different*
  /// codepoints to the same glyph name (`today` is `0xe8df` in Symbols but
  /// `0xe66a` in Material Icons), so an engine-level family fallback would
  /// silently render a *wrong* glyph rather than a sensible one. Degradation is
  /// therefore an explicit resolver decision, never an engine accident.
  final IconData degradedFallback;

  @override
  bool operator ==(Object other) =>
      other is MaterialSymbolsGlyph &&
      other.iconData == iconData &&
      other.fill == fill &&
      other.weight == weight &&
      other.grade == grade &&
      other.opticalSize == opticalSize &&
      other.degradedFallback == degradedFallback;

  @override
  int get hashCode =>
      Object.hash(iconData, fill, weight, grade, opticalSize, degradedFallback);
}

/// A glyph served from the Flutter-bundled Material Icons family — the
/// absent-glyph fallback that keeps every token renderable regardless of the
/// Material Symbols subset state.
@immutable
final class MaterialIconsGlyph extends ForgeGlyph {
  const MaterialIconsGlyph(this.icon);

  final IconData icon;

  @override
  IconData get iconData => icon;

  @override
  bool operator ==(Object other) =>
      other is MaterialIconsGlyph && other.icon == icon;

  @override
  int get hashCode => icon.hashCode;
}

/// Resolves semantic [ForgeIconToken]s to concrete [ForgeGlyph]s, preferring
/// the pinned Material Symbols subset bundled with the app and falling back to
/// Material Icons for any absent glyph (`UXR-TKN-010`).
///
/// The bundled subset is registered in `pubspec.yaml` under
/// [MaterialSymbolsManifest.fontFamily], so [instance] serves the Material
/// Symbols path for every symbol listed in
/// [MaterialSymbolsManifest.codepoints].
///
/// The [manifest] is injectable so tests can pin an arbitrary subset state, and
/// [degraded] names the graceful-degradation path explicitly rather than
/// leaving it to chance.
@immutable
final class ForgeIconResolver {
  const ForgeIconResolver({this.manifest = MaterialSymbolsManifest.current});

  /// The shared production resolver, backed by the bundled subset.
  static const ForgeIconResolver instance = ForgeIconResolver();

  /// An explicit graceful-degradation resolver: the bundled family is treated
  /// as unavailable, so every token resolves to its Material Icons pair and the
  /// outlined/filled distinction is preserved. Use this when the bundled family
  /// cannot be relied on (e.g. an asset-stripped host) and in tests that must
  /// exercise the fallback rather than merely claim it.
  static final ForgeIconResolver degraded = ForgeIconResolver(
    manifest: MaterialSymbolsManifest.current.withoutBundledFont(),
  );

  final MaterialSymbolsManifest manifest;

  /// Whether this resolver serves glyphs from the bundled Material Symbols
  /// family at all.
  bool get usesBundledFamily => manifest.bundledFontAvailable;

  /// Resolves [token] for the given [selected] state.
  ///
  /// Resolution order:
  ///  1. If the bundled Material Symbols subset contains the token's glyph,
  ///     serve it with the pinned axes and the `FILL` value for [selected].
  ///  2. Otherwise fall back to the token's Material Icons glyph for [selected]
  ///     (absent-glyph fallback).
  ForgeGlyph resolve(ForgeIconToken token, {bool selected = false}) {
    if (manifest.hasGlyph(token.symbol)) {
      return MaterialSymbolsGlyph(
        iconData: token.symbolsIcon,
        fill: selected ? 1 : 0,
        weight: manifest.weight.toDouble(),
        grade: manifest.grade.toDouble(),
        opticalSize: manifest.opticalSize.toDouble(),
        degradedFallback: token.fallback(selected: selected),
      );
    }
    return MaterialIconsGlyph(token.fallback(selected: selected));
  }
}
