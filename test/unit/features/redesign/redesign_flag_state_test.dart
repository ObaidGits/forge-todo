import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/redesign_flag_store.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// Domain + codec unit tests for the dormant device-local rollback foundation
/// (`UXR-ROL-002`): the checked-in [FoundryReleaseManifest] and the atomic
/// device-local [RedesignFlagState], plus the fail-closed [RedesignFlagStateCodec].
///
/// **Validates: Requirements UXR-ROL-002**
void main() {
  group('RedesignRoute', () {
    test('accepts opaque route shapes and preserves the value', () {
      expect(RedesignRoute('/today').value, '/today');
      expect(RedesignRoute('/tasks/:taskId').value, '/tasks/:taskId');
      expect(
        RedesignRoute('/goals/:goalId/roadmap').value,
        '/goals/:goalId/roadmap',
      );
    });

    test('rejects non-route / delimiter-bearing / content-bearing values', () {
      expect(() => RedesignRoute('today'), throwsFormatException); // no slash
      expect(() => RedesignRoute('/a,b'), throwsFormatException); // comma
      expect(() => RedesignRoute('/a;b'), throwsFormatException); // semicolon
      expect(() => RedesignRoute(''), throwsFormatException);
    });

    test('tryParse returns null instead of throwing for invalid input', () {
      expect(RedesignRoute.tryParse('/today'), isNotNull);
      expect(RedesignRoute.tryParse('not a route'), isNull);
      expect(RedesignRoute.tryParse('/has,comma'), isNull);
    });

    test('value equality makes routes usable as set members', () {
      expect(RedesignRoute('/today'), RedesignRoute('/today'));
      final Set<RedesignRoute> routes = <RedesignRoute>{
        RedesignRoute('/today'),
        RedesignRoute('/today'),
      };
      expect(routes, hasLength(1));
    });
  });

  group('FoundryReleaseManifest', () {
    test('checked-in manifest is dormant and behavior-preserving', () {
      final FoundryReleaseManifest manifest = FoundryReleaseManifest.checkedIn;
      expect(manifest.manifestVersion, greaterThanOrEqualTo(1));
      expect(manifest.preferenceSchemaVersion, greaterThanOrEqualTo(1));
      expect(manifest.releaseDefault, ReleaseChannel.releaseDefault);
      // Phase 0 enables nothing: no route is eligible yet.
      expect(manifest.eligibleRoutes, isEmpty);
    });

    test('eligibility reflects the declared allowlist', () {
      final FoundryReleaseManifest manifest = FoundryReleaseManifest(
        manifestVersion: 2,
        preferenceSchemaVersion: 1,
        eligibleRoutes: <RedesignRoute>{RedesignRoute('/today')},
        releaseDefault: ReleaseChannel.promoted,
      );
      expect(manifest.isEligible(RedesignRoute('/today')), isTrue);
      expect(manifest.isEligible(RedesignRoute('/tasks')), isFalse);
    });

    test('eligibleRoutes is an unmodifiable snapshot', () {
      final FoundryReleaseManifest manifest = FoundryReleaseManifest(
        manifestVersion: 1,
        preferenceSchemaVersion: 1,
        eligibleRoutes: <RedesignRoute>{RedesignRoute('/today')},
        releaseDefault: ReleaseChannel.releaseDefault,
      );
      expect(
        () => manifest.eligibleRoutes.add(RedesignRoute('/tasks')),
        throwsUnsupportedError,
      );
    });

    test('rejects out-of-range versions', () {
      expect(
        () => FoundryReleaseManifest(
          manifestVersion: 0,
          preferenceSchemaVersion: 1,
          eligibleRoutes: const <RedesignRoute>{},
          releaseDefault: ReleaseChannel.releaseDefault,
        ),
        throwsArgumentError,
      );
      expect(
        () => FoundryReleaseManifest(
          manifestVersion: 1,
          preferenceSchemaVersion: 0,
          eligibleRoutes: const <RedesignRoute>{},
          releaseDefault: ReleaseChannel.releaseDefault,
        ),
        throwsArgumentError,
      );
    });

    test('value equality is order-independent for eligible routes', () {
      final FoundryReleaseManifest a = FoundryReleaseManifest(
        manifestVersion: 1,
        preferenceSchemaVersion: 1,
        eligibleRoutes: <RedesignRoute>{
          RedesignRoute('/today'),
          RedesignRoute('/tasks'),
        },
        releaseDefault: ReleaseChannel.releaseDefault,
      );
      final FoundryReleaseManifest b = FoundryReleaseManifest(
        manifestVersion: 1,
        preferenceSchemaVersion: 1,
        eligibleRoutes: <RedesignRoute>{
          RedesignRoute('/tasks'),
          RedesignRoute('/today'),
        },
        releaseDefault: ReleaseChannel.releaseDefault,
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });
  });

  group('RedesignFlagState', () {
    test('oldOnly default enables nothing (dormant / behavior-preserving)', () {
      final RedesignFlagState state = RedesignFlagState.oldOnly;
      expect(state.isOldOnly, isTrue);
      expect(state.enabledRoutes, isEmpty);
      expect(state.appliedVersion, 0);
      expect(state.provenance, FlagProvenance.manifestDefault);
    });

    test('records applied version, enabled allowlisted routes, provenance', () {
      final RedesignFlagState state = RedesignFlagState(
        appliedVersion: 3,
        enabledRoutes: <RedesignRoute>{RedesignRoute('/today')},
        provenance: FlagProvenance.promoted,
      );
      expect(state.appliedVersion, 3);
      expect(state.isRouteEnabled(RedesignRoute('/today')), isTrue);
      expect(state.isRouteEnabled(RedesignRoute('/tasks')), isFalse);
      expect(state.isOldOnly, isFalse);
      expect(state.provenance, FlagProvenance.promoted);
    });

    test('enabledRoutes is an unmodifiable snapshot', () {
      final RedesignFlagState state = RedesignFlagState(
        appliedVersion: 1,
        enabledRoutes: <RedesignRoute>{RedesignRoute('/today')},
        provenance: FlagProvenance.promoted,
      );
      expect(
        () => state.enabledRoutes.add(RedesignRoute('/tasks')),
        throwsUnsupportedError,
      );
    });

    test('rejects a negative applied version', () {
      expect(
        () => RedesignFlagState(
          appliedVersion: -1,
          enabledRoutes: const <RedesignRoute>{},
          provenance: FlagProvenance.manifestDefault,
        ),
        throwsArgumentError,
      );
    });

    test('copyWith replaces only the named fields', () {
      final RedesignFlagState base = RedesignFlagState(
        appliedVersion: 1,
        enabledRoutes: <RedesignRoute>{RedesignRoute('/today')},
        provenance: FlagProvenance.promoted,
      );
      final RedesignFlagState next = base.copyWith(appliedVersion: 2);
      expect(next.appliedVersion, 2);
      expect(next.enabledRoutes, base.enabledRoutes);
      expect(next.provenance, base.provenance);
    });
  });

  group('RedesignFlagStateCodec', () {
    test('round-trips a populated state exactly', () {
      final RedesignFlagState state = RedesignFlagState(
        appliedVersion: 7,
        enabledRoutes: <RedesignRoute>{
          RedesignRoute('/today'),
          RedesignRoute('/tasks/:taskId'),
        },
        provenance: FlagProvenance.promoted,
      );
      final RedesignFlagState decoded = RedesignFlagStateCodec.decode(
        RedesignFlagStateCodec.encode(state),
      );
      expect(decoded, state);
    });

    test('round-trips the old-only default', () {
      final RedesignFlagState decoded = RedesignFlagStateCodec.decode(
        RedesignFlagStateCodec.encode(RedesignFlagState.oldOnly),
      );
      expect(decoded, RedesignFlagState.oldOnly);
    });

    test('null and empty payloads fail closed to old-only', () {
      expect(RedesignFlagStateCodec.decode(null), RedesignFlagState.oldOnly);
      expect(RedesignFlagStateCodec.decode(''), RedesignFlagState.oldOnly);
    });

    test('unknown route/provenance tokens are dropped, not enabled', () {
      final RedesignFlagState decoded = RedesignFlagStateCodec.decode(
        'applied=2;provenance=made_up;routes=/today,not_a_route,/tasks',
      );
      // Unknown provenance falls back to manifestDefault; unknown route dropped.
      expect(decoded.provenance, FlagProvenance.manifestDefault);
      expect(decoded.enabledRoutes, <RedesignRoute>{
        RedesignRoute('/today'),
        RedesignRoute('/tasks'),
      });
      expect(decoded.appliedVersion, 2);
    });

    test('a negative applied token fails closed to 0', () {
      final RedesignFlagState decoded = RedesignFlagStateCodec.decode(
        'applied=-5;provenance=promoted;routes=',
      );
      expect(decoded.appliedVersion, 0);
    });

    test('arbitrary corrupt payloads never throw and never enable an '
        'unintended route (generative fail-closed fixture)', () {
      final Random random = Random(1103);
      const List<String> fragments = <String>[
        'applied=',
        'provenance=',
        'routes=',
        '/today',
        '/tasks',
        'promoted',
        'made_up',
        'not_a_route',
        ';',
        ',',
        '=',
        '{',
        '\u0000',
        '   ',
        '-1',
        '99999999999999999999',
        'applied=applied=applied',
      ];

      for (int i = 0; i < 300; i += 1) {
        final int parts = random.nextInt(10);
        final StringBuffer buffer = StringBuffer();
        for (int p = 0; p < parts; p += 1) {
          buffer.write(fragments[random.nextInt(fragments.length)]);
        }
        final String payload = buffer.toString();

        // Decode must never throw for any payload...
        final RedesignFlagState decoded = RedesignFlagStateCodec.decode(
          payload,
        );

        // ...applied version is always well-formed...
        expect(
          decoded.appliedVersion,
          greaterThanOrEqualTo(0),
          reason: 'payload="$payload" produced a negative applied version',
        );
        // ...and only genuinely valid, known route shapes are ever enabled.
        for (final RedesignRoute route in decoded.enabledRoutes) {
          expect(
            RedesignRoute.tryParse(route.value),
            isNotNull,
            reason: 'payload="$payload" enabled an invalid route',
          );
        }
      }
    });
  });

  group('InMemoryRedesignFlagStore', () {
    test('load returns old-only for an unknown profile', () async {
      final InMemoryRedesignFlagStore store = InMemoryRedesignFlagStore();
      final RedesignFlagState state = await store.load(ProfileId('p1'));
      expect(state, RedesignFlagState.oldOnly);
    });

    test('save then load round-trips and isolates per profile', () async {
      final InMemoryRedesignFlagStore store = InMemoryRedesignFlagStore();
      final ProfileId a = ProfileId('a');
      final ProfileId b = ProfileId('b');
      final RedesignFlagState custom = RedesignFlagState(
        appliedVersion: 1,
        enabledRoutes: <RedesignRoute>{RedesignRoute('/today')},
        provenance: FlagProvenance.promoted,
      );

      await store.save(a, custom);

      expect(await store.load(a), custom);
      expect(await store.load(b), RedesignFlagState.oldOnly);
    });
  });
}
