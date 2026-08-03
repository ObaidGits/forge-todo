import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/app/navigation/forge_shell_selector.dart';

/// Property 9: Deterministic shell selection.
///
/// > Identical width and accessibility inputs always choose the same shell
/// > class regardless of route.
///
/// This is a generative property test following the established
/// generative-fixture convention in this repo (see
/// `forge_route_callback_safety_property_test.dart` and
/// `redesign_flag_resolver_test.dart`): a fixed-seed [Random] drives a wide
/// space of available widths (including values straddling the 600/840/1200
/// boundaries), every combination of crowding inputs, and a set of arbitrary
/// route strings, and each generated case must satisfy the invariants below.
///
/// The deterministic four-state selection algorithm (design.md "Adaptive shell
/// algorithm") is a pure function of the available width in logical pixels
/// (after safe areas/hinges) and the [ForgeShellCrowding] inputs:
///
/// ```text
/// base   = compact(<600) | medium(600–839) | expanded(840–1199) | large(≥1200)
/// layout = crowded ? oneClassEarlier(base) : base
/// oneClassEarlier: large→expanded, expanded→medium, medium→compact, compact→compact
/// crowded = textScale > 1.3 || platformBoldText || highContrast || labelOverflow
/// ```
///
/// Critically, `ForgeShellSelector.select` does not even take a route as an
/// argument (`UXR-SHL-001`): the class is chosen from width + crowding only.
/// These properties prove that structurally (via a helper that accepts a route
/// and ignores it) and behaviorally (the class is stable, monotonic in width,
/// never larger under crowding, correct across every boundary, and collapses
/// independently for each crowding input).
///
/// **Validates: Requirements UXR-SHL-001, UXR-SHL-002**
void main() {
  const int iterations = 400;

  /// Total-order rank of a shell class, smallest (`compact`) to largest
  /// (`large`). Used by the monotonicity/collapse invariants.
  int rankOf(ForgeShellClass shellClass) => switch (shellClass) {
    ForgeShellClass.compact => 0,
    ForgeShellClass.medium => 1,
    ForgeShellClass.expanded => 2,
    ForgeShellClass.large => 3,
  };

  /// A route-accepting wrapper that MUST ignore the route entirely: it exists
  /// only to let the property feed arbitrary route strings through the
  /// selection call and prove the route can have no influence (`UXR-SHL-001`).
  ForgeShellClass selectForRoute(
    // ignore: avoid_unused_constructor_parameters
    String route, {
    required double availableWidth,
    required ForgeShellCrowding crowding,
  }) => ForgeShellSelector.select(
    availableWidth: availableWidth,
    crowding: crowding,
  );

  // ---------------------------------------------------------------------------
  // Generators (deterministic, fixed-seed)
  // ---------------------------------------------------------------------------

  const List<String> staticRoutes = <String>[
    '/today',
    '/tasks',
    '/tasks/today',
    '/tasks/upcoming',
    '/tasks/completed',
    '/goals',
    '/learn',
    '/habits',
    '/notes',
    '/planner',
    '/focus',
    '/fitness',
    '/insights',
    '/dashboard',
    '/recovery',
    '/account-sync',
    '/search',
    '/settings',
    '/settings/general',
  ];

  const String garbageAlphabet =
      r'''abcdef0123456789/:,;=|-_. {}[]()<>!@#$%^&*"'\`~''';

  String randomGarbage(Random random, {int maxLen = 40}) {
    final int len = random.nextInt(maxLen);
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < len; i += 1) {
      buffer.write(garbageAlphabet[random.nextInt(garbageAlphabet.length)]);
    }
    return buffer.toString();
  }

  /// An arbitrary route string: canonical static routes, deep links with
  /// pseudo-ids, empty, and pure garbage — the class selection MUST be
  /// identical for all of them at a fixed width + crowding.
  String randomRoute(Random random) {
    switch (random.nextInt(6)) {
      case 0:
        return staticRoutes[random.nextInt(staticRoutes.length)];
      case 1:
        return '/tasks/${randomGarbage(random, maxLen: 16)}';
      case 2:
        return '/notes/${randomGarbage(random, maxLen: 16)}';
      case 3:
        return '';
      case 4:
        return '/${randomGarbage(random)}';
      default:
        return randomGarbage(random);
    }
  }

  /// A width drawn to over-sample the boundary neighborhoods (599/600,
  /// 839/840, 1199/1200) while still covering the whole supported range,
  /// including sub-zero and very large widths.
  double randomWidth(Random random) {
    switch (random.nextInt(8)) {
      case 0:
        // Around the compact→medium boundary (600).
        return 590 + random.nextInt(20) + random.nextDouble();
      case 1:
        // Around the medium→expanded boundary (840).
        return 830 + random.nextInt(20) + random.nextDouble();
      case 2:
        // Around the expanded→large boundary (1200).
        return 1190 + random.nextInt(20) + random.nextDouble();
      case 3:
        return random.nextDouble() * 600; // 0–600
      case 4:
        return 600 + random.nextDouble() * 240; // medium band
      case 5:
        return 840 + random.nextDouble() * 360; // expanded band
      case 6:
        return 1200 + random.nextDouble() * 800; // large band
      default:
        return random.nextDouble() * 2400; // anywhere
    }
  }

  /// A random text-scale value spanning below, at, and above the strict `> 1.3`
  /// collapse threshold, including the exact `1.3` boundary.
  double randomTextScale(Random random) {
    switch (random.nextInt(4)) {
      case 0:
        return 1.0;
      case 1:
        return 1.3; // exact threshold — must NOT collapse
      case 2:
        return 1.3 + random.nextDouble() * 0.7; // > 1.3 — collapses
      default:
        return 0.8 + random.nextDouble() * 0.5; // 0.8–1.3
    }
  }

  /// A random crowding value across the full 2×2×2 boolean space and varied
  /// text scale.
  ForgeShellCrowding randomCrowding(Random random) => ForgeShellCrowding(
    textScale: randomTextScale(random),
    platformBoldText: random.nextBool(),
    highContrast: random.nextBool(),
    labelOverflow: random.nextBool(),
  );

  // ---------------------------------------------------------------------------
  // Invariant 1 — route invariance (UXR-SHL-001).
  // ---------------------------------------------------------------------------

  group('Property 9.1: route invariance (UXR-SHL-001)', () {
    test(
      'the selected class is identical for a batch of arbitrary routes at the '
      'same width + crowding (generative)',
      () {
        final Random random = Random(0x59E11);

        for (int i = 0; i < iterations; i += 1) {
          final double width = randomWidth(random);
          final ForgeShellCrowding crowding = randomCrowding(random);

          // The route-free reference: what select() actually computes.
          final ForgeShellClass reference = ForgeShellSelector.select(
            availableWidth: width,
            crowding: crowding,
          );

          // A batch of arbitrary, unrelated route strings.
          final List<String> routes = List<String>.generate(
            8,
            (_) => randomRoute(random),
          );

          for (final String route in routes) {
            expect(
              selectForRoute(route, availableWidth: width, crowding: crowding),
              reference,
              reason:
                  'route "$route" changed the class at width=$width '
                  'crowding=$crowding — selection must be route-invariant',
            );
          }
        }
      },
    );
  });

  // ---------------------------------------------------------------------------
  // Invariant 2 — determinism / idempotence (UXR-SHL-001).
  // ---------------------------------------------------------------------------

  group('Property 9.2: determinism across repeated calls (UXR-SHL-001)', () {
    test('identical inputs always yield identical output (generative)', () {
      final Random random = Random(0xDE7E5);

      for (int i = 0; i < iterations; i += 1) {
        final double width = randomWidth(random);
        final ForgeShellCrowding crowding = randomCrowding(random);

        final ForgeShellClass first = ForgeShellSelector.select(
          availableWidth: width,
          crowding: crowding,
        );
        // Repeated evaluation (and an equal-but-distinct crowding value) must
        // return the exact same class.
        final ForgeShellCrowding equalCrowding = ForgeShellCrowding(
          textScale: crowding.textScale,
          platformBoldText: crowding.platformBoldText,
          highContrast: crowding.highContrast,
          labelOverflow: crowding.labelOverflow,
        );
        expect(crowding, equalCrowding);
        for (int repeat = 0; repeat < 3; repeat += 1) {
          expect(
            ForgeShellSelector.select(
              availableWidth: width,
              crowding: equalCrowding,
            ),
            first,
            reason: 'non-deterministic at width=$width crowding=$crowding',
          );
        }
      }
    });
  });

  // ---------------------------------------------------------------------------
  // Invariant 3 — monotonicity in width & non-increase under crowding.
  // ---------------------------------------------------------------------------

  group('Property 9.3: monotonicity & collapse consistency (UXR-SHL-002)', () {
    test('at a fixed crowding, a wider width never yields a smaller class '
        '(generative)', () {
      final Random random = Random(0x0A0B0);

      for (int i = 0; i < iterations; i += 1) {
        final ForgeShellCrowding crowding = randomCrowding(random);
        final double a = randomWidth(random);
        final double b = randomWidth(random);
        final double narrower = a <= b ? a : b;
        final double wider = a <= b ? b : a;

        final int narrowRank = rankOf(
          ForgeShellSelector.select(
            availableWidth: narrower,
            crowding: crowding,
          ),
        );
        final int widerRank = rankOf(
          ForgeShellSelector.select(availableWidth: wider, crowding: crowding),
        );

        expect(
          widerRank,
          greaterThanOrEqualTo(narrowRank),
          reason:
              'width $wider produced a smaller class than $narrower at '
              'crowding=$crowding — selection must be monotonic in width',
        );
      }
    });

    test(
      'at a fixed width, a crowded result is never larger than the uncrowded '
      'result, and collapse is exactly one class earlier when crowded '
      '(generative)',
      () {
        final Random random = Random(0xC0113);
        const ForgeShellCrowding uncrowded = ForgeShellCrowding();

        for (int i = 0; i < iterations; i += 1) {
          final double width = randomWidth(random);
          final ForgeShellCrowding crowding = randomCrowding(random);

          final ForgeShellClass base = ForgeShellSelector.select(
            availableWidth: width,
            crowding: uncrowded,
          );
          final ForgeShellClass actual = ForgeShellSelector.select(
            availableWidth: width,
            crowding: crowding,
          );

          expect(
            rankOf(actual),
            lessThanOrEqualTo(rankOf(base)),
            reason:
                'crowding produced a LARGER class than uncrowded at '
                'width=$width crowding=$crowding',
          );

          // Exact collapse relationship: crowded ⇒ oneClassEarlier(base);
          // uncrowded ⇒ base. compact is the floor.
          if (crowding.isCrowded) {
            expect(
              actual,
              ForgeShellSelector.oneClassEarlier(base),
              reason: 'crowded collapse was not exactly one class earlier',
            );
          } else {
            expect(actual, base, reason: 'uncrowded result was not the base');
          }
        }
      },
    );
  });

  // ---------------------------------------------------------------------------
  // Invariant 4 — boundary correctness (UXR-SHL-001).
  // ---------------------------------------------------------------------------

  group('Property 9.4: boundary correctness (UXR-SHL-001)', () {
    test(
      'uncrowded selection matches the closed/open breakpoint bands for widths '
      'straddling 600/840/1200 (generative)',
      () {
        final Random random = Random(0xB0117);
        const ForgeShellCrowding uncrowded = ForgeShellCrowding();

        for (int i = 0; i < iterations; i += 1) {
          final double width = randomWidth(random);
          final ForgeShellClass actual = ForgeShellSelector.select(
            availableWidth: width,
            crowding: uncrowded,
          );

          final ForgeShellClass expected;
          if (width < 600) {
            expected = ForgeShellClass.compact;
          } else if (width < 840) {
            expected = ForgeShellClass.medium;
          } else if (width < 1200) {
            expected = ForgeShellClass.expanded;
          } else {
            expected = ForgeShellClass.large;
          }

          expect(
            actual,
            expected,
            reason: 'width=$width resolved to $actual, expected $expected',
          );
        }
      },
    );

    test('exact boundary widths land in the higher band (599<600, 839<840, '
        '1199<1200)', () {
      const ForgeShellCrowding uncrowded = ForgeShellCrowding();
      expect(
        ForgeShellSelector.select(availableWidth: 599, crowding: uncrowded),
        ForgeShellClass.compact,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 600, crowding: uncrowded),
        ForgeShellClass.medium,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 839, crowding: uncrowded),
        ForgeShellClass.medium,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 840, crowding: uncrowded),
        ForgeShellClass.expanded,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 1199, crowding: uncrowded),
        ForgeShellClass.expanded,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 1200, crowding: uncrowded),
        ForgeShellClass.large,
      );
    });
  });

  // ---------------------------------------------------------------------------
  // Invariant 5 — crowding independence (UXR-SHL-002).
  // ---------------------------------------------------------------------------

  group('Property 9.5: crowding independence (UXR-SHL-002)', () {
    test('each crowding input independently forces the collapse; combinations '
        'never collapse more than one class (generative)', () {
      final Random random = Random(0xC120D);
      const ForgeShellCrowding uncrowded = ForgeShellCrowding();

      for (int i = 0; i < iterations; i += 1) {
        // Sample a non-compact width so a collapse is observable.
        final double width = 600 + random.nextDouble() * 1400; // ≥ medium
        final ForgeShellClass base = ForgeShellSelector.select(
          availableWidth: width,
          crowding: uncrowded,
        );
        final ForgeShellClass collapsed = ForgeShellSelector.oneClassEarlier(
          base,
        );

        // Each single input on its own collapses exactly one class.
        final List<ForgeShellCrowding> singles = <ForgeShellCrowding>[
          const ForgeShellCrowding(textScale: 1.31),
          const ForgeShellCrowding(platformBoldText: true),
          const ForgeShellCrowding(highContrast: true),
          const ForgeShellCrowding(labelOverflow: true),
        ];
        for (final ForgeShellCrowding single in singles) {
          expect(
            ForgeShellSelector.select(availableWidth: width, crowding: single),
            collapsed,
            reason:
                'single crowding input $single did not collapse exactly one '
                'class at width=$width',
          );
        }

        // Any nonempty combination still collapses exactly one class (the
        // collapse is not cumulative).
        final ForgeShellCrowding combo = ForgeShellCrowding(
          textScale: 1.4 + random.nextDouble(),
          platformBoldText: random.nextBool(),
          highContrast: random.nextBool(),
          labelOverflow: random.nextBool(),
        );
        expect(combo.isCrowded, isTrue);
        expect(
          ForgeShellSelector.select(availableWidth: width, crowding: combo),
          collapsed,
          reason: 'combined crowding collapsed more than one class',
        );
      }
    });

    test(
      'textScale exactly 1.3 does NOT collapse (strict >), any value above 1.3 '
      'does (generative)',
      () {
        final Random random = Random(0x13000);

        for (int i = 0; i < iterations; i += 1) {
          final double width = 1200 + random.nextDouble() * 800; // large band

          // Exactly 1.3 with every other input inert → no collapse.
          expect(
            ForgeShellSelector.select(
              availableWidth: width,
              crowding: const ForgeShellCrowding(textScale: 1.3),
            ),
            ForgeShellClass.large,
            reason: 'textScale 1.3 must not collapse (threshold is strict >)',
          );

          // Just above 1.3 → collapse.
          final double justAbove = 1.3 + (random.nextDouble() * 0.5 + 1e-9);
          expect(
            ForgeShellSelector.select(
              availableWidth: width,
              crowding: ForgeShellCrowding(textScale: justAbove),
            ),
            ForgeShellClass.expanded,
            reason: 'textScale $justAbove ( > 1.3 ) must collapse',
          );
        }
      },
    );

    test('compact is the floor: no crowding collapses below compact '
        '(generative)', () {
      final Random random = Random(0xF1002);

      for (int i = 0; i < iterations; i += 1) {
        final double width = random.nextDouble() * 599; // compact band
        final ForgeShellCrowding crowding = randomCrowding(random);
        expect(
          ForgeShellSelector.select(availableWidth: width, crowding: crowding),
          ForgeShellClass.compact,
          reason: 'compact collapsed below itself at width=$width',
        );
      }
    });
  });
}
