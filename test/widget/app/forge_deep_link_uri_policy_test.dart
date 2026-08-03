import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/app_router.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/config/app_config.dart';
import 'package:forge/forge_app.dart';
import 'package:go_router/go_router.dart';

/// Deep-link safety coverage (`UXR-IA-006`): deep links preserve existing
/// opaque-ID routes and pass `UriPolicy` before navigation.
///
/// **Validates: Requirements UXR-IA-006**
void main() {
  const AppConfig config = AppConfig(
    environment: ForgeEnvironment.production,
    releaseChannel: ReleaseChannel.nightly,
    buildRevision: 'test-revision',
  );
  // A well-formed opaque (UUID v7) record id — the only thing a detail route
  // ever carries.
  const String opaqueId = '01890f3e-7b8a-7cc2-8b34-123456789abc';

  testWidgets('a valid opaque-ID deep link passes UriPolicy and opens', (
    WidgetTester tester,
  ) async {
    final GoRouter router = createForgeRouter(
      initialLocation: '/tasks/$opaqueId',
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ForgeApp(config: config, router: router));
    await tester.pumpAndSettle();

    // The opaque route resolves (no invalid-link error) and the opaque id is
    // never echoed into the visible chrome.
    expect(find.text('This link cannot be opened'), findsNothing);
    expect(find.text(opaqueId), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a deep link with a non-opaque id is gated before navigation', (
    WidgetTester tester,
  ) async {
    final GoRouter router = createForgeRouter(
      initialLocation: '/tasks/pick-up-groceries',
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ForgeApp(config: config, router: router));
    await tester.pumpAndSettle();

    // UriPolicy rejects the non-opaque identifier: the localized, non-reflective
    // error is shown and the rejected text is never echoed back.
    expect(find.text('This link cannot be opened'), findsOneWidget);
    expect(find.textContaining('pick-up-groceries'), findsNothing);
    expect(find.text('Return to The Forge'), findsOneWidget);
  });

  testWidgets('UriPolicy is the gate: a route the default allows but a strict '
      'policy rejects is blocked before navigation', (
    WidgetTester tester,
  ) async {
    // A policy with a tiny component budget rejects an otherwise valid opaque
    // id, proving the router consults UriPolicy rather than a hardcoded list.
    final GoRouter router = createForgeRouter(
      initialLocation: '/notes/$opaqueId',
      uriPolicy: UriPolicy(maximumComponentBytes: 4),
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(ForgeApp(config: config, router: router));
    await tester.pumpAndSettle();

    expect(find.text('This link cannot be opened'), findsOneWidget);
    expect(find.textContaining(opaqueId), findsNothing);
  });

  testWidgets('opaque-ID route validation matches UriPolicy directly', (
    WidgetTester tester,
  ) async {
    // The router-facing contract: validateRouteLocation admits opaque-ID routes
    // and rejects reflective/non-canonical ones, so deep links preserve opaque
    // routes and nothing else.
    final UriPolicy policy = UriPolicy();
    expect(policy.validateRouteLocation('/tasks/$opaqueId'), isNull);
    expect(policy.validateRouteLocation('/notes/$opaqueId'), isNull);
    expect(policy.validateRouteLocation('/tasks/pick-up-groceries'), isNotNull);
  });
}
