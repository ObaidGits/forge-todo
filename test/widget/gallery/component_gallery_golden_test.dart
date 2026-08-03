import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/gallery/component_gallery.dart';

import '../../helpers/forge_icon_font.dart';
import 'gallery_harness.dart';

/// Golden snapshots for the Forge Foundry component review gallery.
///
/// **Validates: Requirements UXR-FND-001, UXR-CMP-004, UXR-A11Y-001,
/// UXR-A11Y-006, UXR-QA-001**
///
/// The gallery renders every shared component in every required state plus the
/// four brand motifs. This test captures one deterministic golden per review-
/// matrix variant (light / dark / high-contrast, 130% and 200% text, RTL,
/// reduced motion, and 40% localization expansion), which is the visual
/// evidence surface for the automated evidence matrix (`UXR-QA-001`). Each
/// pump also proves the whole catalog lays out without throwing under that
/// variant's theme, text scale, expansion, direction, and motion settings.
void main() {
  setUpAll(loadForgeIconFont);

  for (final GalleryVariant variant in galleryVariants) {
    testWidgets('component gallery golden — ${variant.name}', (
      WidgetTester tester,
    ) async {
      await pumpGalleryVariant(
        tester,
        ComponentGallery(expandText: variant.expandText),
        variant: variant,
      );

      await expectLater(
        find.byType(ComponentGallery),
        matchesGoldenFile('goldens/component_gallery_${variant.suffix}.png'),
      );
    });
  }
}
