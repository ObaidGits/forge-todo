import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/features/tasks/domain/task_due.dart';

import 'tasks_widget_harness.dart';

/// Localization-tolerance tests for the Tranche A Tasks surface (task 7.2).
///
/// The Tasks list composes the shared `Section`/`FilterBar`/`ActionRow`/
/// `StateView` anatomy plus the primary-action toolbar, so it is a
/// representative Tranche A surface for exercising the localization axes of the
/// design "Localization rules": 40% text expansion without truncation/overflow,
/// RTL mirroring, and voice-control name matching (visible label ≡ accessible
/// name).
///
/// **Validates: Requirements UXR-LOC-002, UXR-LOC-003, UXR-LOC-005**
void main() {
  late TasksWidgetHarness h;

  setUp(() async {
    h = await TasksWidgetHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  /// Pseudo-expands [text] by ~40% with Latin filler so layout must tolerate
  /// the longer localized string in place (mirrors the component gallery's
  /// 40%-expansion axis, `UXR-LOC-003`).
  String pseudoExpand(String text) {
    final int extra = (text.runes.length * 0.4).ceil().clamp(1, 40);
    return '$text ${'expansion' * extra}';
  }

  Future<void> seedRepresentativeTasks() async {
    // A long overdue title, a due-today title, and a priority all stress the
    // ActionRow title + metadata layout under expansion/RTL.
    await h.createTask(
      title: pseudoExpand('File the quarterly taxes'),
      due: TaskDue.onDate('2024-06-10'),
    );
    await h.createTask(
      title: pseudoExpand('Prepare the weekly standup summary'),
      due: TaskDue.onDate('2024-06-15'),
    );
  }

  group('UXR-LOC-003 40% expansion tolerance', () {
    testWidgets('expanded strings at compact width raise no overflow', (
      WidgetTester tester,
    ) async {
      await seedRepresentativeTasks();

      // Compact width + 130% text is the crowding stressor from design.md
      // (`crowded = textScale > 1.3 || … || labelOverflow`); paired with
      // ~40%-expanded content it exercises the localization-expansion axis.
      await h.pumpApp(tester, size: const Size(360, 800), textScale: 1.3);

      // No RenderFlex overflow or other layout exception while laying out the
      // expanded, compact, large-text surface.
      expect(tester.takeException(), isNull);
      // The expanded task rows are still composed (never dropped/clipped away).
      expect(find.byType(ActionRow), findsWidgets);
    });

    testWidgets('expanded strings at expanded width raise no overflow', (
      WidgetTester tester,
    ) async {
      await seedRepresentativeTasks();

      await h.pumpApp(tester, size: const Size(1200, 900), textScale: 1.3);

      expect(tester.takeException(), isNull);
      expect(find.byType(ActionRow), findsWidgets);
    });
  });

  group('UXR-LOC-003 RTL mirroring', () {
    testWidgets('renders mirrored under RTL without overflow', (
      WidgetTester tester,
    ) async {
      await seedRepresentativeTasks();

      await h.pumpApp(
        tester,
        size: const Size(420, 900),
        textDirection: TextDirection.rtl,
      );

      // The surface lays out mirrored with no overflow/layout exception.
      expect(tester.takeException(), isNull);
      expect(find.byType(ActionRow), findsWidgets);

      // The Tranche A subtree resolves to RTL, so directional insets
      // (start/end) mirror rather than pinning to physical left/right.
      final BuildContext rowContext = tester.element(
        find.byType(ActionRow).first,
      );
      expect(Directionality.of(rowContext), TextDirection.rtl);
    });

    testWidgets('RTL at 200% text still raises no overflow', (
      WidgetTester tester,
    ) async {
      await seedRepresentativeTasks();

      await h.pumpApp(
        tester,
        size: const Size(420, 900),
        textScale: 2.0,
        textDirection: TextDirection.rtl,
      );

      expect(tester.takeException(), isNull);
    });
  });

  group('UXR-LOC-005 voice-control name matching', () {
    testWidgets(
      'actionable controls expose an accessible name matching their label',
      (WidgetTester tester) async {
        final SemanticsHandle handle = tester.ensureSemantics();

        await h.createTask(
          title: 'File taxes',
          due: TaskDue.onDate('2024-06-10'),
        );
        await h.pumpApp(tester);

        // The primary action button's visible label ("New task") is also its
        // accessible name, so "tap New task" voice control resolves it.
        final SemanticsData buttonData = tester
            .getSemantics(find.widgetWithText(FilledButton, 'New task'))
            .getSemanticsData();
        expect(buttonData.label, 'New task');
        expect(buttonData.flagsCollection.isButton, isTrue);
        expect(buttonData.hasAction(SemanticsAction.tap), isTrue);

        // The task row's visible title is exposed verbatim as the row's
        // accessible name (never re-worded), so voice control can address it.
        final Finder row = find.byType(ActionRow).first;
        final SemanticsNode rowNode = tester.getSemantics(row);
        expect(_collectLabels(rowNode), contains('File taxes'));

        handle.dispose();
      },
    );
  });
}

/// Gathers the semantics labels in [node]'s subtree so a row's visible title
/// can be asserted to appear as an accessible name.
List<String> _collectLabels(SemanticsNode node) {
  final List<String> labels = <String>[];
  void visit(SemanticsNode n) {
    final SemanticsData data = n.getSemanticsData();
    if (data.label.isNotEmpty) {
      labels.add(data.label);
    }
    n.visitChildren((SemanticsNode child) {
      visit(child);
      return true;
    });
  }

  visit(node);
  return labels;
}
