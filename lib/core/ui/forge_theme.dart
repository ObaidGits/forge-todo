import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/forge_typography.dart';

abstract final class ForgeTheme {
  /// The Forge seed: molten ember. The whole app's tonal palette derives from
  /// the colour of worked steel, so "Forge" is legible before a single label is
  /// read. (Was indigo `#4F5DFF`; the forge identity makes ember primary.)
  static const Color seed = Color(0xFFFF5A1F);

  /// The cool counterweight to ember, used for secondary/quiet accents so the
  /// palette is not monochromatic orange.
  static const Color secondarySeed = Color(0xFF4F5DFF);

  // ---- Forge canvas (dark) -------------------------------------------------
  // A forge is dark and lit by its own fire. Material's seeded dark surfaces
  // come out orange-tinted and muddy, so the canvas is overridden to neutral
  // charcoal and the ember hue is reserved for things that are actually hot.
  static const Color _canvas = Color(0xFF0F1115);
  static const Color _canvasLowest = Color(0xFF0A0C0F);
  static const Color _canvasLow = Color(0xFF14171D);
  static const Color _canvasContainer = Color(0xFF191D24);
  static const Color _canvasHigh = Color(0xFF20252E);
  static const Color _canvasHighest = Color(0xFF283039);
  static const Color _onCanvas = Color(0xFFF2F4F7);
  static const Color _onCanvasVariant = Color(0xFFA9B2BF);
  // The outline must stay a legible boundary against the near-black canvas:
  // WCAG requires 3:1 for non-text UI, and a darker steel (`#3A424E`) only
  // reaches 1.86:1 on `#0F1115`. `#5A6472` measures 3.18:1.
  static const Color _canvasOutline = Color(0xFF5A6472);
  static const Color _canvasOutlineVariant = Color(0xFF262C35);

  static ThemeData light({bool highContrast = false}) =>
      _theme(brightness: Brightness.light, highContrast: highContrast);

  static ThemeData dark({bool highContrast = false}) =>
      _theme(brightness: Brightness.dark, highContrast: highContrast);

  static ThemeData _theme({
    required Brightness brightness,
    required bool highContrast,
  }) {
    final bool isDark = brightness == Brightness.dark;
    ColorScheme colors = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      contrastLevel: highContrast ? 1 : 0,
    ).copyWith(secondary: _secondaryFor(brightness, highContrast));

    // The forge canvas applies to the normal dark theme only; high contrast
    // keeps Material's deterministic maximum-contrast surfaces untouched.
    if (isDark && !highContrast) {
      colors = colors.copyWith(
        surface: _canvas,
        surfaceContainerLowest: _canvasLowest,
        surfaceContainerLow: _canvasLow,
        surfaceContainer: _canvasContainer,
        surfaceContainerHigh: _canvasHigh,
        surfaceContainerHighest: _canvasHighest,
        onSurface: _onCanvas,
        onSurfaceVariant: _onCanvasVariant,
        outline: _canvasOutline,
        outlineVariant: _canvasOutlineVariant,
      );
    }
    final ForgeSemanticColors semantic = _semanticColors(
      colors,
      brightness: brightness,
      highContrast: highContrast,
    );
    final ThemeData base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: colors,
      visualDensity: VisualDensity.standard,
      materialTapTargetSize: MaterialTapTargetSize.padded,
    );
    return base.copyWith(
      // Platform system text theme with the exact Forge role overrides
      // (`UXR-TKN-005`); no new text typeface is introduced.
      textTheme: ForgeTypography.apply(base.textTheme),
      // Cards are tonally aligned with the metal surface (`A4`): the flat card
      // color is the *mid tone* [ForgeMetalSurface]'s gradient is built around
      // ([ForgeMetalTokens.baseOf]) and both are cut to the same
      // [ForgeMetalTokens.cardShape], so a plain `Card` and a metal panel sit on
      // one plane. A card opts into the sheen by wrapping its content:
      // `Card(clipBehavior: Clip.antiAlias, child: ForgeMetalSurface(...))`.
      cardTheme: CardThemeData(
        elevation: ForgeElevation.level0,
        color: ForgeMetalTokens.baseOf(colors),
        shape: ForgeMetalTokens.cardShape,
      ),
      // Striking something off is the app's core act, so a checked box fills
      // with the ember accent everywhere — not just in the shared `ActionRow`
      // that already did it by hand (`B8`). It is a small, non-dominant accent,
      // so the one-dominant-Ember-per-viewport budget is untouched
      // (`UXR-MTF-003`), and it resolves through `ForgeCaptureTokens` so high
      // contrast deterministically swaps to `primary/onPrimary` (`UXR-TKN-009`).
      // The check glyph itself is the non-colour carrier (`NFR-A11Y-003`).
      checkboxTheme: _checkboxTheme(colors, semantic, highContrast),
      focusColor: colors.primary.withValues(alpha: 0.18),
      // Transient messages float and are swiped away horizontally
      // (`UXR-FBK-001`). Both choices are deliberate: the framework default is a
      // *fixed* bar dismissed *downwards*, which on a compact viewport sits under
      // the navigation bar and fights the capture FAB, and whose dismiss gesture
      // collides with the bottom-sheet drag direction. Duration and the close
      // affordance are decided per message tier by `showForgeMessage`, never here.
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        dismissDirection: DismissDirection.horizontal,
        insetPadding: EdgeInsets.all(ForgeSpacing.md),
      ),
      inputDecorationTheme: const InputDecorationTheme(
        border: OutlineInputBorder(
          borderRadius: BorderRadius.all(Radius.circular(ForgeRadii.control)),
        ),
      ),
      extensions: <ThemeExtension<dynamic>>[
        semantic,
        _heat(colors, brightness: brightness, highContrast: highContrast),
      ],
    );
  }

  /// The ember completion control (`B8`).
  ///
  /// Only the *checked* fill and its glyph colour are themed; the unchecked
  /// outline stays Material's, so error/disabled behaviour is untouched.
  static CheckboxThemeData _checkboxTheme(
    ColorScheme colors,
    ForgeSemanticColors semantic,
    bool highContrast,
  ) {
    final ForgeCaptureColors ember = ForgeCaptureTokens.colors(
      colors,
      semantic,
      highContrast: highContrast,
    );
    return CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith<Color?>((
        Set<WidgetState> states,
      ) {
        if (states.contains(WidgetState.disabled) ||
            !states.contains(WidgetState.selected)) {
          return null; // Material's defaults own these.
        }
        return ember.background;
      }),
      checkColor: WidgetStatePropertyAll<Color>(ember.foreground),
    );
  }

  /// The cool secondary role, kept indigo so the palette has a counterweight to
  /// ember instead of reading as one flat orange.
  static Color _secondaryFor(Brightness brightness, bool highContrast) {
    if (highContrast) {
      // Let Material's high-contrast generation own the role.
      return ColorScheme.fromSeed(
        seedColor: secondarySeed,
        brightness: brightness,
        contrastLevel: 1,
      ).secondary;
    }
    return ColorScheme.fromSeed(
      seedColor: secondarySeed,
      brightness: brightness,
    ).secondary;
  }

  /// Selects the heat ramp for the active canvas (`ForgeHeat`).
  static ForgeHeat _heat(
    ColorScheme colors, {
    required Brightness brightness,
    required bool highContrast,
  }) {
    if (highContrast) {
      return ForgeHeat.highContrastOf(colors);
    }
    return brightness == Brightness.dark
        ? ForgeHeat.darkRamp
        : ForgeHeat.lightRamp;
  }

  /// Builds the custom semantic color roles (`UXR-TKN-003`, `UXR-TKN-004`,
  /// `UXR-TKN-009`).
  ///
  /// Under high contrast the custom Success/Warning/Info/Ember hues are not
  /// rendered: foreground/icon roles resolve to [ColorScheme.onSurface] and
  /// container roles resolve to [ColorScheme.surface] (`UXR-TKN-009`).
  /// Components add the mandatory 2 dp [ColorScheme.outline] border via
  /// [ForgeBorders.focus]. The focus ring is `primary` normally and
  /// `onSurface` in high contrast; the scrim is [ColorScheme.scrim] at 32%.
  static ForgeSemanticColors _semanticColors(
    ColorScheme colors, {
    required Brightness brightness,
    required bool highContrast,
  }) {
    final Color focusRing = highContrast ? colors.onSurface : colors.primary;
    final Color scrim = colors.scrim.withValues(alpha: ForgeScrim.opacity);

    if (highContrast) {
      // Deterministic high-contrast rendering: custom hues collapse to
      // onSurface (foreground/icon) and surface (container).
      final Color foreground = colors.onSurface;
      final Color container = colors.surface;
      return ForgeSemanticColors(
        success: foreground,
        onSuccess: container,
        successContainer: container,
        onSuccessContainer: foreground,
        warning: foreground,
        onWarning: container,
        warningContainer: container,
        onWarningContainer: foreground,
        info: foreground,
        onInfo: container,
        infoContainer: container,
        onInfoContainer: foreground,
        ember: foreground,
        onEmber: container,
        focusRing: focusRing,
        scrim: scrim,
      );
    }

    final bool dark = brightness == Brightness.dark;
    return ForgeSemanticColors(
      success: dark ? const Color(0xFF75DB8A) : const Color(0xFF176B35),
      onSuccess: dark ? const Color(0xFF003914) : Colors.white,
      successContainer: dark
          ? const Color(0xFF075226)
          : const Color(0xFFB9F3C5),
      onSuccessContainer: dark ? Colors.white : const Color(0xFF002109),
      warning: dark ? const Color(0xFFFFC66A) : const Color(0xFF7A4E00),
      onWarning: dark ? const Color(0xFF402900) : Colors.white,
      warningContainer: dark
          ? const Color(0xFF5C3B00)
          : const Color(0xFFFFDFA5),
      onWarningContainer: dark ? Colors.white : const Color(0xFF271900),
      info: dark ? const Color(0xFF9CCAFF) : const Color(0xFF075A9C),
      onInfo: dark ? const Color(0xFF003258) : Colors.white,
      infoContainer: dark ? const Color(0xFF00497D) : const Color(0xFFD1E4FF),
      onInfoContainer: dark ? Colors.white : const Color(0xFF001D35),
      // Ember accent role. Aligned with the forge glow so capture, active
      // focus, and milestones read as the same fire as the heat ramp.
      //
      // The light value is deliberately darker than the dark-canvas ember: on a
      // light surface the accent carries white text, and a brighter orange
      // (`#E2571F`) only reaches 3.74:1 against white — below the 4.5:1 AA
      // floor. `#C2451A` measures 5.02:1 and matches the light heat ramp's
      // `hot` stop, so the accent and the ramp stay one colour language.
      ember: dark ? const Color(0xFFFF7A33) : const Color(0xFFC2451A),
      onEmber: dark ? const Color(0xFF1A0E06) : Colors.white,
      focusRing: focusRing,
      scrim: scrim,
    );
  }
}
