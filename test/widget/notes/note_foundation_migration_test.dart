import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/core/ui/components/status_indicator.dart';
import 'package:forge/features/notes/application/note_command_service.dart';
import 'package:forge/features/notes/application/note_commands.dart';

import 'notes_widget_harness.dart';

/// Tests for the Notes list/editor foundation migration to the Forge Foundry
/// composed anatomy (task 6.5).
///
/// **Validates: Requirements UXR-SCR-005, UXR-STA-001, UXR-SAFE-003**
void main() {
  late NotesWidgetHarness h;

  setUp(() async {
    h = await NotesWidgetHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  Finder bodyField() => find.widgetWithText(TextField, 'Note body');

  // --- Composed list anatomy (UXR-SCR-005, UXR-STA-001) -------------------

  group('composed notes list anatomy (UXR-SCR-005)', () {
    testWidgets('the list shows a heading with a live count and row excerpts', (
      WidgetTester tester,
    ) async {
      await h.createNote(title: 'Roadmap', body: 'grocery budget');
      await h.createNote(title: 'Meeting', body: 'travel plans');
      await h.pumpApp(tester);

      // Heading composes the count of the current view.
      expect(find.text('Notes (2)'), findsOneWidget);
      // Rows render an excerpt drawn from the note body.
      expect(find.text('grocery budget'), findsOneWidget);
      expect(find.text('travel plans'), findsOneWidget);
    });

    testWidgets('an empty view renders a StateView with a create action', (
      WidgetTester tester,
    ) async {
      await h.pumpApp(tester);

      // The empty state uses the shared StateView (UXR-STA-001, UXR-STA-003)
      // rather than a bare message, and offers a distinct primary action.
      expect(find.byType(StateView), findsOneWidget);
      expect(find.text('No notes forged yet'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Write the first note'),
        findsOneWidget,
      );

      // Invoking it opens the title-first create dialog.
      await tester.tap(
        find.widgetWithText(FilledButton, 'Write the first note'),
      );
      await tester.pumpAndSettle();
      expect(find.widgetWithText(FilledButton, 'Create'), findsOneWidget);
    });
  });

  // --- Quiet save-status progression (UXR-SCR-005, UXR-FBK-001) -----------

  group('quiet save-status progression (UXR-SCR-005)', () {
    testWidgets('clean → dirty → saved is shown quietly via StatusIndicator', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Status', body: 'start');
      await h.pumpApp(tester, initialLocation: '/notes/$id');

      // Clean/saved on load.
      expect(find.byType(StatusIndicator), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);

      // Editing moves the quiet status to "Unsaved changes".
      await tester.enterText(bodyField(), 'start plus edits');
      await tester.pump();
      expect(find.text('Unsaved changes'), findsOneWidget);
      expect(find.text('Saved'), findsNothing);

      // Saving returns to the quiet saved status with no success toast — the
      // routine commit is silent (UXR-FBK-001).
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
    });
  });

  // --- Failure retention with Retry (UXR-SAFE-003) ------------------------

  group('failure retention with Retry (UXR-SAFE-003)', () {
    testWidgets('a save failure retains the input and offers Retry', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Fails', body: 'v1');
      await h.pumpApp(
        tester,
        initialLocation: '/notes/$id',
        commandService: const _StubNoteCommandService(_storageFailure),
      );

      await tester.enterText(bodyField(), 'v1 with a precious edit');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      // The failure is reported as text with a Retry action, never a false
      // success, and the typed input is retained verbatim.
      expect(find.text("Couldn't save"), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.text('v1 with a precious edit'), findsOneWidget);
      // Nothing was committed: the canonical body is unchanged.
      expect(
        await h.scalar(
          "SELECT COUNT(*) FROM notes WHERE id = ? AND body = 'v1'",
          <Object?>[id],
        ),
        1,
      );
    });
  });

  // --- Conflict preservation (UXR-SCR-005, UXR-SAFE-003) ------------------

  group('conflict preservation (UXR-SCR-005)', () {
    testWidgets('a save conflict preserves both copies without overwriting', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Conflicted', body: 'base');
      await h.pumpApp(
        tester,
        initialLocation: '/notes/$id',
        commandService: const _StubNoteCommandService(_conflictFailure),
      );

      await tester.enterText(bodyField(), 'my local edit');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();

      // The conflict banner names the conflict and offers non-overwriting
      // resolution; the status chip shows the conflict too.
      expect(find.text('This note changed elsewhere'), findsOneWidget);
      expect(find.text('Editing conflict'), findsOneWidget);
      expect(
        find.widgetWithText(FilledButton, 'Keep my version'),
        findsOneWidget,
      );
      expect(
        find.widgetWithText(TextButton, 'View other version'),
        findsOneWidget,
      );

      // The local edit is retained in the editor.
      expect(find.text('my local edit'), findsOneWidget);
      // Neither copy was overwritten: the canonical body is still the base.
      expect(
        await h.scalar(
          "SELECT COUNT(*) FROM notes WHERE id = ? AND body = 'base'",
          <Object?>[id],
        ),
        1,
      );

      // Viewing the other version is a read-only, non-overwriting action.
      await tester.tap(find.widgetWithText(TextButton, 'View other version'));
      await tester.pumpAndSettle();
      expect(find.text('Other version'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Close'));
      await tester.pumpAndSettle();
      // Local edit still intact after inspecting the other copy.
      expect(find.text('my local edit'), findsOneWidget);
    });

    testWidgets('keeping my version clears the conflict banner', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Conflicted', body: 'base');
      await h.pumpApp(
        tester,
        initialLocation: '/notes/$id',
        commandService: const _StubNoteCommandService(_conflictFailure),
      );

      await tester.enterText(bodyField(), 'keep this');
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.text('This note changed elsewhere'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Keep my version'));
      await tester.pumpAndSettle();
      expect(find.text('This note changed elsewhere'), findsNothing);
      // The local edit is still present.
      expect(find.text('keep this'), findsOneWidget);
    });
  });

  // --- Safe dirty-back / Escape (UXR-SCR-005, UXR-IA-006) -----------------

  group('safe dirty-back guard (UXR-SCR-005)', () {
    testWidgets('back with unsaved edits offers Keep editing / Discard', (
      WidgetTester tester,
    ) async {
      await h.createNote(title: 'Guard me', body: 'original');
      // Open the editor via the list so there is a back stack to pop.
      await h.pumpApp(tester);
      await tester.tap(find.text('Guard me'));
      await tester.pumpAndSettle();

      await tester.enterText(bodyField(), 'unsaved work');
      await tester.pump();

      // A back gesture is intercepted while dirty and asks before discarding.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsOneWidget);

      // Keep editing leaves the draft and the route untouched.
      await tester.tap(find.widgetWithText(TextButton, 'Keep editing'));
      await tester.pumpAndSettle();
      expect(find.text('Discard changes?'), findsNothing);
      expect(bodyField(), findsOneWidget);
      expect(find.text('unsaved work'), findsOneWidget);
    });
  });

  // --- Attachment Post-V1 remote-sync notice (UXR-SCR-005) ----------------

  group('attachment Post-V1 remote-sync notice (UXR-SCR-005)', () {
    testWidgets('the editor no longer claims attachment sync is unbuilt', (
      WidgetTester tester,
    ) async {
      // Attachment bytes now replicate, so the old "planned after V1" notice was
      // false — and it sat above the writing area on every note. Both the claim
      // and the placement are gone: files live in the options sheet.
      final String id = await h.createNote(title: 'Attach', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id');

      expect(find.textContaining('planned after V1'), findsNothing);
    });
  });

  // --- Preserved backlink/attachment/reminder controls (Tranche A) --------

  group('preserved controls still work (Tranche A scope)', () {
    testWidgets('the linked-items control remains reachable', (
      WidgetTester tester,
    ) async {
      final String id = await h.createNote(title: 'Links', body: 'x');
      await h.pumpApp(tester, initialLocation: '/notes/$id');

      // Linking is still reachable, but through the note options sheet rather
      // than its own button in the title row: the editor's chrome is now writing
      // plus one entry point for everything else.
      expect(find.byKey(const Key('note-options-open')), findsOneWidget);
      await tester.tap(find.byKey(const Key('note-options-open')));
      await tester.pumpAndSettle();
      expect(find.text('Linked items'), findsWidgets);
    });
  });
}

const Failure _storageFailure = Failure(
  kind: FailureKind.storage,
  code: 'note.storage_error',
  safeMessageKey: 'error.storage',
  retryable: true,
);

const Failure _conflictFailure = Failure(
  kind: FailureKind.conflict,
  code: 'note.conflict',
  safeMessageKey: 'error.conflict',
  retryable: false,
);

/// A [NoteCommandService] whose mutating calls always fail with a fixed
/// [Failure], used to exercise the editor's failure/conflict presentation.
final class _StubNoteCommandService implements NoteCommandService {
  const _StubNoteCommandService(this._failure);

  final Failure _failure;

  Future<Result<CommittedCommandResult>> _fail() async =>
      Failed<CommittedCommandResult>(_failure);

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateNoteInput input,
  }) => _fail();

  @override
  Future<Result<CommittedCommandResult>> update({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required UpdateNoteInput input,
  }) => _fail();

  @override
  Future<Result<CommittedCommandResult>> setPinned({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required bool pinned,
  }) => _fail();

  @override
  Future<Result<CommittedCommandResult>> setArchived({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required bool archived,
  }) => _fail();

  @override
  Future<Result<CommittedCommandResult>> resolveLink({
    required CommandId commandId,
    required ProfileId profileId,
    required String linkId,
    required NoteId chosenNoteId,
  }) => _fail();

  @override
  Future<Result<CommittedCommandResult>> linkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) => _fail();

  @override
  Future<Result<CommittedCommandResult>> unlinkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) => _fail();
}
