/// Wave 13 completion property suite — global-shortcut exactly-once emission.
///
/// Exercises the desktop global-shortcut wiring ([DesktopShell] +
/// [SharedHotkeyRegistry], R13.1/R13.2/R13.7) with a plugin-free
/// [GlobalHotkeyBinder] double (no real window/tray/hotkey plugins). The double
/// models each OS grab independently: a simulated key press fires *every* active
/// registration for that chord, so a duplicate registration would be observable
/// as a duplicate emission. Properties, proven across randomized operation
/// sequences (repeated start, toggle enable/disable, remaps):
///
/// * **At most one active grab per hotkey.** The capture (and toggle) chord is
///   never registered more than once concurrently — repeated `start()` and
///   enable calls do not stack grabs.
/// * **Exactly-once emission.** Each capture-key press invokes the capture
///   action exactly once (never zero while registered, never twice), and a
///   capture press never triggers the widget toggle.
/// * **Remap moves the grab atomically.** After remapping capture to a free
///   chord, the new chord fires exactly once and the old chord fires zero.
///
/// **Validates: Requirements NFR-REL-003, R-GEN-005**
library;

import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/desktop_bindings.dart';

import '../../../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-COMPLETION-SHORTCUT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('14.16'),
  requirements: <RequirementId>[
    RequirementId('NFR-REL-003'),
    RequirementId('R-GEN-005'),
  ],
);

/// A plugin-free [GlobalHotkeyBinder] double that models every OS grab as an
/// independent live registration. A press fires all active callbacks for a
/// chord, so a leaked/duplicate registration surfaces as a duplicate emission.
final class _MultiGrabBinder implements GlobalHotkeyBinder {
  bool succeed = true;
  final Map<HotkeyChord, List<Future<void> Function()>> _grabs =
      <HotkeyChord, List<Future<void> Function()>>{};

  int activeGrabs(HotkeyChord chord) => _grabs[chord]?.length ?? 0;

  /// Simulates an OS key press for [chord]: invokes every active callback.
  Future<void> press(HotkeyChord chord) async {
    final List<Future<void> Function()> callbacks =
        List<Future<void> Function()>.of(_grabs[chord] ?? const []);
    for (final Future<void> Function() cb in callbacks) {
      await cb();
    }
  }

  @override
  Future<bool> register(
    HotkeyChord chord,
    Future<void> Function() onPressed,
  ) async {
    if (!succeed) {
      return false;
    }
    (_grabs[chord] ??= <Future<void> Function()>[]).add(onPressed);
    return true;
  }

  @override
  Future<void> unregister(HotkeyChord chord) async {
    final List<Future<void> Function()>? grabs = _grabs[chord];
    if (grabs == null || grabs.isEmpty) {
      return;
    }
    grabs.removeLast();
    if (grabs.isEmpty) {
      _grabs.remove(chord);
    }
  }
}

// A pool of free chords never equal to the default toggle/capture combos.
const List<HotkeyChord> _freeChords = <HotkeyChord>[
  HotkeyChord(
    key: PhysicalKeyboardKey.space,
    modifiers: <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.alt},
  ),
  HotkeyChord(
    key: PhysicalKeyboardKey.keyK,
    modifiers: <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.shift},
  ),
  HotkeyChord(
    key: PhysicalKeyboardKey.keyJ,
    modifiers: <HotkeyModifier>{HotkeyModifier.meta, HotkeyModifier.alt},
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DesktopShell global-shortcut exactly-once properties', () {
    testWithEvidence(
      _evidence('CAPTURE-EXACTLY-ONCE'),
      'each capture press emits exactly one capture action with a single '
      'active grab across randomized operation sequences',
      () async {
        for (int seed = 0; seed < 200; seed += 1) {
          final Random rng = Random(seed);

          final _MultiGrabBinder binder = _MultiGrabBinder();
          final DesktopShell shell = DesktopShell(
            hotkeys: binder,
            registry: SharedHotkeyRegistry(),
          );
          int captureCount = 0;
          int toggleCount = 0;
          shell.bind(
            DesktopShellActions(
              onOpenFull: () async {},
              onToggleWidget: () async => toggleCount++,
              onQuickAdd: () async {},
              onCapture: () async => captureCount++,
              onClose: () async {},
              onQuit: () async {},
            ),
          );

          await shell.start();
          expect(
            shell.captureHotkeyRegistered,
            isTrue,
            reason: 'seed=$seed capture not registered at start',
          );

          int expectedCaptureEmissions = 0;

          final int ops = 1 + rng.nextInt(6);
          for (int op = 0; op < ops; op += 1) {
            switch (rng.nextInt(4)) {
              case 0:
                // Repeated start must be idempotent (no extra grabs).
                await shell.start();
              case 1:
                // Toggle enable/disable affects only the toggle hotkey.
                await shell.applyHotkeyEnabled(rng.nextBool());
              case 2:
                // Remap the toggle onto a free chord (never the capture combo).
                await shell.remap(
                  HotkeyRole.toggle,
                  _freeChords[rng.nextInt(_freeChords.length)],
                );
              case 3:
                // A capture press: exactly one emission.
                await binder.press(shell.registry.captureChord);
                expectedCaptureEmissions += 1;
            }

            // Invariant after every op: never more than one active capture grab.
            expect(
              binder.activeGrabs(shell.registry.captureChord),
              lessThanOrEqualTo(1),
              reason: 'seed=$seed op=$op stacked capture grabs',
            );
            expect(
              captureCount,
              expectedCaptureEmissions,
              reason: 'seed=$seed op=$op capture emissions drifted',
            );
          }

          // A final capture press still emits exactly once.
          final int before = captureCount;
          await binder.press(shell.registry.captureChord);
          expect(
            captureCount,
            before + 1,
            reason: 'seed=$seed final press not exactly-once',
          );
          // Capture never triggered the widget toggle.
          expect(toggleCount, 0, reason: 'seed=$seed capture leaked to toggle');

          await shell.stop();
        }
      },
    );

    testWithEvidence(
      _evidence('REMAP-MOVES-GRAB'),
      'remapping capture to a free chord moves the single grab: the new chord '
      'fires once and the old chord fires zero',
      () async {
        for (int seed = 0; seed < 100; seed += 1) {
          final Random rng = Random(seed);
          final _MultiGrabBinder binder = _MultiGrabBinder();
          final DesktopShell shell = DesktopShell(
            hotkeys: binder,
            registry: SharedHotkeyRegistry(),
          );
          int captureCount = 0;
          shell.bind(
            DesktopShellActions(
              onOpenFull: () async {},
              onToggleWidget: () async {},
              onQuickAdd: () async {},
              onCapture: () async => captureCount++,
              onClose: () async {},
              onQuit: () async {},
            ),
          );
          await shell.start();

          final HotkeyChord oldChord = shell.registry.captureChord;
          final HotkeyChord newChord =
              _freeChords[rng.nextInt(_freeChords.length)];
          final HotkeyRemapResult result = await shell.remap(
            HotkeyRole.capture,
            newChord,
          );
          expect(result.accepted, isTrue, reason: 'seed=$seed remap rejected');

          // The old chord no longer fires.
          await binder.press(oldChord);
          expect(captureCount, 0, reason: 'seed=$seed old chord still fired');

          // The new chord fires exactly once, with a single active grab.
          expect(
            binder.activeGrabs(newChord),
            1,
            reason: 'seed=$seed new chord not singly-grabbed',
          );
          await binder.press(newChord);
          expect(captureCount, 1, reason: 'seed=$seed new chord not once');

          await shell.stop();
        }
      },
    );
  });
}
