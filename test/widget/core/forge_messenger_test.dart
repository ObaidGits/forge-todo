/// In-app alerts (`UXR-FBK-001`, `UXR-A11Y-005`, R-GEN-003).
///
/// These pin the three properties that were reported broken:
///
/// 1. **Every tier can be closed by hand.** Previously only the blocking tier drew
///    a close icon, so a confirmation or an Undo offer could be removed only by an
///    undiscoverable swipe.
/// 2. **Every tier eventually clears itself.** The blocking tier's "never
///    auto-dismisses" was a one-DAY duration, indistinguishable from stuck.
/// 3. **Messages appear at the top.** A `SnackBar` always animates from the bottom
///    of its `Scaffold`, where on a phone it lands on the navigation bar.
///
/// The timer is also asserted to die with its widget: a pending timer at teardown
/// is how a dismissed message later closes its own replacement.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

void main() {
  Future<void> pumpAndShow(
    WidgetTester tester, {
    required ForgeMessageTier tier,
    String message = 'Saved',
    String? actionLabel,
    VoidCallback? onAction,
  }) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          appBar: AppBar(title: const Text('Host')),
          body: Builder(
            builder: (BuildContext context) {
              ctx = context;
              return const SizedBox(height: 400);
            },
          ),
        ),
      ),
    );
    showForgeMessage(
      ctx,
      message,
      tier: tier,
      actionLabel: actionLabel,
      onAction: onAction,
    );
    await tester.pumpAndSettle();
  }

  group('every tier is closable by hand', () {
    for (final ForgeMessageTier tier in ForgeMessageTier.values) {
      testWidgets('${tier.name} shows a close button that dismisses', (
        WidgetTester tester,
      ) async {
        await pumpAndShow(tester, tier: tier);

        expect(find.text('Saved'), findsOneWidget);
        expect(
          find.byKey(const Key('forge-message-close')),
          findsOneWidget,
          reason: 'a message the user cannot remove is the reported complaint',
        );

        await tester.tap(find.byKey(const Key('forge-message-close')));
        await tester.pumpAndSettle();

        expect(find.text('Saved'), findsNothing);
      });
    }
  });

  group('every tier eventually clears itself', () {
    testWidgets('a transient confirmation auto-dismisses', (
      WidgetTester tester,
    ) async {
      await pumpAndShow(tester, tier: ForgeMessageTier.transient);
      expect(find.text('Saved'), findsOneWidget);

      await tester.pump(kForgeTransientMessage);
      await tester.pumpAndSettle();

      expect(find.text('Saved'), findsNothing);
    });

    testWidgets('a blocking failure auto-dismisses too, just later', (
      WidgetTester tester,
    ) async {
      // The old value was one day. A must-read message should be readable, not
      // permanent — it occupies layout above the content the whole time.
      await pumpAndShow(tester, tier: ForgeMessageTier.blocking);

      await tester.pump(kForgeReversibleMessage);
      expect(
        find.text('Saved'),
        findsOneWidget,
        reason: 'still readable well past the reversible window',
      );

      await tester.pump(kForgeBlockingMessage);
      await tester.pumpAndSettle();

      expect(find.text('Saved'), findsNothing);
    });

    test('blocking outlives reversible, which outlives transient', () {
      expect(
        ForgeMessageTier.blocking.visibility,
        greaterThan(ForgeMessageTier.reversible.visibility),
      );
      expect(
        ForgeMessageTier.reversible.visibility,
        greaterThan(ForgeMessageTier.transient.visibility),
      );
    });
  });

  group('placement', () {
    testWidgets('the message renders above the body content', (
      WidgetTester tester,
    ) async {
      // Top placement, asserted geometrically rather than by widget type: what
      // matters to the user is that it is not down by their thumbs.
      await pumpAndShow(tester, tier: ForgeMessageTier.transient);

      final double messageTop = tester.getTopLeft(find.text('Saved')).dy;
      final double bodyTop = tester.getTopLeft(find.byType(SizedBox).first).dy;

      expect(
        messageTop,
        lessThanOrEqualTo(bodyTop),
        reason: 'the alert must sit above the content, not over the bottom bar',
      );
    });

    testWidgets('it is a MaterialBanner, not a SnackBar', (
      WidgetTester tester,
    ) async {
      await pumpAndShow(tester, tier: ForgeMessageTier.transient);

      expect(find.byType(MaterialBanner), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  group('actions', () {
    testWidgets('an Undo action runs and closes the message', (
      WidgetTester tester,
    ) async {
      // Dismissing before running matters: the action may navigate, and a banner
      // left behind would strand itself on the next screen.
      int undos = 0;
      await pumpAndShow(
        tester,
        tier: ForgeMessageTier.reversible,
        actionLabel: 'Undo',
        onAction: () => undos += 1,
      );

      await tester.tap(find.widgetWithText(TextButton, 'Undo'));
      await tester.pumpAndSettle();

      expect(undos, 1);
      expect(find.text('Saved'), findsNothing);
    });

    testWidgets('the close button coexists with an action', (
      WidgetTester tester,
    ) async {
      await pumpAndShow(
        tester,
        tier: ForgeMessageTier.reversible,
        actionLabel: 'Undo',
        onAction: () {},
      );

      expect(find.widgetWithText(TextButton, 'Undo'), findsOneWidget);
      expect(find.byKey(const Key('forge-message-close')), findsOneWidget);
    });
  });

  group('replacement', () {
    testWidgets('a second message replaces the first rather than stacking', (
      WidgetTester tester,
    ) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) {
                ctx = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      showForgeMessage(ctx, 'First');
      await tester.pumpAndSettle();
      showForgeMessage(ctx, 'Second');
      await tester.pumpAndSettle();

      expect(find.text('First'), findsNothing);
      expect(find.text('Second'), findsOneWidget);
      expect(find.byType(MaterialBanner), findsOneWidget);
    });

    testWidgets('the outgoing timer cannot dismiss the incoming message', (
      WidgetTester tester,
    ) async {
      // The bug this prevents: a replaced message's countdown firing later and
      // closing whatever is on screen then, so a confirmation vanishes instantly
      // because something else was shown just before it.
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) {
                ctx = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      showForgeMessage(ctx, 'Short', tier: ForgeMessageTier.transient);
      await tester.pumpAndSettle();
      // Replace with a long-lived one almost immediately.
      showForgeMessage(ctx, 'Long', tier: ForgeMessageTier.blocking);
      await tester.pumpAndSettle();

      // Past the short tier's window: the replacement must still be there.
      await tester.pump(kForgeTransientMessage);
      await tester.pumpAndSettle();

      expect(find.text('Long'), findsOneWidget);
    });
  });

  testWidgets('clearForgeMessages removes the current message', (
    WidgetTester tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) {
              ctx = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    showForgeMessage(ctx, 'Saved');
    await tester.pumpAndSettle();
    clearForgeMessages(ctx);
    await tester.pumpAndSettle();

    expect(find.text('Saved'), findsNothing);
  });
}
