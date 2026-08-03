import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_motion.dart';
import 'package:forge/core/ui/forge_tokens.dart';

void main() {
  Widget host({
    required bool disableAnimations,
    required WidgetBuilder builder,
  }) {
    return MaterialApp(
      home: Builder(
        builder: (BuildContext context) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(disableAnimations: disableAnimations),
          child: Builder(builder: builder),
        ),
      ),
    );
  }

  test('the five motion tokens carry the exact durations and curves', () {
    // UXR-TKN-007.
    expect(ForgeMotionToken.values, hasLength(5));

    expect(
      ForgeMotionToken.immediate.spec.duration,
      const Duration(milliseconds: 80),
    );
    expect(
      ForgeMotionToken.micro.spec.duration,
      const Duration(milliseconds: 120),
    );
    expect(
      ForgeMotionToken.content.spec.duration,
      const Duration(milliseconds: 200),
    );
    expect(
      ForgeMotionToken.spatial.spec.duration,
      const Duration(milliseconds: 280),
    );
    expect(
      ForgeMotionToken.milestone.spec.duration,
      const Duration(milliseconds: 560),
    );

    for (final ForgeMotionToken token in <ForgeMotionToken>[
      ForgeMotionToken.immediate,
      ForgeMotionToken.micro,
      ForgeMotionToken.content,
      ForgeMotionToken.milestone,
    ]) {
      expect(token.spec.enterCurve, ForgeCurves.standard);
      expect(token.spec.exitCurve, ForgeCurves.standard);
    }
    // Spatial has distinct enter/exit curves.
    expect(ForgeMotionToken.spatial.spec.enterCurve, ForgeCurves.spatialEnter);
    expect(ForgeMotionToken.spatial.spec.exitCurve, ForgeCurves.spatialExit);
    expect(ForgeCurves.standard, const Cubic(0.2, 0, 0, 1));
    expect(ForgeCurves.spatialEnter, const Cubic(0, 0, 0.2, 1));
    expect(ForgeCurves.spatialExit, const Cubic(0.4, 0, 1, 1));
  });

  test('legacy ForgeDurations map 1:1 onto the motion tokens', () {
    // Backward compatibility: existing micro/content are unchanged.
    expect(ForgeDurations.micro, const Duration(milliseconds: 120));
    expect(ForgeDurations.content, const Duration(milliseconds: 200));
    expect(ForgeMotionToken.micro.spec.duration, ForgeDurations.micro);
    expect(ForgeMotionToken.content.spec.duration, ForgeDurations.content);
    // Additive tokens exposed alongside the legacy ones.
    expect(ForgeDurations.immediate, const Duration(milliseconds: 80));
    expect(ForgeDurations.spatial, const Duration(milliseconds: 280));
    expect(ForgeDurations.milestone, const Duration(milliseconds: 560));
  });

  testWidgets('reduced motion zeroes spatial and milestone, preserves others', (
    WidgetTester tester,
  ) async {
    // UXR-TKN-007: spatial movement and milestone effects -> 0 ms; immediate,
    // micro, content unchanged; opacity substitute is 120 ms.
    await tester.pumpWidget(
      host(
        disableAnimations: true,
        builder: (BuildContext context) {
          expect(
            ForgeMotion.motionDuration(context, ForgeMotionToken.spatial),
            Duration.zero,
          );
          expect(
            ForgeMotion.motionDuration(context, ForgeMotionToken.milestone),
            Duration.zero,
          );
          expect(
            ForgeMotion.motionDuration(context, ForgeMotionToken.immediate),
            const Duration(milliseconds: 80),
          );
          expect(
            ForgeMotion.motionDuration(context, ForgeMotionToken.micro),
            const Duration(milliseconds: 120),
          );
          expect(
            ForgeMotion.motionDuration(context, ForgeMotionToken.content),
            const Duration(milliseconds: 200),
          );
          // Spatial spec collapses to zero-duration but keeps its curves.
          final ForgeMotionSpec spatial = ForgeMotion.motionSpec(
            context,
            ForgeMotionToken.spatial,
          );
          expect(spatial.duration, Duration.zero);
          expect(spatial.enterCurve, ForgeCurves.spatialEnter);
          expect(
            ForgeMotion.reducedOpacityFade,
            const Duration(milliseconds: 120),
          );
          return const SizedBox.shrink();
        },
      ),
    );
  });

  testWidgets('normal motion returns each token full duration', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      host(
        disableAnimations: false,
        builder: (BuildContext context) {
          for (final ForgeMotionToken token in ForgeMotionToken.values) {
            expect(
              ForgeMotion.motionDuration(context, token),
              token.spec.duration,
            );
          }
          return const SizedBox.shrink();
        },
      ),
    );
  });
}
