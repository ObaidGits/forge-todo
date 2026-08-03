import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';

class _RecordingSectionIntents implements SectionIntents {
  int action = 0;
  int collapse = 0;
  int retry = 0;

  @override
  void actionInvoked() => action++;

  @override
  void collapseToggled() => collapse++;

  @override
  void retryRequested() => retry++;
}

/// A const intents sink, for the cases that pump a `const` widget tree.
class _NoopSectionIntents implements SectionIntents {
  const _NoopSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(body: child),
    ),
  );
}

bool _hasHeader(WidgetTester tester) => tester
    .widgetList<Semantics>(find.byType(Semantics))
    .any((Semantics s) => s.properties.header ?? false);

void main() {
  group('Section states (UXR-CMP-004)', () {
    testWidgets('normal shows heading, count and content', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Section(
          state: const SectionViewState(title: 'Today', count: 3),
          intents: _RecordingSectionIntents(),
          child: const Text('body'),
        ),
      );
      expect(find.text('Today (3)'), findsOneWidget);
      expect(find.text('body'), findsOneWidget);
      expect(_hasHeader(tester), isTrue);
    });

    testWidgets('empty state shows an icon + message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Section(
          state: const SectionViewState(
            title: 'Upcoming',
            kind: SectionKind.empty,
            emptyLabel: 'Nothing scheduled',
          ),
          intents: _RecordingSectionIntents(),
        ),
      );
      expect(find.text('Nothing scheduled'), findsOneWidget);
      expect(find.byIcon(Icons.inbox_outlined), findsOneWidget);
    });

    testWidgets('error state offers retry', (WidgetTester tester) async {
      final _RecordingSectionIntents intents = _RecordingSectionIntents();
      await _pump(
        tester,
        Section(
          state: const SectionViewState(
            title: 'Goals',
            kind: SectionKind.error,
            errorLabel: 'Could not load goals',
          ),
          intents: intents,
        ),
      );
      expect(find.text('Could not load goals'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline), findsOneWidget);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      expect(intents.retry, 1);
    });
  });

  group('Section heading presence (B6)', () {
    Color? countColor(WidgetTester tester, String plain) {
      final Text heading = tester.widget<Text>(find.text(plain));
      final List<InlineSpan> spans = (heading.textSpan! as TextSpan).children!;
      return spans.last.style?.color;
    }

    Finder emberRule(Color accent) => find.byWidgetPredicate(
      (Widget w) =>
          w is DecoratedBox &&
          w.decoration is BoxDecoration &&
          (w.decoration as BoxDecoration).color == accent,
    );

    testWidgets('the title is bold and the count is picked out in ember', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Section(
          state: const SectionViewState(title: 'Today', count: 3),
          intents: _RecordingSectionIntents(),
          child: const Text('body'),
        ),
      );

      final ThemeData theme = ForgeTheme.light();
      final ForgeSemanticColors semantic = theme
          .extension<ForgeSemanticColors>()!;

      // The heading is still one string for a screen reader and for finders.
      expect(find.text('Today (3)'), findsOneWidget);
      final Text heading = tester.widget<Text>(find.text('Today (3)'));
      expect(heading.style!.fontWeight, ForgeSectionTokens.titleWeight);
      expect(
        heading.style!.fontWeight,
        isNot(theme.textTheme.titleMedium!.fontWeight),
        reason: 'a heading must outweigh the body text under it',
      );
      expect(heading.style!.color, theme.colorScheme.onSurface);
      expect(countColor(tester, 'Today (3)'), semantic.ember);

      // A short ember rule is struck before the title: a filled shape, so the
      // heading never depends on colour alone (NFR-A11Y-003).
      expect(emberRule(semantic.ember), findsOneWidget);
      expect(
        tester.getSize(emberRule(semantic.ember)).width,
        ForgeSectionTokens.ruleWidth,
      );
      // Decorative — it adds nothing to the accessible name.
      expect(
        find.ancestor(
          of: emberRule(semantic.ember),
          matching: find.byType(ExcludeSemantics),
        ),
        findsWidgets,
      );
    });

    testWidgets('a countless heading renders the title alone', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Section(
          state: const SectionViewState(title: 'Focus'),
          intents: _RecordingSectionIntents(),
          child: const Text('body'),
        ),
      );
      expect(find.text('Focus'), findsOneWidget);
      final Text heading = tester.widget<Text>(find.text('Focus'));
      expect((heading.textSpan! as TextSpan).children, hasLength(1));
    });

    testWidgets('the rule tracks the title at 200% text scale', (
      WidgetTester tester,
    ) async {
      final Color accent = ForgeTheme.light()
          .extension<ForgeSemanticColors>()!
          .ember;
      await _pump(
        tester,
        Section(
          state: const SectionViewState(title: 'Today', count: 3),
          intents: _RecordingSectionIntents(),
          child: const Text('body'),
        ),
      );
      final double normal = tester.getSize(emberRule(accent)).height;

      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.light(),
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Scaffold(
              body: Section(
                state: const SectionViewState(title: 'Today', count: 3),
                intents: _RecordingSectionIntents(),
                child: const Text('body'),
              ),
            ),
          ),
        ),
      );
      expect(tester.getSize(emberRule(accent)).height, normal * 2);
    });

    testWidgets('a collapsible heading tints its chevron instead of adding a '
        'second leading mark', (WidgetTester tester) async {
      await _pump(
        tester,
        Section(
          state: const SectionViewState(
            title: 'Completed',
            count: 2,
            collapsible: true,
            kind: SectionKind.collapsed,
          ),
          intents: _RecordingSectionIntents(),
        ),
      );
      final Color accent = ForgeTheme.light()
          .extension<ForgeSemanticColors>()!
          .ember;
      expect(find.text('Completed (2)'), findsOneWidget);
      expect(
        tester.widget<Icon>(find.byIcon(Icons.chevron_right)).color,
        accent,
      );
      expect(emberRule(accent), findsNothing);
    });

    testWidgets('high contrast collapses the accent to onSurface', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ForgeTheme.light(highContrast: true),
          home: const Scaffold(
            body: MediaQuery(
              data: MediaQueryData(highContrast: true),
              child: Section(
                state: SectionViewState(title: 'Today', count: 3),
                intents: _NoopSectionIntents(),
                child: Text('body'),
              ),
            ),
          ),
        ),
      );
      final ColorScheme hc = ForgeTheme.light(highContrast: true).colorScheme;
      expect(countColor(tester, 'Today (3)'), hc.onSurface);
      expect(emberRule(hc.onSurface), findsOneWidget);
    });
  });

  group('Section heading focus order', () {
    testWidgets('non-actionable heading is not focusable (no button/InkWell)', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        Section(
          state: const SectionViewState(title: 'Plain'),
          intents: _RecordingSectionIntents(),
          child: const Text('body'),
        ),
      );
      expect(find.byType(InkWell), findsNothing);
    });

    testWidgets('collapsible heading is actionable and toggles', (
      WidgetTester tester,
    ) async {
      final _RecordingSectionIntents intents = _RecordingSectionIntents();
      await _pump(
        tester,
        Section(
          state: const SectionViewState(
            title: 'Completed',
            collapsible: true,
            kind: SectionKind.collapsed,
          ),
          intents: intents,
        ),
      );
      await tester.tap(find.text('Completed'));
      await tester.pump();
      expect(intents.collapse, 1);
    });

    testWidgets('heading action emits actionInvoked', (
      WidgetTester tester,
    ) async {
      final _RecordingSectionIntents intents = _RecordingSectionIntents();
      await _pump(
        tester,
        Section(
          state: const SectionViewState(
            title: 'Today',
            count: 12,
            actionLabel: 'Show all',
          ),
          intents: intents,
          child: const Text('body'),
        ),
      );
      await tester.tap(find.text('Show all'));
      await tester.pump();
      expect(intents.action, 1);
    });
  });
}
