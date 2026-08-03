import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/icons/material_symbols_manifest.dart';

/// Registers the committed Material Symbols subset with the test font
/// collection (`UXR-TKN-010`, `UXR-QA-001`).
///
/// `flutter test` does not register pubspec font families, so a bundled-symbol
/// glyph renders as a notdef box unless it is loaded explicitly. Golden tests
/// call this in `setUpAll` so the captured image shows the glyphs the app
/// actually ships. The subset binary is SHA-256 pinned by the manifest, so the
/// result stays deterministic across machines.
///
/// No-op when the manifest reports no bundled binary, in which case every token
/// resolves through the Material Icons fallback anyway.
Future<void> loadForgeIconFont() async {
  const MaterialSymbolsManifest manifest = MaterialSymbolsManifest.current;
  if (!manifest.bundledFontAvailable) {
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();
  final ByteData font = await rootBundle.load(manifest.fontAsset);
  final FontLoader loader = FontLoader(manifest.fontFamily)
    ..addFont(Future<ByteData>.value(font));
  await loader.load();
}
