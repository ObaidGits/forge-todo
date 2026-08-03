import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';

/// Unit coverage for the pure navigation-safety contracts (`UXR-IA-006`,
/// `UXR-IA-007`).
///
/// Covers Escape resolution, the pane-collapse/expand route transfer contract,
/// and the focus return-target resolution — the value semantics task 4.3's
/// `PaneHost` and the Tranche A editors consume.
///
/// **Validates: Requirements UXR-IA-006, UXR-IA-007**
void main() {
  group('resolveForgeEscape (UXR-IA-006)', () {
    test('closes the top transient surface first, before selection', () {
      expect(
        resolveForgeEscape(
          hasTransientSurface: true,
          hasClearableSelection: true,
        ),
        ForgeEscapeAction.closeTransientSurface,
      );
    });

    test('clears selection only when no transient surface is open', () {
      expect(
        resolveForgeEscape(
          hasTransientSurface: false,
          hasClearableSelection: true,
        ),
        ForgeEscapeAction.clearSelection,
      );
    });

    test('is ignored (never exits the app) when nothing to close or clear', () {
      expect(
        resolveForgeEscape(
          hasTransientSurface: false,
          hasClearableSelection: false,
        ),
        ForgeEscapeAction.ignore,
      );
    });
  });

  group('ForgePaneRoutes collapse/expand transfer (UXR-IA-006)', () {
    test('detail becomes the active route when a record is selected', () {
      const ForgePaneRoutes routes = ForgePaneRoutes(
        listRoute: '/notes',
        selectedDetailRoute: '/notes/01890f3e-7b8a-7cc2-8b34-123456789abc',
      );
      expect(
        routes.collapsedActiveRoute,
        '/notes/01890f3e-7b8a-7cc2-8b34-123456789abc',
      );
      expect(routes.hasSelection, isTrue);
    });

    test('list stays active when nothing is selected', () {
      const ForgePaneRoutes routes = ForgePaneRoutes(listRoute: '/notes');
      expect(routes.collapsedActiveRoute, '/notes');
      expect(routes.hasSelection, isFalse);
    });

    test('expanding a detail route returns the selection to the pane', () {
      final ForgePaneRoutes routes = ForgePaneRoutes.expanded(
        activeRoute: '/tasks/01890f3e-7b8a-7cc2-8b34-123456789abc',
        listRoute: '/tasks',
      );
      expect(
        routes.selectedDetailRoute,
        '/tasks/01890f3e-7b8a-7cc2-8b34-123456789abc',
      );
    });

    test('expanding the list route yields no selection', () {
      final ForgePaneRoutes routes = ForgePaneRoutes.expanded(
        activeRoute: '/tasks',
        listRoute: '/tasks',
      );
      expect(routes.selectedDetailRoute, isNull);
    });

    test('expanding an unrelated route yields no selection', () {
      final ForgePaneRoutes routes = ForgePaneRoutes.expanded(
        activeRoute: '/notes/abc',
        listRoute: '/tasks',
      );
      expect(routes.selectedDetailRoute, isNull);
    });

    test('collapse then expand round-trips a two-pane state', () {
      const ForgePaneRoutes original = ForgePaneRoutes(
        listRoute: '/notes',
        selectedDetailRoute: '/notes/01890f3e-7b8a-7cc2-8b34-123456789abc',
      );
      final ForgePaneRoutes restored = ForgePaneRoutes.expanded(
        activeRoute: original.collapsedActiveRoute,
        listRoute: original.listRoute,
      );
      expect(restored, original);
    });

    test('collapse then expand round-trips a no-selection state', () {
      const ForgePaneRoutes original = ForgePaneRoutes(listRoute: '/notes');
      final ForgePaneRoutes restored = ForgePaneRoutes.expanded(
        activeRoute: original.collapsedActiveRoute,
        listRoute: original.listRoute,
      );
      expect(restored, original);
    });
  });

  group('forgeResolveReturnTarget (UXR-IA-006)', () {
    testWidgets('returns to the invoker when it is still mounted', (
      WidgetTester tester,
    ) async {
      final FocusNode invoker = FocusNode(debugLabel: 'invoker');
      final FocusNode row = FocusNode(debugLabel: 'row');
      addTearDown(invoker.dispose);
      addTearDown(row.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: <Widget>[
                Focus(focusNode: invoker, child: const Text('invoker')),
                Focus(focusNode: row, child: const Text('row')),
              ],
            ),
          ),
        ),
      );

      expect(
        forgeResolveReturnTarget(invoker: invoker, nearestSurvivingRow: row),
        same(invoker),
      );
    });

    testWidgets(
      'falls back to the nearest surviving row when invoker is gone',
      (WidgetTester tester) async {
        final FocusNode row = FocusNode(debugLabel: 'row');
        addTearDown(row.dispose);
        // An invoker node that was never attached to the tree stands in for a
        // deleted control (its context is null).
        final FocusNode deletedInvoker = FocusNode(debugLabel: 'deleted');
        addTearDown(deletedInvoker.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Focus(focusNode: row, child: const Text('row')),
            ),
          ),
        );

        expect(
          forgeResolveReturnTarget(
            invoker: deletedInvoker,
            nearestSurvivingRow: row,
          ),
          same(row),
        );
      },
    );

    test('returns null when neither target survives', () {
      expect(
        forgeResolveReturnTarget(invoker: null, nearestSurvivingRow: null),
        isNull,
      );
    });
  });
}
