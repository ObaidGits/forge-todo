import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/icons/forge_icon_set.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/icons/material_symbols_manifest.dart';

/// Icon-resolver invariants (`UXR-TKN-010`, `UXR-PRF-003`).
///
/// The resolver prefers the deterministic bundled Material Symbols subset and
/// falls back to the Flutter-bundled Material Icons glyph for any absent glyph,
/// so every token is always renderable regardless of the subset state.
void main() {
  const ForgeIconResolver production = ForgeIconResolver.instance;
  const MaterialSymbolsManifest current = MaterialSymbolsManifest.current;

  group('production resolver (bundled subset delivered)', () {
    test('every token resolves to the bundled Material Symbols subset with '
        'the pinned axes', () {
      // The subset binary is committed, so the Material Symbols path is live.
      expect(current.bundledFontAvailable, isTrue);
      for (final ForgeIconToken token in ForgeIconToken.values) {
        for (final bool selected in <bool>[false, true]) {
          final ForgeGlyph glyph = production.resolve(
            token,
            selected: selected,
          );
          expect(glyph, isA<MaterialSymbolsGlyph>(), reason: token.symbol);
          final MaterialSymbolsGlyph symbol = glyph as MaterialSymbolsGlyph;
          expect(symbol.fontFamily, current.fontFamily);
          expect(symbol.codepoint, current.codepointOf(token.symbol));
          expect(symbol.iconData, token.symbolsIcon);
          // Degradation is representable on the bundled path, never accidental.
          expect(symbol.degradedFallback, token.fallback(selected: selected));
          // The FILL axis carries the selected/unselected distinction.
          expect(symbol.fill, selected ? 1 : 0);
          expect(symbol.weight, current.weight.toDouble());
          expect(symbol.grade, current.grade.toDouble());
          expect(symbol.opticalSize, current.opticalSize.toDouble());
        }
      }
    });

    test('a runtime-degraded family sends every token through the Material '
        'Icons fallback', () {
      // Models the asset failing to load or being stripped from a build: no
      // token is ever left unrendered.
      final ForgeIconResolver degraded = ForgeIconResolver(
        manifest: current.withoutBundledFont(),
      );
      for (final ForgeIconToken token in ForgeIconToken.values) {
        for (final bool selected in <bool>[false, true]) {
          final ForgeGlyph glyph = degraded.resolve(token, selected: selected);
          expect(glyph, isA<MaterialIconsGlyph>(), reason: token.symbol);
          expect(
            (glyph as MaterialIconsGlyph).icon,
            token.fallback(selected: selected),
          );
        }
      }
    });
  });

  group('partial Material Symbols subset', () {
    // Inject a manifest that declares the font available with a known subset.
    final MaterialSymbolsManifest withSubset = MaterialSymbolsManifest(
      upstreamSource: current.upstreamSource,
      upstreamRef: current.upstreamRef,
      upstreamCommit: current.upstreamCommit,
      upstreamFontSha256: current.upstreamFontSha256,
      fontRelativePath: current.fontRelativePath,
      fontFamily: 'MaterialSymbolsOutlined',
      fontAsset: current.fontAsset,
      fill: const <int>[0, 1],
      weight: 400,
      grade: 0,
      opticalSize: 24,
      metadataOpticalSize: 20,
      licenseFile: current.licenseFile,
      fontFileSha256: 'a' * 64,
      bundledFontAvailable: true,
      codepoints: const <String, int>{'today': 0xe000, 'more_horiz': 0xe001},
    );
    final ForgeIconResolver resolver = ForgeIconResolver(manifest: withSubset);

    test('a present glyph resolves to the Material Symbols font', () {
      final ForgeGlyph unselected = resolver.resolve(ForgeIconToken.today);
      final ForgeGlyph selected = resolver.resolve(
        ForgeIconToken.today,
        selected: true,
      );
      expect(unselected, isA<MaterialSymbolsGlyph>());
      expect(selected, isA<MaterialSymbolsGlyph>());
      final MaterialSymbolsGlyph u = unselected as MaterialSymbolsGlyph;
      final MaterialSymbolsGlyph s = selected as MaterialSymbolsGlyph;
      // The manifest decides *presence*; the rendered glyph is the token's
      // const IconData, so the codepoint always matches the shipped subset.
      expect(u.codepoint, ForgeIconToken.today.symbolsIcon.codePoint);
      expect(u.fontFamily, MaterialSymbolsManifest.familyName);
      // The FILL axis carries the selected/unselected distinction.
      expect(u.fill, 0);
      expect(s.fill, 1);
      expect(u.weight, 400);
      expect(u.opticalSize, 24);
    });

    test('an absent glyph falls back to Material Icons (absent-glyph '
        'fallback)', () {
      // `search` is not in the injected codepoint subset.
      final ForgeGlyph glyph = resolver.resolve(ForgeIconToken.search);
      expect(glyph, isA<MaterialIconsGlyph>());
      expect(
        (glyph as MaterialIconsGlyph).icon,
        ForgeIconToken.search.outlined,
      );
    });
  });

  test('property: resolution is total and deterministic across the manifest '
      'state space', () {
    for (int seed = 0; seed < 500; seed += 1) {
      final Random rng = Random(seed);
      final bool available = rng.nextBool();
      // A random subset of symbols is "present" in the bundled font.
      final List<String> allSymbols = ForgeIconToken.values
          .map((ForgeIconToken t) => t.symbol)
          .toSet()
          .toList(growable: false);
      final Map<String, int> codepoints = <String, int>{};
      for (final String symbol in allSymbols) {
        if (rng.nextBool()) {
          codepoints[symbol] = 0xe000 + rng.nextInt(0x500);
        }
      }
      final MaterialSymbolsManifest manifest = MaterialSymbolsManifest(
        upstreamSource: 'https://github.com/google/material-design-icons',
        upstreamRef: 'test',
        upstreamCommit: '0' * 40,
        upstreamFontSha256: 'c' * 64,
        fontRelativePath: 'font.ttf',
        fontFamily: 'MaterialSymbolsOutlined',
        fontAsset: 'assets/fonts/material_symbols/subset.ttf',
        fill: const <int>[0, 1],
        weight: 400,
        grade: 0,
        opticalSize: 24,
        metadataOpticalSize: 20,
        licenseFile: 'license.txt',
        fontFileSha256: available
            ? 'b' * 64
            : MaterialSymbolsManifest.pendingFontDropIn,
        bundledFontAvailable: available,
        codepoints: codepoints,
      );
      final ForgeIconResolver resolver = ForgeIconResolver(manifest: manifest);
      final ForgeIconToken token =
          ForgeIconToken.values[rng.nextInt(ForgeIconToken.values.length)];
      final bool selected = rng.nextBool();

      final ForgeGlyph first = resolver.resolve(token, selected: selected);
      final ForgeGlyph second = resolver.resolve(token, selected: selected);
      // Deterministic.
      expect(first, second);

      final bool present = available && codepoints.containsKey(token.symbol);
      if (present) {
        expect(first, isA<MaterialSymbolsGlyph>());
      } else {
        // Total: any absent glyph is always renderable via the fallback.
        expect(first, isA<MaterialIconsGlyph>());
        expect(
          (first as MaterialIconsGlyph).icon,
          token.fallback(selected: selected),
        );
      }
    }
  });
}
