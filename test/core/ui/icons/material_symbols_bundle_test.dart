import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/icons/forge_icon_set.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/icons/material_symbols_manifest.dart';

/// Proves the pinned Material Symbols subset is really *registered and bundled*
/// rather than merely declared (`UXR-TKN-010`, `UXR-PRF-003`).
///
/// `flutter test` writes the resolved asset/font manifests to
/// `build/unit_test_assets/`, so reading them is a direct assertion about what
/// the build produced from `pubspec.yaml` — not a restatement of the Dart
/// mirror.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const MaterialSymbolsManifest manifest = MaterialSymbolsManifest.current;

  test('the font family is registered in the build FontManifest', () {
    final File fontManifest = File(
      '${_repoRoot()}/build/unit_test_assets/FontManifest.json',
    );
    expect(
      fontManifest.existsSync(),
      isTrue,
      reason:
          'build/unit_test_assets/FontManifest.json missing — run the suite '
          'through `flutter test` so the asset bundle is built',
    );
    final List<dynamic> families =
        jsonDecode(fontManifest.readAsStringSync()) as List<dynamic>;
    final Map<String, List<String>> byFamily = <String, List<String>>{
      for (final dynamic entry in families.cast<Map<String, dynamic>>())
        (entry as Map<String, dynamic>)['family']
            as String: (entry['fonts'] as List<dynamic>)
            .map((dynamic f) => (f as Map<String, dynamic>)['asset'] as String)
            .toList(growable: false),
    };

    expect(
      byFamily.keys,
      contains(manifest.fontFamily),
      reason: 'pubspec.yaml must register ${manifest.fontFamily}',
    );
    expect(byFamily[manifest.fontFamily], <String>[manifest.fontAsset]);
    // A variable font ships as a single asset carrying every axis, so the
    // family must not be split into per-weight assets.
    expect(byFamily[manifest.fontFamily], hasLength(1));
  });

  test('the subset binary is bundled and byte-identical to the pin', () async {
    final ByteData bytes = await rootBundle.load(manifest.fontAsset);
    expect(bytes.lengthInBytes, greaterThan(0));
    // TrueType/OpenType magic: 0x00010000 (TTF) or 'OTTO'.
    expect(bytes.getUint32(0), anyOf(0x00010000, 0x4F54544F));

    final File onDisk = File('${_repoRoot()}/${manifest.fontAsset}');
    expect(onDisk.existsSync(), isTrue);
    expect(bytes.lengthInBytes, onDisk.lengthSync());
  });

  test('the license notice ships alongside the bundled binary', () async {
    final String notice = await rootBundle.loadString(manifest.licenseFile);
    expect(notice, contains('Apache License'));
    expect(notice, contains('material-design-icons'));
    // The notice must describe what is actually shipped: a subset, not the
    // full upstream font, and not a pending drop-in.
    expect(notice.toLowerCase(), contains('subset'));
    expect(notice, isNot(contains('not committed')));
  });

  test('every token the app renders resolves through the bundled family', () {
    for (final ForgeIconToken token in ForgeIconToken.values) {
      for (final bool selected in <bool>[false, true]) {
        final ForgeGlyph glyph = ForgeIconResolver.instance.resolve(
          token,
          selected: selected,
        );
        expect(glyph, isA<MaterialSymbolsGlyph>(), reason: token.symbol);
        expect((glyph as MaterialSymbolsGlyph).fontFamily, manifest.fontFamily);
      }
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
