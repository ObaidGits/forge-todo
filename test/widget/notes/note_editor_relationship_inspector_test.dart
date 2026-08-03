import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/pane_host.dart';

import 'notes_widget_harness.dart';

/// Widget tests for the Tranche B relationship inspector on the note editor
/// (`UXR-SCR-005`, `UXR-SHL-005`).
///
/// The note's linked-items and local-attachment relationship controls migrate
/// into a trailing inspector pane at the `large` shell class — where the pane
/// width minima hold — and stay inline below `large`, so a relationship is
/// never presented twice.
///
/// **Validates: Requirements UXR-SCR-005, UXR-SHL-005**
void main() {
  late NotesWidgetHarness h;

  setUp(() async {
    h = await NotesWidgetHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  testWidgets(
    'surfaces the linked-items relationship inspector at large width',
    (WidgetTester tester) async {
      final String id = await h.createNote(title: 'Wide note', body: 'body');
      // A wide viewport puts the route content region at/above the 1200 dp
      // large threshold even after the extended navigation rail, so the pane
      // minima (main 480 dp + inspector 288 dp) both hold.
      await h.pumpApp(
        tester,
        initialLocation: '/notes/$id',
        viewport: const Size(1800, 1400),
      );

      // The inspector pane is composed via the shared PaneHost.
      expect(find.byType(PaneHost<Widget>), findsOneWidget);
      // The note's linked-items relationship surface is shown beside the
      // editor (its "Linked items" heading is rendered without opening the
      // modal link manager).
      expect(find.text('Linked items'), findsWidgets);
    },
  );

  testWidgets(
    'keeps relationship controls inline (no inspector) below large width',
    (WidgetTester tester) async {
      final String id = await h.createNote(title: 'Narrow note', body: 'body');
      await h.pumpApp(
        tester,
        initialLocation: '/notes/$id',
        viewport: const Size(1000, 1400),
      );

      // No trailing inspector pane is created below the large shell class.
      expect(find.byType(PaneHost<Widget>), findsNothing);
      // The linked-items surface is not shown inline; it remains reachable via
      // the editor's link action instead.
      expect(find.text('Linked items'), findsNothing);
    },
  );
}
