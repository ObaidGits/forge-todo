/// The note editor's chrome budget and the note options sheet
/// (R-NOTE-001, UXR-SCR-005).
///
/// ## What was wrong
///
/// The editor stacked a title row, a save button, a status chip, a labelled
/// edit/preview switch, an attachment-sync notice, the whole attachment section
/// and a formatting toolbar **above** the text field. On a phone the writing area
/// — the only reason the screen exists — ended up in the bottom third.
///
/// These tests pin the fix as a measurable property rather than a vibe: the body
/// field must occupy most of the screen, the toolbar must be opt-in, and
/// everything that is not writing must be reachable from one control.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'notes_widget_harness.dart';

void main() {
  late NotesWidgetHarness h;

  setUp(() async {
    h = await NotesWidgetHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  /// A phone-sized viewport, which is where the problem was reported.
  const Size phone = Size(400, 860);

  Finder bodyField() => find.byType(TextField).last;

  group('the writing area gets the screen', () {
    testWidgets('the body field occupies most of a phone screen', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Note', body: 'hello');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);

      final double bodyHeight = tester.getSize(bodyField()).height;
      // More than half the viewport. The old layout left roughly a third.
      expect(
        bodyHeight,
        greaterThan(phone.height * 0.5),
        reason: 'writing is the purpose of the screen and must dominate it',
      );
    });

    testWidgets('no attachment section is stacked above the editor', (
      WidgetTester tester,
    ) async {
      // It moved into the options sheet. Inline, it cost a header, an action and
      // an empty-state paragraph on every note, whether or not files were used.
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);

      expect(find.text('Add attachment'), findsNothing);
      expect(find.textContaining('No attachments yet'), findsNothing);
    });

    testWidgets('the stale sync claim is gone', (WidgetTester tester) async {
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);

      expect(find.textContaining('planned after V1'), findsNothing);
    });
  });

  group('formatting tools are opt-in', () {
    testWidgets('the toolbar is hidden by default', (
      WidgetTester tester,
    ) async {
      // A plain page is the right default for a note. Markdown still works when
      // typed by hand, so hiding the buttons removes chrome, not capability.
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);

      expect(find.byTooltip('Bold'), findsNothing);
      expect(find.byTooltip('Link'), findsNothing);
    });

    testWidgets('the toolbar appears when enabled', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(
        tester,
        initialLocation: '/notes/$id',
        viewport: phone,
        advancedFormatting: true,
      );

      expect(find.byTooltip('Bold'), findsOneWidget);
    });

    testWidgets('enabling it costs writing space, which is the trade', (
      WidgetTester tester,
    ) async {
      // Stated as a test so the cost is explicit: the toolbar is not free, which
      // is exactly why it is off unless asked for.
      final String id = await h.createNote(title: 'Note', body: 'x');

      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);
      final double simple = tester.getSize(bodyField()).height;
      await h.close();

      h = await NotesWidgetHarness.open();
      final String id2 = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(
        tester,
        initialLocation: '/notes/$id2',
        viewport: phone,
        advancedFormatting: true,
      );
      final double advanced = tester.getSize(bodyField()).height;

      expect(advanced, lessThan(simple));
    });
  });

  group('the options sheet holds everything that is not writing', () {
    testWidgets('one control opens it', (WidgetTester tester) async {
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);

      expect(find.byKey(const Key('note-options-open')), findsOneWidget);

      await tester.tap(find.byKey(const Key('note-options-open')));
      await tester.pumpAndSettle();

      expect(find.text('Note options'), findsOneWidget);
    });

    testWidgets('it contains files, links and the formatting toggle', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);
      await tester.tap(find.byKey(const Key('note-options-open')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('note-options-advanced')), findsOneWidget);
      expect(find.text('Files'), findsOneWidget);
      expect(find.text('Linked items'), findsWidgets);
    });

    testWidgets('the files section is mounted inside it', (
      WidgetTester tester,
    ) async {
      // The feature has to still be reachable after being moved — a tidier screen
      // that hides the feature entirely would be a worse outcome. This harness
      // does not wire an attachment store, so `AttachmentSection` correctly
      // renders nothing; what is asserted here is that the sheet is where it now
      // lives. Its behaviour once wired is covered by
      // `attachment_section_test.dart` and the real-pipeline database test.
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);
      await tester.tap(find.byKey(const Key('note-options-open')));
      await tester.pumpAndSettle();

      expect(find.text('Files'), findsOneWidget);
      // And it is NOT in the editor body any more.
      await tester.tap(find.byKey(const Key('note-options-done')));
      await tester.pumpAndSettle();
      expect(find.text('Files'), findsNothing);
    });

    testWidgets('it closes again', (WidgetTester tester) async {
      final String id = await h.createNote(title: 'Note', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);
      await tester.tap(find.byKey(const Key('note-options-open')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('note-options-done')));
      await tester.pumpAndSettle();

      expect(find.text('Note options'), findsNothing);
    });
  });

  group('edit and preview', () {
    testWidgets('one icon switches between them', (WidgetTester tester) async {
      // Previously a labelled segmented button, which spent a full row of height
      // on two words the icons already say.
      final String id = await h.createNote(title: 'Note', body: '# Heading');
      await h.pumpApp(tester, initialLocation: '/notes/$id', viewport: phone);

      expect(find.byKey(const Key('note-mode-toggle')), findsOneWidget);

      await tester.tap(find.byKey(const Key('note-mode-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Heading'), findsOneWidget);

      await tester.tap(find.byKey(const Key('note-mode-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsWidgets);
    });
  });
}
