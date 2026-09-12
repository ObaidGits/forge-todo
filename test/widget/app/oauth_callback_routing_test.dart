import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/app_router.dart';

/// OAuth callback links must never be routed as navigation.
///
/// The regression this guards: signing in with Google launches the system
/// browser, so Forge is **already running** when the redirect returns. Android
/// redelivers `forge://auth/callback?code=…` as a new intent, Flutter pushes it
/// through `didPushRouteInformation`, and go_router tries to match it as a route.
/// It does not match, so the user was shown "This link cannot be opened — the link
/// is invalid or is not allowed by Forge's privacy policy" on top of a sign-in
/// that was actually in progress.
///
/// `overridePlatformDefaultLocation` covers only the cold start, which is why the
/// earlier desktop fix did not help here: desktop resolves the redirect in-process
/// through a loopback listener and never produces a deep link at all.
///
/// [isForgeAuthCallbackLocation] is the decision the router's `onException` makes,
/// so it is tested directly.
///
/// **Validates: Requirements R-SYNC-001, R-SEC-005**
void main() {
  group('isForgeAuthCallbackLocation', () {
    test('recognises the success callback', () {
      expect(
        isForgeAuthCallbackLocation(
          Uri.parse('forge://auth/callback?code=abc123&state=xyz'),
        ),
        isTrue,
      );
    });

    test('recognises an error callback', () {
      // A denied consent must also be stepped over, not shown as a bad link.
      expect(
        isForgeAuthCallbackLocation(
          Uri.parse('forge://auth/callback?error=access_denied'),
        ),
        isTrue,
      );
    });

    test('recognises a path-only warm-start push', () {
      // Some hosts deliver the intent with scheme and host already consumed.
      expect(isForgeAuthCallbackLocation(Uri.parse('/callback')), isTrue);
    });

    test('does not claim the widget deep link', () {
      // Widget links are real navigation and must keep reaching the router.
      expect(
        isForgeAuthCallbackLocation(Uri.parse('forge://widget/task/abc')),
        isFalse,
      );
    });

    test('does not claim ordinary app routes', () {
      expect(isForgeAuthCallbackLocation(Uri.parse('/today')), isFalse);
      expect(isForgeAuthCallbackLocation(Uri.parse('/account-sync')), isFalse);
      expect(isForgeAuthCallbackLocation(Uri.parse('/invalid-link')), isFalse);
    });

    test('does not claim an unrelated scheme or host', () {
      expect(
        isForgeAuthCallbackLocation(Uri.parse('https://example.com/callback')),
        isFalse,
      );
      expect(
        isForgeAuthCallbackLocation(Uri.parse('forge://app/today')),
        isFalse,
      );
    });
  });

  test('the invalid-link route is a real route, not only an error builder', () {
    // `onException` sends a genuinely bad link here. It has to be routable, or
    // the router would fall through and the two cases could not be told apart.
    expect(forgeInvalidLinkRoute, '/invalid-link');
  });
}
