import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_destination.dart';
import 'package:forge/app/navigation/forge_progress_subdestination.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_resolver.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/redesign_startup_override.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// Property 4: Route and callback safety.
///
/// > Existing route paths, opaque IDs, restoration scopes, `UriPolicy`, lock
/// > gating, and single-instance OAuth callback behavior remain valid across
/// > every flag state.
///
/// This is a generative property test following the established
/// generative-fixture convention in this repo (see
/// `redesign_flag_resolver_test.dart` and
/// `redesign_fail_closed_rollout_property_test.dart`): a fixed-seed [Random]
/// drives a wide space of routes (canonical + malformed + injection +
/// opaque-ID + non-opaque), every device-local flag state, and callback
/// argument vectors, and each generated case must satisfy the invariants.
///
/// The behavior-preserving rollout layer (`UXR-ROL-001`) gates **presentation
/// only**: it never changes what a route path *means*, whether an opaque ID is
/// valid, which routes `UriPolicy` admits, how a locked/unavailable
/// subdestination falls back, or how the single-instance desktop/OAuth callback
/// is admitted. The route/URI/lock/callback surfaces are pure functions that do
/// not take the flag state as an input; this property proves — across the full
/// space of flag states, including the ephemeral startup override — that their
/// results are identical to the flag-independent reference, so a route valid
/// under one flag state is valid under all (`UXR-ROL-001`, `UXR-IA-006`).
///
/// **Validates: Requirements UXR-ROL-001, UXR-IA-006**
void main() {
  const int iterations = 300;

  // ---------------------------------------------------------------------------
  // Generators (deterministic, fixed-seed)
  // ---------------------------------------------------------------------------

  /// A random RFC-9562 UUIDv7 (version nibble `7`, variant `8|9|a|b`), the sole
  /// opaque identifier shape `UriPolicy` admits.
  String uuidV7(Random random) {
    const String hexDigits = '0123456789abcdef';
    String hex(int count) => List<String>.generate(
      count,
      (_) => hexDigits[random.nextInt(16)],
    ).join();
    final String variant = '89ab'[random.nextInt(4)];
    return '${hex(8)}-${hex(4)}-7${hex(3)}-$variant${hex(3)}-${hex(12)}';
  }

  /// The canonical static routes the router and [UriPolicy] both accept.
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
    '/settings/appearance',
    '/settings/accessibility',
    '/settings/privacy',
    '/settings/areas',
    '/settings/notifications',
  ];

  /// A random canonical route: either a static route or an opaque-ID route with
  /// a freshly generated UUIDv7 in every id position.
  String randomCanonicalRoute(Random random) {
    switch (random.nextInt(12)) {
      case 0:
        return '/tasks/${uuidV7(random)}';
      case 1:
        return '/goals/${uuidV7(random)}';
      case 2:
        return '/goals/${uuidV7(random)}/roadmap';
      case 3:
        return '/learn/${uuidV7(random)}';
      case 4:
        return '/learn/${uuidV7(random)}/item/${uuidV7(random)}';
      case 5:
        return '/habits/${uuidV7(random)}';
      case 6:
        return '/notes/${uuidV7(random)}';
      case 7:
        return '/planner/${uuidV7(random)}';
      case 8:
        return '/focus/${uuidV7(random)}';
      case 9:
        return '/fitness/${uuidV7(random)}';
      case 10:
        return '/tasks/filter/${uuidV7(random)}';
      default:
        return staticRoutes[random.nextInt(staticRoutes.length)];
    }
  }

  /// Progress-owned route shapes (Goals / Learning / Habits), used for the
  /// last-safe-subdestination lock-gating invariant.
  String randomProgressRoute(Random random) {
    switch (random.nextInt(8)) {
      case 0:
        return '/goals';
      case 1:
        return '/goals/${uuidV7(random)}';
      case 2:
        return '/goals/${uuidV7(random)}/roadmap';
      case 3:
        return '/learn';
      case 4:
        return '/learn/${uuidV7(random)}';
      case 5:
        return '/learn/${uuidV7(random)}/item/${uuidV7(random)}';
      case 6:
        return '/habits';
      default:
        return '/habits/${uuidV7(random)}';
    }
  }

  const String garbageAlphabet =
      r'''abcdef0123456789/:,;=|-_. {}[]()<>!@#$%^&*"'\`~''';

  String randomGarbage(Random random, {int maxLen = 48}) {
    final int len = random.nextInt(maxLen);
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < len; i += 1) {
      buffer.write(garbageAlphabet[random.nextInt(garbageAlphabet.length)]);
    }
    return buffer.toString();
  }

  /// A raw inbound value that `UriPolicy.evaluateInbound` MUST reject:
  /// content-shaped identifiers, injection attempts, query content, wrong
  /// scheme/host, non-canonical encoding, oversized components, and pure
  /// garbage.
  String randomMalformedInbound(Random random) {
    switch (random.nextInt(15)) {
      case 0:
        // Content-shaped (non-opaque) identifier where an opaque id is required.
        return 'forge://app/notes/private-note-title';
      case 1:
        // Query content leak.
        return 'forge://app/search?query=${randomGarbage(random, maxLen: 12)}';
      case 2:
        // Duplicate query parameter.
        return 'forge://app/today?item=one&item=two';
      case 3:
        // Non-canonical percent-encoding of an otherwise-valid route.
        return 'forge://app/%74oday';
      case 4:
        // Untrusted inbound host (deny-by-default).
        return 'forge://evil/today';
      case 5:
        // Wrong scheme.
        return 'https://app/today';
      case 6:
        // Not-a-uuid in an id position.
        return 'forge://app/tasks/not-a-uuid-$random';
      case 7:
        // Embedded whitespace / injection.
        return 'forge://app/notes/rm -rf /';
      case 8:
        // Foreign scheme file path.
        return 'file:///tmp/${randomGarbage(random, maxLen: 12)}';
      case 9:
        // Oversized single path component (> maximumComponentBytes).
        return 'forge://app/${'a' * (260 + random.nextInt(64))}';
      case 10:
        // Oversized id component.
        return 'forge://app/tasks/${'b' * (300 + random.nextInt(128))}';
      case 11:
        // Path traversal.
        return 'forge://app/../etc/passwd';
      case 12:
        // Empty / whitespace.
        return random.nextBool() ? '' : '   ';
      case 13:
        // Unknown top-level route segment (disallowed route).
        return 'forge://app/${randomGarbage(random, maxLen: 10)}';
      default:
        return randomGarbage(random);
    }
  }

  /// The seven device-local flag states of the rollout layer, each resolved to
  /// its [FlagResolution]: the four named channels
  /// (`releaseDefault`, `promoted`, `preview`, `userPinnedOldOnly`), the
  /// emergency-rolled-back state, a `releaseDefault` manifest whose own default
  /// is `promoted` (the "new shell on by default" case), and the ephemeral
  /// packaged startup override. The [universe] is enabled/eligible so genuinely
  /// varied presentations are exercised.
  List<(String, FlagResolution)> flagStatesFor(
    Random random,
    Set<RedesignRoute> universe,
  ) {
    FoundryReleaseManifest manifest(ReleaseChannel releaseDefault) =>
        FoundryReleaseManifest(
          manifestVersion: 1 + random.nextInt(20),
          preferenceSchemaVersion: 1 + random.nextInt(3),
          eligibleRoutes: universe,
          releaseDefault: releaseDefault,
        );

    RedesignFlagState enabled(FlagProvenance provenance) => RedesignFlagState(
      appliedVersion: random.nextInt(20),
      enabledRoutes: universe,
      provenance: provenance,
    );

    final FoundryReleaseManifest dormant = manifest(
      ReleaseChannel.releaseDefault,
    );
    final FoundryReleaseManifest promotedDefault = manifest(
      ReleaseChannel.promoted,
    );

    return <(String, FlagResolution)>[
      (
        'releaseDefault-dormant',
        RedesignFlagResolver.resolve(
          manifest: dormant,
          state: RedesignFlagState.oldOnly,
        ),
      ),
      (
        'releaseDefault-promoted-manifest',
        RedesignFlagResolver.resolve(
          manifest: promotedDefault,
          state: RedesignFlagState(
            appliedVersion: random.nextInt(20),
            enabledRoutes: const <RedesignRoute>{},
            provenance: FlagProvenance.manifestDefault,
          ),
        ),
      ),
      (
        'promoted',
        RedesignFlagResolver.resolve(
          manifest: dormant,
          state: enabled(FlagProvenance.promoted),
        ),
      ),
      (
        'preview',
        RedesignFlagResolver.resolve(
          manifest: dormant,
          state: enabled(FlagProvenance.preview),
        ),
      ),
      (
        'userPinnedOldOnly',
        RedesignFlagResolver.resolve(
          manifest: promotedDefault,
          state: RedesignFlagState.pinnedOldOnly(
            appliedVersion: random.nextInt(20),
          ),
        ),
      ),
      (
        'emergencyRolledBack',
        RedesignFlagResolver.resolve(
          manifest: promotedDefault,
          state: enabled(FlagProvenance.emergencyRolledBack),
        ),
      ),
      (
        'ephemeralStartupOverride',
        RedesignFlagResolver.resolve(
          manifest: promotedDefault,
          state: enabled(FlagProvenance.promoted),
          startupOverride: const RedesignStartupOverride(forceOldOnly: true),
        ),
      ),
    ];
  }

  // ---------------------------------------------------------------------------
  // Invariant 1 — route paths and opaque IDs remain valid across flag states.
  // ---------------------------------------------------------------------------

  group('Property 4.1: routes & opaque IDs valid across flag states', () {
    test('a canonical route resolves the same destination and passes UriPolicy '
        'identically under every flag state (generative)', () {
      final Random random = Random(0x04A7E);
      final UriPolicy policy = UriPolicy();

      for (int i = 0; i < iterations; i += 1) {
        final String location = randomCanonicalRoute(random);
        final RedesignRoute route = RedesignRoute(location);

        // Flag-independent reference facts.
        final UriRejection? referenceValidity = policy.validateRouteLocation(
          location,
        );
        final ForgeDestination referenceDestination =
            ForgeDestination.forLocation(location);
        final UriPolicyDecision referenceInbound = policy.evaluateInbound(
          'forge://app$location',
        );

        // A canonical route is valid, resolves to a *real* owning destination
        // (never the unknown-route fallback via a missing map entry), and
        // route resolution agrees with UriPolicy validity.
        expect(
          referenceValidity,
          isNull,
          reason: 'canonical route $location was not accepted by UriPolicy',
        );
        final String firstSegment = location.split('/')[1];
        expect(
          forgeRouteDestinations.containsKey(firstSegment),
          isTrue,
          reason: 'no route→destination mapping for /$firstSegment',
        );
        expect(referenceInbound.allowed, isTrue);
        expect(referenceInbound.routeLocation, location);

        final Set<RedesignRoute> universe = <RedesignRoute>{route};
        final List<(String, FlagResolution)> states = flagStatesFor(
          random,
          universe,
        );

        for (final (String name, FlagResolution resolution) in states) {
          // The route path's validity and meaning never change with the flag
          // state (`UXR-ROL-001`): the pure route/URI surfaces yield exactly
          // the flag-independent reference under every state.
          expect(
            policy.validateRouteLocation(location),
            referenceValidity,
            reason: 'route validity changed under $name for $location',
          );
          expect(
            ForgeDestination.forLocation(location),
            referenceDestination,
            reason: 'destination changed under $name for $location',
          );
          expect(
            policy.evaluateInbound('forge://app$location').allowed,
            referenceInbound.allowed,
            reason: 'inbound admission changed under $name for $location',
          );

          // Opaque IDs stay opaque: every id-shaped segment is a UUIDv7 and
          // never content, under every flag state.
          for (final String segment in Uri.parse(location).pathSegments) {
            if (UriPolicy.isOpaqueId(segment)) {
              expect(
                RegExp(
                  r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}'
                  r'-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
                ).hasMatch(segment),
                isTrue,
              );
            }
          }

          // The rollout only ever changes *presentation*, and always within
          // the coexistence rule (no Old-shell/New-route pairing).
          expect(
            FlagResolution.isCoexistenceAllowed(
              shellIsNew: resolution.shellIsNew,
              routeIsNew: resolution.isRouteNew(route),
            ),
            isTrue,
            reason: 'coexistence violated under $name for $location',
          );
        }

        // The states genuinely vary presentation while validity stays fixed:
        // at least one state presents the route new and at least one old.
        final Set<bool> presentations = states
            .map(((String, FlagResolution) s) => s.$2.isRouteNew(route))
            .toSet();
        expect(presentations, <bool>{
          true,
          false,
        }, reason: 'flag states did not exercise both presentations');
      }
    });

    test('a non-opaque (content) identifier is rejected under every flag state '
        '(generative)', () {
      final Random random = Random(0x0C0DE);
      final UriPolicy policy = UriPolicy();

      for (int i = 0; i < iterations; i += 1) {
        // A content string in an id position is never opaque and never valid.
        final String content = 'note-${randomGarbage(random, maxLen: 10)}title';
        expect(UriPolicy.isOpaqueId(content), isFalse);

        final String location = '/notes/$content';
        final UriRejection? reference = policy.validateRouteLocation(location);
        expect(reference, isNotNull, reason: 'content id accepted: $location');

        final List<(String, FlagResolution)> states = flagStatesFor(
          random,
          <RedesignRoute>{RedesignRoute('/notes')},
        );
        for (final (String name, _) in states) {
          expect(
            policy.validateRouteLocation(location),
            reference,
            reason: 'content-id rejection changed under $name',
          );
        }
      }
    });
  });

  // ---------------------------------------------------------------------------
  // Invariant 2 — restoration scope stability.
  // ---------------------------------------------------------------------------

  group('Property 4.2: restoration scope stable across flag states', () {
    test('the restoration id derived from the route→destination map is stable '
        'across every flag state (generative)', () {
      final Random random = Random(0x2E570);

      for (int i = 0; i < iterations; i += 1) {
        final String location = randomCanonicalRoute(random);

        // The restoration id the router tags a route with is derived from the
        // single authoritative route→destination map (design.md "Single
        // authoritative route→destination map"): the owning destination.
        final ForgeDestination reference = ForgeDestination.forLocation(
          location,
        );
        final String referenceRestorationId = reference.name;

        final List<(String, FlagResolution)> states = flagStatesFor(
          random,
          <RedesignRoute>{RedesignRoute(location)},
        );
        for (final (String name, _) in states) {
          expect(
            ForgeDestination.forLocation(location).name,
            referenceRestorationId,
            reason: 'restoration id changed under $name for $location',
          );
        }
      }
    });
  });

  // ---------------------------------------------------------------------------
  // Invariant 3 — UriPolicy inbound admission.
  // ---------------------------------------------------------------------------

  group('Property 4.3: UriPolicy inbound invariant across flag states', () {
    test('canonical deep links are accepted and malformed/injection/oversized '
        'inputs rejected identically under every flag state (generative)', () {
      final Random random = Random(0x03117);
      final UriPolicy policy = UriPolicy();

      for (int i = 0; i < iterations; i += 1) {
        final String canonical = randomCanonicalRoute(random);
        final String malformedRaw = randomMalformedInbound(random);

        final UriPolicyDecision canonicalRef = policy.evaluateInbound(
          'forge://app$canonical',
        );
        final UriPolicyDecision malformedRef = policy.evaluateInbound(
          malformedRaw,
        );

        expect(canonicalRef.allowed, isTrue);
        expect(
          malformedRef.allowed,
          isFalse,
          reason: 'malformed input was admitted: "$malformedRaw"',
        );
        // A rejected input never echoes the raw value back.
        expect(malformedRef.canonicalUri, isNull);
        expect(malformedRef.routeLocation, isNull);

        final List<(String, FlagResolution)> states = flagStatesFor(
          random,
          <RedesignRoute>{RedesignRoute(canonical)},
        );
        for (final (String name, _) in states) {
          expect(
            policy.evaluateInbound('forge://app$canonical').allowed,
            canonicalRef.allowed,
            reason: 'canonical admission changed under $name',
          );
          expect(
            policy.evaluateInbound(malformedRaw).allowed,
            malformedRef.allowed,
            reason: 'malformed rejection changed under $name',
          );
        }
      }
    });
  });

  // ---------------------------------------------------------------------------
  // Invariant 4 — lock / maintenance gating preserved.
  // ---------------------------------------------------------------------------

  group('Property 4.4: lock gating preserved across flag states', () {
    test(
      'a locked / unavailable Progress subdestination falls back to /goals and '
      'an available one is preserved, identically under every flag state '
      '(generative)',
      () {
        final Random random = Random(0x10CCED);

        for (int i = 0; i < iterations; i += 1) {
          final String subdestination = randomProgressRoute(random);
          // Model the runtime gate: locked/deleted/unavailable/release-
          // inapplicable targets report unavailable and MUST fall back.
          final bool locked = random.nextBool();
          bool availability(String location) => !locked;

          final String reference = () {
            final ForgeProgressSubdestinationStore store =
                ForgeProgressSubdestinationStore();
            store.record(subdestination);
            return store.resolveDefault(isAvailable: availability);
          }();

          expect(
            reference,
            locked
                ? ForgeProgressSubdestinationStore.tableDefault
                : subdestination,
            reason: 'lock gating computed an unexpected reference default',
          );

          final List<(String, FlagResolution)> states = flagStatesFor(
            random,
            <RedesignRoute>{RedesignRoute(subdestination)},
          );
          for (final (String name, _) in states) {
            // A fresh store per flag state proves the fallback outcome depends
            // only on the lock state, never on the rollout flag.
            final ForgeProgressSubdestinationStore store =
                ForgeProgressSubdestinationStore();
            store.record(subdestination);
            expect(
              store.resolveDefault(isAvailable: availability),
              reference,
              reason: 'lock gating changed under $name for $subdestination',
            );
          }
        }
      },
    );
  });

  // ---------------------------------------------------------------------------
  // Invariant 5 — single-instance OAuth / desktop callback.
  // ---------------------------------------------------------------------------

  group('Property 4.5: single-instance callback across flag states', () {
    test(
      'evaluateDesktopArguments admits exactly one canonical inbound callback '
      'and rejects 0 or 2+ arguments, identically under every flag state '
      '(generative)',
      () {
        final Random random = Random(0x0A011);
        final UriPolicy policy = UriPolicy();

        for (int i = 0; i < iterations; i += 1) {
          final String canonical = randomCanonicalRoute(random);
          final String callback = 'forge://app$canonical';

          // Exactly one canonical inbound callback → admitted.
          final UriPolicyDecision single = policy.evaluateDesktopArguments(
            <String>[callback],
          );
          // Zero arguments → rejected (no single instance to route).
          final UriPolicyDecision none = policy.evaluateDesktopArguments(
            const <String>[],
          );
          // Two or more arguments → rejected (single-instance admits one only).
          final int extra = 1 + random.nextInt(3);
          final UriPolicyDecision many = policy.evaluateDesktopArguments(
            <String>[callback, ...List<String>.filled(extra, callback)],
          );

          expect(single.allowed, isTrue);
          expect(single.routeLocation, canonical);
          expect(none.allowed, isFalse);
          expect(none.rejection, UriRejection.unsupportedArgument);
          expect(many.allowed, isFalse);
          expect(many.rejection, UriRejection.unsupportedArgument);

          final List<(String, FlagResolution)> states = flagStatesFor(
            random,
            <RedesignRoute>{RedesignRoute(canonical)},
          );
          for (final (String name, _) in states) {
            expect(
              policy.evaluateDesktopArguments(<String>[callback]).allowed,
              isTrue,
              reason: 'single callback admission changed under $name',
            );
            expect(
              policy.evaluateDesktopArguments(const <String>[]).rejection,
              UriRejection.unsupportedArgument,
              reason: 'empty-argument rejection changed under $name',
            );
            expect(
              policy.evaluateDesktopArguments(<String>[
                callback,
                callback,
              ]).rejection,
              UriRejection.unsupportedArgument,
              reason: 'multi-argument rejection changed under $name',
            );
          }
        }
      },
    );

    test('a malformed single desktop argument is rejected under every flag '
        'state (generative)', () {
      final Random random = Random(0x0BAD1);
      final UriPolicy policy = UriPolicy();

      for (int i = 0; i < iterations; i += 1) {
        final String malformed = randomMalformedInbound(random);
        final UriPolicyDecision reference = policy.evaluateDesktopArguments(
          <String>[malformed],
        );
        expect(reference.allowed, isFalse);

        final List<(String, FlagResolution)> states = flagStatesFor(
          random,
          const <RedesignRoute>{},
        );
        for (final (String name, _) in states) {
          expect(
            policy.evaluateDesktopArguments(<String>[malformed]).allowed,
            isFalse,
            reason: 'malformed desktop argument admitted under $name',
          );
        }
      }
    });
  });

  // ---------------------------------------------------------------------------
  // Example anchors (fault-injection + canonical cases).
  // ---------------------------------------------------------------------------

  group('Property 4: example anchors', () {
    final UriPolicy policy = UriPolicy();
    const String taskId = '01890f3e-7b8a-7cc2-8b34-123456789abc';

    test('canonical opaque-ID deep link is admitted and content id is not', () {
      expect(
        policy.evaluateInbound('forge://app/tasks/$taskId').allowed,
        isTrue,
      );
      expect(
        policy.evaluateInbound('forge://app/notes/secret-title').rejection,
        UriRejection.invalidIdentifier,
      );
    });

    test(
      'More-owned and Search routes resolve to their canonical destination',
      () {
        expect(
          ForgeDestination.forLocation('/dashboard'),
          ForgeDestination.settings,
        );
        expect(
          ForgeDestination.forLocation('/account-sync'),
          ForgeDestination.settings,
        );
        expect(ForgeDestination.forLocation('/search'), ForgeDestination.today);
      },
    );

    test('single-instance rule: one canonical callback in, zero/two out', () {
      expect(
        policy.evaluateDesktopArguments(<String>['forge://app/today']).allowed,
        isTrue,
      );
      expect(
        policy.evaluateDesktopArguments(const <String>[]).rejection,
        UriRejection.unsupportedArgument,
      );
      expect(
        policy.evaluateDesktopArguments(<String>[
          'forge://app/today',
          'forge://app/tasks',
        ]).rejection,
        UriRejection.unsupportedArgument,
      );
    });
  });
}
