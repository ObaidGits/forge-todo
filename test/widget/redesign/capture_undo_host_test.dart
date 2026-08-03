import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/capture_undo_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/presentation/capture_recent_activity.dart';
import 'package:forge/features/redesign/presentation/capture_undo_controller.dart';
import 'package:forge/features/redesign/presentation/capture_undo_host.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget tests for the capture success-feedback host: the notice renders with
/// Undo-first / Open-second ≥48 dp actions, `Ctrl+Z`/`Cmd+Z` triggers undo,
/// hover pauses the timer, focus is never stolen from the origin, and the
/// persistent Undo-creation alternative is reachable after the timed notice
/// dismisses (`UXR-CAP-007`, `UXR-CAP-008`, `UXR-CAP-009`, `UXR-SAFE-001`).
///
/// **Validates: Requirements UXR-CAP-007, UXR-CAP-008, UXR-CAP-009,
/// UXR-SAFE-001**
const CaptureUndoLabels _labels = CaptureUndoLabels(
  summary: 'Task created',
  undoLabel: 'Undo',
  openLabel: 'Open',
  shortcutHint: 'Press Control or Command + Z to undo',
  undoneAnnouncement: 'Task creation undone',
  failureMessage: 'Could not undo. The task was kept.',
);

CaptureUndoController _buildController({ReverseCreation? reverseCreation}) {
  return CaptureUndoController(
    activeVisibility: const Duration(seconds: 8),
    reverseCreation:
        reverseCreation ?? (TaskId _) async => const UndoCompleted(),
  );
}

Future<CaptureUndoController> _pumpHost(
  WidgetTester tester, {
  ReverseCreation? reverseCreation,
  CaptureOpenTask? onOpenTask,
  Widget? child,
}) async {
  final CaptureUndoController controller = _buildController(
    reverseCreation: reverseCreation,
  );
  addTearDown(controller.dispose);

  await tester.pumpWidget(
    ProviderScope(
      overrides: <Override>[
        captureUndoControllerProvider.overrideWithValue(controller),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: CaptureUndoHost(
            onOpenTask: onOpenTask,
            child: child ?? const _FocusableChild(),
          ),
        ),
      ),
    ),
  );
  return controller;
}

class _FocusableChild extends StatelessWidget {
  const _FocusableChild();

  @override
  Widget build(BuildContext context) {
    return const Center(child: SizedBox(height: 40, child: TextField()));
  }
}

void _show(CaptureUndoController c, {String task = 'task-1'}) {
  c.show(
    taskId: TaskId(task),
    commandId: CommandId('cmd-$task'),
    name: 'Buy milk',
    labels: _labels,
  );
}

void main() {
  testWidgets('renders the notice with Undo first and Open second, ≥48 dp', (
    WidgetTester tester,
  ) async {
    final CaptureUndoController controller = await _pumpHost(tester);

    _show(controller);
    await tester.pump();

    expect(find.text('Task created'), findsOneWidget);
    final Finder undo = find.widgetWithText(TextButton, 'Undo');
    final Finder open = find.widgetWithText(TextButton, 'Open');
    expect(undo, findsOneWidget);
    expect(open, findsOneWidget);

    // Undo comes first (leading) in reading order.
    expect(tester.getTopLeft(undo).dx, lessThan(tester.getTopLeft(open).dx));

    // Both are at least 48 dp targets (`UXR-TKN-008`).
    expect(tester.getSize(undo).height, greaterThanOrEqualTo(48.0));
    expect(tester.getSize(undo).width, greaterThanOrEqualTo(48.0));
    expect(tester.getSize(open).height, greaterThanOrEqualTo(48.0));
    expect(tester.getSize(open).width, greaterThanOrEqualTo(48.0));

    controller.dismiss();
    await tester.pump();
  });

  testWidgets('Ctrl+Z triggers undo while the notice is active', (
    WidgetTester tester,
  ) async {
    int reversed = 0;
    final CaptureUndoController controller = await _pumpHost(
      tester,
      reverseCreation: (TaskId _) async {
        reversed++;
        return const UndoCompleted();
      },
    );

    // Focus the child text field so the shortcut resolves within the host.
    await tester.tap(find.byType(TextField));
    await tester.pump();

    _show(controller);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(reversed, 1);
    expect(controller.hasActiveNotice, isFalse);
  });

  testWidgets('Cmd+Z triggers undo while the notice is active', (
    WidgetTester tester,
  ) async {
    int reversed = 0;
    final CaptureUndoController controller = await _pumpHost(
      tester,
      reverseCreation: (TaskId _) async {
        reversed++;
        return const UndoCompleted();
      },
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();
    _show(controller);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();

    expect(reversed, 1);
  });

  testWidgets('Ctrl+Z does not trigger capture undo when no notice is active', (
    WidgetTester tester,
  ) async {
    int reversed = 0;
    await _pumpHost(
      tester,
      reverseCreation: (TaskId _) async {
        reversed++;
        return const UndoCompleted();
      },
    );
    await tester.tap(find.byType(TextField));
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(reversed, 0);
  });

  testWidgets('the timer dismisses the notice after 8 s of active visibility', (
    WidgetTester tester,
  ) async {
    final CaptureUndoController controller = await _pumpHost(tester);
    _show(controller);
    await tester.pump();
    expect(find.text('Task created'), findsOneWidget);

    await tester.pump(const Duration(seconds: 8));
    await tester.pump();
    expect(controller.hasActiveNotice, isFalse);
    expect(find.text('Task created'), findsNothing);
  });

  testWidgets('pointer hover pauses the countdown; exit resumes it', (
    WidgetTester tester,
  ) async {
    final CaptureUndoController controller = await _pumpHost(tester);
    _show(controller);
    await tester.pump();

    final TestGesture gesture = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
    );
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(find.text('Task created')));
    await tester.pump();

    // Hovered: the notice survives well past the active window.
    await tester.pump(const Duration(seconds: 12));
    expect(controller.hasActiveNotice, isTrue);

    // Exit resumes; the remaining window then elapses.
    await gesture.moveTo(const Offset(-100, -100));
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    await tester.pump();
    expect(controller.hasActiveNotice, isFalse);
  });

  testWidgets('the notice never steals focus from the origin field', (
    WidgetTester tester,
  ) async {
    final CaptureUndoController controller = await _pumpHost(tester);

    await tester.tap(find.byType(TextField));
    await tester.pump();
    final FocusNode before = FocusManager.instance.primaryFocus!;

    _show(controller);
    await tester.pump();
    await tester.pump();

    // Focus stays at the origin; the notice did not autofocus.
    expect(FocusManager.instance.primaryFocus, same(before));

    controller.dismiss();
    await tester.pump();
  });

  testWidgets('Open activates navigation and wins atomically', (
    WidgetTester tester,
  ) async {
    int reversed = 0;
    TaskId? opened;
    final CaptureUndoController controller = await _pumpHost(
      tester,
      reverseCreation: (TaskId _) async {
        reversed++;
        return const UndoCompleted();
      },
      onOpenTask: (TaskId id) => opened = id,
    );
    _show(controller);
    await tester.pump();

    await tester.tap(find.widgetWithText(TextButton, 'Open'));
    await tester.pumpAndSettle();

    expect(opened, TaskId('task-1'));
    expect(reversed, 0);
    expect(controller.hasActiveNotice, isFalse);
  });

  testWidgets(
    'persistent Undo creation is reachable in Recent Activity after timeout',
    (WidgetTester tester) async {
      int reversed = 0;
      final CaptureUndoController controller = await _pumpHost(
        tester,
        reverseCreation: (TaskId _) async {
          reversed++;
          return const UndoCompleted();
        },
      );
      _show(controller, task: 'task-77');

      // Let the transient notice time out.
      await tester.pump(const Duration(seconds: 8));
      await tester.pump();
      expect(controller.hasActiveNotice, isFalse);
      // Reversibility survives via the persistent entry.
      expect(controller.hasEntry(TaskId('task-77')), isTrue);

      // Render the Recent Activity surface over the same controller.
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            captureUndoControllerProvider.overrideWithValue(controller),
          ],
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const Scaffold(body: CaptureRecentActivitySheet()),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Buy milk'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Undo'));
      await tester.pumpAndSettle();

      expect(reversed, 1);
      expect(controller.hasEntry(TaskId('task-77')), isFalse);
    },
  );
}
