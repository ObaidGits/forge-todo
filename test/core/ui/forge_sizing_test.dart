import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_tokens.dart';

void main() {
  test('spacing scale matches the Foundry registry', () {
    // UXR-TKN-006: spacing scale 4, 8, 12, 16, 24, 32, 48, 64.
    expect(
      <double>[
        ForgeSpacing.xxs,
        ForgeSpacing.xs,
        ForgeSpacing.sm,
        ForgeSpacing.md,
        ForgeSpacing.lg,
        ForgeSpacing.xl,
        ForgeSpacing.xxl,
        ForgeSpacing.xxxl,
      ],
      <double>[4, 8, 12, 16, 24, 32, 48, 64],
    );
  });

  test('radius controls/cards/prominent match the registry', () {
    // UXR-TKN-006: controls 8, cards/sheets 12, prominent panels 16.
    expect(ForgeRadii.control, 8);
    expect(ForgeRadii.card, 12);
    expect(ForgeRadii.prominent, 16);
  });

  test('sizing tokens define touch target, rows, and content widths', () {
    // UXR-TKN-006: 48x48 touch target; desktop row 48 default / 40 dense;
    // content widths prose 760, forms 720, dashboards 1200.
    expect(ForgeSizes.minimumInteractiveDimension, 48);
    expect(ForgeSizes.desktopRowDefault, 48);
    expect(ForgeSizes.desktopRowDense, 40);
    expect(ForgeSizes.readableContentMaxWidth, 760);
    expect(ForgeSizes.formMaxWidth, 720);
    expect(ForgeSizes.dashboardMaxWidth, 1200);
  });

  test('elevation exposes only levels 0-3', () {
    // UXR-TKN-006: elevation levels 0-3 only; nothing exceeds level 3.
    expect(ForgeElevation.level0, 0);
    expect(ForgeElevation.level1, 1);
    expect(ForgeElevation.level2, 2);
    expect(ForgeElevation.level3, 3);
    expect(ForgeElevation.levels, <double>[0, 1, 2, 3]);
    expect(
      ForgeElevation.levels.reduce((double a, double b) => a > b ? a : b),
      3,
    );
  });

  test('border widths: 1 dp normal, 2 dp focus/high contrast', () {
    // UXR-TKN-006 / UXR-TKN-004.
    expect(ForgeBorders.normal, 1);
    expect(ForgeBorders.focus, 2);
  });
}
