import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/pane_host.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';

/// `PaneHost` pane constants, minimum-driven appearance, collapse order,
/// clamped resize, ±16 dp divider stepping, and reset/restore
/// (`UXR-SHL-005`, `UXR-SHL-006`, `UXR-CMP-003`).
class _RecordingPaneIntents implements PaneHostIntents {
  final List<(PaneKind, double)> resizes = <(PaneKind, double)>[];
  final List<PaneKind> collapses = <PaneKind>[];
  int resets = 0;
  OpaqueRouteId? lastSelection;
  bool selectionChangedCalled = false;

  @override
  void resizeRequested(PaneKind pane, double logicalPixels) =>
      resizes.add((pane, logicalPixels));

  @override
  void resetWidths() => resets++;

  @override
  void collapsed(PaneKind pane) => collapses.add(pane);

  @override
  void selectionChanged(OpaqueRouteId? opaqueId) {
    selectionChangedCalled = true;
    lastSelection = opaqueId;
  }
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  double width = 1400,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, 600);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(body: child),
    ),
  );
}

PaneHost<String> _host(
  PaneHostViewState<String> state,
  PaneHostIntents intents,
) => PaneHost<String>(
  state: state,
  intents: intents,
  paneBuilder: (BuildContext context, String content) => Text(content),
);

void main() {
  group('Pane constants match design.md "Pane constants"', () {
    test('rail, sidebar, main, inspector, and padding tokens', () {
      expect(ForgePaneTokens.railCompact, 80);
      expect(ForgePaneTokens.railExtended, 216);
      expect(ForgePaneTokens.contextSidebarMin, 216);
      expect(ForgePaneTokens.contextSidebarDefault, 240);
      expect(ForgePaneTokens.contextSidebarMax, 288);
      expect(ForgePaneTokens.mainMin, 480);
      expect(ForgePaneTokens.inspectorMin, 288);
      expect(ForgePaneTokens.inspectorDefault, 320);
      expect(ForgePaneTokens.inspectorMax, 400);
      expect(ForgePaneTokens.outerPaddingCompact, 16);
      expect(ForgePaneTokens.outerPaddingMedium, 24);
      expect(ForgePaneTokens.outerPaddingLarge, 32);
    });

    test('divider is a 12 dp hit target, 1 dp line, 2 dp focus, ±16 step', () {
      expect(ForgePaneDividerTokens.hitWidth, 12);
      expect(ForgePaneDividerTokens.lineWidth, 1);
      expect(ForgePaneDividerTokens.focusLineWidth, 2);
      expect(ForgePaneDividerTokens.keyboardStep, 16);
    });
  });

  group('PaneWidths clamping and stepping (UXR-SHL-006)', () {
    test('constructor clamps context sidebar and inspector to bounds', () {
      final PaneWidths tooSmall = PaneWidths(contextSidebar: 0, inspector: 0);
      expect(tooSmall.contextSidebar, ForgePaneTokens.contextSidebarMin);
      expect(tooSmall.inspector, ForgePaneTokens.inspectorMin);

      final PaneWidths tooLarge = PaneWidths(
        contextSidebar: 9999,
        inspector: 9999,
      );
      expect(tooLarge.contextSidebar, ForgePaneTokens.contextSidebarMax);
      expect(tooLarge.inspector, ForgePaneTokens.inspectorMax);
    });

    test('defaults are the design default widths', () {
      expect(PaneWidths.defaults.contextSidebar, 240);
      expect(PaneWidths.defaults.inspector, 320);
      expect(PaneWidths.defaults.isDefault, isTrue);
    });

    test('stepped moves by ±16 dp and clamps at the bounds', () {
      const PaneWidths base = PaneWidths.defaults;
      expect(base.stepped(PaneKind.contextSidebar, 1).contextSidebar, 256);
      expect(base.stepped(PaneKind.contextSidebar, -1).contextSidebar, 224);
      // 240 + 4*16 = 304 -> clamped to the 288 max.
      expect(base.stepped(PaneKind.contextSidebar, 4).contextSidebar, 288);
      // 320 - 4*16 = 256 -> clamped to the 288 min.
      expect(base.stepped(PaneKind.inspector, -4).inspector, 288);
    });

    test('reset restores the defaults', () {
      final PaneWidths widened = PaneWidths(
        contextSidebar: 288,
        inspector: 400,
      );
      expect(widened.isDefault, isFalse);
      expect(widened.reset(), PaneWidths.defaults);
    });

    test('the main pane width is derived, not stored', () {
      expect(
        () => PaneWidths.defaults.widthOf(PaneKind.main),
        throwsArgumentError,
      );
    });
  });

  group('resolvePanes — minimum-driven appearance (UXR-SHL-005)', () {
    test('large shows all three panes only when every minimum fits', () {
      // rail 216 + main 480 + (216+12) + (288+12) = 1224.
      final PaneResolution atThreshold = resolvePanes(
        availableWidth: 1224,
        layout: ShellLayout.large,
        wantsContextSidebar: true,
        wantsInspector: true,
        railWidth: ForgePaneTokens.railExtended,
        railLabelsCollapsible: true,
      );
      expect(atThreshold.showContextSidebar, isTrue);
      expect(atThreshold.showInspector, isTrue);
      expect(atThreshold.secondaryPaneCount, 2);

      final PaneResolution justBelow = resolvePanes(
        availableWidth: 1223,
        layout: ShellLayout.large,
        wantsContextSidebar: true,
        wantsInspector: true,
        railWidth: ForgePaneTokens.railExtended,
        railLabelsCollapsible: true,
      );
      // The inspector minimum + main minimum no longer both hold, so the
      // inspector does not appear; the context sidebar still does.
      expect(justBelow.showInspector, isFalse);
      expect(justBelow.showContextSidebar, isTrue);
    });

    test(
      'a pane never appears if the 480 dp main minimum would be violated',
      () {
        // Enough for main + context but not with the inspector.
        final PaneResolution r = resolvePanes(
          availableWidth: 480 + 216 + 12 + 100,
          layout: ShellLayout.large,
          wantsContextSidebar: true,
          wantsInspector: true,
        );
        expect(r.showContextSidebar, isTrue);
        expect(r.showInspector, isFalse);
      },
    );
  });

  group('resolvePanes — collapse order (UXR-SHL-006)', () {
    test('inspector collapses before the context sidebar', () {
      // Fits context + main but not the inspector too.
      final PaneResolution r = resolvePanes(
        availableWidth: 480 + 216 + 12 + 50,
        layout: ShellLayout.large,
        wantsContextSidebar: true,
        wantsInspector: true,
      );
      expect(r.showInspector, isFalse, reason: 'inspector drops first');
      expect(r.showContextSidebar, isTrue);
    });

    test('context sidebar collapses after the inspector when still tight', () {
      // Only enough for the main minimum (+ its own space); both drop.
      final PaneResolution r = resolvePanes(
        availableWidth: 500,
        layout: ShellLayout.large,
        wantsContextSidebar: true,
        wantsInspector: true,
      );
      expect(r.showInspector, isFalse);
      expect(r.showContextSidebar, isFalse);
      expect(r.isSinglePane, isTrue);
    });

    test(
      'extended rail labels collapse before the single-pane route (large)',
      () {
        // 216 extended rail + 480 main = 696 does not fit; collapsing the rail to
        // 80 makes 80 + 480 = 560 fit. Panes are already dropped by then.
        final PaneResolution r = resolvePanes(
          availableWidth: 690,
          layout: ShellLayout.large,
          wantsContextSidebar: true,
          wantsInspector: true,
          railWidth: ForgePaneTokens.railExtended,
          railLabelsCollapsible: true,
        );
        expect(r.railLabelsCollapsed, isTrue);
        expect(r.railWidth, ForgePaneTokens.railCompact);
        expect(r.isSinglePane, isTrue);
      },
    );
  });

  group('resolvePanes — layout ceilings', () {
    test('compact and medium never host a persistent secondary/inspector', () {
      for (final ShellLayout layout in <ShellLayout>[
        ShellLayout.compact,
        ShellLayout.medium,
      ]) {
        final PaneResolution r = resolvePanes(
          availableWidth: 2000,
          layout: layout,
          wantsContextSidebar: true,
          wantsInspector: true,
        );
        expect(r.isSinglePane, isTrue, reason: '$layout is single-pane');
      }
    });

    test(
      'expanded hosts at most one secondary pane (inspector drops first)',
      () {
        final PaneResolution r = resolvePanes(
          availableWidth: 2000,
          layout: ShellLayout.expanded,
          wantsContextSidebar: true,
          wantsInspector: true,
        );
        expect(r.secondaryPaneCount, 1);
        expect(r.showContextSidebar, isTrue);
        expect(r.showInspector, isFalse);
      },
    );

    test('large hosts up to two secondary panes', () {
      final PaneResolution r = resolvePanes(
        availableWidth: 2000,
        layout: ShellLayout.large,
        wantsContextSidebar: true,
        wantsInspector: true,
      );
      expect(r.secondaryPaneCount, 2);
    });
  });

  group('PaneHost rendering (1/2/3 pane)', () {
    testWidgets('large renders three panes with landmark labels', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _host(
          const PaneHostViewState<String>(
            primary: 'MAIN',
            secondary: 'CONTEXT',
            inspector: 'INSPECT',
            layout: ShellLayout.large,
          ),
          _RecordingPaneIntents(),
        ),
      );
      expect(find.text('MAIN'), findsOneWidget);
      expect(find.text('CONTEXT'), findsOneWidget);
      expect(find.text('INSPECT'), findsOneWidget);
      expect(_hasLandmark(tester, 'Context'), isTrue);
      expect(_hasLandmark(tester, 'Main content'), isTrue);
      expect(_hasLandmark(tester, 'Inspector'), isTrue);
    });

    testWidgets('expanded renders two panes (no inspector)', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _host(
          const PaneHostViewState<String>(
            primary: 'MAIN',
            secondary: 'CONTEXT',
            inspector: 'INSPECT',
            layout: ShellLayout.expanded,
          ),
          _RecordingPaneIntents(),
        ),
        width: 1000,
      );
      expect(find.text('MAIN'), findsOneWidget);
      expect(find.text('CONTEXT'), findsOneWidget);
      expect(find.text('INSPECT'), findsNothing);
    });

    testWidgets('compact renders a single main pane', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        _host(
          const PaneHostViewState<String>(
            primary: 'MAIN',
            secondary: 'CONTEXT',
            inspector: 'INSPECT',
            layout: ShellLayout.compact,
          ),
          _RecordingPaneIntents(),
        ),
        width: 500,
      );
      expect(find.text('MAIN'), findsOneWidget);
      expect(find.text('CONTEXT'), findsNothing);
      expect(find.text('INSPECT'), findsNothing);
    });
  });

  group('PaneHost divider keyboard resize and reset (UXR-SHL-006)', () {
    testWidgets('arrow keys step the focused divider by ±16 dp (clamped)', (
      WidgetTester tester,
    ) async {
      final _RecordingPaneIntents intents = _RecordingPaneIntents();
      await _pump(
        tester,
        _host(
          const PaneHostViewState<String>(
            primary: 'MAIN',
            secondary: 'CONTEXT',
            inspector: 'INSPECT',
            layout: ShellLayout.large,
          ),
          intents,
        ),
      );

      // The dividers are the only focusable nodes; Tab focuses the first one
      // (the context-sidebar divider).
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(intents.resizes, isNotEmpty);
      // Growing the context sidebar right by one 16 dp step from 240 -> 256.
      expect(intents.resizes.last, (PaneKind.contextSidebar, 256.0));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      // Left from the 240 base -> 224 (each event is computed from view state,
      // which the recorder does not mutate).
      expect(intents.resizes.last, (PaneKind.contextSidebar, 224.0));
    });

    testWidgets('Home key requests the default widths (keyboard reset)', (
      WidgetTester tester,
    ) async {
      final _RecordingPaneIntents intents = _RecordingPaneIntents();
      await _pump(
        tester,
        _host(
          const PaneHostViewState<String>(
            primary: 'MAIN',
            secondary: 'CONTEXT',
            inspector: 'INSPECT',
            layout: ShellLayout.large,
          ),
          intents,
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pump();
      expect(intents.resets, 1);
    });

    testWidgets('double-tapping a divider restores the defaults', (
      WidgetTester tester,
    ) async {
      final _RecordingPaneIntents intents = _RecordingPaneIntents();
      await _pump(
        tester,
        _host(
          const PaneHostViewState<String>(
            primary: 'MAIN',
            secondary: 'CONTEXT',
            inspector: 'INSPECT',
            layout: ShellLayout.large,
          ),
          intents,
        ),
      );
      // Double-tap the first divider (just right of the context sidebar).
      final Offset dividerCenter = tester.getCenter(
        find.byType(GestureDetector).first,
      );
      await tester.tapAt(dividerCenter);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(dividerCenter);
      // Flush the double-tap recognizer's pending timer.
      await tester.pump(const Duration(milliseconds: 400));
      expect(intents.resets, 1);
    });
  });
}

bool _hasLandmark(WidgetTester tester, String label) => tester
    .widgetList<Semantics>(find.byType(Semantics))
    .any((Semantics s) => s.properties.label == label);
