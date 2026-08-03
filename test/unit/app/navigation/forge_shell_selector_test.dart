import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/app/navigation/forge_shell_selector.dart';

/// Unit coverage for the deterministic four-state shell-class selection
/// algorithm (design.md "Adaptive shell algorithm").
///
/// The algorithm is a pure function of the available logical width (after safe
/// areas/hinges) and the crowding inputs:
///
/// ```text
/// base   = compact(<600) | medium(600–839) | expanded(840–1199) | large(≥1200)
/// layout = crowded ? oneClassEarlier(base) : base
/// oneClassEarlier: large→expanded, expanded→medium, medium→compact, compact→compact
/// crowded = textScale > 1.3 || platformBoldText || highContrast || labelOverflow
/// ```
///
/// **Validates: Requirements UXR-SHL-001, UXR-SHL-002, UXR-SHL-010**
void main() {
  const ForgeShellCrowding uncrowded = ForgeShellCrowding();

  group('baseClassFor — breakpoint boundaries (UXR-SHL-001)', () {
    test('below 600 is compact', () {
      expect(ForgeShellSelector.baseClassFor(0), ForgeShellClass.compact);
      expect(ForgeShellSelector.baseClassFor(320), ForgeShellClass.compact);
      expect(ForgeShellSelector.baseClassFor(599), ForgeShellClass.compact);
    });

    test('599 vs 600 is the compact→medium boundary', () {
      expect(ForgeShellSelector.baseClassFor(599), ForgeShellClass.compact);
      expect(ForgeShellSelector.baseClassFor(600), ForgeShellClass.medium);
    });

    test('600–839 is medium', () {
      expect(ForgeShellSelector.baseClassFor(600), ForgeShellClass.medium);
      expect(ForgeShellSelector.baseClassFor(720), ForgeShellClass.medium);
      expect(ForgeShellSelector.baseClassFor(839), ForgeShellClass.medium);
    });

    test('839 vs 840 is the medium→expanded boundary', () {
      expect(ForgeShellSelector.baseClassFor(839), ForgeShellClass.medium);
      expect(ForgeShellSelector.baseClassFor(840), ForgeShellClass.expanded);
    });

    test('840–1199 is expanded', () {
      expect(ForgeShellSelector.baseClassFor(840), ForgeShellClass.expanded);
      expect(ForgeShellSelector.baseClassFor(1024), ForgeShellClass.expanded);
      expect(ForgeShellSelector.baseClassFor(1199), ForgeShellClass.expanded);
    });

    test('1199 vs 1200 is the expanded→large boundary', () {
      expect(ForgeShellSelector.baseClassFor(1199), ForgeShellClass.expanded);
      expect(ForgeShellSelector.baseClassFor(1200), ForgeShellClass.large);
    });

    test('1200 and above is large', () {
      expect(ForgeShellSelector.baseClassFor(1200), ForgeShellClass.large);
      expect(ForgeShellSelector.baseClassFor(1920), ForgeShellClass.large);
    });
  });

  group('oneClassEarlier — collapse mapping (UXR-SHL-002)', () {
    test('collapses each class exactly one step, compact is the floor', () {
      expect(
        ForgeShellSelector.oneClassEarlier(ForgeShellClass.large),
        ForgeShellClass.expanded,
      );
      expect(
        ForgeShellSelector.oneClassEarlier(ForgeShellClass.expanded),
        ForgeShellClass.medium,
      );
      expect(
        ForgeShellSelector.oneClassEarlier(ForgeShellClass.medium),
        ForgeShellClass.compact,
      );
      expect(
        ForgeShellSelector.oneClassEarlier(ForgeShellClass.compact),
        ForgeShellClass.compact,
      );
    });
  });

  group('select — uncrowded resolves to the base class', () {
    test('each width band returns its base class', () {
      expect(
        ForgeShellSelector.select(availableWidth: 400, crowding: uncrowded),
        ForgeShellClass.compact,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 700, crowding: uncrowded),
        ForgeShellClass.medium,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 1000, crowding: uncrowded),
        ForgeShellClass.expanded,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 1400, crowding: uncrowded),
        ForgeShellClass.large,
      );
    });

    test('defaults to uncrowded when no crowding is supplied', () {
      expect(
        ForgeShellSelector.select(availableWidth: 1400),
        ForgeShellClass.large,
      );
    });
  });

  group('crowding inputs are independent (UXR-SHL-002)', () {
    // A large-width viewport (1400) collapses to expanded under each input.
    test('textScale > 1.3 alone collapses one class earlier', () {
      expect(
        ForgeShellSelector.select(
          availableWidth: 1400,
          crowding: const ForgeShellCrowding(textScale: 1.31),
        ),
        ForgeShellClass.expanded,
      );
    });

    test('textScale exactly 1.3 does NOT collapse (strict >)', () {
      expect(
        ForgeShellSelector.select(
          availableWidth: 1400,
          crowding: const ForgeShellCrowding(textScale: 1.3),
        ),
        ForgeShellClass.large,
      );
    });

    test('platform bold text alone collapses without any text scaling', () {
      expect(
        ForgeShellSelector.select(
          availableWidth: 1400,
          crowding: const ForgeShellCrowding(platformBoldText: true),
        ),
        ForgeShellClass.expanded,
      );
    });

    test('high contrast alone collapses without any text scaling', () {
      expect(
        ForgeShellSelector.select(
          availableWidth: 1400,
          crowding: const ForgeShellCrowding(highContrast: true),
        ),
        ForgeShellClass.expanded,
      );
    });

    test('label overflow alone collapses without any text scaling', () {
      expect(
        ForgeShellSelector.select(
          availableWidth: 1400,
          crowding: const ForgeShellCrowding(labelOverflow: true),
        ),
        ForgeShellClass.expanded,
      );
    });

    test('bold/high-contrast/overflow do not substitute for text scaling: '
        'text stays at 100% yet the class still collapses', () {
      const ForgeShellCrowding boldOnly = ForgeShellCrowding(
        platformBoldText: true,
      );
      expect(boldOnly.textScale, 1.0);
      expect(boldOnly.isCrowded, isTrue);
    });

    test('compact never collapses below compact under any crowding', () {
      expect(
        ForgeShellSelector.select(
          availableWidth: 320,
          crowding: const ForgeShellCrowding(
            textScale: 2.0,
            platformBoldText: true,
            highContrast: true,
            labelOverflow: true,
          ),
        ),
        ForgeShellClass.compact,
      );
    });
  });

  group('collapse across every boundary (UXR-SHL-002)', () {
    const ForgeShellCrowding crowded = ForgeShellCrowding(textScale: 2.0);

    test('large collapses to expanded', () {
      expect(
        ForgeShellSelector.select(availableWidth: 1200, crowding: crowded),
        ForgeShellClass.expanded,
      );
    });

    test('expanded collapses to medium', () {
      expect(
        ForgeShellSelector.select(availableWidth: 840, crowding: crowded),
        ForgeShellClass.medium,
      );
    });

    test('medium collapses to compact', () {
      expect(
        ForgeShellSelector.select(availableWidth: 600, crowding: crowded),
        ForgeShellClass.compact,
      );
    });
  });

  group('route invariance (UXR-SHL-001)', () {
    test('identical width + accessibility inputs always resolve to the same '
        'class regardless of how many times/order they are evaluated', () {
      const List<double> widths = <double>[
        320,
        599,
        600,
        839,
        840,
        1199,
        1200,
        1600,
      ];
      const List<ForgeShellCrowding> inputs = <ForgeShellCrowding>[
        ForgeShellCrowding(),
        ForgeShellCrowding(textScale: 1.5),
        ForgeShellCrowding(platformBoldText: true),
        ForgeShellCrowding(highContrast: true),
        ForgeShellCrowding(labelOverflow: true),
      ];
      for (final double width in widths) {
        for (final ForgeShellCrowding crowding in inputs) {
          final ForgeShellClass first = ForgeShellSelector.select(
            availableWidth: width,
            crowding: crowding,
          );
          final ForgeShellClass second = ForgeShellSelector.select(
            availableWidth: width,
            crowding: crowding,
          );
          expect(
            first,
            second,
            reason: 'width=$width crowding=$crowding must be deterministic',
          );
        }
      }
    });
  });

  group('tablet width→class mapping and split-view (UXR-SHL-010)', () {
    test('small tablet portrait (~600–839) resolves to medium', () {
      expect(
        ForgeShellSelector.select(availableWidth: 768, crowding: uncrowded),
        ForgeShellClass.medium,
      );
    });

    test('large tablet portrait (~840–1199) resolves to expanded', () {
      expect(
        ForgeShellSelector.select(availableWidth: 900, crowding: uncrowded),
        ForgeShellClass.expanded,
      );
    });

    test('tablet landscape (~1024–1365) resolves to expanded then large', () {
      expect(
        ForgeShellSelector.select(availableWidth: 1024, crowding: uncrowded),
        ForgeShellClass.expanded,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 1365, crowding: uncrowded),
        ForgeShellClass.large,
      );
    });

    test('split-view/multitasking uses the measured pane width and collapses '
        'gracefully to compact/medium', () {
      // A large tablet at 1200 handing a narrow third to Forge resolves by
      // the measured pane width, not the physical screen width.
      expect(
        ForgeShellSelector.select(availableWidth: 420, crowding: uncrowded),
        ForgeShellClass.compact,
      );
      expect(
        ForgeShellSelector.select(availableWidth: 700, crowding: uncrowded),
        ForgeShellClass.medium,
      );
    });

    test(
      'crowding collapses tablets one class earlier, same as other devices',
      () {
        // Large tablet portrait at 900 (expanded) with 200% text → medium.
        expect(
          ForgeShellSelector.select(
            availableWidth: 900,
            crowding: const ForgeShellCrowding(textScale: 2.0),
          ),
          ForgeShellClass.medium,
        );
      },
    );
  });

  group('ForgeShellCrowding value semantics', () {
    test('isCrowded is false only when every input is inert', () {
      expect(const ForgeShellCrowding().isCrowded, isFalse);
      expect(const ForgeShellCrowding(textScale: 1.0).isCrowded, isFalse);
      expect(const ForgeShellCrowding(textScale: 1.3).isCrowded, isFalse);
    });

    test('equal inputs are equal and share a hash code', () {
      const ForgeShellCrowding a = ForgeShellCrowding(
        textScale: 1.5,
        highContrast: true,
      );
      const ForgeShellCrowding b = ForgeShellCrowding(
        textScale: 1.5,
        highContrast: true,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });
  });
}
