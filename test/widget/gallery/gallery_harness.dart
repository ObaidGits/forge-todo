import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';

/// A single review-matrix variant for the component gallery (`UXR-QA-001`,
/// `UXR-A11Y-001`, `UXR-A11Y-006`).
///
/// Each variant pins one point of the review matrix — theme brightness, high
/// contrast, text scale (100/130/200%), text direction (LTR/RTL), reduced
/// motion, and 40% localization expansion — so a golden can be captured
/// deterministically for it.
@immutable
class GalleryVariant {
  const GalleryVariant({
    required this.name,
    required this.brightness,
    this.highContrast = false,
    this.textScale = 1.0,
    this.textDirection = TextDirection.ltr,
    this.reducedMotion = false,
    this.expandText = false,
  });

  final String name;
  final Brightness brightness;
  final bool highContrast;
  final double textScale;
  final TextDirection textDirection;
  final bool reducedMotion;
  final bool expandText;

  /// The golden file suffix for this variant.
  String get suffix => name;

  /// The built Forge theme for this variant, with the deterministic Ahem test
  /// font forced onto the role table so goldens are pixel-stable while the
  /// real [ForgeTheme] colors, semantic extension, and metrics are preserved.
  ThemeData theme() {
    final ThemeData base = brightness == Brightness.dark
        ? ForgeTheme.dark(highContrast: highContrast)
        : ForgeTheme.light(highContrast: highContrast);
    return base.copyWith(
      platform: TargetPlatform.linux,
      textTheme: base.textTheme.apply(fontFamily: 'Ahem'),
      primaryTextTheme: base.primaryTextTheme.apply(fontFamily: 'Ahem'),
    );
  }
}

/// The review-matrix variants. Every axis value (dark, both high-contrast
/// polarities, 130% and 200% text, RTL, reduced motion, and 40% expansion) is
/// covered by at least one variant, over a light/standard/1.0/LTR baseline.
const List<GalleryVariant> galleryVariants = <GalleryVariant>[
  GalleryVariant(name: 'light', brightness: Brightness.light),
  GalleryVariant(name: 'dark', brightness: Brightness.dark),
  GalleryVariant(
    name: 'light-high-contrast',
    brightness: Brightness.light,
    highContrast: true,
  ),
  GalleryVariant(
    name: 'dark-high-contrast',
    brightness: Brightness.dark,
    highContrast: true,
  ),
  GalleryVariant(
    name: 'text-130',
    brightness: Brightness.light,
    textScale: 1.3,
  ),
  GalleryVariant(
    name: 'text-200',
    brightness: Brightness.light,
    textScale: 2.0,
  ),
  GalleryVariant(
    name: 'rtl',
    brightness: Brightness.light,
    textDirection: TextDirection.rtl,
  ),
  GalleryVariant(
    name: 'reduced-motion',
    brightness: Brightness.light,
    reducedMotion: true,
  ),
  GalleryVariant(
    name: 'expansion-40',
    brightness: Brightness.light,
    expandText: true,
  ),
];

/// Pumps [child] inside a MaterialApp configured for [variant]: the built Forge
/// theme, a pinned 1000×2400 viewport at devicePixelRatio 1, the variant's text
/// scale / high-contrast / reduced-motion MediaQuery, and its text direction.
Future<void> pumpGalleryVariant(
  WidgetTester tester,
  Widget child, {
  required GalleryVariant variant,
}) async {
  const Size size = Size(1000, 2400);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final MediaQueryData mediaQueryData = MediaQueryData(
    size: size,
    devicePixelRatio: 1,
    textScaler: TextScaler.linear(variant.textScale),
    highContrast: variant.highContrast,
    disableAnimations: variant.reducedMotion,
    platformBrightness: variant.brightness,
  );

  await tester.pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: variant.theme(),
      builder: (BuildContext context, Widget? appChild) => MediaQuery(
        data: mediaQueryData,
        child: Directionality(
          textDirection: variant.textDirection,
          child: appChild ?? const SizedBox.shrink(),
        ),
      ),
      home: child,
    ),
  );
  await tester.pump();
}
