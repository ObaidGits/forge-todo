import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/destructive_preview.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingDestructiveIntents implements DestructivePreviewIntents {
  int cancels = 0;
  int confirms = 0;
  String? text;

  @override
  void cancelRequested() => cancels++;

  @override
  void confirmRequested() => confirms++;

  @override
  void confirmationTextChanged(String value) => text = value;
}

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  group('DestructivePreview states (UXR-SAFE-002, UXR-CMP-004)', () {
    testWidgets('loading-count shows a counting message', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete permanently',
            kind: DestructivePreviewKind.loadingCount,
          ),
          intents: _RecordingDestructiveIntents(),
        ),
      );
      expect(find.text('Counting affected items…'), findsOneWidget);
    });

    testWidgets('ready names counts, consequences and undo availability', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete permanently',
            kind: DestructivePreviewKind.ready,
            affectedCounts: <AffectedCount>[
              AffectedCount(label: 'Tasks', count: 12),
            ],
            consequences: <String>['Attachments will be removed.'],
            backupImplication: 'Not included in the last backup.',
          ),
          intents: _RecordingDestructiveIntents(),
        ),
      );
      expect(find.text('Tasks: 12'), findsOneWidget);
      expect(find.text('Attachments will be removed.'), findsOneWidget);
      expect(find.text('This cannot be undone.'), findsOneWidget);
      expect(find.text('Not included in the last backup.'), findsOneWidget);
    });

    testWidgets('blocked states the explicit blocking reasons', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Wipe account',
            kind: DestructivePreviewKind.blocked,
            blockers: <String>['A sync is in progress.'],
          ),
          intents: _RecordingDestructiveIntents(),
        ),
      );
      expect(find.text('Blocked'), findsOneWidget);
      expect(find.text('A sync is in progress.'), findsOneWidget);
    });

    testWidgets('failed leaves live state unchanged and shows the error', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete permanently',
            kind: DestructivePreviewKind.failed,
            errorMessage: 'The delete could not be completed.',
          ),
          intents: _RecordingDestructiveIntents(),
        ),
      );
      expect(find.text('The delete could not be completed.'), findsOneWidget);
    });
  });

  group('DestructivePreview confirmation gating (UXR-SAFE-002)', () {
    testWidgets('confirm is disabled until the typed phrase matches', (
      WidgetTester tester,
    ) async {
      final _RecordingDestructiveIntents intents =
          _RecordingDestructiveIntents();

      // Not yet matched: confirm disabled.
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete',
            kind: DestructivePreviewKind.ready,
            confirmationMode: ConfirmationMode.typedPhrase,
            requiredConfirmationText: 'DELETE',
            confirmationInput: '',
          ),
          intents: intents,
        ),
      );
      FilledButton confirm = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Delete'),
      );
      expect(confirm.onPressed, isNull);

      // Matched: confirm enabled and emits confirmRequested.
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete',
            kind: DestructivePreviewKind.ready,
            confirmationMode: ConfirmationMode.typedPhrase,
            requiredConfirmationText: 'DELETE',
            confirmationInput: 'DELETE',
          ),
          intents: intents,
        ),
      );
      confirm = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Delete'),
      );
      expect(confirm.onPressed, isNotNull);
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pump();
      expect(intents.confirms, 1);
    });

    testWidgets('confirm is disabled when blocked', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Wipe',
            kind: DestructivePreviewKind.blocked,
            blockers: <String>['Pending changes.'],
          ),
          intents: _RecordingDestructiveIntents(),
        ),
      );
      final FilledButton confirm = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, 'Wipe'),
      );
      expect(confirm.onPressed, isNull);
    });
  });

  group('DestructivePreview cancel is safe + default (UXR-SAFE-002)', () {
    testWidgets('Cancel has initial focus', (WidgetTester tester) async {
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete permanently',
            kind: DestructivePreviewKind.ready,
          ),
          intents: _RecordingDestructiveIntents(),
        ),
      );
      await tester.pumpAndSettle();
      final OutlinedButton cancel = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, 'Cancel'),
      );
      expect(cancel.autofocus, isTrue);
    });

    testWidgets('Escape triggers cancel', (WidgetTester tester) async {
      final _RecordingDestructiveIntents intents =
          _RecordingDestructiveIntents();
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete permanently',
            kind: DestructivePreviewKind.ready,
          ),
          intents: intents,
        ),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(intents.cancels, greaterThanOrEqualTo(1));
    });

    testWidgets('tapping Cancel emits cancelRequested', (
      WidgetTester tester,
    ) async {
      final _RecordingDestructiveIntents intents =
          _RecordingDestructiveIntents();
      await _pump(
        tester,
        DestructivePreview(
          state: const DestructivePreviewState(
            actionLabel: 'Delete permanently',
            kind: DestructivePreviewKind.ready,
          ),
          intents: intents,
        ),
      );
      await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel'));
      await tester.pump();
      expect(intents.cancels, 1);
    });
  });
}
