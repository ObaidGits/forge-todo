import 'dart:ui' show DisplayFeature, DisplayFeatureType, DisplayFeatureState;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/window_state.dart';
import 'package:forge/app/navigation/forge_shell_insets.dart';

/// Unit coverage for the pure fold-hinge geometry and the documented desktop
/// minimum behind `UXR-SHL-007` (design.md "Pane constants": "Desktop minimum
/// is 900×600. … Fold hinges are never crossed by a control.").
///
/// The IME-inset and hinge *widgets* are exercised as widgets in
/// `test/widget/app/forge_scaffold_insets_continuity_test.dart`; here we lock
/// the deterministic geometry the widgets are built on.
///
/// **Validates: Requirements UXR-SHL-007**
void main() {
  DisplayFeature hinge(Rect bounds, {DisplayFeatureState? state}) =>
      DisplayFeature(
        bounds: bounds,
        type: DisplayFeatureType.hinge,
        state: state ?? DisplayFeatureState.postureFlat,
      );

  DisplayFeature fold(Rect bounds, DisplayFeatureState state) => DisplayFeature(
    bounds: bounds,
    type: DisplayFeatureType.fold,
    state: state,
  );

  DisplayFeature cutout(Rect bounds) => DisplayFeature(
    bounds: bounds,
    type: DisplayFeatureType.cutout,
    state: DisplayFeatureState.unknown,
  );

  group('desktop minimum size (UXR-SHL-007)', () {
    test('supported desktop minimum is exactly 900x600', () {
      expect(WindowState.minWidth, 900);
      expect(WindowState.minHeight, 600);
    });

    test(
      'a narrower restored geometry is raised to the minimum, never clipped',
      () {
        const WindowState narrower = WindowState(width: 720, height: 480);
        final WindowState clamped = narrower.clampedToMinimum();
        expect(clamped.width, WindowState.minWidth);
        expect(clamped.height, WindowState.minHeight);
      },
    );
  });

  group('forgeHingesFrom (UXR-SHL-007)', () {
    test('extracts a vertical (book-fold) hinge that splits left/right', () {
      final List<ForgeHinge> hinges = forgeHingesFrom(<DisplayFeature>[
        hinge(const Rect.fromLTWH(590, 0, 20, 800)),
      ]);
      expect(hinges, hasLength(1));
      expect(hinges.single.isVertical, isTrue);
      expect(hinges.single.bounds, const Rect.fromLTWH(590, 0, 20, 800));
    });

    test('extracts a horizontal hinge that splits top/bottom', () {
      final List<ForgeHinge> hinges = forgeHingesFrom(<DisplayFeature>[
        hinge(const Rect.fromLTWH(0, 390, 1200, 20)),
      ]);
      expect(hinges, hasLength(1));
      expect(hinges.single.isVertical, isFalse);
    });

    test('a half-opened fold divides; a flat seamless fold does not', () {
      final List<ForgeHinge> half = forgeHingesFrom(<DisplayFeature>[
        fold(
          const Rect.fromLTWH(600, 0, 0, 800),
          DisplayFeatureState.postureHalfOpened,
        ),
      ]);
      expect(half, hasLength(1));

      final List<ForgeHinge> flat = forgeHingesFrom(<DisplayFeature>[
        fold(
          const Rect.fromLTWH(600, 0, 0, 800),
          DisplayFeatureState.postureFlat,
        ),
      ]);
      expect(flat, isEmpty);
    });

    test('non-hinge display features (cutouts) are ignored', () {
      final List<ForgeHinge> hinges = forgeHingesFrom(<DisplayFeature>[
        cutout(const Rect.fromLTWH(10, 0, 20, 20)),
      ]);
      expect(hinges, isEmpty);
    });
  });

  group('forgeLargestUsableRegion (UXR-SHL-007)', () {
    test('with no hinge returns the whole size', () {
      final Rect region = forgeLargestUsableRegion(
        const Size(1200, 800),
        const <ForgeHinge>[],
      );
      expect(region, const Rect.fromLTWH(0, 0, 1200, 800));
    });

    test('a centred vertical hinge yields one whole side, never the band', () {
      const Size size = Size(1200, 800);
      final List<ForgeHinge> hinges = forgeHingesFrom(<DisplayFeature>[
        hinge(const Rect.fromLTWH(590, 0, 20, 800)),
      ]);
      final Rect region = forgeLargestUsableRegion(size, hinges);
      // Left half is 590 wide, right half is 590 wide; the larger-or-equal wins
      // (left), and the region never overlaps the 590..610 hinge band.
      expect(region.width, 590);
      expect(region.right, lessThanOrEqualTo(590));
    });

    test('an off-centre vertical hinge yields the larger surviving side', () {
      const Size size = Size(1200, 800);
      final List<ForgeHinge> hinges = forgeHingesFrom(<DisplayFeature>[
        hinge(const Rect.fromLTWH(300, 0, 20, 800)),
      ]);
      final Rect region = forgeLargestUsableRegion(size, hinges);
      // Right side (320..1200 = 880) is larger than the left (0..300 = 300).
      expect(region.left, 320);
      expect(region.width, 880);
    });

    test(
      'a horizontal hinge yields the larger of top/bottom, clear of band',
      () {
        const Size size = Size(1000, 800);
        final List<ForgeHinge> hinges = forgeHingesFrom(<DisplayFeature>[
          hinge(const Rect.fromLTWH(0, 300, 1000, 40)),
        ]);
        final Rect region = forgeLargestUsableRegion(size, hinges);
        // Bottom (340..800 = 460) beats top (0..300 = 300).
        expect(region.top, 340);
        expect(region.height, 460);
      },
    );

    test('the resulting region never intersects any hinge band', () {
      const Size size = Size(1200, 800);
      final List<ForgeHinge> hinges = forgeHingesFrom(<DisplayFeature>[
        hinge(const Rect.fromLTWH(590, 0, 20, 800)),
      ]);
      final Rect region = forgeLargestUsableRegion(size, hinges);
      for (final ForgeHinge h in hinges) {
        expect(
          region.overlaps(h.bounds),
          isFalse,
          reason: 'a control-safe region must not overlap a hinge band',
        );
      }
    });
  });
}
