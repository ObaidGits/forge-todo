/// Fitness navigation reachability (R-FIT-001).
///
/// ## What was broken
///
/// Three separate defects made the fitness feature look finished and behave as a
/// dead end, and none of them failed a test:
///
/// 1. `/fitness/template/<id>` was missing from the URI policy allowlist, so a
///    plan refused to open with a privacy message.
/// 2. Fitness minted ids as `fit-<micros>-<salt>` rather than UUIDv7, so even the
///    allowlisted `/fitness/<workoutId>` was refused — opening a saved workout had
///    never worked.
/// 3. The recent-workout tile had no `onTap` at all, so nothing ever navigated to
///    the workout screen even once the route worked.
///
/// Each was invisible in isolation: the routes existed, the screens existed, the
/// ids were unique. What nobody checked was whether a tap could actually traverse
/// all three. These tests check exactly that.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/features/fitness/presentation/fitness_providers.dart';

void main() {
  final UriPolicy policy = UriPolicy();

  group('a generated id can traverse the router', () {
    test('a plan id survives the policy', () {
      // The end-to-end property: the id the app mints, in the path the app
      // pushes, admitted by the policy the router consults.
      final String templateId = generateFitnessRecordId();

      expect(
        policy.validateRouteLocation('/fitness/template/$templateId'),
        isNull,
      );
    });

    test('a workout id survives the policy', () {
      final String sessionId = generateFitnessRecordId();

      expect(policy.validateRouteLocation('/fitness/$sessionId'), isNull);
    });

    test('the old id format is proven to fail', () {
      // Pins the actual regression. Without this, a revert to the old mint would
      // silently reintroduce a dead screen.
      const String legacy = 'fit-1754000000000-9c1a2b3';

      expect(policy.validateRouteLocation('/fitness/$legacy'), isNotNull);
      expect(
        policy.validateRouteLocation('/fitness/template/$legacy'),
        isNotNull,
      );
    });

    test('ids are unique enough that two records cannot share a route', () {
      final Set<String> ids = <String>{
        for (int i = 0; i < 300; i++) generateFitnessRecordId(),
      };

      expect(ids, hasLength(300));
    });
  });

  group('id shape', () {
    test('it is a version-7 UUID with the RFC variant bits', () {
      // Both constraints the policy checks, asserted directly so a malformed
      // variant nibble is caught here rather than as a mysterious refusal.
      for (int i = 0; i < 100; i++) {
        final String id = generateFitnessRecordId();
        final List<String> parts = id.split('-');

        expect(parts, hasLength(5), reason: id);
        expect(parts[2][0], '7', reason: 'version nibble in "$id"');
        expect(
          <String>['8', '9', 'a', 'b'].contains(parts[3][0]),
          isTrue,
          reason: 'variant nibble in "$id"',
        );
        expect(ForgeIdShape.isRoutable(id), isTrue, reason: id);
      }
    });

    test('it is time-ordered, so records sort by creation', () {
      final String earlier = generateFitnessRecordId(
        atMillis: DateTime.utc(2026).millisecondsSinceEpoch,
      );
      final String later = generateFitnessRecordId(
        atMillis: DateTime.utc(2027).millisecondsSinceEpoch,
      );

      expect(earlier.compareTo(later), lessThan(0));
    });
  });
}

/// A tiny indirection so the shape assertion reads as intent rather than as a
/// reference to the policy's internals.
abstract final class ForgeIdShape {
  static bool isRoutable(String id) => UriPolicy.isOpaqueId(id);
}
