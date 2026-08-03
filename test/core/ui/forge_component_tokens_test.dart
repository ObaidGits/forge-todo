import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';

void main() {
  // UXR-TKN-008: component tokens are typed aliases over primitive/semantic
  // roles with the exact values in design.md.
  group('geometry aliases (UXR-TKN-008)', () {
    test('navigation dimensions match the registry', () {
      expect(ForgeNavigationTokens.compactBarMinHeight, 80);
      expect(ForgeNavigationTokens.railWidth, 80);
      expect(ForgeNavigationTokens.extendedRailWidth, 216);
      expect(
        ForgeNavigationTokens.targetSize,
        ForgeSizes.minimumInteractiveDimension,
      );
      expect(ForgeNavigationTokens.targetSize, 48);
      // Indicator radius aliases the card radius (12 dp).
      expect(ForgeNavigationTokens.indicatorRadius, ForgeRadii.card);
      expect(ForgeNavigationTokens.indicatorRadius, 12);
      // Focus ring 2 dp / 2 dp offset, aliased to the focus border width.
      expect(ForgeNavigationTokens.focusRingWidth, ForgeBorders.focus);
      expect(ForgeNavigationTokens.focusRingOffset, ForgeBorders.focus);
      expect(ForgeNavigationTokens.focusRingWidth, 2);
      expect(ForgeNavigationTokens.focusRingOffset, 2);
    });

    test('capture/FAB dimensions match the registry', () {
      expect(ForgeCaptureTokens.size, 56);
      expect(ForgeCaptureTokens.radius, ForgeRadii.prominent);
      expect(ForgeCaptureTokens.radius, 16);
      expect(ForgeCaptureTokens.elevation, ForgeElevation.level3);
      expect(ForgeCaptureTokens.elevation, 3);
      expect(ForgeCaptureTokens.hoverOverlay, ForgeStateOverlays.hover);
      expect(ForgeCaptureTokens.hoverOverlay, 0.08);
      expect(ForgeCaptureTokens.pressedOverlay, ForgeStateOverlays.pressed);
      expect(ForgeCaptureTokens.pressedOverlay, 0.12);
      expect(
        ForgeCaptureTokens.disabledForegroundOpacity,
        ForgeStateOverlays.disabledForeground,
      );
      expect(
        ForgeCaptureTokens.disabledContainerOpacity,
        ForgeStateOverlays.disabledContainer,
      );
    });

    test('action row dimensions match the registry', () {
      expect(
        ForgeActionRowTokens.minHeight,
        ForgeSizes.minimumInteractiveDimension,
      );
      expect(ForgeActionRowTokens.minHeight, 48);
      expect(ForgeActionRowTokens.horizontalPadding, ForgeSpacing.sm);
      expect(ForgeActionRowTokens.horizontalPadding, 12);
      expect(ForgeActionRowTokens.gap, ForgeSpacing.sm);
      expect(ForgeActionRowTokens.gap, 12);
      expect(ForgeActionRowTokens.radius, ForgeRadii.control);
      expect(ForgeActionRowTokens.radius, 8);
      expect(ForgeActionRowTokens.overdueRequiresIconAndLabel, isTrue);
    });

    test('input dimensions match the registry', () {
      expect(ForgeInputTokens.minHeight, 56);
      expect(ForgeInputTokens.horizontalPadding, ForgeSpacing.md);
      expect(ForgeInputTokens.horizontalPadding, 16);
      expect(ForgeInputTokens.radius, ForgeRadii.control);
      expect(ForgeInputTokens.radius, 8);
      expect(ForgeInputTokens.borderWidth, ForgeBorders.normal);
      expect(ForgeInputTokens.borderWidth, 1);
      expect(ForgeInputTokens.focusBorderWidth, ForgeBorders.focus);
      expect(ForgeInputTokens.focusBorderWidth, 2);
      expect(ForgeInputTokens.helperGap, ForgeSpacing.xxs);
      expect(ForgeInputTokens.helperGap, 4);
      expect(ForgeInputTokens.errorRequiresIconAndText, isTrue);
    });

    test('dialog/sheet dimensions match the registry', () {
      expect(ForgeDialogTokens.maxFormWidth, ForgeSizes.formMaxWidth);
      expect(ForgeDialogTokens.maxFormWidth, 720);
      expect(ForgeDialogTokens.compactPadding, ForgeSpacing.md);
      expect(ForgeDialogTokens.compactPadding, 16);
      expect(ForgeDialogTokens.expandedPadding, ForgeSpacing.lg);
      expect(ForgeDialogTokens.expandedPadding, 24);
      expect(ForgeDialogTokens.gap, ForgeSpacing.md);
      expect(ForgeDialogTokens.gap, 16);
      expect(ForgeDialogTokens.radius, ForgeRadii.card);
      expect(ForgeDialogTokens.radius, 12);
      expect(ForgeDialogTokens.elevation, ForgeElevation.level3);
      expect(ForgeDialogTokens.elevation, 3);
      expect(ForgeDialogTokens.scrimOpacity, ForgeScrim.opacity);
      expect(ForgeDialogTokens.scrimOpacity, 0.32);
      expect(ForgeDialogTokens.compactSheetUsesSafeAreaBottomInset, isTrue);
    });

    test('pane divider dimensions match the registry', () {
      expect(ForgePaneDividerTokens.lineWidth, ForgeBorders.normal);
      expect(ForgePaneDividerTokens.lineWidth, 1);
      expect(ForgePaneDividerTokens.hitWidth, ForgeSpacing.sm);
      expect(ForgePaneDividerTokens.hitWidth, 12);
      expect(ForgePaneDividerTokens.focusLineWidth, ForgeBorders.focus);
      expect(ForgePaneDividerTokens.focusLineWidth, 2);
      expect(ForgePaneDividerTokens.keyboardStep, ForgeSpacing.md);
      expect(ForgePaneDividerTokens.keyboardStep, 16);
    });

    test('status/undo notice dimensions match the registry', () {
      expect(
        ForgeNoticeTokens.minHeight,
        ForgeSizes.minimumInteractiveDimension,
      );
      expect(ForgeNoticeTokens.minHeight, 48);
      expect(ForgeNoticeTokens.verticalPadding, ForgeSpacing.sm);
      expect(ForgeNoticeTokens.verticalPadding, 12);
      expect(ForgeNoticeTokens.horizontalPadding, ForgeSpacing.md);
      expect(ForgeNoticeTokens.horizontalPadding, 16);
      expect(ForgeNoticeTokens.radius, ForgeRadii.control);
      expect(ForgeNoticeTokens.radius, 8);
      expect(ForgeNoticeTokens.elevation, ForgeElevation.level2);
      expect(ForgeNoticeTokens.elevation, 2);
      expect(
        ForgeNoticeTokens.actionMinSize,
        ForgeSizes.minimumInteractiveDimension,
      );
      expect(ForgeNoticeTokens.requiresTextAndIcon, isTrue);
      // Undo first/primary, Open second.
      expect(ForgeNoticeTokens.actionOrder, <String>['undo', 'open']);
    });

    test('selected/focus/error dimensions match the registry', () {
      expect(ForgeStateTokens.focusRingWidth, ForgeBorders.focus);
      expect(ForgeStateTokens.focusRingWidth, 2);
      expect(ForgeStateTokens.selectedRadius, ForgeRadii.control);
      expect(ForgeStateTokens.selectedRadius, 8);
    });
  });

  group('color roles resolve from the scheme (UXR-TKN-008)', () {
    final ColorScheme scheme = ForgeTheme.light().colorScheme;
    final ForgeSemanticColors semantic = ForgeTheme.light()
        .extension<ForgeSemanticColors>()!;

    test('navigation unselected/selected use the correct roles', () {
      expect(
        ForgeNavigationTokens.unselectedForeground(scheme),
        scheme.onSurfaceVariant,
      );
      expect(ForgeNavigationTokens.unselectedContainer(scheme), scheme.surface);
      expect(
        ForgeNavigationTokens.selectedForeground(scheme),
        scheme.onSecondaryContainer,
      );
      expect(
        ForgeNavigationTokens.selectedContainer(scheme),
        scheme.secondaryContainer,
      );
    });

    test('action row containers/foreground use the correct roles', () {
      // The resting row is transparent so it shows the surface it sits on
      // rather than punching an opaque `surface` hole through a metal panel.
      expect(ForgeActionRowTokens.defaultContainer(scheme), Colors.transparent);
      // Hover / pressed / selected are restrained ember washes (`B8`), ordered
      // 8% < 12% pressed, with selection the strongest at 16%.
      final ForgeRowStateColors resting = ForgeActionRowTokens.stateColors(
        scheme,
        semantic,
        highContrast: false,
      );
      expect(resting.container, Colors.transparent);
      expect(resting.foreground, scheme.onSurface);
      expect(resting.edgeColor, isNull);

      expect(
        ForgeActionRowTokens.stateColors(
          scheme,
          semantic,
          highContrast: false,
          hovered: true,
        ).container,
        semantic.ember.withValues(
          alpha: ForgeActionRowTokens.emberHoverOpacity,
        ),
      );
      expect(
        ForgeActionRowTokens.stateColors(
          scheme,
          semantic,
          highContrast: false,
          pressed: true,
        ).container,
        semantic.ember.withValues(
          alpha: ForgeActionRowTokens.emberPressedOpacity,
        ),
      );
      final ForgeRowStateColors selected = ForgeActionRowTokens.stateColors(
        scheme,
        semantic,
        highContrast: false,
        selected: true,
      );
      expect(
        selected.container,
        semantic.ember.withValues(
          alpha: ForgeActionRowTokens.emberSelectedOpacity,
        ),
      );
      // Selection is carried by shape too: a 1 dp ember edge (`NFR-A11Y-003`).
      expect(selected.edgeColor, semantic.ember);
      expect(selected.edgeWidth, ForgeBorders.normal);
      expect(
        ForgeActionRowTokens.emberHoverOpacity,
        lessThan(ForgeActionRowTokens.emberPressedOpacity),
      );
      expect(
        ForgeActionRowTokens.emberPressedOpacity,
        lessThan(ForgeActionRowTokens.emberSelectedOpacity),
      );
      // Overdue is the row state that has earned heat, so it reads ember.
      expect(ForgeActionRowTokens.overdueForeground(semantic), semantic.ember);
    });

    test('section heading accent is the ember role at bold weight', () {
      expect(
        ForgeSectionTokens.accent(scheme, semantic, highContrast: false),
        semantic.ember,
      );
      expect(ForgeSectionTokens.titleWeight, FontWeight.w700);
      expect(ForgeSectionTokens.ruleWidth, ForgeBorders.focus);
      expect(ForgeSectionTokens.ruleHeight, ForgeSpacing.md);
      expect(ForgeSectionTokens.ruleGap, ForgeSpacing.xs);
    });

    test('input borders use outline / primary / error', () {
      expect(ForgeInputTokens.borderColor(scheme), scheme.outline);
      expect(ForgeInputTokens.focusBorderColor(scheme), scheme.primary);
      expect(ForgeInputTokens.errorColor(scheme), scheme.error);
    });

    test('dialog scrim equals ColorScheme.scrim at 32%', () {
      expect(
        ForgeDialogTokens.scrim(scheme),
        scheme.scrim.withValues(alpha: ForgeScrim.opacity),
      );
      // Consistent with the semantic-color scrim.
      expect(ForgeDialogTokens.scrim(scheme), semantic.scrim);
    });

    test('pane divider line uses outlineVariant', () {
      expect(ForgePaneDividerTokens.lineColor(scheme), scheme.outlineVariant);
    });

    test('capture normal state uses ember/onEmber with no outline', () {
      final ForgeCaptureColors colors = ForgeCaptureTokens.colors(
        scheme,
        semantic,
        highContrast: false,
      );
      expect(colors.background, semantic.ember);
      expect(colors.foreground, semantic.onEmber);
      expect(colors.outline, isNull);
    });

    test('selected/focus/error state colors resolve deterministically', () {
      final ForgeStateColors selected = ForgeStateTokens.selected(scheme);
      expect(selected.container, scheme.secondaryContainer);
      expect(selected.foreground, scheme.onSecondaryContainer);

      final ForgeStateColors focused = ForgeStateTokens.focused(
        scheme,
        highContrast: false,
      );
      expect(focused.ringColor, scheme.primary);
      expect(focused.ringWidth, ForgeBorders.focus);

      final ForgeStateColors error = ForgeStateTokens.error(scheme);
      expect(error.container, scheme.error);
      expect(error.foreground, scheme.onError);
      expect(error.requiresIconAndText, isTrue);

      final ForgeStateColors errorEmphasized = ForgeStateTokens.error(
        scheme,
        emphasized: true,
      );
      expect(errorEmphasized.container, scheme.errorContainer);
      expect(errorEmphasized.foreground, scheme.onErrorContainer);
      expect(errorEmphasized.requiresIconAndText, isTrue);
    });
  });

  group('high-contrast determinism (UXR-TKN-009)', () {
    test(
      'capture uses primary/onPrimary with a 2 dp outline in high contrast',
      () {
        for (final ThemeData theme in <ThemeData>[
          ForgeTheme.light(highContrast: true),
          ForgeTheme.dark(highContrast: true),
        ]) {
          final ColorScheme scheme = theme.colorScheme;
          final ForgeSemanticColors semantic = theme
              .extension<ForgeSemanticColors>()!;
          final ForgeCaptureColors colors = ForgeCaptureTokens.colors(
            scheme,
            semantic,
            highContrast: true,
          );
          // Not the custom ember hue — primary/onPrimary instead.
          expect(colors.background, scheme.primary);
          expect(colors.foreground, scheme.onPrimary);
          // Mandatory 2 dp outline.
          expect(colors.outline, isNotNull);
          expect(colors.outline!.color, scheme.outline);
          expect(colors.outline!.width, ForgeBorders.focus);
          expect(colors.outline!.width, 2);
        }
      },
    );

    test(
      'focus ring and pane focus line collapse to onSurface in high contrast',
      () {
        final ColorScheme scheme = ForgeTheme.light(
          highContrast: true,
        ).colorScheme;
        expect(
          ForgeNavigationTokens.focusRing(scheme, highContrast: true),
          scheme.onSurface,
        );
        expect(
          ForgeNavigationTokens.focusRing(scheme, highContrast: false),
          scheme.primary,
        );
        expect(
          ForgePaneDividerTokens.focusLineColor(scheme, highContrast: true),
          scheme.onSurface,
        );
        expect(
          ForgePaneDividerTokens.focusLineColor(scheme, highContrast: false),
          scheme.primary,
        );
        expect(
          ForgeStateTokens.focused(scheme, highContrast: true).ringColor,
          scheme.onSurface,
        );
      },
    );

    test('custom-hued action-row overdue role collapses to onSurface in high '
        'contrast via the semantic extension', () {
      // UXR-TKN-009: custom Success/Warning/Info/Ember foregrounds render
      // with onSurface in high contrast; the action-row overdue role reads
      // from the semantic extension so it inherits that determinism.
      final ThemeData theme = ForgeTheme.light(highContrast: true);
      final ColorScheme scheme = theme.colorScheme;
      final ForgeSemanticColors semantic = theme
          .extension<ForgeSemanticColors>()!;
      expect(
        ForgeActionRowTokens.overdueForeground(semantic),
        scheme.onSurface,
      );
      // Capture likewise never renders the custom ember hue in high contrast.
      expect(semantic.ember, scheme.onSurface);
    });

    test('high contrast renders no ember row wash and falls back to the '
        'Material selected pair with the mandatory outline', () {
      for (final ThemeData theme in <ThemeData>[
        ForgeTheme.light(highContrast: true),
        ForgeTheme.dark(highContrast: true),
      ]) {
        final ColorScheme scheme = theme.colorScheme;
        final ForgeSemanticColors semantic = theme
            .extension<ForgeSemanticColors>()!;
        // Pointer feedback paints nothing at all in high contrast.
        for (final ForgeRowStateColors state in <ForgeRowStateColors>[
          ForgeActionRowTokens.stateColors(
            scheme,
            semantic,
            highContrast: true,
            hovered: true,
          ),
          ForgeActionRowTokens.stateColors(
            scheme,
            semantic,
            highContrast: true,
            pressed: true,
          ),
        ]) {
          expect(state.container, Colors.transparent);
          expect(state.edgeColor, isNull);
        }
        final ForgeRowStateColors selected = ForgeActionRowTokens.stateColors(
          scheme,
          semantic,
          highContrast: true,
          selected: true,
        );
        expect(selected.container, scheme.secondaryContainer);
        expect(selected.foreground, scheme.onSecondaryContainer);
        expect(selected.edgeColor, scheme.outline);
        expect(selected.edgeWidth, ForgeBorders.focus);
        // The section heading accent collapses the same way.
        expect(
          ForgeSectionTokens.accent(scheme, semantic, highContrast: true),
          scheme.onSurface,
        );
      }
    });

    test('high-contrast outline helper is outline at 2 dp', () {
      final ColorScheme scheme = ForgeTheme.dark(
        highContrast: true,
      ).colorScheme;
      final ForgeHighContrastOutline outline = ForgeHighContrastOutline.of(
        scheme,
      );
      expect(outline.color, scheme.outline);
      expect(outline.width, ForgeBorders.focus);
    });
  });
}
