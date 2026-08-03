import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_group_navigator.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget coverage for the grouped-navigation switchers (`UXR-IA-004`).
///
/// Exercises per-class presentation, the full keyboard/position/focus
/// semantics of [ForgeGroupSwitcherView], heading focus on open, invoker focus
/// on cancel, and current-item position semantics, plus scaffold wiring that
/// activating Progress/More opens the appropriate switcher.
///
/// **Validates: Requirements UXR-IA-004**
void main() {
  Widget wrapView({
    required ForgeNavGroup group,
    required List<ForgeGroupItem> items,
    required String currentLocation,
    required ValueChanged<ForgeGroupItem> onSelect,
    required VoidCallback onCancel,
  }) {
    return MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ForgeTheme.light(),
      home: Scaffold(
        body: ForgeGroupSwitcherView(
          group: group,
          items: items,
          currentLocation: currentLocation,
          onSelect: onSelect,
          onCancel: onCancel,
        ),
      ),
    );
  }

  group('switcher view content and semantics (UXR-IA-004)', () {
    testWidgets('renders the group heading and every member label', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/today',
          onSelect: (_) {},
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Progress'), findsOneWidget);
      expect(find.text('Goals'), findsOneWidget);
      expect(find.text('Learning Resources'), findsOneWidget);
      expect(find.text('Habits'), findsOneWidget);
    });

    testWidgets('exposes current-item position semantics for each item', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/goals',
          onSelect: (_) {},
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      final List<String> values = _collectSemanticsValues(tester);
      expect(values, containsAll(<String>['1 of 3', '2 of 3', '3 of 3']));
      handle.dispose();
    });

    testWidgets('marks the current item as selected', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/goals',
          onSelect: (_) {},
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      final ListTile goalsTile = tester.widget<ListTile>(
        find.ancestor(of: find.text('Goals'), matching: find.byType(ListTile)),
      );
      expect(goalsTile.selected, isTrue);

      final ListTile habitsTile = tester.widget<ListTile>(
        find.ancestor(of: find.text('Habits'), matching: find.byType(ListTile)),
      );
      expect(habitsTile.selected, isFalse);
    });
  });

  group('keyboard and focus semantics (UXR-IA-004)', () {
    testWidgets('focus moves to the heading when the switcher opens', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/today',
          onSelect: (_) {},
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'ForgeGroupSwitcher.heading',
      );
    });

    testWidgets('End focuses the last item and Home focuses the first', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/today',
          onSelect: (_) {},
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pump();
      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'ForgeGroupSwitcher.item.2',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'ForgeGroupSwitcher.item.0',
      );
    });

    testWidgets('Arrow Down/Up move focus between items', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/today',
          onSelect: (_) {},
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'ForgeGroupSwitcher.item.1',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'ForgeGroupSwitcher.item.0',
      );
    });

    testWidgets('Enter activates the focused item', (
      WidgetTester tester,
    ) async {
      ForgeGroupItem? selected;
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/today',
          onSelect: (ForgeGroupItem item) => selected = item,
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(selected, ForgeGroupItem.habits);
    });

    testWidgets('Space activates the focused item', (
      WidgetTester tester,
    ) async {
      ForgeGroupItem? selected;
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/today',
          onSelect: (ForgeGroupItem item) => selected = item,
          onCancel: () {},
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();

      expect(selected, ForgeGroupItem.learningResources);
    });

    testWidgets('Escape requests cancel', (WidgetTester tester) async {
      bool cancelled = false;
      await tester.pumpWidget(
        wrapView(
          group: ForgeNavGroup.progress,
          items: ForgeNavGroup.progress.items(isLarge: false),
          currentLocation: '/today',
          onSelect: (_) {},
          onCancel: () => cancelled = true,
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(cancelled, isTrue);
    });
  });

  group('invoker focus on cancel (UXR-IA-004)', () {
    testWidgets('cancelling the switcher returns focus to the invoker', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          home: const _InvokerHarness(),
        ),
      );
      await tester.pumpAndSettle();

      // Focus the invoker, then open the switcher from it.
      await tester.tap(find.text('Open switcher'));
      await tester.pumpAndSettle();
      expect(find.text('Goals'), findsOneWidget);

      // Cancel via Escape; focus must return to the invoker button.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.text('Goals'), findsNothing);
      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'invoker-button',
      );
    });
  });

  group('scaffold wiring opens the switcher (UXR-IA-004)', () {
    GoRouter buildRouter({String initialLocation = '/today'}) {
      const List<String> routes = <String>[
        '/today',
        '/tasks',
        '/goals',
        '/learn',
        '/habits',
        '/notes',
        '/settings',
      ];
      return GoRouter(
        initialLocation: initialLocation,
        routes: <RouteBase>[
          ShellRoute(
            builder:
                (BuildContext context, GoRouterState state, Widget child) =>
                    ForgeScaffold(showMenuBar: false, child: child),
            routes: <RouteBase>[
              for (final String path in routes)
                GoRoute(
                  path: path,
                  builder: (BuildContext context, GoRouterState state) =>
                      const SizedBox.shrink(),
                ),
            ],
          ),
        ],
      );
    }

    Future<void> pumpCompact(WidgetTester tester, GoRouter router) async {
      tester.view.physicalSize = const Size(420, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          routerConfig: router,
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('re-activating the selected Progress group opens a sheet', (
      WidgetTester tester,
    ) async {
      // Progress is the selected destination (`/learn`); re-activating it opens
      // the switcher (`UXR-IA-004`), rather than resolving a default. The route
      // is `/learn` so the app-bar title ("Learn") does not collide with any of
      // the switcher member labels.
      final GoRouter router = buildRouter(initialLocation: '/learn');
      addTearDown(router.dispose);
      await pumpCompact(tester, router);

      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();

      // Modal bottom sheet lists the Progress members.
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Goals'), findsOneWidget);
      expect(find.text('Learning Resources'), findsOneWidget);
      expect(find.text('Habits'), findsOneWidget);
    });

    testWidgets('selecting a member from the switcher navigates to its route', (
      WidgetTester tester,
    ) async {
      final GoRouter router = buildRouter(initialLocation: '/learn');
      addTearDown(router.dispose);
      await pumpCompact(tester, router);

      // Re-activate Progress to open the switcher, then choose Habits.
      await tester.tap(find.text('Progress'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Habits'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(router.routerDelegate.currentConfiguration.uri.path, '/habits');
    });

    testWidgets('activating More on compact opens its switcher', (
      WidgetTester tester,
    ) async {
      final GoRouter router = buildRouter();
      addTearDown(router.dispose);
      await pumpCompact(tester, router);

      await tester.tap(find.text('More'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Planner'), findsOneWidget);
      expect(find.text('Focus'), findsOneWidget);
      expect(find.text('Dashboard'), findsOneWidget);
      expect(find.text('Account & Sync'), findsOneWidget);
      expect(find.text('Recovery'), findsOneWidget);
    });
  });
}

/// Collects every non-empty `SemanticsData.value` under the switcher view.
List<String> _collectSemanticsValues(WidgetTester tester) {
  final List<String> values = <String>[];
  void visit(SemanticsNode node) {
    final String value = node.getSemanticsData().value;
    if (value.isNotEmpty) {
      values.add(value);
    }
    node.visitChildren((SemanticsNode child) {
      visit(child);
      return true;
    });
  }

  visit(tester.getSemantics(find.byType(ForgeGroupSwitcherView)));
  return values;
}

/// A minimal host that mirrors the scaffold's invoker-focus-on-cancel behavior:
/// it captures the primary focus before opening the switcher and restores it
/// when the switcher is cancelled.
class _InvokerHarness extends StatefulWidget {
  const _InvokerHarness();

  @override
  State<_InvokerHarness> createState() => _InvokerHarnessState();
}

class _InvokerHarnessState extends State<_InvokerHarness> {
  final FocusNode _buttonFocus = FocusNode(debugLabel: 'invoker-button');

  @override
  void dispose() {
    _buttonFocus.dispose();
    super.dispose();
  }

  Future<void> _open(BuildContext context) async {
    _buttonFocus.requestFocus();
    final FocusNode? invoker = FocusManager.instance.primaryFocus;
    final ForgeGroupItem? selected = await showForgeGroupSwitcher(
      context,
      group: ForgeNavGroup.progress,
      presentation: ForgeGroupPresentation.modalSheet,
      isLarge: false,
      currentLocation: '/today',
    );
    if (selected == null) {
      invoker?.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: TextButton(
          focusNode: _buttonFocus,
          onPressed: () => _open(context),
          child: const Text('Open switcher'),
        ),
      ),
    );
  }
}
