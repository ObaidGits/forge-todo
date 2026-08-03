import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/icons/material_symbols_manifest.dart';

/// Provenance, pinning, and Dart/JSON parity for the bundled Material Symbols
/// subset (`UXR-TKN-010`, `UXR-PRF-003`).
void main() {
  final File manifestFile = File(
    '${_repoRoot()}/assets/fonts/material_symbols/manifest.json',
  );
  late final Map<String, dynamic> json;

  setUpAll(() {
    expect(manifestFile.existsSync(), isTrue, reason: 'manifest.json missing');
    json = jsonDecode(manifestFile.readAsStringSync()) as Map<String, dynamic>;
  });

  test('upstream source, ref, and font path are pinned', () {
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    expect(m.upstreamSource, isNotEmpty);
    expect(m.upstreamSource, startsWith('https://'));
    expect(m.upstreamRef, isNotEmpty);
    expect(m.fontRelativePath, contains('MaterialSymbolsOutlined'));
  });

  test('the pin resolves to an exact upstream revision', () {
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    // upstreamRef is the human-readable pin; upstreamCommit is what makes it
    // reproducible. A branch name alone is not a pin.
    expect(m.upstreamCommit, matches(RegExp(r'^[0-9a-f]{40}$')));
    expect(m.upstreamFontSha256, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(m.upstreamFontSha256, isNot(m.fontFileSha256));
  });

  test('the Apache-2.0 license notice is shipped', () {
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    final File license = File('${_repoRoot()}/${m.licenseFile}');
    expect(license.existsSync(), isTrue, reason: 'license notice missing');
    expect(license.readAsStringSync(), contains('Apache License'));
  });

  test('Dart mirror matches the checked-in JSON manifest', () {
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    expect(m.upstreamSource, json['upstreamSource']);
    expect(m.upstreamRef, json['upstreamRef']);
    expect(m.upstreamCommit, json['upstreamCommit']);
    expect(m.upstreamFontSha256, json['upstreamFontSha256']);
    expect(m.fontRelativePath, json['fontRelativePath']);
    expect(m.fontFamily, json['fontFamily']);
    expect(m.fontAsset, json['fontAsset']);
    expect(m.fontFileSha256, json['fontFileSha256']);
    expect(m.bundledFontAvailable, json['bundledFontAvailable']);
    expect(
      m.codepoints,
      (json['codepoints'] as Map<String, dynamic>).cast<String, int>(),
    );

    final Map<String, dynamic> axes = json['axes'] as Map<String, dynamic>;
    expect(m.fill, (axes['FILL'] as List<dynamic>).cast<int>());
    expect(m.weight, axes['wght']);
    expect(m.grade, axes['GRAD']);
    expect(m.opticalSize, axes['opsz']);
    expect(m.metadataOpticalSize, axes['metadataOpsz']);

    final Map<String, dynamic> license =
        json['license'] as Map<String, dynamic>;
    expect(m.licenseFile, license['noticeFile']);
  });

  test('pinned axes follow the design contract (FILL 0/1, wght 400, grade 0, '
      'opsz 24; 20 dp metadata)', () {
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    expect(m.fill, <int>[0, 1]);
    expect(m.weight, 400);
    expect(m.grade, 0);
    expect(m.opticalSize, 24);
    expect(m.metadataOpticalSize, 20);
  });

  test('the shipped subset binary matches its SHA-256 pin', () {
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    expect(m.bundledFontAvailable, isTrue);
    expect(m.fontFileSha256, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(m.fontFileSha256, isNot(MaterialSymbolsManifest.pendingFontDropIn));

    final File font = File('${_repoRoot()}/${m.fontAsset}');
    expect(font.existsSync(), isTrue, reason: 'subset binary missing');
    expect(
      sha256.convert(font.readAsBytesSync()).toString(),
      m.fontFileSha256,
      reason:
          'the committed subset drifted from its pin — regenerate with '
          'tool/material_symbols/build_subset.py',
    );
  });

  test('the subset is a deterministic subset, not the whole upstream font', () {
    // UXR-PRF-003: bundle size is part of the contract. The upstream variable
    // font is ~8.1 MiB; only the pinned glyph list ships.
    final File font = File(
      '${_repoRoot()}/${MaterialSymbolsManifest.current.fontAsset}',
    );
    expect(font.lengthSync(), lessThan(512 * 1024));
  });

  test('every semantic token symbol is declared and has a codepoint', () {
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    final List<String> declared = (json['symbols'] as List<dynamic>)
        .cast<String>();
    for (final ForgeIconToken token in ForgeIconToken.values) {
      expect(
        declared,
        contains(token.symbol),
        reason: '${token.symbol} must be listed in manifest.json symbols',
      );
      expect(
        m.hasGlyph(token.symbol),
        isTrue,
        reason: '${token.symbol} must have a codepoint in the bundled subset',
      );
    }
    // No stray codepoints beyond the declared subset.
    expect(m.codepoints.keys.toSet(), declared.toSet());
  });

  test('each token const glyph matches its manifest codepoint and family', () {
    // ForgeIconToken.symbolsIcon must be const for release icon tree-shaking,
    // so the codepoint is duplicated out of the manifest. This is the guard
    // that keeps the manifest the single source of truth.
    final MaterialSymbolsManifest m = MaterialSymbolsManifest.current;
    expect(m.fontFamily, MaterialSymbolsManifest.familyName);
    for (final ForgeIconToken token in ForgeIconToken.values) {
      expect(
        token.symbolsIcon.fontFamily,
        MaterialSymbolsManifest.familyName,
        reason: token.symbol,
      );
      expect(
        token.symbolsIcon.codePoint,
        m.codepointOf(token.symbol),
        reason: '${token.symbol} drifted from manifest.json',
      );
    }
  });

  test('withoutBundledFont preserves the pin but disables the family', () {
    final MaterialSymbolsManifest degraded = MaterialSymbolsManifest.current
        .withoutBundledFont();
    expect(degraded.bundledFontAvailable, isFalse);
    expect(
      degraded.fontFileSha256,
      MaterialSymbolsManifest.current.fontFileSha256,
    );
    expect(degraded.codepoints, MaterialSymbolsManifest.current.codepoints);
    for (final ForgeIconToken token in ForgeIconToken.values) {
      expect(degraded.hasGlyph(token.symbol), isFalse);
    }
  });
}

String _repoRoot() {
  Directory dir = Directory.current;
  while (!File('${dir.path}/pubspec.yaml').existsSync()) {
    final Directory parent = dir.parent;
    if (parent.path == dir.path) {
      break;
    }
    dir = parent;
  }
  return dir.path;
}
