import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget coverage for the navigation-safety surfaces (`UXR-IA-006`,
/// `UXR-IA-007`): the dirty-draft back guard, heading focus on open, and the
/// non-truncating navigation label.
///
/// **Validates: Requirements UXR-IA-006, UXR-IA-007**
void main() {
  Widget wrap(Widget child) {
    return MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ForgeTheme.light(),
      home: child,
    );
  }

  group('ForgeDirtyDraftGuard back safety (UXR-IA-006)', () {
    testWidgets('back on a clean surface pops immediately', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          Navigator(
            onGenerateRoute: (RouteSettings settings) =>
                MaterialPageRoute<void>(
                  builder: (BuildContext context) => Scaffold(
                    body: Center(
                      child: ElevatedButton(
                        onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (BuildContext context) =>
                                const ForgeDirtyDraftGuard(
                                  isDirty: false,
                                  child: Scaffold(body: Text('editor')),
                                ),
                          ),
                        ),
                        child: const Text('open'),
                      ),
                    ),
                  ),
                ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('editor'), findsOneWidget);

      // A clean surface pops with no confirmation.
      final NavigatorState navigator = tester.state(
        find.byType(Navigator).last,
      );
      await navigator.maybePop();
      await tester.pumpAndSettle();

      expect(find.text('editor'), findsNothing);
      expect(find.text('open'), findsOneWidget);
    });

    testWidgets('back on a dirty surface asks before discarding, and Keep '
        'editing preserves the draft', (WidgetTester tester) async {
      await tester.pumpWidget(wrap(const _GuardHarness(startDirty: true)));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.text('editor'), findsOneWidget);

      // Attempt back: the guard intercepts and shows the confirmation.
      final NavigatorState navigator = tester.state(
        find.byType(Navigator).last,
      );
      await navigator.maybePop();
      await tester.pumpAndSettle();

      expect(find.text('Discard changes?'), findsOneWidget);

      // Keep editing: nothing is discarded and the editor remains.
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();

      expect(find.text('Discard changes?'), findsNothing);
      expect(find.text('editor'), findsOneWidget);
    });

    testWidgets('explicit Discard pops the route and runs onDiscard', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(wrap(const _GuardHarness(startDirty: true)));

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final NavigatorState navigator = tester.state(
        find.byType(Navigator).last,
      );
      await navigator.maybePop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(find.text('editor'), findsNothing);
      // The base route reflects that onDiscard ran before the pop.
      expect(find.text('discarded: true'), findsOneWidget);
    });
  });

  group('Escape does not discard edits (UXR-IA-006)', () {
    testWidgets('Escape closes the transient dialog without discarding the '
        'dirty draft', (WidgetTester tester) async {
      await tester.pumpWidget(
        wrap(const _GuardHarness(startDirty: true, showTransientButton: true)),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Open a transient surface (a dialog) over the dirty editor.
      await tester.tap(find.text('open dialog'));
      await tester.pumpAndSettle();
      expect(find.text('transient'), findsOneWidget);

      // Escape closes the transient surface only; the editor (and its dirty
      // draft) survive.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.text('transient'), findsNothing);
      expect(find.text('editor'), findsOneWidget);
    });
  });

  group('ForgeHeadingFocus (UXR-IA-006)', () {
    testWidgets('moves focus to the heading when opened', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          const Scaffold(
            body: ForgeHeadingFocus(
              debugLabel: 'page-heading',
              child: Text('Notes'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.binding.focusManager.primaryFocus?.debugLabel,
        'page-heading',
      );
    });

    testWidgets('marks the heading as a semantic header', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await tester.pumpWidget(
        wrap(const Scaffold(body: ForgeHeadingFocus(child: Text('Notes')))),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSemantics(find.text('Notes')),
        isSemantics(label: 'Notes', isHeader: true),
      );
      handle.dispose();
    });
  });

  group('forgeNavigationLabel integrity (UXR-IA-007)', () {
    testWidgets('renders visible text that wraps and never ellipsizes', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        wrap(
          Scaffold(
            body: SizedBox(width: 64, child: forgeNavigationLabel('Progress')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final Text label = tester.widget<Text>(find.text('Progress'));
      expect(label.overflow, TextOverflow.visible);
      expect(label.softWrap, isTrue);
      expect(label.maxLines, forgeNavigationLabelMaxLines);
    });
  });
}

/// A two-route harness whose second route is a [ForgeDirtyDraftGuard] editor.
///
/// The base route displays whether the editor's `onDiscard` ran, so a test can
/// assert the discard side effect fired even after the editor route has popped.
class _GuardHarness extends StatefulWidget {
  const _GuardHarness({
    required this.startDirty,
    this.showTransientButton = false,
  });

  final bool startDirty;
  final bool showTransientButton;

  @override
  State<_GuardHarness> createState() => _GuardHarnessState();
}

class _GuardHarnessState extends State<_GuardHarness> {
  bool _discarded = false;

  @override
  Widget build(BuildContext context) {
    return Navigator(
      onGenerateRoute: (RouteSettings settings) => MaterialPageRoute<void>(
        builder: (BuildContext context) => Scaffold(
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text('discarded: $_discarded'),
                ElevatedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) => _EditorRoute(
                        startDirty: widget.startDirty,
                        showTransientButton: widget.showTransientButton,
                        onDiscard: () => setState(() => _discarded = true),
                      ),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EditorRoute extends StatelessWidget {
  const _EditorRoute({
    required this.startDirty,
    required this.showTransientButton,
    required this.onDiscard,
  });

  final bool startDirty;
  final bool showTransientButton;
  final VoidCallback onDiscard;

  @override
  Widget build(BuildContext context) {
    return ForgeDirtyDraftGuard(
      isDirty: startDirty,
      onDiscard: onDiscard,
      child: Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Text('editor'),
              if (showTransientButton)
                ElevatedButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (BuildContext dialogContext) =>
                        const AlertDialog(content: Text('transient')),
                  ),
                  child: const Text('open dialog'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
