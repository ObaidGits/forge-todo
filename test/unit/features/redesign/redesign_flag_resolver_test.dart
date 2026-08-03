import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_resolver.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/redesign_startup_override.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// Deterministic flag-resolution + coexistence unit tests for the
/// behavior-preserving rollout layer (`UXR-ROL-002`, `UXR-ROL-003`,
/// `UXR-ROL-004`).
///
/// **Validates: Requirements UXR-ROL-002, UXR-ROL-003, UXR-ROL-004**
void main() {
  final RedesignRoute today = RedesignRoute('/today');
  final RedesignRoute tasks = RedesignRoute('/tasks');
  final RedesignRoute notes = RedesignRoute('/notes');

  FoundryReleaseManifest manifest({
    Set<RedesignRoute> eligible = const <RedesignRoute>{},
    ReleaseChannel releaseDefault = ReleaseChannel.releaseDefault,
    int version = 1,
  }) => FoundryReleaseManifest(
    manifestVersion: version,
    preferenceSchemaVersion: 1,
    eligibleRoutes: eligible,
    releaseDefault: releaseDefault,
  );

  RedesignFlagState state({
    required FlagProvenance provenance,
    Set<RedesignRoute> enabled = const <RedesignRoute>{},
    int applied = 1,
  }) => RedesignFlagState(
    appliedVersion: applied,
    enabledRoutes: enabled,
    provenance: provenance,
  );

  group('FlagProvenance ↔ ReleaseChannel mapping', () {
    test('every provenance maps to its channel (total, 1:1)', () {
      expect(
        FlagProvenance.manifestDefault.channel,
        ReleaseChannel.releaseDefault,
      );
      expect(FlagProvenance.promoted.channel, ReleaseChannel.promoted);
      expect(
        FlagProvenance.userPinnedOldOnly.channel,
        ReleaseChannel.userPinnedOldOnly,
      );
      expect(FlagProvenance.preview.channel, ReleaseChannel.preview);
    });
  });

  group('dormant / behavior-preserving defaults', () {
    test('the checked-in manifest with old-only state resolves old shell', () {
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: FoundryReleaseManifest.checkedIn,
        state: RedesignFlagState.oldOnly,
      );
      expect(r.shellIsNew, isFalse);
      expect(r.newRoutes, isEmpty);
      expect(r.presentationFor(today), RoutePresentation.old);
    });
  });

  group('releaseDefault channel follows the manifest', () {
    test('a dormant releaseDefault manifest enables nothing', () {
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(eligible: <RedesignRoute>{today, tasks}),
        state: state(provenance: FlagProvenance.manifestDefault),
      );
      expect(r.shellIsNew, isFalse);
      expect(r.newRoutes, isEmpty);
    });

    test(
      'a promoted manifest default enables all eligible routes by default',
      () {
        final FlagResolution r = RedesignFlagResolver.resolve(
          manifest: manifest(
            eligible: <RedesignRoute>{today, tasks},
            releaseDefault: ReleaseChannel.promoted,
          ),
          // The stored routes are ignored for releaseDefault; the manifest wins.
          state: state(provenance: FlagProvenance.manifestDefault),
        );
        expect(r.shellIsNew, isTrue);
        expect(r.newRoutes, <RedesignRoute>{today, tasks});
        expect(r.presentationFor(today), RoutePresentation.newDesign);
        expect(r.presentationFor(notes), RoutePresentation.old); // not eligible
      },
    );
  });

  group('promoted channel = locally approved ∩ manifest eligibility', () {
    test('enables only stored routes that remain manifest-eligible', () {
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(eligible: <RedesignRoute>{today}),
        state: state(
          provenance: FlagProvenance.promoted,
          enabled: <RedesignRoute>{today, tasks},
        ),
      );
      // /today is eligible and enabled → new; /tasks is enabled but not
      // eligible → dropped (falls back to old).
      expect(r.newRoutes, <RedesignRoute>{today});
      expect(r.presentationFor(today), RoutePresentation.newDesign);
      expect(r.presentationFor(tasks), RoutePresentation.old);
    });

    test('an enabled route that is not eligible never turns on', () {
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(eligible: const <RedesignRoute>{}),
        state: state(
          provenance: FlagProvenance.promoted,
          enabled: <RedesignRoute>{today, tasks},
        ),
      );
      expect(r.shellIsNew, isFalse);
      expect(r.newRoutes, isEmpty);
    });
  });

  group('preview channel resolves like promoted for the selecting device', () {
    test('enables stored routes intersected with eligibility', () {
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(eligible: <RedesignRoute>{today, tasks}),
        state: state(
          provenance: FlagProvenance.preview,
          enabled: <RedesignRoute>{tasks},
        ),
      );
      expect(r.channel, ReleaseChannel.preview);
      expect(r.newRoutes, <RedesignRoute>{tasks});
    });

    test('preview is never a shipped manifest default', () {
      // A (mis)configured preview manifest default resolves dormant, not on.
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(
          eligible: <RedesignRoute>{today},
          releaseDefault: ReleaseChannel.preview,
        ),
        state: state(provenance: FlagProvenance.manifestDefault),
      );
      expect(r.shellIsNew, isFalse);
    });
  });

  group('userPinnedOldOnly always resolves old, never overwritten', () {
    test('pin forces old shell even when routes are eligible and enabled', () {
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(
          eligible: <RedesignRoute>{today, tasks},
          releaseDefault: ReleaseChannel.promoted,
        ),
        state: RedesignFlagState.pinnedOldOnly(appliedVersion: 3),
      );
      expect(r.userPinActive, isTrue);
      expect(r.shellIsNew, isFalse);
      expect(r.newRoutes, isEmpty);
      expect(r.presentationFor(today), RoutePresentation.old);
    });
  });

  group('ephemeral startup-argument override (UXR-ROL-004)', () {
    test('forces old-only for the run without touching the stored state', () {
      final RedesignFlagState stored = state(
        provenance: FlagProvenance.promoted,
        enabled: <RedesignRoute>{today},
      );
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(eligible: <RedesignRoute>{today}),
        state: stored,
        startupOverride: const RedesignStartupOverride(forceOldOnly: true),
      );
      expect(r.startupOverrideActive, isTrue);
      expect(r.shellIsNew, isFalse);
      expect(r.newRoutes, isEmpty);
      // The raw state is preserved unchanged for diagnostics.
      expect(r.rawState, stored);
      expect(r.rawState.enabledRoutes, <RedesignRoute>{today});
    });

    test('parses the classic-ui flag and its alias from arguments', () {
      expect(
        RedesignStartupOverride.fromArguments(<String>[
          '--other',
          RedesignStartupOverride.classicUiFlag,
        ]).forceOldOnly,
        isTrue,
      );
      expect(
        RedesignStartupOverride.fromArguments(<String>[
          RedesignStartupOverride.classicUiAlias,
        ]).forceOldOnly,
        isTrue,
      );
      expect(
        RedesignStartupOverride.fromArguments(const <String>[
          '--verbose',
        ]).forceOldOnly,
        isFalse,
      );
      expect(
        RedesignStartupOverride.fromArguments(const <String>[]).forceOldOnly,
        isFalse,
      );
    });
  });

  group('coexistence oracle (UXR-ROL-003)', () {
    test('only Old shell / New route is disallowed', () {
      expect(
        FlagResolution.isCoexistenceAllowed(
          shellIsNew: false,
          routeIsNew: false,
        ),
        isTrue, // Old/Old
      );
      expect(
        FlagResolution.isCoexistenceAllowed(
          shellIsNew: true,
          routeIsNew: false,
        ),
        isTrue, // New/Old
      );
      expect(
        FlagResolution.isCoexistenceAllowed(shellIsNew: true, routeIsNew: true),
        isTrue, // New/New
      );
      expect(
        FlagResolution.isCoexistenceAllowed(
          shellIsNew: false,
          routeIsNew: true,
        ),
        isFalse, // Old/New
      );
    });

    test('every resolver output satisfies the coexistence rule', () {
      final FlagResolution r = RedesignFlagResolver.resolve(
        manifest: manifest(
          eligible: <RedesignRoute>{today, tasks},
          releaseDefault: ReleaseChannel.promoted,
        ),
        state: state(provenance: FlagProvenance.manifestDefault),
      );
      for (final RedesignRoute route in <RedesignRoute>[today, tasks, notes]) {
        expect(
          FlagResolution.isCoexistenceAllowed(
            shellIsNew: r.shellIsNew,
            routeIsNew: r.isRouteNew(route),
          ),
          isTrue,
        );
      }
    });
  });

  group('determinism', () {
    test('identical inputs always yield an identical decision', () {
      final FoundryReleaseManifest m = manifest(
        eligible: <RedesignRoute>{today, tasks},
        releaseDefault: ReleaseChannel.promoted,
      );
      final RedesignFlagState s = state(
        provenance: FlagProvenance.promoted,
        enabled: <RedesignRoute>{today},
      );
      final FlagResolution a = RedesignFlagResolver.resolve(
        manifest: m,
        state: s,
      );
      final FlagResolution b = RedesignFlagResolver.resolve(
        manifest: m,
        state: s,
      );
      expect(a.shellIsNew, b.shellIsNew);
      expect(a.newRoutes, b.newRoutes);
      expect(a.channel, b.channel);
    });

    test(
      'fuzzed inputs never produce the disallowed Old-shell/New-route pairing '
      'and never enable an ineligible route (generative)',
      () {
        final Random random = Random(4242);
        final List<RedesignRoute> universe = <RedesignRoute>[
          today,
          tasks,
          notes,
        ];
        const List<FlagProvenance> provenances = FlagProvenance.values;
        const List<ReleaseChannel> channels = ReleaseChannel.values;

        Set<RedesignRoute> pick() =>
            universe.where((_) => random.nextBool()).toSet();

        for (int i = 0; i < 400; i += 1) {
          final Set<RedesignRoute> eligible = pick();
          final FoundryReleaseManifest m = manifest(
            eligible: eligible,
            releaseDefault: channels[random.nextInt(channels.length)],
          );
          final RedesignFlagState s = state(
            provenance: provenances[random.nextInt(provenances.length)],
            enabled: pick(),
          );
          final RedesignStartupOverride override = random.nextBool()
              ? const RedesignStartupOverride(forceOldOnly: true)
              : RedesignStartupOverride.none;

          final FlagResolution r = RedesignFlagResolver.resolve(
            manifest: m,
            state: s,
            startupOverride: override,
          );

          // No new route may ever appear under the old shell.
          for (final RedesignRoute route in universe) {
            expect(
              FlagResolution.isCoexistenceAllowed(
                shellIsNew: r.shellIsNew,
                routeIsNew: r.isRouteNew(route),
              ),
              isTrue,
              reason: 'coexistence violated for $route',
            );
          }
          // Only manifest-eligible routes are ever new.
          for (final RedesignRoute route in r.newRoutes) {
            expect(
              m.isEligible(route),
              isTrue,
              reason: 'ineligible route $route was enabled',
            );
          }
          // A pin or override always forces old-only.
          if (s.isUserPinnedOldOnly || override.forceOldOnly) {
            expect(r.shellIsNew, isFalse);
            expect(r.newRoutes, isEmpty);
          }
        }
      },
    );
  });
}
