import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';

void main() {
  test('themes use Material 3, padded targets, and semantic color roles', () {
    final ThemeData light = ForgeTheme.light();
    final ThemeData dark = ForgeTheme.dark();

    expect(light.useMaterial3, isTrue);
    expect(light.materialTapTargetSize, MaterialTapTargetSize.padded);
    expect(light.extension<ForgeSemanticColors>(), isNotNull);
    expect(dark.extension<ForgeSemanticColors>(), isNotNull);
  });

  test(
    'color scheme is generated from the pinned seed and contrast config',
    () {
      // UXR-TKN-002: Material schemes generated with seed #4F5DFF, Material 3,
      // both brightnesses, and contrastLevel 0.0 normal / 1.0 high contrast.
      final ColorScheme reference = ColorScheme.fromSeed(
        seedColor: ForgeTheme.seed,
        brightness: Brightness.light,
      );
      // The Forge seed is molten ember: the whole tonal palette derives from
      // the colour of worked steel (was indigo `#4F5DFF`).
      expect(ForgeTheme.seed, const Color(0xFFFF5A1F));
      expect(ForgeTheme.light().colorScheme.primary, reference.primary);
      expect(ForgeTheme.light().brightness, Brightness.light);
      expect(ForgeTheme.dark().brightness, Brightness.dark);

      final ColorScheme highContrastReference = ColorScheme.fromSeed(
        seedColor: ForgeTheme.seed,
        brightness: Brightness.light,
        contrastLevel: 1,
      );
      expect(
        ForgeTheme.light(highContrast: true).colorScheme.primary,
        highContrastReference.primary,
      );
    },
  );

  test('semantic status and accent roles use the exact design values', () {
    // UXR-TKN-003: exact Success/Warning/Info/Ember values.
    final ForgeSemanticColors light = ForgeTheme.light()
        .extension<ForgeSemanticColors>()!;
    expect(light.success, const Color(0xFF176B35));
    expect(light.onSuccess, const Color(0xFFFFFFFF));
    expect(light.successContainer, const Color(0xFFB9F3C5));
    expect(light.onSuccessContainer, const Color(0xFF002109));
    expect(light.warning, const Color(0xFF7A4E00));
    expect(light.onWarning, const Color(0xFFFFFFFF));
    expect(light.warningContainer, const Color(0xFFFFDFA5));
    expect(light.onWarningContainer, const Color(0xFF271900));
    expect(light.info, const Color(0xFF075A9C));
    expect(light.onInfo, const Color(0xFFFFFFFF));
    expect(light.infoContainer, const Color(0xFFD1E4FF));
    expect(light.onInfoContainer, const Color(0xFF001D35));
    // Darker than the dark-canvas ember so white `onEmber` clears 4.5:1
    // (`#E2571F` only reached 3.74:1); matches the light heat ramp's `hot`.
    expect(light.ember, const Color(0xFFC2451A));
    expect(light.onEmber, const Color(0xFFFFFFFF));

    final ForgeSemanticColors dark = ForgeTheme.dark()
        .extension<ForgeSemanticColors>()!;
    expect(dark.success, const Color(0xFF75DB8A));
    expect(dark.onSuccess, const Color(0xFF003914));
    expect(dark.successContainer, const Color(0xFF075226));
    expect(dark.onSuccessContainer, const Color(0xFFFFFFFF));
    expect(dark.warning, const Color(0xFFFFC66A));
    expect(dark.onWarning, const Color(0xFF402900));
    expect(dark.warningContainer, const Color(0xFF5C3B00));
    expect(dark.onWarningContainer, const Color(0xFFFFFFFF));
    expect(dark.info, const Color(0xFF9CCAFF));
    expect(dark.onInfo, const Color(0xFF003258));
    expect(dark.infoContainer, const Color(0xFF00497D));
    expect(dark.onInfoContainer, const Color(0xFFFFFFFF));
    // Aligned with the dark heat ramp's `hot` stop so the accent and the ramp
    // speak one colour language. `#1A0E06` on `#FF7A33` measures 7.29:1.
    expect(dark.ember, const Color(0xFFFF7A33));
    expect(dark.onEmber, const Color(0xFF1A0E06));
  });

  test('state overlays, focus ring, and scrim follow the token spec', () {
    // UXR-TKN-004.
    expect(ForgeStateOverlays.hover, 0.08);
    expect(ForgeStateOverlays.focus, 0.12);
    expect(ForgeStateOverlays.pressed, 0.12);
    expect(ForgeStateOverlays.dragged, 0.16);
    expect(ForgeStateOverlays.disabledForeground, 0.38);
    expect(ForgeStateOverlays.disabledContainer, 0.12);
    expect(ForgeScrim.opacity, 0.32);
    expect(ForgeBorders.focus, 2);
    expect(ForgeBorders.normal, 1);

    final ThemeData light = ForgeTheme.light();
    final ForgeSemanticColors colors = light.extension<ForgeSemanticColors>()!;
    // Focus ring is primary in normal themes.
    expect(colors.focusRing, light.colorScheme.primary);
    // Scrim is ColorScheme.scrim at 32%.
    expect(
      colors.scrim,
      light.colorScheme.scrim.withValues(alpha: ForgeScrim.opacity),
    );

    final ThemeData highContrast = ForgeTheme.light(highContrast: true);
    final ForgeSemanticColors hcColors = highContrast
        .extension<ForgeSemanticColors>()!;
    // Focus ring is onSurface in high contrast.
    expect(hcColors.focusRing, highContrast.colorScheme.onSurface);
  });

  test('high contrast collapses custom hues to onSurface/surface', () {
    // UXR-TKN-009: foreground/icon → onSurface, container → surface; no custom
    // hue rendered.
    for (final ThemeData theme in <ThemeData>[
      ForgeTheme.light(highContrast: true),
      ForgeTheme.dark(highContrast: true),
    ]) {
      final ColorScheme scheme = theme.colorScheme;
      final ForgeSemanticColors colors = theme
          .extension<ForgeSemanticColors>()!;
      for (final Color foreground in <Color>[
        colors.success,
        colors.onSuccessContainer,
        colors.warning,
        colors.onWarningContainer,
        colors.info,
        colors.onInfoContainer,
        colors.ember,
      ]) {
        expect(foreground, scheme.onSurface);
      }
      for (final Color container in <Color>[
        colors.successContainer,
        colors.onSuccess,
        colors.warningContainer,
        colors.onWarning,
        colors.infoContainer,
        colors.onInfo,
        colors.onEmber,
      ]) {
        expect(container, scheme.surface);
      }
    }
  });

  test('semantic colors copy and interpolate every role', () {
    const ForgeSemanticColors original = ForgeSemanticColors(
      success: Color(0xff010101),
      onSuccess: Color(0xff020202),
      successContainer: Color(0xff030303),
      onSuccessContainer: Color(0xff040404),
      warning: Color(0xff050505),
      onWarning: Color(0xff060606),
      warningContainer: Color(0xff070707),
      onWarningContainer: Color(0xff080808),
      info: Color(0xff090909),
      onInfo: Color(0xff0a0a0a),
      infoContainer: Color(0xff0b0b0b),
      onInfoContainer: Color(0xff0c0c0c),
      ember: Color(0xff0d0d0d),
      onEmber: Color(0xff0e0e0e),
      focusRing: Color(0xff0f0f0f),
      scrim: Color(0xff101010),
    );
    const ForgeSemanticColors target = ForgeSemanticColors(
      success: Color(0xff111111),
      onSuccess: Color(0xff121212),
      successContainer: Color(0xff131313),
      onSuccessContainer: Color(0xff141414),
      warning: Color(0xff151515),
      onWarning: Color(0xff161616),
      warningContainer: Color(0xff171717),
      onWarningContainer: Color(0xff181818),
      info: Color(0xff191919),
      onInfo: Color(0xff1a1a1a),
      infoContainer: Color(0xff1b1b1b),
      onInfoContainer: Color(0xff1c1c1c),
      ember: Color(0xff1d1d1d),
      onEmber: Color(0xff1e1e1e),
      focusRing: Color(0xff1f1f1f),
      scrim: Color(0xff202020),
    );

    final ForgeSemanticColors copied = original.copyWith(
      success: target.success,
      onSuccess: target.onSuccess,
      successContainer: target.successContainer,
      onSuccessContainer: target.onSuccessContainer,
      warning: target.warning,
      onWarning: target.onWarning,
      warningContainer: target.warningContainer,
      onWarningContainer: target.onWarningContainer,
      info: target.info,
      onInfo: target.onInfo,
      infoContainer: target.infoContainer,
      onInfoContainer: target.onInfoContainer,
      ember: target.ember,
      onEmber: target.onEmber,
      focusRing: target.focusRing,
      scrim: target.scrim,
    );
    expect(_semanticRoles(copied), _semanticRoles(target));
    expect(original.lerp(null, 0.5), same(original));

    final ForgeSemanticColors midpoint = original.lerp(target, 0.5);
    expect(
      _semanticRoles(midpoint),
      List<Color>.generate(
        _semanticRoles(original).length,
        (int index) => Color.lerp(
          _semanticRoles(original)[index],
          _semanticRoles(target)[index],
          0.5,
        )!,
      ),
    );
  });

  test('high contrast themes increase generated scheme contrast', () {
    final ThemeData ordinary = ForgeTheme.light();
    final ThemeData highContrast = ForgeTheme.light(highContrast: true);

    expect(
      _contrastRatio(
        highContrast.colorScheme.onSurface,
        highContrast.colorScheme.surface,
      ),
      greaterThanOrEqualTo(
        _contrastRatio(
          ordinary.colorScheme.onSurface,
          ordinary.colorScheme.surface,
        ),
      ),
    );
  });
}

List<Color> _semanticRoles(ForgeSemanticColors colors) => <Color>[
  colors.success,
  colors.onSuccess,
  colors.successContainer,
  colors.onSuccessContainer,
  colors.warning,
  colors.onWarning,
  colors.warningContainer,
  colors.onWarningContainer,
  colors.info,
  colors.onInfo,
  colors.infoContainer,
  colors.onInfoContainer,
  colors.ember,
  colors.onEmber,
  colors.focusRing,
  colors.scrim,
];

double _contrastRatio(Color foreground, Color background) {
  final double lighter =
      foreground.computeLuminance() > background.computeLuminance()
      ? foreground.computeLuminance()
      : background.computeLuminance();
  final double darker =
      foreground.computeLuminance() > background.computeLuminance()
      ? background.computeLuminance()
      : foreground.computeLuminance();
  return (lighter + 0.05) / (darker + 0.05);
}
