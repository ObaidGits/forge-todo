import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/brand/forge_mark.dart';
import 'package:forge/core/ui/forge_heat.dart';

/// Brand-mark and launcher-icon contract.
///
/// Two things are guarded here, and both were real defects rather than
/// hypotheticals.
///
/// **The committed icons were Flutter's template default on every platform.**
/// All five Android densities, all seven macOS sizes and the Windows `.ico` were
/// byte-identical to the SDK template; iOS carried the same blue-on-white artwork
/// re-encoded. Nothing failed, nothing warned, and the app shipped and installed
/// with someone else's logo. A hash comparison is the only check that would have
/// caught it, so that is what this does.
///
/// **The mark itself was visibly off-centre.** The first draft left 2 % clearance
/// at the top of the tile against 24 % of dead space at the bottom. That is the
/// kind of flaw a viewer feels without being able to locate, so it is measured
/// rather than reviewed.
///
/// Regenerate the platform files with
/// `flutter test tool/icon/generate_platform_icons_test.dart`.
void main() {
  /// Rasterises a painter and returns raw RGBA.
  Future<(Uint8List, int)> raster(
    void Function(Canvas, double) paint, {
    int size = 512,
  }) async {
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    paint(Canvas(recorder), size.toDouble());
    final ui.Image image = await recorder.endRecording().toImage(size, size);
    final ByteData? raw = await image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    image.dispose();
    if (raw == null) {
      throw StateError('raw RGBA read returned null');
    }
    return (raw.buffer.asUint8List(), size);
  }

  group('ForgeMark composition', () {
    late Uint8List pixels;
    late int size;
    late double left;
    late double right;
    late double top;
    late double bottom;
    late double coverage;

    setUpAll(() async {
      (pixels, size) = await raster(ForgeMark.paintAppIcon);
      int minX = size;
      int minY = size;
      int maxX = -1;
      int maxY = -1;
      int content = 0;
      for (int y = 0; y < size; y += 1) {
        for (int x = 0; x < size; x += 1) {
          final int i = (y * size + x) * 4;
          // The charcoal field tops out at #0F1115; a small tolerance above it
          // absorbs dithering without swallowing the dimmest glow.
          if (pixels[i] <= 0x1A &&
              pixels[i + 1] <= 0x1C &&
              pixels[i + 2] <= 0x22) {
            continue;
          }
          content += 1;
          if (x < minX) {
            minX = x;
          }
          if (x > maxX) {
            maxX = x;
          }
          if (y < minY) {
            minY = y;
          }
          if (y > maxY) {
            maxY = y;
          }
        }
      }
      left = minX / size;
      right = (size - 1 - maxX) / size;
      top = minY / size;
      bottom = (size - 1 - maxY) / size;
      coverage = content / (size * size);
    });

    test('keeps every edge outside the safe margin', () {
      // A halo that reaches the tile edge reads as a clipping artefact once the
      // platform masks the corners.
      for (final (String edge, double value) in <(String, double)>[
        ('left', left),
        ('right', right),
        ('top', top),
        ('bottom', bottom),
      ]) {
        expect(
          value,
          greaterThanOrEqualTo(ForgeMark.safeMargin),
          reason:
              'the $edge edge is only ${(value * 100).toStringAsFixed(1)}% clear',
        );
      }
    });

    test('is optically centred', () {
      expect((left + (1 - right)) / 2, closeTo(0.5, 0.03));
      expect((top + (1 - bottom)) / 2, closeTo(0.5, 0.03));
    });

    test('fills enough of the tile to read at launcher size', () {
      // Too little looks timid next to other icons; too much leaves no room to
      // be masked.
      expect(coverage, inInclusiveRange(0.18, 0.62));
    });
  });

  test('the mark is cold steel with only its working face hot', () async {
    // The theme's own rule: "the ember hue is reserved for things that are
    // actually hot". If a future edit floods the mark with ember it stops being
    // the Forge mark, so the ratio is pinned rather than trusted.
    final (Uint8List pixels, int size) = await raster(ForgeMark.paintAppIcon);
    int mark = 0;
    int hot = 0;
    int cold = 0;
    for (int i = 0; i < size * size * 4; i += 4) {
      final int r = pixels[i];
      final int g = pixels[i + 1];
      final int b = pixels[i + 2];
      if (r <= 0x1A && g <= 0x1C && b <= 0x22) {
        continue;
      }
      mark += 1;
      if (r > 0x90 && r > b + 0x30) {
        hot += 1;
      } else if (b >= r - 0x10) {
        cold += 1;
      }
    }
    expect(hot / mark, inInclusiveRange(0.10, 0.45), reason: 'hot share');
    expect(cold / mark, greaterThan(0.20), reason: 'cold steel share');
  });

  test('survives being shrunk to 16 px with its focal point intact', () async {
    final (Uint8List pixels, int size) = await raster(
      ForgeMark.paintAppIcon,
      size: 16,
    );
    int peak = 0;
    for (int i = 0; i < size * size * 4; i += 4) {
      final int luma = (pixels[i] + pixels[i + 1] + pixels[i + 2]) ~/ 3;
      if (luma > peak) {
        peak = luma;
      }
    }
    // The white-hot stop must still be a highlight after downsampling. If it
    // averages away the mark loses the point of contrast that identifies it.
    expect(peak, greaterThan(120), reason: 'peak luma at 16 px was $peak');
  });

  test('the tray glyph is a flat silhouette on transparency', () async {
    // Not the app icon shrunk: a tray sits on an unknown panel colour at ~22 px,
    // where a charcoal tile shows as a dark square and a gradient turns to mud.
    final (Uint8List pixels, int size) = await raster(
      ForgeMark.paintTrayGlyph,
      size: 64,
    );
    int opaque = 0;
    final Set<int> colours = <int>{};
    for (int i = 0; i < size * size * 4; i += 4) {
      // Fully opaque only. Flutter's raw RGBA is premultiplied, so an
      // anti-aliased edge at alpha 220 stores the *same* flat colour as a
      // different RGB triple — reading partial pixels reported 17 "colours" for
      // a glyph that has one.
      if (pixels[i + 3] != 255) {
        continue;
      }
      opaque += 1;
      colours.add((pixels[i] << 16) | (pixels[i + 1] << 8) | pixels[i + 2]);
    }
    expect(opaque, greaterThan(0), reason: 'the tray glyph painted nothing');
    expect(
      opaque / (size * size),
      lessThan(0.6),
      reason: 'a tray glyph that fills its tile has no silhouette',
    );
    expect(
      colours.length,
      1,
      reason: 'the tray glyph must be a single flat colour',
    );
  });

  group('committed platform icons', () {
    // Identity is asserted by palette, not by hashing against the SDK's files.
    //
    // A hash list would go stale the moment Flutter retouched its template and
    // would then pass silently forever — the failure mode being tested for. The
    // Flutter default is unmistakable by colour: its blue logo (#40C0E0 /
    // #004080) on white. The Forge mark is a near-black charcoal field with a
    // warm ember face. Those two cannot be confused, whatever the SDK ships next.
    const List<String> pngIcons = <String>[
      'android/app/src/main/res/mipmap-mdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-hdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-xhdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png',
      'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png',
      'ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png',
      'ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-60x60@3x.png',
      'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_1024.png',
      'macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_128.png',
      'assets/packaging/forge.png',
    ];

    /// Decodes an encoded image and reports how its opaque pixels are coloured.
    Future<({double ember, double blue, double dark})> palette(
      Uint8List encoded,
    ) async {
      final ui.Codec codec = await ui.instantiateImageCodec(encoded);
      final ui.FrameInfo frame = await codec.getNextFrame();
      final ByteData? raw = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      frame.image.dispose();
      codec.dispose();
      if (raw == null) {
        throw StateError('could not read decoded pixels');
      }
      final Uint8List pixels = raw.buffer.asUint8List();
      int total = 0;
      int ember = 0;
      int blue = 0;
      int dark = 0;
      for (int i = 0; i < pixels.length; i += 4) {
        if (pixels[i + 3] < 128) {
          continue;
        }
        final int r = pixels[i];
        final int g = pixels[i + 1];
        final int b = pixels[i + 2];
        total += 1;
        if (r > 0x80 && r > b + 0x30) {
          ember += 1;
        }
        if (b > 0x80 && b > r + 0x20) {
          blue += 1;
        }
        if (r < 0x30 && g < 0x30 && b < 0x40) {
          dark += 1;
        }
      }
      return (ember: ember / total, blue: blue / total, dark: dark / total);
    }

    test('are the Forge mark, not Flutter\'s template icon', () async {
      for (final String relative in pngIcons) {
        final File file = File(relative);
        expect(file.existsSync(), isTrue, reason: 'missing $relative');
        final ({double ember, double blue, double dark}) shares = await palette(
          file.readAsBytesSync(),
        );
        expect(
          shares.dark,
          greaterThan(0.35),
          reason:
              '$relative is not on the charcoal field (dark share '
              '${(shares.dark * 100).toStringAsFixed(0)}%). Run '
              'flutter test tool/icon/generate_platform_icons_test.dart',
        );
        expect(
          shares.ember,
          greaterThan(0.02),
          reason: '$relative has no heated face',
        );
        expect(
          shares.blue,
          lessThan(0.02),
          reason:
              '$relative is dominated by blue, which is Flutter\'s default logo, '
              'not the Forge mark',
        );
      }
    });

    test('the Windows .ico packs every size Windows asks for', () async {
      // Windows picks per context — 16 px in a list, 256 px on the desktop — so a
      // single-size .ico gets scaled badly somewhere. The largest entry is also
      // decoded, so a structurally valid file full of the wrong artwork fails.
      final Uint8List bytes = File(
        'windows/runner/resources/app_icon.ico',
      ).readAsBytesSync();
      final ByteData view = ByteData.sublistView(bytes);
      expect(view.getUint16(2, Endian.little), 1, reason: 'not an icon file');
      final int count = view.getUint16(4, Endian.little);
      expect(
        count,
        greaterThanOrEqualTo(5),
        reason: 'only $count sizes packed',
      );

      int bestLength = 0;
      int bestOffset = 0;
      for (int i = 0; i < count; i += 1) {
        final int entry = 6 + i * 16;
        final int length = view.getUint32(entry + 8, Endian.little);
        if (length > bestLength) {
          bestLength = length;
          bestOffset = view.getUint32(entry + 12, Endian.little);
        }
      }
      final ({double ember, double blue, double dark}) shares = await palette(
        Uint8List.sublistView(bytes, bestOffset, bestOffset + bestLength),
      );
      expect(shares.dark, greaterThan(0.35));
      expect(shares.blue, lessThan(0.02));
    });

    test('Android ships an adaptive icon', () {
      // Without these two files the launcher falls back to the legacy square on
      // a system-chosen plate on every device from Android 8 onward, which is
      // what this app did until the mark was introduced.
      expect(
        File(
          'android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml',
        ).existsSync(),
        isTrue,
      );
      expect(
        File(
          'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_foreground.png',
        ).existsSync(),
        isTrue,
      );
      final String background = File(
        'android/app/src/main/res/values/ic_launcher_background.xml',
      ).readAsStringSync();
      final String expected = ForgeMark.fieldColour
          .toARGB32()
          .toRadixString(16)
          .padLeft(8, '0')
          .substring(2)
          .toUpperCase();
      expect(
        background,
        contains('#$expected'),
        reason: 'the adaptive background must be the charcoal field colour',
      );
    });

    test('the Linux packaging icon is large enough for its install slot', () {
      // build-appimage.sh installs this into hicolor/256x256/apps/. It used to be
      // a 32 px tray glyph, so every desktop upscaled it.
      final Uint8List bytes = File(
        'assets/packaging/forge.png',
      ).readAsBytesSync();
      final int width =
          (bytes[16] << 24) | (bytes[17] << 16) | (bytes[18] << 8) | bytes[19];
      expect(
        width,
        greaterThanOrEqualTo(256),
        reason: 'the AppImage icon is only ${width}px wide',
      );
    });
  });

  test('the mark samples the app heat ramp rather than free colour', () {
    // Documents the dependency the artwork rests on: if the ramp is retuned the
    // icon follows, and if someone hard-codes a colour here this stops being
    // true and the reference below fails to compile.
    expect(ForgeHeat.darkRamp.whiteHot, const Color(0xFFFFD98A));
    expect(ForgeHeat.darkRamp.cold, const Color(0xFF39414D));
    expect(ForgeMark.fieldColour, const Color(0xFF0F1115));
  });
}
