import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/motifs/forge_motif_tokens.dart';

void main() {
  final ColorScheme normal = ForgeTheme.light().colorScheme;
  final ColorScheme hc = ForgeTheme.light(highContrast: true).colorScheme;

  // UXR-MTF-001 / UXR-MTF-002 / UXR-MTF-004: motif geometry is a typed alias
  // over the existing spacing/border/radius primitives (no raw literals).
  group('geometry aliases', () {
    test('Threadline geometry matches the registry', () {
      expect(ForgeMotifTokens.threadlineLineWidth, ForgeBorders.focus);
      expect(ForgeMotifTokens.threadlineLineWidth, 2);
      expect(ForgeMotifTokens.threadlineNodeSize, ForgeSpacing.xs);
      expect(ForgeMotifTokens.threadlineNodeSize, 8);
      expect(ForgeMotifTokens.threadlineNodeContentGap, ForgeSpacing.md);
      expect(ForgeMotifTokens.threadlineNodeContentGap, 16);
    });

    test('Horizon geometry matches the registry', () {
      expect(ForgeMotifTokens.horizonLineWidth, ForgeBorders.normal);
      expect(ForgeMotifTokens.horizonLineWidth, 1);
      expect(ForgeMotifTokens.horizonMarkerWidth, ForgeBorders.focus);
      expect(ForgeMotifTokens.horizonMarkerWidth, 2);
    });

    test('Layered Clarity geometry matches the registry', () {
      expect(ForgeMotifTokens.layeredRadius, ForgeRadii.card);
      expect(ForgeMotifTokens.layeredRadius, 12);
      expect(ForgeMotifTokens.layeredSpacing, ForgeSpacing.md);
      expect(ForgeMotifTokens.layeredBorderWidth, ForgeBorders.normal);
      expect(ForgeMotifTokens.layeredMaxNesting, 2);
    });

    test('Ember and high-contrast budgets match the registry', () {
      expect(ForgeMotifTokens.emberMaxDominantPerViewport, 1);
      expect(ForgeMotifTokens.highContrastStrokeWidth, ForgeBorders.focus);
      expect(ForgeMotifTokens.highContrastStrokeWidth, 2);
    });
  });

  // UXR-MTF-001: outlineVariant normally, primary for the current item.
  group('Threadline stroke resolution', () {
    test('line uses outlineVariant at 2 dp normally', () {
      final ForgeMotifStroke stroke = ForgeMotifTokens.threadlineLineStroke(
        normal,
        highContrast: false,
      );
      expect(stroke.color, normal.outlineVariant);
      expect(stroke.width, 2);
    });

    test('node uses outlineVariant normally and primary for current', () {
      expect(
        ForgeMotifTokens.threadlineNodeColor(
          normal,
          isCurrent: false,
          highContrast: false,
        ),
        normal.outlineVariant,
      );
      expect(
        ForgeMotifTokens.threadlineNodeColor(
          normal,
          isCurrent: true,
          highContrast: false,
        ),
        normal.primary,
      );
    });
  });

  // UXR-MTF-002: 1 dp line, 2 dp marker; label handled by the widget.
  group('Horizon stroke resolution', () {
    test('line is 1 dp outlineVariant, marker is 2 dp primary normally', () {
      final ForgeMotifStroke line = ForgeMotifTokens.horizonLineStroke(
        normal,
        highContrast: false,
      );
      final ForgeMotifStroke marker = ForgeMotifTokens.horizonMarkerStroke(
        normal,
        highContrast: false,
      );
      expect(line.color, normal.outlineVariant);
      expect(line.width, 1);
      expect(marker.color, normal.primary);
      expect(marker.width, 2);
    });
  });

  // UXR-MTF-005: Threadline/Horizon use onSurface at 2 dp stroke in high
  // contrast.
  group('high-contrast stroke behavior', () {
    test('Threadline line + node collapse to onSurface at 2 dp', () {
      final ForgeMotifStroke line = ForgeMotifTokens.threadlineLineStroke(
        hc,
        highContrast: true,
      );
      expect(line.color, hc.onSurface);
      expect(line.width, 2);
      for (final bool current in <bool>[false, true]) {
        expect(
          ForgeMotifTokens.threadlineNodeColor(
            hc,
            isCurrent: current,
            highContrast: true,
          ),
          hc.onSurface,
        );
      }
    });

    test('Horizon line + marker collapse to onSurface at 2 dp', () {
      final ForgeMotifStroke line = ForgeMotifTokens.horizonLineStroke(
        hc,
        highContrast: true,
      );
      final ForgeMotifStroke marker = ForgeMotifTokens.horizonMarkerStroke(
        hc,
        highContrast: true,
      );
      expect(line.color, hc.onSurface);
      expect(line.width, 2);
      expect(marker.color, hc.onSurface);
      expect(marker.width, 2);
    });
  });

  // UXR-MTF-003 / UXR-TKN-009: Ember reads from the semantic extension so it
  // inherits the high-contrast collapse to onSurface.
  group('Ember accent resolution', () {
    test('normal Ember uses the semantic ember pair', () {
      final ForgeSemanticColors semantic = ForgeTheme.light()
          .extension<ForgeSemanticColors>()!;
      expect(ForgeMotifTokens.emberColor(semantic), semantic.ember);
      expect(ForgeMotifTokens.emberForeground(semantic), semantic.onEmber);
    });

    test('high-contrast Ember collapses to onSurface via the extension', () {
      final ThemeData theme = ForgeTheme.light(highContrast: true);
      final ForgeSemanticColors semantic = theme
          .extension<ForgeSemanticColors>()!;
      expect(
        ForgeMotifTokens.emberColor(semantic),
        theme.colorScheme.onSurface,
      );
    });
  });

  // UXR-MTF-004: at most two nested tonal levels; level 1 low, level 2 high.
  group('Layered Clarity surface steps', () {
    test('level 1 uses surfaceContainerLow, level 2 surfaceContainerHigh', () {
      expect(
        ForgeMotifTokens.layeredSurface(normal, level: 1),
        normal.surfaceContainerLow,
      );
      expect(
        ForgeMotifTokens.layeredSurface(normal, level: 2),
        normal.surfaceContainerHigh,
      );
    });

    test('level beyond the maximum asserts', () {
      expect(
        () => ForgeMotifTokens.layeredSurface(normal, level: 3),
        throwsA(isA<AssertionError>()),
      );
    });
  });
}
