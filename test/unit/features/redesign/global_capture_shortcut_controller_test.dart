import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/global_capture_shortcut_providers.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';

/// Tests the Riverpod controller that resolves the capture shortcut at startup
/// and drives reassignment (`UXR-CAP-011`).
///
/// **Validates: Requirements UXR-CAP-011**
void main() {
  final CaptureChord ctrlN = captureChordFrom(
    LogicalKeyboardKey.keyN,
    label: 'N',
    modifiers: const <CaptureModifier>{CaptureModifier.control},
  );
  final CaptureChord ctrlK = captureChordFrom(
    LogicalKeyboardKey.keyK,
    label: 'K',
    modifiers: const <CaptureModifier>{CaptureModifier.control},
  );
  final CaptureChord altJ = captureChordFrom(
    LogicalKeyboardKey.keyJ,
    label: 'J',
    modifiers: const <CaptureModifier>{CaptureModifier.alt},
  );

  ProviderContainer containerWith(List<ForgeCommandBinding> reserved) {
    final ProviderContainer container = ProviderContainer(
      overrides: <Override>[
        reservedCaptureBindingsProvider.overrideWithValue(reserved),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.linux);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test(
    'startup binds the platform default Ctrl+N with no reserved conflict',
    () {
      final ProviderContainer container = containerWith(
        const <ForgeCommandBinding>[],
      );
      final GlobalCaptureShortcut state = container.read(
        globalCaptureShortcutProvider,
      );
      expect(state, isA<CaptureShortcutAssigned>());
      expect(state.chord, equals(ctrlN));
    },
  );

  test(
    'startup resolves to Not assigned when the default chord is reserved',
    () {
      final ProviderContainer container = containerWith(<ForgeCommandBinding>[
        ForgeCommandBinding(
          commandId: 'os.new',
          label: 'New window',
          chord: ctrlN,
        ),
      ]);
      final GlobalCaptureShortcut state = container.read(
        globalCaptureShortcutProvider,
      );
      expect(state, isA<CaptureShortcutNotAssigned>());
      expect(
        (state as CaptureShortcutNotAssigned).conflictingCommand,
        'New window',
      );
    },
  );

  test('reassign rejects a chord that duplicates a Forge command', () {
    final ProviderContainer container = containerWith(
      const <ForgeCommandBinding>[],
    );
    final GlobalCaptureShortcutController controller = container.read(
      globalCaptureShortcutProvider.notifier,
    );
    // Ctrl+K is the built-in Search binding.
    final CaptureReassignOutcome outcome = controller.reassign(ctrlK);
    expect(outcome, isA<CaptureReassignRejectedDuplicate>());
    expect(
      (outcome as CaptureReassignRejectedDuplicate).conflictingCommand,
      'Search',
    );
    // State unchanged (still the default assignment).
    expect(container.read(globalCaptureShortcutProvider).chord, equals(ctrlN));
  });

  test('reassign to a free chord binds it', () {
    final ProviderContainer container = containerWith(
      const <ForgeCommandBinding>[],
    );
    final GlobalCaptureShortcutController controller = container.read(
      globalCaptureShortcutProvider.notifier,
    );
    final CaptureReassignOutcome outcome = controller.reassign(altJ);
    expect(outcome.accepted, isTrue);
    expect(container.read(globalCaptureShortcutProvider).chord, equals(altJ));
  });

  test('resetToDefault restores the platform default chord', () {
    final ProviderContainer container = containerWith(
      const <ForgeCommandBinding>[],
    );
    final GlobalCaptureShortcutController controller = container.read(
      globalCaptureShortcutProvider.notifier,
    );
    controller.reassign(altJ);
    controller.resetToDefault();
    expect(container.read(globalCaptureShortcutProvider).chord, equals(ctrlN));
  });

  test('Apple platform default is Cmd+N', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    final ProviderContainer container = containerWith(
      const <ForgeCommandBinding>[],
    );
    final CaptureChord cmdN = captureChordFrom(
      LogicalKeyboardKey.keyN,
      label: 'N',
      modifiers: const <CaptureModifier>{CaptureModifier.meta},
    );
    expect(container.read(globalCaptureShortcutProvider).chord, equals(cmdN));
  });
}
