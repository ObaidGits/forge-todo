import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_intensity.dart';
import 'package:forge/core/ui/forge_motion.dart';

/// Unit tests for the Calm / Forge visual-intensity dial (`G2`).
///
/// The contract under test is the composition rule: **Calm is in addition to
/// reduced motion, never a replacement for it.** Either signal alone suppresses
/// decorative motion, neither can re-enable what the other suppressed, and
/// essential transitions survive in every combination.
void main() {
  ForgeIntensityResolution resolution(
    ForgeIntensity intensity, {
    required bool reduceMotion,
  }) => ForgeIntensityResolution(
    intensity: intensity,
    reduceMotion: reduceMotion,
  );

  group('defaults and parsing', () {
    test(
      'the fallback intensity is Forge (dark-first, fire-first identity)',
      () {
        expect(ForgeIntensity.fallback, ForgeIntensity.forge);
      },
    );

    test('wire tokens round-trip', () {
      for (final ForgeIntensity value in ForgeIntensity.values) {
        expect(ForgeIntensity.tryParse(value.wire), value);
      }
    });

    test('absent or unknown tokens parse to null so callers can fall back', () {
      expect(ForgeIntensity.tryParse(null), isNull);
      expect(ForgeIntensity.tryParse(''), isNull);
      expect(ForgeIntensity.tryParse('blazing'), isNull);
    });
  });

  group('ember glow', () {
    test('Forge intensity keeps the glow, Calm turns it off', () {
      expect(
        resolution(ForgeIntensity.forge, reduceMotion: false).emberGlowEnabled,
        isTrue,
      );
      expect(
        resolution(ForgeIntensity.calm, reduceMotion: false).emberGlowEnabled,
        isFalse,
      );
    });

    test(
      'reduced motion alone does not remove the glow (it is not motion)',
      () {
        expect(
          resolution(ForgeIntensity.forge, reduceMotion: true).emberGlowEnabled,
          isTrue,
        );
      },
    );
  });

  group('decorative motion', () {
    test('runs only when Forge is chosen and the OS allows motion', () {
      expect(
        resolution(
          ForgeIntensity.forge,
          reduceMotion: false,
        ).decorativeMotionEnabled,
        isTrue,
      );
    });

    test('Calm suppresses it even when the OS allows motion', () {
      expect(
        resolution(
          ForgeIntensity.calm,
          reduceMotion: false,
        ).decorativeMotionEnabled,
        isFalse,
      );
    });

    test('reduced motion suppresses it even at Forge intensity', () {
      expect(
        resolution(
          ForgeIntensity.forge,
          reduceMotion: true,
        ).decorativeMotionEnabled,
        isFalse,
      );
    });

    test('a decorative duration collapses to zero when suppressed', () {
      const Duration flare = Duration(milliseconds: 560);
      expect(
        resolution(
          ForgeIntensity.forge,
          reduceMotion: false,
        ).decorativeDuration(flare),
        flare,
      );
      expect(
        resolution(
          ForgeIntensity.calm,
          reduceMotion: false,
        ).decorativeDuration(flare),
        Duration.zero,
      );
      expect(
        resolution(
          ForgeIntensity.forge,
          reduceMotion: true,
        ).decorativeDuration(flare),
        Duration.zero,
      );
    });
  });

  group('motion tokens', () {
    test('essential tokens keep their duration in every mode', () {
      const List<ForgeMotionToken> essential = <ForgeMotionToken>[
        ForgeMotionToken.immediate,
        ForgeMotionToken.micro,
        ForgeMotionToken.content,
      ];
      for (final ForgeIntensity intensity in ForgeIntensity.values) {
        for (final bool reduce in <bool>[false, true]) {
          for (final ForgeMotionToken token in essential) {
            expect(
              resolution(intensity, reduceMotion: reduce).motionDuration(token),
              token.spec.duration,
              reason: '$token must survive $intensity / reduceMotion=$reduce',
            );
          }
        }
      }
    });

    test('reducible tokens collapse under Calm OR reduced motion', () {
      const List<ForgeMotionToken> reducible = <ForgeMotionToken>[
        ForgeMotionToken.spatial,
        ForgeMotionToken.milestone,
      ];
      for (final ForgeMotionToken token in reducible) {
        expect(
          resolution(
            ForgeIntensity.forge,
            reduceMotion: false,
          ).motionDuration(token),
          token.spec.duration,
        );
        expect(
          resolution(
            ForgeIntensity.calm,
            reduceMotion: false,
          ).motionDuration(token),
          Duration.zero,
        );
        expect(
          resolution(
            ForgeIntensity.forge,
            reduceMotion: true,
          ).motionDuration(token),
          Duration.zero,
        );
        expect(
          resolution(
            ForgeIntensity.calm,
            reduceMotion: true,
          ).motionDuration(token),
          Duration.zero,
        );
      }
    });
  });

  group('ForgeIntensityScope', () {
    /// Pumps a probe under [data], optionally wrapped in a scope, and returns
    /// the resolution the probe observed.
    Future<ForgeIntensityResolution> probe(
      WidgetTester tester, {
      ForgeIntensity? scoped,
      MediaQueryData data = const MediaQueryData(),
    }) async {
      ForgeIntensityResolution? seen;
      final Widget probe = MediaQuery(
        data: data,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Builder(
            builder: (BuildContext context) {
              seen = ForgeIntensityScope.resolve(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpWidget(
        scoped == null
            ? probe
            : ForgeIntensityScope(intensity: scoped, child: probe),
      );
      return seen!;
    }

    testWidgets('falls back to Forge when no scope is installed', (
      WidgetTester tester,
    ) async {
      final ForgeIntensityResolution seen = await probe(tester);
      expect(seen.intensity, ForgeIntensity.forge);
      expect(seen.reduceMotion, isFalse);
      expect(seen.emberGlowEnabled, isTrue);
      expect(seen.decorativeMotionEnabled, isTrue);
    });

    testWidgets('publishes the chosen intensity and folds in reduced motion', (
      WidgetTester tester,
    ) async {
      final ForgeIntensityResolution seen = await probe(
        tester,
        scoped: ForgeIntensity.calm,
        data: const MediaQueryData(disableAnimations: true),
      );
      expect(seen.intensity, ForgeIntensity.calm);
      expect(seen.reduceMotion, isTrue);
      expect(seen.emberGlowEnabled, isFalse);
      expect(seen.decorativeMotionEnabled, isFalse);
    });

    testWidgets('Calm alone suppresses decorative motion, glow stays off', (
      WidgetTester tester,
    ) async {
      final ForgeIntensityResolution seen = await probe(
        tester,
        scoped: ForgeIntensity.calm,
      );
      expect(seen.reduceMotion, isFalse);
      expect(seen.emberGlowEnabled, isFalse);
      expect(seen.decorativeMotionEnabled, isFalse);
    });

    testWidgets('OS reduced motion is respected at Forge intensity', (
      WidgetTester tester,
    ) async {
      final ForgeIntensityResolution seen = await probe(
        tester,
        scoped: ForgeIntensity.forge,
        data: const MediaQueryData(disableAnimations: true),
      );
      // Reduced motion is an accessibility signal: choosing Forge cannot undo it.
      expect(seen.decorativeMotionEnabled, isFalse);
      // But a static glow is not motion, so it stays.
      expect(seen.emberGlowEnabled, isTrue);
    });
  });
}
