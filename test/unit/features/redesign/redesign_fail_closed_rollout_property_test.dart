import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/redesign_flag_store.dart';
import 'package:forge/features/redesign/application/redesign_rollout_service.dart';
import 'package:forge/features/redesign/domain/emergency_rollback.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_resolver.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/redesign_startup_override.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// Property 10: Fail-closed rollout.
///
/// > A corrupt/unknown flag payload resolves to old-only for that start, a user
/// > pin is never overwritten, and rollback changes presentation only.
///
/// This is a generative property test that follows the established
/// generative-fixture convention in this repo (see
/// `redesign_flag_resolver_test.dart`): a fixed-seed [Random] drives a wide
/// space of manifests, stored states, corrupt payloads, provenances, and
/// startup overrides, and every generated case must satisfy the invariant.
///
/// It proves three fail-closed invariants across that space:
///
///   1. Any corrupt/unknown/malformed/null/empty stored payload decodes and
///      resolves to old-only and never enables a new route (`UXR-ROL-002`),
///      while preserving diagnosable raw state.
///   2. A user pin (`userPinnedOldOnly`) is never silently overwritten across
///      resolution, channel writes, emergency rollback, and manifest migration
///      (`UXR-ROL-002`, `UXR-ROL-004`).
///   3. Emergency rollback (and the rollout layer as a whole) changes
///      presentation only — never a schema downgrade, never a content
///      migration, never an opaque route/record/draft (`UXR-ROL-001`,
///      `UXR-ROL-005`).
///
/// **Validates: Requirements UXR-ROL-001, UXR-ROL-002, UXR-ROL-004, UXR-ROL-005**
void main() {
  // ---------------------------------------------------------------------------
  // Generators (deterministic, fixed-seed)
  // ---------------------------------------------------------------------------

  const int iterations = 500;

  // A small universe of well-formed opaque route shapes plus generated ones.
  const List<String> baseRouteShapes = <String>[
    '/today',
    '/tasks',
    '/tasks/upcoming',
    '/tasks/:taskId',
    '/notes',
    '/search',
    '/goals',
    '/planner',
    '/focus',
    '/dashboard',
    '/account-sync',
    '/recovery',
  ];

  /// A random well-formed route. Never contains the `,`/`;` codec delimiters,
  /// so it can round-trip through the codec.
  RedesignRoute randomRoute(Random random) {
    final String base = baseRouteShapes[random.nextInt(baseRouteShapes.length)];
    if (random.nextBool()) {
      return RedesignRoute(base);
    }
    // Occasionally append an opaque id-shaped segment (still valid, still
    // delimiter-free) to widen the route space.
    final int suffix = random.nextInt(1 << 20);
    return RedesignRoute('$base/$suffix');
  }

  Set<RedesignRoute> randomRouteSet(Random random, {int max = 5}) {
    final int count = random.nextInt(max + 1);
    final Set<RedesignRoute> routes = <RedesignRoute>{};
    for (int i = 0; i < count; i += 1) {
      routes.add(randomRoute(random));
    }
    return routes;
  }

  FoundryReleaseManifest randomManifest(Random random) {
    const List<ReleaseChannel> channels = ReleaseChannel.values;
    return FoundryReleaseManifest(
      manifestVersion: 1 + random.nextInt(50),
      preferenceSchemaVersion: 1 + random.nextInt(5),
      eligibleRoutes: randomRouteSet(random, max: 6),
      releaseDefault: channels[random.nextInt(channels.length)],
    );
  }

  RedesignFlagState randomState(Random random) {
    const List<FlagProvenance> provenances = FlagProvenance.values;
    return RedesignFlagState(
      appliedVersion: random.nextInt(50),
      enabledRoutes: randomRouteSet(random, max: 6),
      provenance: provenances[random.nextInt(provenances.length)],
    );
  }

  // Clearly-bogus provenance/channel tokens: none of these equals a recognized
  // `wire`, so `fromWireOrNull` returns null and the codec falls back to the
  // safe `manifestDefault` provenance. This keeps every generated payload
  // genuinely corrupt/unknown (it can never recover a *promoting* channel).
  const List<String> bogusTokens = <String>[
    'PROMOTED',
    'promote',
    'new_shell',
    'enable_everything',
    'release',
    'default',
    '???',
    '',
    '💥',
    'user_pinned', // truncated — not the real wire
    'promoted_all_routes',
    '0xDEADBEEF',
  ];

  const String garbageAlphabet =
      r'''abcdef0123456789/:,;=|-_. {}[]()<>!@#$%^&*"'\`~💥🔥''';

  String randomGarbage(Random random, {int maxLen = 64}) {
    final int len = random.nextInt(maxLen);
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < len; i += 1) {
      buffer.write(garbageAlphabet[random.nextInt(garbageAlphabet.length)]);
    }
    return buffer.toString();
  }

  /// Produces a genuinely corrupt/unknown/malformed stored payload (or null).
  ///
  /// Deliberately never emits a recognized *promoting* provenance wire
  /// (`promoted`/`preview`) paired with routes, so the codec can only ever
  /// decode these to the safe `manifestDefault` default — exactly the
  /// fail-closed obligation under test. Content-shaped and injection-shaped
  /// garbage is included to prove no delimiter/content can break out of a
  /// field.
  String? randomCorruptPayload(Random random) {
    switch (random.nextInt(11)) {
      case 0:
        return null;
      case 1:
        return '';
      case 2:
        return randomGarbage(random);
      case 3:
        // Truncated / partial encoding.
        return 'applied=${randomGarbage(random, maxLen: 8)}';
      case 4:
        // Wrong delimiters (`:` and `|` instead of `=`/`;`).
        return 'applied:${random.nextInt(9)}|provenance:'
            '${bogusTokens[random.nextInt(bogusTokens.length)]}';
      case 5:
        // Unknown provenance token + otherwise well-formed shape.
        final Set<RedesignRoute> routes = randomRouteSet(random, max: 3);
        return 'applied=${random.nextInt(9)};'
            'provenance=${bogusTokens[random.nextInt(bogusTokens.length)]};'
            'routes=${routes.map((RedesignRoute r) => r.value).join(',')}';
      case 6:
        // Invalid route shapes / injection attempt in the routes field.
        return 'applied=3;provenance='
            '${bogusTokens[random.nextInt(bogusTokens.length)]};'
            'routes=not a route,rm -rf /,;drop table settings;,'
            'search text with spaces,${randomGarbage(random, maxLen: 12)}';
      case 7:
        // Negative / non-numeric applied version.
        return 'applied=-${random.nextInt(999)};provenance='
            '${bogusTokens[random.nextInt(bogusTokens.length)]};routes=';
      case 8:
        // Content-shaped payload (as if a note body leaked into the field).
        return 'Remember to buy milk; call mom, then finish the report.';
      case 9:
        // Duplicated / conflicting keys.
        return 'provenance=${bogusTokens[random.nextInt(bogusTokens.length)]};'
            'applied=1;applied=2;routes=/today;routes=/tasks';
      default:
        // Structurally valid keys, all values garbage.
        return 'applied=${randomGarbage(random, maxLen: 6)};'
            'provenance=${randomGarbage(random, maxLen: 6)};'
            'routes=${randomGarbage(random, maxLen: 20)}';
    }
  }

  RedesignStartupOverride randomOverride(Random random) => random.nextBool()
      ? const RedesignStartupOverride(forceOldOnly: true)
      : RedesignStartupOverride.none;

  final ProfileId profile = ProfileId('profile-under-test');

  // ---------------------------------------------------------------------------
  // Invariant 1 — corrupt/unknown/malformed/null/empty payload fails closed.
  // ---------------------------------------------------------------------------

  group('Property 10.1: corrupt payload resolves old-only (UXR-ROL-002)', () {
    test('null and empty payloads decode to the exact old-only default', () {
      expect(RedesignFlagStateCodec.decode(null), RedesignFlagState.oldOnly);
      expect(RedesignFlagStateCodec.decode(''), RedesignFlagState.oldOnly);
    });

    test(
      'every generated corrupt payload fails closed and never enables a route '
      'beyond the manifest baseline (generative)',
      () {
        final Random random = Random(0xC0FFEE);

        for (int i = 0; i < iterations; i += 1) {
          final String? raw = randomCorruptPayload(random);
          final FoundryReleaseManifest manifest = randomManifest(random);

          // Decoding is total and never throws.
          final RedesignFlagState decoded = RedesignFlagStateCodec.decode(raw);

          // A corrupt/unknown payload can never recover a promoting provenance:
          // it always falls back to the safe manifest-default origin.
          expect(
            decoded.provenance,
            FlagProvenance.manifestDefault,
            reason: 'corrupt payload recovered a non-default provenance: $raw',
          );

          final FlagResolution resolved = RedesignFlagResolver.resolve(
            manifest: manifest,
            state: decoded,
            rawStoredValue: raw,
          );

          // The payload contributes nothing: it resolves exactly as the
          // behavior-preserving old-only baseline does under the same manifest.
          final FlagResolution baseline = RedesignFlagResolver.resolve(
            manifest: manifest,
            state: RedesignFlagState.oldOnly,
          );
          expect(
            resolved.shellIsNew,
            baseline.shellIsNew,
            reason: 'corrupt payload changed shell selection: $raw',
          );
          expect(
            resolved.newRoutes,
            baseline.newRoutes,
            reason: 'corrupt payload changed the new-route set: $raw',
          );

          // Whatever routes it recovered, none is ever outside eligibility.
          for (final RedesignRoute route in resolved.newRoutes) {
            expect(manifest.isEligible(route), isTrue);
          }

          // Diagnosable raw state is preserved (UXR-ROL-002).
          expect(resolved.rawStoredValue, raw);
        }
      },
    );

    test(
      'under a dormant (non-promoting) manifest a corrupt payload is strictly '
      'old-only (generative)',
      () {
        final Random random = Random(0x0DDBA11);
        const List<ReleaseChannel> dormantDefaults = <ReleaseChannel>[
          ReleaseChannel.releaseDefault,
          ReleaseChannel.preview,
          ReleaseChannel.userPinnedOldOnly,
          ReleaseChannel.emergencyRolledBack,
        ];

        for (int i = 0; i < iterations; i += 1) {
          final String? raw = randomCorruptPayload(random);
          final FoundryReleaseManifest manifest = FoundryReleaseManifest(
            manifestVersion: 1 + random.nextInt(20),
            preferenceSchemaVersion: 1,
            eligibleRoutes: randomRouteSet(random, max: 6),
            releaseDefault:
                dormantDefaults[random.nextInt(dormantDefaults.length)],
          );

          final FlagResolution resolved = RedesignFlagResolver.resolve(
            manifest: manifest,
            state: RedesignFlagStateCodec.decode(raw),
            startupOverride: randomOverride(random),
          );

          expect(
            resolved.shellIsNew,
            isFalse,
            reason: 'corrupt payload enabled the new shell: $raw',
          );
          expect(
            resolved.newRoutes,
            isEmpty,
            reason: 'corrupt payload enabled a new route: $raw',
          );
        }
      },
    );
  });

  // ---------------------------------------------------------------------------
  // Invariant 2 — a user pin is never silently overwritten.
  // ---------------------------------------------------------------------------

  group('Property 10.2: user pin is never overwritten (UXR-ROL-004)', () {
    test('a pin resolves old-only under any manifest, override, and manifest '
        'migration (generative)', () {
      final Random random = Random(0x50FA);

      for (int i = 0; i < iterations; i += 1) {
        final RedesignFlagState pin = RedesignFlagState.pinnedOldOnly(
          appliedVersion: random.nextInt(50),
        );

        // "Manifest migration": resolve the same pin against two arbitrary
        // manifest versions — the pin must resolve old-only for both.
        final FoundryReleaseManifest before = randomManifest(random);
        final FoundryReleaseManifest after = randomManifest(random);

        for (final FoundryReleaseManifest manifest in <FoundryReleaseManifest>[
          before,
          after,
        ]) {
          final FlagResolution resolved = RedesignFlagResolver.resolve(
            manifest: manifest,
            state: pin,
            startupOverride: randomOverride(random),
          );
          expect(resolved.userPinActive, isTrue);
          expect(resolved.shellIsNew, isFalse);
          expect(resolved.newRoutes, isEmpty);
          expect(resolved.channel, ReleaseChannel.userPinnedOldOnly);
        }
      }
    });

    test('a pinned device survives an arbitrary sequence of write intents '
        '(generative)', () async {
      final Random random = Random(0xBADF00D);

      for (int i = 0; i < 120; i += 1) {
        final InMemoryRedesignFlagStore store = InMemoryRedesignFlagStore();
        final RedesignRolloutService service = RedesignRolloutService(
          store,
          manifest: randomManifest(random),
        );

        // Pin the device via the atomic Use-previous-interface action.
        await service.usePreviousInterface(profile);
        expect(await service.isPinnedToPreviousInterface(profile), isTrue);

        // Fire a random sequence of operations that must NOT clear the pin.
        final int ops = 1 + random.nextInt(6);
        for (int op = 0; op < ops; op += 1) {
          switch (random.nextInt(4)) {
            case 0:
              // Emergency rollback must return the pin unchanged.
              final EmergencyRollbackOutcome outcome = await service
                  .emergencyRollback(
                    profile,
                    timing: random.nextBool()
                        ? RollbackTiming.sameSessionSafeFrame
                        : RollbackTiming.nextStartup,
                  );
              expect(outcome.userPinPreserved, isTrue);
              expect(outcome.nextState.isUserPinnedOldOnly, isTrue);
            case 1:
              // Applying a non-pin channel state must be refused.
              await expectLater(
                service.applyChannelState(
                  profile,
                  randomState(
                    random,
                  ).copyWith(provenance: FlagProvenance.promoted),
                ),
                throwsA(isA<StateError>()),
              );
            case 2:
              // Leaving the pin without explicit opt-in must be refused.
              await expectLater(
                service.leavePreviousInterface(profile, confirmedByUser: false),
                throwsA(isA<StateError>()),
              );
            default:
              // Resolving for a start never mutates the stored pin.
              final FlagResolution resolved = await service.resolveForStart(
                profile,
              );
              expect(resolved.shellIsNew, isFalse);
          }

          // After every operation the durable state is still the user pin.
          expect(await service.isPinnedToPreviousInterface(profile), isTrue);
        }

        // The pin only leaves through explicit user opt-in.
        await service.leavePreviousInterface(profile, confirmedByUser: true);
        expect(await service.isPinnedToPreviousInterface(profile), isFalse);
      }
    });

    test('EmergencyRollback.rollBackState returns a pin unchanged', () {
      final RedesignFlagState pin = RedesignFlagState.pinnedOldOnly(
        appliedVersion: 7,
      );
      expect(EmergencyRollback.rollBackState(pin), pin);
    });
  });

  // ---------------------------------------------------------------------------
  // Invariant 3 — rollback changes presentation only.
  // ---------------------------------------------------------------------------

  group('Property 10.3: rollback changes presentation only (UXR-ROL-005)', () {
    test('emergency rollback never downgrades schema or migrates content, and '
        'only ever weakens toward old-only (generative)', () {
      final Random random = Random(0xF00DCAFE);
      final List<LifeAreaId?> areaChoices = <LifeAreaId?>[
        null,
        LifeAreaId('area-work'),
        LifeAreaId('area-personal'),
        LifeAreaId('area-health'),
      ];

      for (int i = 0; i < iterations; i += 1) {
        final RedesignFlagState current = randomState(random);
        final RollbackTiming timing = random.nextBool()
            ? RollbackTiming.sameSessionSafeFrame
            : RollbackTiming.nextStartup;
        final LifeAreaId? parentAreaId =
            areaChoices[random.nextInt(areaChoices.length)];
        final LifeAreaId? draftAreaId =
            areaChoices[random.nextInt(areaChoices.length)];
        final LifeAreaId? sessionAreaId =
            areaChoices[random.nextInt(areaChoices.length)];

        final EmergencyRollbackOutcome outcome = EmergencyRollback.apply(
          current: current,
          timing: timing,
          parentAreaId: parentAreaId,
          draftAreaId: draftAreaId,
          sessionExplicitAreaId: sessionAreaId,
        );

        // Presentation-only guarantees: no schema downgrade, no content
        // migration, panes collapse.
        expect(outcome.schemaDowngraded, isFalse);
        expect(outcome.contentMigrated, isFalse);
        expect(outcome.panesCollapsed, isTrue);

        // Never a schema downgrade: the applied version is preserved.
        expect(outcome.nextState.appliedVersion, current.appliedVersion);

        if (current.isUserPinnedOldOnly) {
          // A pin is preserved verbatim.
          expect(outcome.nextState, current);
          expect(outcome.userPinPreserved, isTrue);
        } else {
          // Otherwise the route flags are disabled (weaken toward old-only)
          // and the origin becomes the re-promotable emergency-rollback mark.
          expect(outcome.nextState.enabledRoutes, isEmpty);
          expect(
            outcome.nextState.provenance,
            FlagProvenance.emergencyRolledBack,
          );
          expect(outcome.userPinPreserved, isFalse);
        }

        // The rolled-back state always resolves old-only against any manifest
        // (route flags are disabled before shell selection).
        final FlagResolution resolved = RedesignFlagResolver.resolve(
          manifest: randomManifest(random),
          state: outcome.nextState,
        );
        if (!current.isUserPinnedOldOnly) {
          expect(resolved.shellIsNew, isFalse);
          expect(resolved.newRoutes, isEmpty);
        }

        // The creation area holds only an opaque id drawn from the inputs
        // (or null) — it never fabricates or carries content.
        final LifeAreaId? resolvedArea = outcome.creationArea.areaId;
        if (resolvedArea != null) {
          expect(
            <LifeAreaId?>[
              parentAreaId,
              draftAreaId,
              sessionAreaId,
            ].contains(resolvedArea),
            isTrue,
            reason: 'rollback invented a creation area id',
          );
        }

        // The session context survives only a same-session safe-frame
        // rollback (UXR-ROL-005).
        expect(
          outcome.creationAreaContextSurvived,
          timing == RollbackTiming.sameSessionSafeFrame,
        );
      }
    });

    test('creation-area resolution is deterministic (generative)', () {
      final Random random = Random(0x1234ABCD);
      final List<LifeAreaId?> areaChoices = <LifeAreaId?>[
        null,
        LifeAreaId('a1'),
        LifeAreaId('a2'),
      ];

      for (int i = 0; i < 200; i += 1) {
        final RollbackTiming timing = random.nextBool()
            ? RollbackTiming.sameSessionSafeFrame
            : RollbackTiming.nextStartup;
        final LifeAreaId? parent =
            areaChoices[random.nextInt(areaChoices.length)];
        final LifeAreaId? draft =
            areaChoices[random.nextInt(areaChoices.length)];
        final LifeAreaId? session =
            areaChoices[random.nextInt(areaChoices.length)];

        final CreationAreaResolution a = EmergencyRollback.resolveCreationArea(
          timing: timing,
          parentAreaId: parent,
          draftAreaId: draft,
          sessionExplicitAreaId: session,
        );
        final CreationAreaResolution b = EmergencyRollback.resolveCreationArea(
          timing: timing,
          parentAreaId: parent,
          draftAreaId: draft,
          sessionExplicitAreaId: session,
        );
        expect(a, b);
      }
    });

    test('the full rollout resolution is deterministic across the fuzzed space '
        '(generative)', () {
      final Random random = Random(0xDECAFBAD);
      for (int i = 0; i < iterations; i += 1) {
        final FoundryReleaseManifest manifest = randomManifest(random);
        final RedesignFlagState state = randomState(random);
        final RedesignStartupOverride override = randomOverride(random);

        final FlagResolution a = RedesignFlagResolver.resolve(
          manifest: manifest,
          state: state,
          startupOverride: override,
        );
        final FlagResolution b = RedesignFlagResolver.resolve(
          manifest: manifest,
          state: state,
          startupOverride: override,
        );
        expect(a.shellIsNew, b.shellIsNew);
        expect(a.newRoutes, b.newRoutes);
        expect(a.channel, b.channel);
        // Coexistence holds for every resolver output (UXR-ROL-003).
        for (final RedesignRoute route in manifest.eligibleRoutes) {
          expect(
            FlagResolution.isCoexistenceAllowed(
              shellIsNew: a.shellIsNew,
              routeIsNew: a.isRouteNew(route),
            ),
            isTrue,
          );
        }
      }
    });
  });
}
