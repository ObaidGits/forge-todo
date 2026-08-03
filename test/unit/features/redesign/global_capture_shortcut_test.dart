import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';

/// Unit tests for the pure global-capture-shortcut policy (`UXR-CAP-011`).
///
/// The model is platform-free, so the default chord, startup conflict
/// detection (→ "Not assigned"), duplicate rejection on reassign, and the
/// reassign resolution outcomes are all exercised without a window or a
/// keyboard.
///
/// **Validates: Requirements UXR-CAP-011**
void main() {
  // Logical-key ids mirroring Flutter's LogicalKeyboardKey.keyId so the test
  // stays platform-free while matching the real chords.
  const int nKeyId = 0x00000000006e; // n
  const int kKeyId = 0x00000000006b; // k
  const int mKeyId = 0x00000000006d; // m

  CaptureChord ctrl(int keyId, String label, {bool shift = false}) =>
      CaptureChord(
        keyId: keyId,
        keyLabel: label,
        modifiers: <CaptureModifier>{
          CaptureModifier.control,
          if (shift) CaptureModifier.shift,
        },
      );

  CaptureChord cmd(int keyId, String label) => CaptureChord(
    keyId: keyId,
    keyLabel: label,
    modifiers: <CaptureModifier>{CaptureModifier.meta},
  );

  final CaptureChord ctrlN = ctrl(nKeyId, 'N');
  final CaptureChord cmdN = cmd(nKeyId, 'N');
  final CaptureChord ctrlK = ctrl(kKeyId, 'K');

  group('CaptureChord identity and labels', () {
    test('same key + same modifiers conflict regardless of set order', () {
      final CaptureChord a = CaptureChord(
        keyId: nKeyId,
        keyLabel: 'N',
        modifiers: <CaptureModifier>{
          CaptureModifier.control,
          CaptureModifier.shift,
        },
      );
      final CaptureChord b = CaptureChord(
        keyId: nKeyId,
        keyLabel: 'N',
        modifiers: <CaptureModifier>{
          CaptureModifier.shift,
          CaptureModifier.control,
        },
      );
      expect(a.conflictsWith(b), isTrue);
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
    });

    test('different modifiers do not conflict', () {
      expect(ctrlN.conflictsWith(cmdN), isFalse);
    });

    test('different key does not conflict', () {
      expect(ctrlN.conflictsWith(ctrlK), isFalse);
    });

    test('label renders modifiers then key', () {
      expect(ctrlN.label, 'Ctrl+N');
      expect(cmdN.label, 'Cmd+N');
      expect(ctrl(nKeyId, 'N', shift: true).label, 'Ctrl+Shift+N');
    });
  });

  group('resolve — startup/settings conflict detection (UXR-CAP-011)', () {
    test('no reserved conflict binds the candidate chord', () {
      const GlobalCaptureShortcutResolver resolver =
          GlobalCaptureShortcutResolver();
      final GlobalCaptureShortcut resolved = resolver.resolve(ctrlN);
      expect(resolved, isA<CaptureShortcutAssigned>());
      expect(resolved.isAssigned, isTrue);
      expect(resolved.chord, equals(ctrlN));
    });

    test('reserved conflict leaves capture Not assigned and names the '
        'command', () {
      final GlobalCaptureShortcutResolver resolver =
          GlobalCaptureShortcutResolver(
            reserved: <ForgeCommandBinding>[
              ForgeCommandBinding(
                commandId: 'os.newWindow',
                label: 'New window',
                chord: ctrlN,
              ),
            ],
          );
      final GlobalCaptureShortcut resolved = resolver.resolve(ctrlN);
      expect(resolved, isA<CaptureShortcutNotAssigned>());
      expect(resolved.isAssigned, isFalse);
      expect(resolved.chord, isNull);
      expect(
        (resolved as CaptureShortcutNotAssigned).conflictingCommand,
        'New window',
      );
    });

    test('the existing higher-priority binding wins rather than being '
        'shadowed', () {
      // A reserved binding on Ctrl+N means the default capture chord must not
      // shadow it: capture is unbound.
      final GlobalCaptureShortcutResolver resolver =
          GlobalCaptureShortcutResolver(
            reserved: <ForgeCommandBinding>[
              ForgeCommandBinding(
                commandId: 'os.reserved',
                label: 'System',
                chord: cmdN,
              ),
            ],
          );
      // Ctrl+N is free even though Cmd+N is reserved.
      expect(resolver.resolve(ctrlN), isA<CaptureShortcutAssigned>());
      // Cmd+N is reserved -> Not assigned.
      expect(resolver.resolve(cmdN), isA<CaptureShortcutNotAssigned>());
    });
  });

  group('reassign — duplicate rejection and resolution (UXR-CAP-011)', () {
    final GlobalCaptureShortcutResolver resolver =
        GlobalCaptureShortcutResolver(
          forgeCommands: <ForgeCommandBinding>[
            ForgeCommandBinding(
              commandId: 'search',
              label: 'Search',
              chord: ctrlK,
            ),
          ],
          reserved: <ForgeCommandBinding>[
            ForgeCommandBinding(
              commandId: 'os.reserved',
              label: 'System command',
              chord: ctrl(mKeyId, 'M'),
            ),
          ],
        );

    test('a chord duplicating another Forge command is rejected before save '
        'and names the clash', () {
      final CaptureReassignOutcome outcome = resolver.reassign(ctrlK);
      expect(outcome, isA<CaptureReassignRejectedDuplicate>());
      expect(outcome.rejected, isTrue);
      expect(outcome.accepted, isFalse);
      expect(outcome.resolved, isNull);
      expect(
        (outcome as CaptureReassignRejectedDuplicate).conflictingCommand,
        'Search',
      );
    });

    test('a free chord is accepted and binds', () {
      final CaptureReassignOutcome outcome = resolver.reassign(cmdN);
      expect(outcome, isA<CaptureReassignAssigned>());
      expect(outcome.accepted, isTrue);
      expect(outcome.resolved, isA<CaptureShortcutAssigned>());
      expect(outcome.resolved!.chord, equals(cmdN));
    });

    test('a reserved chord is accepted but resolves to Not assigned', () {
      final CaptureReassignOutcome outcome = resolver.reassign(
        ctrl(mKeyId, 'M'),
      );
      expect(outcome, isA<CaptureReassignNotAssigned>());
      expect(outcome.rejected, isFalse);
      expect(outcome.resolved, isA<CaptureShortcutNotAssigned>());
      expect(
        (outcome.resolved! as CaptureShortcutNotAssigned).conflictingCommand,
        'System command',
      );
    });

    test('duplicate rejection takes precedence over a reserved conflict', () {
      // A chord that is both a Forge duplicate and reserved is rejected as a
      // duplicate (checked first) rather than silently unbound.
      final GlobalCaptureShortcutResolver both = GlobalCaptureShortcutResolver(
        forgeCommands: <ForgeCommandBinding>[
          ForgeCommandBinding(
            commandId: 'search',
            label: 'Search',
            chord: ctrlK,
          ),
        ],
        reserved: <ForgeCommandBinding>[
          ForgeCommandBinding(commandId: 'os', label: 'OS', chord: ctrlK),
        ],
      );
      expect(both.reassign(ctrlK), isA<CaptureReassignRejectedDuplicate>());
    });
  });
}
