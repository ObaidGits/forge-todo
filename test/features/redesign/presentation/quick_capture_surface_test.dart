import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';
import 'package:forge/core/ui/components/status_indicator.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';
import 'package:forge/features/redesign/presentation/resolved_area_chip.dart';

/// Widget tests for the unified [QuickCaptureSurface]: the three presentation
/// variants render, the title focuses on open, Enter is IME-aware, the empty-
/// title inline failure shows, submit is locked while committing, and the
/// resolved-area chip appears only for a non-Personal area (`UXR-CAP-002`,
/// `UXR-CAP-004`, `UXR-CAP-005`, `UXR-CTX-005`, `UXR-CMP-002`).
///
/// **Validates: Requirements UXR-CAP-002, UXR-CAP-003, UXR-CAP-004,
/// UXR-CAP-005, UXR-CMP-002, UXR-CTX-005**
class _RecordingIntents implements QuickCaptureIntents {
  int submitCount = 0;
  int retryCount = 0;
  int detailsCount = 0;
  String? lastTitle;
  bool? lastIme;

  @override
  void titleChanged(String value, {required bool isImeComposing}) {
    lastTitle = value;
    lastIme = isImeComposing;
  }

  @override
  void areaSelected(LifeAreaId areaId) {}

  @override
  void dueIntentSelected(DueIntent value) {}

  @override
  void detailsRequested() => detailsCount++;

  @override
  Future<CommitResult<TaskId>> submit() async {
    submitCount++;
    return CommitCommitted<TaskId>(TaskId('task-1'));
  }

  @override
  Future<CommitResult<TaskId>> retry() async {
    retryCount++;
    return CommitCommitted<TaskId>(TaskId('task-1'));
  }

  @override
  Future<CancelResult> cancelRequested() async => const CancelClosed();

  @override
  Future<UndoResult> undo(CommandId commandId) async => const UndoUnavailable();

  @override
  void openCreated(TaskId taskId) {}
}

const QuickCaptureLabels _labels = QuickCaptureLabels(
  title: 'Quick Capture',
  fieldLabel: 'Add a task',
  fieldHint: 'What needs doing?',
  submitLabel: 'Add',
  cancelLabel: 'Cancel',
  retryLabel: 'Try again',
);

QuickCaptureViewState _state({
  String title = '',
  bool isImeComposing = false,
  CapturePhase phase = CapturePhase.idle,
  CreationAreaContext area = CreationAreaContext.personal,
  Map<CaptureField, String> errors = const <CaptureField, String>{},
  bool canSubmit = true,
}) {
  return QuickCaptureViewState(
    title: title,
    isImeComposing: isImeComposing,
    area: area,
    due: const NoDueIntent(),
    phase: phase,
    errors: errors,
    canSubmit: canSubmit,
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required QuickCaptureViewState state,
  required QuickCaptureIntents intents,
  required TextEditingController controller,
  required FocusNode focusNode,
  QuickCaptureVariant variant = QuickCaptureVariant.inlineToday,
  String? resolvedAreaName,
  bool autofocus = false,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(),
      home: Scaffold(
        body: QuickCaptureSurface(
          state: state,
          intents: intents,
          titleController: controller,
          titleFocusNode: focusNode,
          labels: _labels,
          variant: variant,
          resolvedAreaName: resolvedAreaName,
          autofocus: autofocus,
        ),
      ),
    ),
  );
}

void main() {
  group('variants render (UXR-CAP-002)', () {
    for (final QuickCaptureVariant variant in QuickCaptureVariant.values) {
      testWidgets('$variant renders the field and submit action', (
        WidgetTester tester,
      ) async {
        final TextEditingController controller = TextEditingController();
        final FocusNode focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await _pump(
          tester,
          state: _state(),
          intents: _RecordingIntents(),
          controller: controller,
          focusNode: focusNode,
          variant: variant,
        );

        expect(find.byType(TextField), findsOneWidget);
        expect(find.text('Add'), findsOneWidget);
      });
    }
  });

  testWidgets('the title receives focus on open (UXR-CAP-004)', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController();
    final FocusNode focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await _pump(
      tester,
      state: _state(),
      intents: _RecordingIntents(),
      controller: controller,
      focusNode: focusNode,
      autofocus: true,
    );
    await tester.pumpAndSettle();

    expect(focusNode.hasFocus, isTrue);
  });

  group('IME-aware Enter (UXR-CAP-004)', () {
    testWidgets('Enter submits when composition is complete', (
      WidgetTester tester,
    ) async {
      final TextEditingController controller = TextEditingController(
        text: 'Task',
      );
      final FocusNode focusNode = FocusNode();
      final _RecordingIntents intents = _RecordingIntents();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        state: _state(title: 'Task', phase: CapturePhase.composing),
        intents: intents,
        controller: controller,
        focusNode: focusNode,
      );
      focusNode.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(intents.submitCount, 1);
    });

    testWidgets('Enter does not submit while the IME is composing', (
      WidgetTester tester,
    ) async {
      final TextEditingController controller = TextEditingController(
        text: 'Ta',
      );
      final FocusNode focusNode = FocusNode();
      final _RecordingIntents intents = _RecordingIntents();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        state: _state(
          title: 'Ta',
          isImeComposing: true,
          phase: CapturePhase.composing,
        ),
        intents: intents,
        controller: controller,
        focusNode: focusNode,
      );
      focusNode.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(intents.submitCount, 0);
    });

    testWidgets('Shift+Enter does not submit', (WidgetTester tester) async {
      final TextEditingController controller = TextEditingController(
        text: 'Task',
      );
      final FocusNode focusNode = FocusNode();
      final _RecordingIntents intents = _RecordingIntents();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        state: _state(title: 'Task', phase: CapturePhase.composing),
        intents: intents,
        controller: controller,
        focusNode: focusNode,
      );
      focusNode.requestFocus();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(intents.submitCount, 0);
    });
  });

  testWidgets('empty-title inline failure is shown (UXR-CAP-005)', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController();
    final FocusNode focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await _pump(
      tester,
      state: _state(
        phase: CapturePhase.validationFailure,
        errors: const <CaptureField, String>{
          CaptureField.title: 'Enter a title to add a task.',
        },
      ),
      intents: _RecordingIntents(),
      controller: controller,
      focusNode: focusNode,
    );

    expect(find.text('Enter a title to add a task.'), findsOneWidget);
  });

  testWidgets('submit is locked (disabled) while committing (UXR-CMP-002)', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController(
      text: 'Task',
    );
    final FocusNode focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await _pump(
      tester,
      state: _state(
        title: 'Task',
        phase: CapturePhase.committing,
        canSubmit: false,
      ),
      intents: _RecordingIntents(),
      controller: controller,
      focusNode: focusNode,
    );

    final FilledButton button = tester.widget<FilledButton>(
      find.byType(FilledButton),
    );
    expect(button.onPressed, isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  group('resolved-area chip (UXR-CTX-005)', () {
    testWidgets('shown for a non-Personal area with a name', (
      WidgetTester tester,
    ) async {
      final TextEditingController controller = TextEditingController();
      final FocusNode focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        state: _state(
          area: CreationAreaContext(
            areaId: LifeAreaId('area-health'),
            source: CreationAreaSource.sessionExplicit,
          ),
        ),
        intents: _RecordingIntents(),
        controller: controller,
        focusNode: focusNode,
        resolvedAreaName: 'Health',
      );

      expect(find.byType(ResolvedAreaChip), findsOneWidget);
      expect(find.text('Health'), findsOneWidget);
    });

    testWidgets('hidden for the Personal fallback area', (
      WidgetTester tester,
    ) async {
      final TextEditingController controller = TextEditingController();
      final FocusNode focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        state: _state(),
        intents: _RecordingIntents(),
        controller: controller,
        focusNode: focusNode,
        resolvedAreaName: null,
      );

      expect(find.byType(ResolvedAreaChip), findsNothing);
    });

    testWidgets('editing the chip requests the details/area flow', (
      WidgetTester tester,
    ) async {
      final TextEditingController controller = TextEditingController();
      final FocusNode focusNode = FocusNode();
      final _RecordingIntents intents = _RecordingIntents();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        state: _state(
          area: CreationAreaContext(
            areaId: LifeAreaId('area-health'),
            source: CreationAreaSource.sessionExplicit,
          ),
        ),
        intents: intents,
        controller: controller,
        focusNode: focusNode,
        resolvedAreaName: 'Health',
      );

      await tester.tap(find.text('Health'));
      await tester.pump();

      expect(intents.detailsCount, 1);
    });
  });

  testWidgets('typing emits titleChanged with the IME composition flag', (
    WidgetTester tester,
  ) async {
    final TextEditingController controller = TextEditingController();
    final FocusNode focusNode = FocusNode();
    final _RecordingIntents intents = _RecordingIntents();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await _pump(
      tester,
      state: _state(),
      intents: intents,
      controller: controller,
      focusNode: focusNode,
    );

    await tester.enterText(find.byType(TextField), 'Hello');
    await tester.pump();

    expect(intents.lastTitle, 'Hello');
    expect(intents.lastIme, isFalse);
  });

  group('storage-failure Retry (UXR-CAP-010, UXR-SAFE-003)', () {
    testWidgets(
      'a storage failure shows the retained input and a Retry action',
      (WidgetTester tester) async {
        final TextEditingController controller = TextEditingController(
          text: 'Keep me',
        );
        final FocusNode focusNode = FocusNode();
        final _RecordingIntents intents = _RecordingIntents();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await _pump(
          tester,
          state: _state(
            title: 'Keep me',
            phase: CapturePhase.storageFailure,
            errors: const <CaptureField, String>{
              CaptureField.general:
                  'Task wasn\'t saved. Your text is still here.',
            },
          ),
          intents: intents,
          controller: controller,
          focusNode: focusNode,
        );

        // Input is retained and the failure is reported as text (not color).
        expect(controller.text, 'Keep me');
        expect(
          find.text('Task wasn\'t saved. Your text is still here.'),
          findsOneWidget,
        );
        expect(find.text('Try again'), findsOneWidget);

        await tester.tap(find.text('Try again'));
        await tester.pump();

        expect(intents.retryCount, 1);
      },
    );

    testWidgets('no Retry action is shown outside a storage failure', (
      WidgetTester tester,
    ) async {
      final TextEditingController controller = TextEditingController(
        text: 'Task',
      );
      final FocusNode focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await _pump(
        tester,
        state: _state(title: 'Task', phase: CapturePhase.composing),
        intents: _RecordingIntents(),
        controller: controller,
        focusNode: focusNode,
      );

      expect(find.text('Try again'), findsNothing);
    });
  });

  group('no in-capture sync status (UXR-CAP-010)', () {
    for (final CapturePhase phase in CapturePhase.values) {
      testWidgets('$phase renders no StatusIndicator', (
        WidgetTester tester,
      ) async {
        final TextEditingController controller = TextEditingController(
          text: phase == CapturePhase.idle ? '' : 'Task',
        );
        final FocusNode focusNode = FocusNode();
        addTearDown(controller.dispose);
        addTearDown(focusNode.dispose);

        await _pump(
          tester,
          state: _state(
            title: phase == CapturePhase.idle ? '' : 'Task',
            phase: phase,
            errors: phase == CapturePhase.storageFailure
                ? const <CaptureField, String>{
                    CaptureField.general: 'Saving failed.',
                  }
                : const <CaptureField, String>{},
          ),
          intents: _RecordingIntents(),
          controller: controller,
          focusNode: focusNode,
        );

        expect(find.byType(StatusIndicator), findsNothing);
      });
    }
  });
}
