/// Layered Clarity brand motif (`UXR-MTF-004`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/motifs/forge_motif_tokens.dart';

/// Propagates the current Layered Clarity nesting depth to descendants so the
/// two-level maximum can be enforced (`UXR-MTF-004`).
class _ForgeLayeredClarityScope extends InheritedWidget {
  const _ForgeLayeredClarityScope({required this.level, required super.child});

  /// The nesting level of the nearest enclosing group (0 when none).
  final int level;

  static int levelOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_ForgeLayeredClarityScope>()
          ?.level ??
      0;

  @override
  bool updateShouldNotify(_ForgeLayeredClarityScope oldWidget) =>
      oldWidget.level != level;
}

/// The Layered Clarity motif: groups content with a tonal **surface step** plus
/// spacing before any border, never a shadow (`UXR-MTF-004`).
///
/// Grouping is conveyed by stepping the surface tone (`surfaceContainerLow`
/// then `surfaceContainerHigh`) and adding spacing; an optional 1 dp
/// `outlineVariant` border may follow. At most two tonal levels may nest — a
/// third nested group trips an assertion in debug. The motif never uses nested
/// card stacks, glass panels, or shadow-only grouping (`UXR-MTF-004`).
///
/// The grouping is purely visual, so it never adds its own semantics; [child]
/// keeps its roles and labels.
final class ForgeLayeredClarity extends StatelessWidget {
  const ForgeLayeredClarity({
    required this.child,
    this.showBorder = false,
    super.key,
  });

  /// The grouped content.
  final Widget child;

  /// Whether to draw the 1 dp `outlineVariant` border after the surface step
  /// and spacing (`UXR-MTF-004`).
  final bool showBorder;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final int level = _ForgeLayeredClarityScope.levelOf(context) + 1;

    assert(
      level <= ForgeMotifTokens.layeredMaxNesting,
      'Layered Clarity permits at most ${ForgeMotifTokens.layeredMaxNesting} '
      'nested tonal levels (UXR-MTF-004); this would be level $level. Use '
      'spacing or a single grouping instead of stacking cards.',
    );

    // Clamp the resolved level so release builds (assertions off) still pick a
    // valid surface tone rather than throwing.
    final int resolvedLevel = level > ForgeMotifTokens.layeredMaxNesting
        ? ForgeMotifTokens.layeredMaxNesting
        : level;

    return _ForgeLayeredClarityScope(
      level: level,
      child: DecoratedBox(
        decoration: BoxDecoration(
          // Surface step conveys grouping — elevation stays at 0 (no shadow).
          color: ForgeMotifTokens.layeredSurface(colors, level: resolvedLevel),
          borderRadius: BorderRadius.circular(ForgeMotifTokens.layeredRadius),
          border: showBorder
              ? Border.all(
                  color: ForgeMotifTokens.layeredBorderColor(colors),
                  width: ForgeMotifTokens.layeredBorderWidth,
                )
              : null,
        ),
        child: Padding(
          padding: const EdgeInsets.all(ForgeMotifTokens.layeredSpacing),
          child: child,
        ),
      ),
    );
  }
}
