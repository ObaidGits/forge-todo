import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_surfaces.dart';
import 'package:forge/core/ui/forge_theme.dart';

/// Guard for **visible boundaries drawn on a metal panel** (`A3`, `A4`,
/// `NFR-A11Y-003`, `UXR-TKN-009`).
///
/// **Validates: Requirements NFR-A11Y-003, UXR-TKN-009, UXR-A11Y-001** — WCAG
/// 2.2 §1.4.11 requires 3:1 for a non-text UI boundary, and a metal panel is a
/// *gradient*, so a boundary has to clear it against the lit top edge, the base
/// tone, and the shaded bottom edge alike.
///
/// ## Why this file exists
///
/// The same defect shipped twice. First a panel border, then the strength
/// panel's row divider, both reaching for [ColorScheme.outlineVariant] — which
/// measures **1.28:1** against the panel base on the forge canvas and 1.19:1
/// against its lit top edge. Both times the widget tree was correct and the
/// screen showed nothing, and both times the tests passed, because no test ever
/// measured a boundary colour against the surface it actually sits on. This one
/// does, for every boundary the app draws on a panel, on both canvases and under
/// both high-contrast polarities.
void main() {
  /// The WCAG 2.2 §1.4.11 non-text minimum.
  const double minimum = ForgeMetalTokens.boundaryMinContrast;

  double ratio(Color a, Color b) {
    final double la = a.computeLuminance();
    final double lb = b.computeLuminance();
    return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
  }

  /// The three tones a boundary drawn across a metal panel has to survive.
  Map<String, Color> planes(ColorScheme colors, {required bool highContrast}) {
    final Color panel = ForgeMetalTokens.baseOf(colors);
    if (highContrast) {
      // High contrast switches the gradient off: the panel paints flat.
      return <String, Color>{'flat panel': panel};
    }
    return <String, Color>{
      'lit top edge': ForgeMetalTokens.topOf(panel),
      'base tone': panel,
      'shaded bottom edge': ForgeMetalTokens.bottomOf(panel),
    };
  }

  final Map<String, ThemeData> themes = <String, ThemeData>{
    'dark': ForgeTheme.dark(),
    'light': ForgeTheme.light(),
    'dark high contrast': ForgeTheme.dark(highContrast: true),
    'light high contrast': ForgeTheme.light(highContrast: true),
  };

  for (final MapEntry<String, ThemeData> entry in themes.entries) {
    final String name = entry.key;
    final ThemeData theme = entry.value;
    final bool highContrast = name.contains('high contrast');
    final ColorScheme colors = theme.colorScheme;
    final ForgeHeat heat = theme.extension<ForgeHeat>()!;

    group('$name — every boundary on a metal panel clears $minimum:1', () {
      final Map<String, Color> tones = planes(
        colors,
        highContrast: highContrast,
      );

      final Map<String, Color> boundaries = <String, Color>{
        // The strength panel's row divider, and the token every future panel
        // boundary must go through.
        'ForgeMetalTokens.boundaryOn': ForgeMetalTokens.boundaryOn(
          colors,
          highContrast: highContrast,
        ),
        // The heat-strip day cell's outline — same token, two stroke weights.
        'heat-strip cell outline': ForgeMetalTokens.boundaryOn(
          colors,
          highContrast: highContrast,
        ),
        // The heat-bar trough's boundary.
        'ForgeHeat.coldEdge': heat.coldEdge,
      };

      for (final MapEntry<String, Color> boundary in boundaries.entries) {
        for (final MapEntry<String, Color> tone in tones.entries) {
          test('${boundary.key} on the ${tone.key}', () {
            final double measured = ratio(boundary.value, tone.value);
            expect(
              measured,
              greaterThanOrEqualTo(minimum),
              reason:
                  '${boundary.key} measures '
                  '${measured.toStringAsFixed(2)}:1 against the panel\'s '
                  '${tone.key} in $name — below the $minimum:1 non-text '
                  'minimum, i.e. invisible on screen',
            );
          });
        }
      }
    });
  }

  group('outlineVariant is not a boundary on a metal panel', () {
    test('the forge canvas figure that caused two regressions is recorded', () {
      final ColorScheme colors = ForgeTheme.dark().colorScheme;
      final Color panel = ForgeMetalTokens.baseOf(colors);
      final Color lit = ForgeMetalTokens.topOf(panel);

      // The measured numbers, kept in the suite rather than only in a comment.
      expect(ratio(colors.outlineVariant, panel), closeTo(1.28, 0.01));
      expect(ratio(colors.outlineVariant, lit), closeTo(1.19, 0.01));

      // And the conclusion, asserted: it cannot be made to work by widening the
      // stroke, so it must never be used here.
      expect(
        ratio(colors.outlineVariant, panel),
        lessThan(ForgeMetalTokens.boundaryMinContrast),
        reason:
            'outlineVariant is Material\'s decorative divider tone, tuned '
            'against the bare canvas. Use ForgeMetalTokens.boundaryOn for '
            'anything drawn on a metal panel.',
      );
    });

    test('boundaryOn beats it by a wide margin on the same panel', () {
      final ColorScheme colors = ForgeTheme.dark().colorScheme;
      final Color panel = ForgeMetalTokens.baseOf(colors);
      expect(
        ratio(ForgeMetalTokens.boundaryOn(colors), panel),
        greaterThan(ratio(colors.outlineVariant, panel) * 2),
      );
    });
  });

  group('boundaryOn holds its contract for any panel base', () {
    for (final MapEntry<String, ThemeData> entry in themes.entries) {
      test('${entry.key} — nested panel tones also clear the minimum', () {
        final ColorScheme colors = entry.value.colorScheme;
        final bool highContrast = entry.key.contains('high contrast');
        // Every tonal step a `ForgeMetalSurface` may be based on, including the
        // nested-panel step the Anvil card uses.
        final List<Color> bases = <Color>[
          colors.surfaceContainerLowest,
          colors.surfaceContainerLow,
          colors.surfaceContainer,
          colors.surfaceContainerHigh,
          colors.surfaceContainerHighest,
        ];
        for (final Color base in bases) {
          final Color boundary = ForgeMetalTokens.boundaryOn(
            colors,
            base: base,
            highContrast: highContrast,
          );
          // High contrast paints the panel flat, so only the base tone exists;
          // otherwise all three gradient tones have to hold.
          final List<Color> tones = highContrast
              ? <Color>[base]
              : <Color>[
                  ForgeMetalTokens.topOf(base),
                  base,
                  ForgeMetalTokens.bottomOf(base),
                ];
          for (final Color tone in tones) {
            expect(
              ratio(boundary, tone),
              greaterThanOrEqualTo(ForgeMetalTokens.boundaryMinContrast),
              reason:
                  'boundaryOn(base: $base) failed against $tone in ${entry.key}',
            );
          }
        }
      });
    }

    test('the resolved boundary is the quietest tone that still works', () {
      // The token searches outward from the panel, so stepping one increment
      // back toward the panel must *fail* — proof it is not louder than needed.
      final ColorScheme colors = ForgeTheme.dark().colorScheme;
      final Color panel = ForgeMetalTokens.baseOf(colors);
      final Color resolved = ForgeMetalTokens.boundaryOn(colors);
      final Color quieter = Color.lerp(
        resolved,
        panel,
        ForgeMetalTokens.boundaryBlendStep * 2,
      )!;
      final double worst = <Color>[
        ForgeMetalTokens.topOf(panel),
        panel,
        ForgeMetalTokens.bottomOf(panel),
      ].map((Color tone) => ratio(quieter, tone)).reduce(math.min);
      expect(worst, lessThan(ForgeMetalTokens.boundaryMinContrast));
    });
  });

  group('the heat-strip cell outline weights still differentiate', () {
    test('a worked day carries a heavier stroke than a cold day', () {
      // Colour is no longer the level carrier on the outline, so the weight
      // difference is the thing that has to survive (`NFR-A11Y-003`).
      expect(
        ForgeHeatStripTokens.activeOutlineWidth,
        greaterThan(ForgeHeatStripTokens.coldOutlineWidth),
      );
    });
  });
}
