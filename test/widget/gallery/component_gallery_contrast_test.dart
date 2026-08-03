import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'gallery_harness.dart';
import 'wcag_contrast.dart';

/// WCAG 2.2 AA contrast check over the component gallery's rendered role pairs.
///
/// **Validates: Requirements UXR-A11Y-001, UXR-CMP-004, UXR-QA-001**
///
/// The check computes the actual contrast of every foreground/background role
/// pair the shared components render — the Material-generated `ColorScheme`
/// pairs and the custom `ForgeSemanticColors` container/accent pairs — from the
/// built Forge theme, across light, dark, and both high-contrast polarities. A
/// pair below its WCAG 2.2 AA threshold (4.5:1 for text, 3.0:1 for non-text UI)
/// is a defect, matching design.md's contrast obligation. No estimate is
/// trusted; each ratio is measured from the real theme.
void main() {
  final List<GalleryVariant> themeVariants = <GalleryVariant>[
    const GalleryVariant(name: 'light', brightness: Brightness.light),
    const GalleryVariant(name: 'dark', brightness: Brightness.dark),
    const GalleryVariant(
      name: 'light-high-contrast',
      brightness: Brightness.light,
      highContrast: true,
    ),
    const GalleryVariant(
      name: 'dark-high-contrast',
      brightness: Brightness.dark,
      highContrast: true,
    ),
  ];

  for (final GalleryVariant variant in themeVariants) {
    test(
      'WCAG 2.2 AA contrast holds for every role pair — ${variant.name}',
      () {
        final ThemeData theme = variant.theme();
        final List<ContrastRolePair> pairs = galleryContrastPairs(
          theme,
          highContrast: variant.highContrast,
        );

        // Guard against an empty/misbuilt pair set silently passing.
        expect(pairs, isNotEmpty);

        final List<ContrastRolePair> failures = pairs
            .where((ContrastRolePair pair) => !pair.passes)
            .toList(growable: false);

        expect(
          failures,
          isEmpty,
          reason:
              '${variant.name} role pairs below WCAG 2.2 AA:\n'
              '${failures.join('\n')}',
        );
      },
    );
  }
}
