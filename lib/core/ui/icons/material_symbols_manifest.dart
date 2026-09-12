import 'package:flutter/foundation.dart';

/// The pinned, reproducible provenance of the repository-bundled Material
/// Symbols icon subset (`UXR-TKN-010`, `UXR-PRF-003`).
///
/// This is the machine mirror of the checked-in reproducible manifest
/// `assets/fonts/material_symbols/manifest.json`. A test
/// (`material_symbols_manifest_test.dart`) asserts the two never diverge.
///
/// ## Deterministic, offline delivery
///
/// The icon family is a deterministic repository-bundled subset of the
/// **official Material Symbols variable font** (`FILL` 0/1, weight 400, grade
/// 0, optical size 24; 20 dp metadata from the same source) — never a
/// runtime/network font or an unpinned package. The upstream source, the exact
/// revision ([upstreamCommit]), the upstream font's SHA-256
/// ([upstreamFontSha256]), and the shipped subset's SHA-256 ([fontFileSha256])
/// are all pinned here; the license notice ships in
/// `assets/fonts/material_symbols/OFL-Apache-2.0.txt`; and the glyph subset is
/// produced by the checked-in reproducible command
/// `tool/material_symbols/build_subset.py` (see
/// `tool/material_symbols/README.md`).
///
/// ## Delivery state
///
/// The subset binary [fontAsset] **is committed** and registered in
/// `pubspec.yaml` under [fontFamily], so [bundledFontAvailable] is `true` and
/// tokens whose symbol appears in [codepoints] render from the bundled family.
///
/// ## Graceful degradation
///
/// Resolution never depends on the font being loadable. A symbol missing from
/// [codepoints] — and, at the widget layer, a family that fails to load at
/// runtime — still resolves to the token's Flutter-bundled Material Icons
/// glyph (absent-glyph fallback), so no token can ever be left unrendered.
/// [withoutBundledFont] forces every token down that path.
@immutable
final class MaterialSymbolsManifest {
  const MaterialSymbolsManifest({
    required this.upstreamSource,
    required this.upstreamRef,
    required this.upstreamCommit,
    required this.upstreamFontSha256,
    required this.fontRelativePath,
    required this.fontFamily,
    required this.fontAsset,
    required this.fill,
    required this.weight,
    required this.grade,
    required this.opticalSize,
    required this.metadataOpticalSize,
    required this.licenseFile,
    required this.fontFileSha256,
    required this.bundledFontAvailable,
    required this.codepoints,
  });

  /// The canonical, pinned upstream repository for the official font.
  final String upstreamSource;

  /// The human-readable pinned upstream version/ref the subset is generated
  /// from. [upstreamCommit] is the exact revision it resolves to.
  final String upstreamRef;

  /// The exact upstream revision (40-hex commit) the subset was fetched from.
  /// This is what makes [upstreamRef] reproducible rather than advisory.
  final String upstreamCommit;

  /// SHA-256 of the full upstream variable font as fetched at [upstreamCommit],
  /// before subsetting. Pins the input as well as the output.
  final String upstreamFontSha256;

  /// Path to the variable font within [upstreamSource] at [upstreamCommit].
  final String fontRelativePath;

  /// The Flutter font family name the subset is registered under in
  /// `pubspec.yaml` (used only on the Material Symbols resolution path).
  final String fontFamily;

  /// Repository-relative path of the committed subset binary.
  final String fontAsset;

  /// Pinned `FILL` axis values (0 unselected, 1 selected).
  final List<int> fill;

  /// Pinned `wght` (weight) axis value.
  final int weight;

  /// Pinned `GRAD` (grade) axis value.
  final int grade;

  /// Pinned `opsz` (optical size) axis value for the default 24 dp icon.
  final int opticalSize;

  /// Pinned `opsz` axis value for 20 dp compact metadata, from the same source.
  final int metadataOpticalSize;

  /// Repository-relative path to the shipped upstream license notice.
  final String licenseFile;

  /// SHA-256 of the shipped subset binary at [fontAsset], or
  /// [pendingFontDropIn] when no binary is delivered.
  final String fontFileSha256;

  /// Whether the bundled Material Symbols binary is present and verified. While
  /// `false`, all tokens resolve through the Material Icons fallback.
  final bool bundledFontAvailable;

  /// Map of Material Symbols glyph name → codepoint for the bundled subset.
  ///
  /// A symbol absent from this map resolves through the Material Icons fallback
  /// (absent-glyph fallback).
  final Map<String, int> codepoints;

  /// Sentinel recorded for [fontFileSha256] when no font binary is delivered.
  /// The reproducible verifier treats this as "not yet delivered".
  static const String pendingFontDropIn = 'PENDING_FONT_BINARY_DROP_IN';

  /// The registered family name, as a compile-time constant.
  ///
  /// [ForgeIconToken.symbolsIcon] needs a *const* `IconData` — Flutter's release
  /// icon tree-shaker rejects non-constant instances — so the family name has to
  /// be available outside an instance getter. [current] uses this same value, so
  /// the two cannot drift.
  static const String familyName = 'MaterialSymbolsOutlined';

  /// The pinned, checked-in manifest for the current release.
  static const MaterialSymbolsManifest current = MaterialSymbolsManifest(
    upstreamSource: 'https://github.com/google/material-design-icons',
    upstreamRef: 'master@2024-05-13',
    upstreamCommit: 'bdccbf5f1ac3b7da212179250499b9376091e93c',
    upstreamFontSha256:
        '64e807d2d305b66a7a596ec8ec4b2c278af4ecae35d26ad95aea5d942f3404e9',
    fontRelativePath:
        'variablefont/MaterialSymbolsOutlined[FILL,GRAD,opsz,wght].ttf',
    fontFamily: familyName,
    fontAsset: 'assets/fonts/material_symbols/MaterialSymbolsOutlined.ttf',
    fill: <int>[0, 1],
    weight: 400,
    grade: 0,
    opticalSize: 24,
    metadataOpticalSize: 20,
    licenseFile: 'assets/fonts/material_symbols/OFL-Apache-2.0.txt',
    fontFileSha256:
        'f30c4773540a16c4623913cc48bd7583e5392a882c47853cf99d97cc0ef8eb95',
    bundledFontAvailable: true,
    codepoints: <String, int>{
      'widgets': 0xe1bd,
      'keyboard': 0xe312,
      'timer': 0xe425,
      'tune': 0xe429,
      'more_horiz': 0xe5d3,
      'note': 0xe66d,
      'checklist': 0xe6b1,
      'school': 0xe80c,
      'dashboard': 0xe871,
      'search': 0xe8b6,
      'settings': 0xe8b8,
      'settings_backup_restore': 0xe8ba,
      'today': 0xe8df,
      'bolt': 0xea0b,
      'cloud_sync': 0xeb5a,
      'event_repeat': 0xeb7b,
      'calendar_month': 0xebcc,
      'insights': 0xf092,
      'flag': 0xf0c6,
      'add_task': 0xf23a,
      'exercise': 0xf6e6,
    },
  );

  /// A copy of this manifest with the bundled family forced unavailable.
  ///
  /// Models runtime graceful degradation (the family failed to load, or the
  /// asset was stripped from a build): every token then resolves through the
  /// Material Icons fallback. Backs `ForgeIconResolver.degraded` and the tests
  /// that exercise that path.
  MaterialSymbolsManifest withoutBundledFont() => MaterialSymbolsManifest(
    upstreamSource: upstreamSource,
    upstreamRef: upstreamRef,
    upstreamCommit: upstreamCommit,
    upstreamFontSha256: upstreamFontSha256,
    fontRelativePath: fontRelativePath,
    fontFamily: fontFamily,
    fontAsset: fontAsset,
    fill: fill,
    weight: weight,
    grade: grade,
    opticalSize: opticalSize,
    metadataOpticalSize: metadataOpticalSize,
    licenseFile: licenseFile,
    fontFileSha256: fontFileSha256,
    bundledFontAvailable: false,
    codepoints: codepoints,
  );

  /// Whether [symbol] is present in the bundled subset (i.e. both the font is
  /// available and the codepoint is known).
  bool hasGlyph(String symbol) =>
      bundledFontAvailable && codepoints.containsKey(symbol);

  /// The codepoint for [symbol] in the bundled subset, or `null` when absent.
  int? codepointOf(String symbol) => codepoints[symbol];
}
