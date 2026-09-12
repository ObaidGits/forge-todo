/// Every route the router validates must be admitted by the URI policy
/// (R-GEN-003, NFR-SEC-002).
///
/// ## Why this guard exists
///
/// `_route()` in the router runs `policy.validateRouteLocation` **before** it
/// builds a screen. A path that is not allowlisted is therefore replaced by
/// *"This link cannot be opened — the link is invalid or is not allowed by Forge's
/// privacy policy"*, with no error, no log, and no clue that a developer simply
/// forgot a list entry. The screen is unreachable while looking like a deliberate
/// security refusal.
///
/// It happened twice in one day: `/fitness/template/:id` and `/reset` were both
/// added as routes with no policy entry, so a workout plan and the entire
/// delete-and-reset surface were dead. Nothing failed — every test passed, because
/// no test connected the two lists.
///
/// This test is that connection. Adding a route without a policy entry now fails
/// here instead of in the user's hands.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/uri_policy.dart';

void main() {
  final UriPolicy policy = UriPolicy();

  /// A representative UUIDv7 id segment.
  const String id = '0191f2c3-4d5e-7f80-8abc-1234567890ab';

  /// Every location reachable through the policy-checked `_route()` helper, with
  /// `:param` segments filled in.
  ///
  /// Maintained by hand on purpose: the point is to state independently what the
  /// app claims to route, so a mismatch with the policy is caught. Deriving both
  /// sides from one source would make the test agree with itself.
  const List<String> policyCheckedRoutes = <String>[
    '/today',
    '/tasks',
    '/tasks/today',
    '/tasks/upcoming',
    '/tasks/completed',
    '/tasks/$id',
    '/tasks/filter/$id',
    '/goals',
    '/goals/$id',
    '/goals/$id/roadmap',
    '/habits',
    '/habits/$id',
    '/learn',
    '/learn/$id',
    '/learn/$id/item/$id',
    '/notes',
    '/notes/$id',
    '/planner',
    '/planner/$id',
    '/focus',
    '/focus/$id',
    '/fitness',
    '/fitness/$id',
    '/fitness/template/$id',
    '/insights',
    '/dashboard',
    '/search',
    '/settings',
    '/settings/appearance',
    '/account-sync',
    '/backup-export',
    '/recovery',
    '/reset',
  ];

  test('every policy-checked route is admitted', () {
    final List<String> rejected = <String>[
      for (final String route in policyCheckedRoutes)
        if (policy.validateRouteLocation(route) != null) route,
    ];

    expect(
      rejected,
      isEmpty,
      reason:
          'these routes exist but the URI policy refuses them, so their screens '
          'show "This link cannot be opened" instead of loading: $rejected',
    );
  });

  test('the allowlist is still an allowlist', () {
    // The guard above would also pass if the policy admitted everything. These
    // assert it still refuses what it should, so a lazy fix (allow all paths)
    // cannot satisfy this file.
    for (final String route in <String>[
      '/tasks/not-an-id',
      '/fitness/fit-1754000000000-9c1',
      '/fitness/template/not-an-id',
      '/fitness/exercise/$id',
      '/goals/$id/unknown',
      '/nope',
      '/settings/../secrets',
    ]) {
      expect(
        policy.validateRouteLocation(route),
        isNotNull,
        reason: '"$route" should be refused',
      );
    }
  });
}
