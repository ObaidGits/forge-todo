import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_set.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/icons/material_symbols_manifest.dart';

/// `ForgeIcon` rendering and accessibility (`UXR-TKN-010`).
///
/// The pinned Material Symbols subset is bundled and registered, so the default
/// resolver renders glyphs from that family with the pinned variable-font axes.
/// The Material Icons fallback is exercised explicitly through
/// [ForgeIconResolver.degraded].
void main() {
  const MaterialSymbolsManifest current = MaterialSymbolsManifest.current;
  final ForgeIconResolver degraded = ForgeIconResolver.degraded;

  Future<void> pump(WidgetTester tester, Widget child) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: Center(child: child)),
      ),
    );
  }

  Icon iconOf(WidgetTester tester) => tester.widget<Icon>(find.byType(Icon));

  group('bundled Material Symbols family', () {
    testWidgets('renders the bundled glyph with its semantic label', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        const ForgeIcon(ForgeIconToken.today, semanticLabel: 'Today'),
      );
      final Icon icon = iconOf(tester);
      expect(icon.icon!.fontFamily, current.fontFamily);
      expect(icon.icon!.codePoint, current.codepointOf('today'));
      expect(icon.semanticLabel, 'Today');
    });

    testWidgets('applies the pinned wght/GRAD/opsz axes', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        const ForgeIcon(ForgeIconToken.settings, semanticLabel: 'Settings'),
      );
      final Icon icon = iconOf(tester);
      expect(icon.weight, current.weight.toDouble());
      expect(icon.grade, current.grade.toDouble());
      expect(icon.opticalSize, current.opticalSize.toDouble());
    });

    testWidgets('selected renders the distinct filled variant via the FILL '
        'axis', (WidgetTester tester) async {
      await pump(
        tester,
        const ForgeIcon(ForgeIconToken.today, semanticLabel: 'Today'),
      );
      expect(iconOf(tester).fill, 0);

      await pump(
        tester,
        const ForgeIcon(
          ForgeIconToken.today,
          semanticLabel: 'Today',
          selected: true,
        ),
      );
      expect(iconOf(tester).fill, 1);
    });

    testWidgets('the outlined/filled pair stays distinct for every state-pair '
        'token', (WidgetTester tester) async {
      for (final ForgeIconToken token in ForgeIconToken.values.where(
        (ForgeIconToken t) => t.isStatePair,
      )) {
        await pump(tester, ForgeIcon(token, semanticLabel: token.name));
        final Icon unselected = iconOf(tester);
        await pump(
          tester,
          ForgeIcon(token, semanticLabel: token.name, selected: true),
        );
        final Icon selected = iconOf(tester);
        // Same glyph, distinct FILL axis: the states never render alike.
        expect(unselected.fill, isNot(selected.fill), reason: token.name);
        expect(unselected.icon, selected.icon, reason: token.name);
      }
    });

    testWidgets('the decorative constructor excludes the glyph from semantics', (
      WidgetTester tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      await pump(tester, const ForgeIcon.decorative(ForgeIconToken.search));
      // The glyph exposes no accessible name of its own; naming is deferred to
      // the ancestor control (e.g. an IconButton tooltip).
      expect(iconOf(tester).semanticLabel, isNull);
      expect(find.byType(ExcludeSemantics), findsWidgets);
      expect(find.bySemanticsLabel('Search'), findsNothing);
      handle.dispose();
    });

    testWidgets('a tooltip provides a visible/long-press label', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        const ForgeIcon(
          ForgeIconToken.commandPalette,
          semanticLabel: 'Command palette',
          tooltip: 'Command palette',
        ),
      );
      expect(find.byType(Tooltip), findsOneWidget);
    });
  });

  group('graceful degradation (bundled family unavailable)', () {
    testWidgets('renders the outlined Material Icons fallback with its '
        'semantic label', (WidgetTester tester) async {
      await pump(
        tester,
        ForgeIcon(
          ForgeIconToken.today,
          semanticLabel: 'Today',
          resolver: degraded,
        ),
      );
      final Icon icon = iconOf(tester);
      expect(icon.icon, ForgeIconToken.today.outlined);
      expect(icon.icon!.fontFamily, isNot(current.fontFamily));
      expect(icon.semanticLabel, 'Today');
    });

    testWidgets('selected renders the distinct filled fallback', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        ForgeIcon(
          ForgeIconToken.today,
          semanticLabel: 'Today',
          selected: true,
          resolver: degraded,
        ),
      );
      final Icon icon = iconOf(tester);
      expect(icon.icon, ForgeIconToken.today.filled);
      expect(icon.icon, isNot(ForgeIconToken.today.outlined));
    });

    testWidgets('every token still renders something sensible', (
      WidgetTester tester,
    ) async {
      for (final ForgeIconToken token in ForgeIconToken.values) {
        await pump(
          tester,
          ForgeIcon(token, semanticLabel: token.name, resolver: degraded),
        );
        expect(find.byType(Icon), findsOneWidget, reason: token.name);
        expect(iconOf(tester).icon, token.outlined, reason: token.name);
      }
    });

    testWidgets('the decorative fallback carries no accessible name', (
      WidgetTester tester,
    ) async {
      await pump(
        tester,
        ForgeIcon.decorative(ForgeIconToken.search, resolver: degraded),
      );
      expect(iconOf(tester).semanticLabel, isNull);
    });
  });
}
