/// Fitness deep links must survive the router's URI policy (R-FIT-001).
///
/// ## The bug this pins
///
/// Every routed path is validated by [UriPolicy] *before* its screen is
/// built. Two independent things went wrong at once:
///
/// 1. `/fitness/template/<id>` was never added to the policy's three-segment
///    allowlist, so tapping a workout plan was refused outright.
/// 2. Fitness minted its record ids as `fit-<micros>-<salt>`, which is not the
///    UUIDv7 shape the policy requires of an id segment — so even the
///    already-allowlisted `/fitness/<workoutId>` was refused. Opening a saved
///    workout had never worked.
///
/// Both surfaced to the user as the same thing: *"This link cannot be opened —
/// the link is invalid or is not allowed by Forge's privacy policy."* A privacy
/// message for the app's own link.
///
/// So this asserts the policy accepts the routes AND that the ids the app actually
/// generates satisfy it. Testing only the former would have left the second bug
/// in place.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/features/fitness/presentation/fitness_providers.dart';

void main() {
  final UriPolicy policy = UriPolicy();

  /// A representative UUIDv7.
  const String id = '0191f2c3-4d5e-7f80-8abc-1234567890ab';

  group('the policy admits fitness routes', () {
    test('a logged workout opens', () {
      expect(policy.validateRouteLocation('/fitness/$id'), isNull);
    });

    test('a workout plan opens', () {
      expect(policy.validateRouteLocation('/fitness/template/$id'), isNull);
    });

    test('the fitness list itself opens', () {
      expect(policy.validateRouteLocation('/fitness'), isNull);
    });
  });

  group('the policy still refuses what it should', () {
    test('a non-id workout segment is refused', () {
      // The original defect: a non-UUID id looks like an untrusted link.
      expect(
        policy.validateRouteLocation('/fitness/fit-1754000000000-9c1'),
        isNotNull,
      );
    });

    test('a non-id template segment is refused', () {
      expect(
        policy.validateRouteLocation('/fitness/template/not-an-id'),
        isNotNull,
      );
    });

    test('an unknown fitness sub-route is refused', () {
      // The allowlist must stay an allowlist: adding one path must not open the
      // namespace to anything under /fitness.
      expect(policy.validateRouteLocation('/fitness/exercise/$id'), isNotNull);
    });

    test('a deeper fitness path is refused', () {
      expect(
        policy.validateRouteLocation('/fitness/template/$id/edit'),
        isNotNull,
      );
    });
  });

  group('the ids the app generates are routable', () {
    test('a generated id matches the policy id shape', () {
      // Guards the real defect rather than a hand-written constant: if the mint
      // regresses to a non-UUID format, this fails even though the allowlist is
      // still correct.
      for (int i = 0; i < 200; i++) {
        final String generated = generateFitnessRecordId();
        expect(
          UriPolicy.isOpaqueId(generated),
          isTrue,
          reason: '"$generated" would be rejected by the router',
        );
        expect(
          policy.validateRouteLocation('/fitness/template/$generated'),
          isNull,
        );
      }
    });

    test('generated ids are unique across a burst', () {
      // Minted from a millisecond clock plus randomness; a collision would make
      // two workouts share a route.
      final Set<String> seen = <String>{};
      for (int i = 0; i < 500; i++) {
        seen.add(generateFitnessRecordId());
      }
      expect(seen, hasLength(500));
    });

    test('generated ids sort in creation order over time', () {
      // UUIDv7 is time-ordered; keeping that property means fitness ids sort
      // alongside ids minted elsewhere in the app.
      final String first = generateFitnessRecordId();
      final String later = generateFitnessRecordId(
        atMillis: DateTime.utc(2030).millisecondsSinceEpoch,
      );
      expect(first.compareTo(later), lessThan(0));
    });
  });
}
