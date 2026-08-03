import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/features/home/presentation/widgets/task_action_row.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget tests for Today's task row (`B7`, `B8`, `B9`).
///
/// **Validates: Requirements UXR-CMP-004, NFR-A11Y-003, UXR-TKN-009** — the row
/// carries the shared heat spine so urgency is visible at a glance, overdue is
/// an ember chip that still pairs an icon with its text, hover and press are
/// restrained ember washes, and none of it is colour-only.
void main() {
  TaskSummary task({
    bool overdue = false,
    bool completed = false,
    String? due,
    String? scheduled,
  }) => TaskSummary(
    id: 't-1',
    title: 'File taxes',
    statusWire: completed ? 'completed' : 'open',
    priorityWire: 'none',
    priorityRank: 0,
    rank: 'm',
    isOverdue: overdue,
    dueDate: due,
    scheduledDate: scheduled,
  );

  Widget host(TaskSummary summary, {bool highContrast = false}) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    theme: ForgeTheme.dark(highContrast: highContrast),
    home: Scaffold(
      body: MediaQuery(
        data: MediaQueryData(highContrast: highContrast),
        child: TaskActionRow(task: summary, onToggleComplete: (bool _) {}),
      ),
    ),
  );

  /// The row's leading heat spine, identified by its capsule radius.
  Color spineColor(WidgetTester tester) =>
      tester.widget<ForgeHeatSpine>(find.byType(ForgeHeatSpine)).color;

  ForgeHeat heat(WidgetTester tester) =>
      ForgeHeat.of(tester.element(find.byType(TaskActionRow)));

  group('the heat spine is present and means something (B7)', () {
    testWidgets('an overdue row burns hot', (WidgetTester tester) async {
      await tester.pumpWidget(host(task(overdue: true, due: '2024-06-10')));
      expect(
        spineColor(tester),
        heat(tester).forFraction(RowHeat.hot.intensity),
      );
    });

    testWidgets('a dated row warms', (WidgetTester tester) async {
      await tester.pumpWidget(host(task(due: '2024-06-15')));
      expect(
        spineColor(tester),
        heat(tester).forFraction(RowHeat.warming.intensity),
      );
    });

    testWidgets('an undated row reads cold — in the visible cold steel, not '
        'the ramp stop that vanishes on a panel', (WidgetTester tester) async {
      await tester.pumpWidget(host(task()));
      expect(spineColor(tester), heat(tester).coldEdge);
      expect(spineColor(tester), isNot(heat(tester).cold));
    });

    testWidgets('a completed row has cooled off', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(task(completed: true, due: '2024-06-10', overdue: false)),
      );
      expect(spineColor(tester), heat(tester).coldEdge);
    });

    testWidgets('the spine spans the row height and stays decorative', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(task(overdue: true, due: '2024-06-10')));
      final Size spine = tester.getSize(find.byType(ForgeHeatSpine));
      final Size row = tester.getSize(find.byType(TaskActionRow));
      expect(spine.width, ForgeActionRowTokens.spineWidth);
      expect(spine.height, row.height);
      // The row is a single semantic node; the spine adds no node of its own.
      expect(find.bySemanticsLabel('File taxes'), findsOneWidget);
    });
  });

  group('ember lands on the states that earn it (B8, B9)', () {
    testWidgets('the overdue badge is ember and still pairs an icon with its '
        'text', (WidgetTester tester) async {
      await tester.pumpWidget(host(task(overdue: true, due: '2024-06-10')));

      final ForgeSemanticColors semantic = ForgeTheme.dark()
          .extension<ForgeSemanticColors>()!;
      expect(find.text('Overdue'), findsOneWidget);
      expect(find.byIcon(Icons.whatshot_outlined), findsOneWidget);
      expect(
        tester.widget<Text>(find.text('Overdue')).style!.color,
        semantic.ember,
      );
      expect(
        tester.widget<Icon>(find.byIcon(Icons.whatshot_outlined)).color,
        semantic.ember,
      );
      // The date is still spelled out beside the badge.
      expect(find.textContaining('Due'), findsOneWidget);
    });

    testWidgets('high contrast renders no ember on the overdue badge', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(task(overdue: true, due: '2024-06-10'), highContrast: true),
      );
      final ColorScheme hc = ForgeTheme.dark(highContrast: true).colorScheme;
      expect(
        tester.widget<Text>(find.text('Overdue')).style!.color,
        hc.onSurface,
      );
      // The icon and the label survive the collapse — the state is still stated.
      expect(find.byIcon(Icons.whatshot_outlined), findsOneWidget);
    });

    testWidgets('a checked box fills with ember', (WidgetTester tester) async {
      await tester.pumpWidget(host(task(completed: true)));
      final ForgeSemanticColors semantic = ForgeTheme.dark()
          .extension<ForgeSemanticColors>()!;
      final CheckboxThemeData checkbox = ForgeTheme.dark().checkboxTheme;
      expect(
        checkbox.fillColor!.resolve(<WidgetState>{WidgetState.selected}),
        semantic.ember,
      );
      expect(
        checkbox.checkColor!.resolve(<WidgetState>{WidgetState.selected}),
        semantic.onEmber,
      );
      // The unchecked and disabled fills stay Material's.
      expect(checkbox.fillColor!.resolve(<WidgetState>{}), isNull);
      expect(
        checkbox.fillColor!.resolve(<WidgetState>{
          WidgetState.selected,
          WidgetState.disabled,
        }),
        isNull,
      );
      // The struck-through title is the non-colour carrier of completion.
      expect(
        tester.widget<Text>(find.text('File taxes')).style!.decoration,
        TextDecoration.lineThrough,
      );
    });

    testWidgets('the resting row is transparent and hover washes it in ember', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(host(task()));

      // The row's own container is the outermost DecoratedBox in the subtree.
      Color container() =>
          (tester
                      .widget<DecoratedBox>(
                        find
                            .descendant(
                              of: find.byType(TaskActionRow),
                              matching: find.byType(DecoratedBox),
                            )
                            .first,
                      )
                      .decoration
                  as BoxDecoration)
              .color!;

      expect(container(), Colors.transparent);

      final TestGesture gesture = await tester.createGesture(
        kind: PointerDeviceKind.mouse,
      );
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(tester.getCenter(find.byType(TaskActionRow)));
      await tester.pumpAndSettle();

      final ForgeSemanticColors semantic = ForgeTheme.dark()
          .extension<ForgeSemanticColors>()!;
      expect(
        container(),
        semantic.ember.withValues(
          alpha: ForgeActionRowTokens.emberHoverOpacity,
        ),
      );
    });
  });
}
