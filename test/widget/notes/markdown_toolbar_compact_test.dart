import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/notes/presentation/markdown_editing.dart';
import 'package:forge/features/notes/presentation/widgets/markdown_toolbar.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Compact Markdown toolbar behaviour.
///
/// Seven 48 dp buttons need 336 dp. On a 360 dp phone the row scrolled
/// horizontally with no visible cue, so the commands past the edge were
/// effectively undiscoverable. Compact now shows four primaries plus an explicit
/// overflow menu, and **every** command stays reachable.
///
/// **Validates: Requirements R-NOTE-001, NFR-A11Y-001**
void main() {
  Widget host({required bool compact, required List<MarkdownCommand> tapped}) {
    return MaterialApp(
      theme: ForgeTheme.dark(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: MarkdownToolbar(compact: compact, onCommand: tapped.add),
      ),
    );
  }

  testWidgets('expanded shows every command inline and no overflow', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host(compact: false, tapped: <MarkdownCommand>[]));
    await tester.pumpAndSettle();

    expect(find.byType(IconButton), findsNWidgets(7));
    expect(
      find.byKey(const ValueKey<String>('markdown-toolbar-overflow')),
      findsNothing,
    );
  });

  testWidgets('compact keeps four inline and the rest in an overflow menu', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(host(compact: true, tapped: <MarkdownCommand>[]));
    await tester.pumpAndSettle();

    // Four primaries plus the overflow trigger.
    expect(find.byIcon(Icons.format_bold), findsOneWidget);
    expect(find.byIcon(Icons.format_list_bulleted), findsOneWidget);
    expect(find.byIcon(Icons.check_box_outlined), findsOneWidget);
    expect(find.byIcon(Icons.link), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('markdown-toolbar-overflow')),
      findsOneWidget,
    );
    // The other three are not silently dropped — they moved, they did not vanish.
    expect(find.byIcon(Icons.format_italic), findsNothing);
  });

  testWidgets('an overflow command still reaches the editor', (
    WidgetTester tester,
  ) async {
    final List<MarkdownCommand> tapped = <MarkdownCommand>[];
    await tester.pumpWidget(host(compact: true, tapped: tapped));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey<String>('markdown-toolbar-overflow')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Italic'));
    await tester.pumpAndSettle();

    expect(tapped, <MarkdownCommand>[MarkdownCommand.italic]);
  });
}
