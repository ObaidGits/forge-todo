import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/desktop_bindings.dart';

/// Unit tests for the [SharedHotkeyRegistry] and [HotkeyChord] (task 14.8;
/// R13.1, R13.7).
///
/// The single shared registry owns BOTH global hotkeys — quick capture and the
/// widget toggle — and guarantees they can never be bound to the same
/// combination: a remap that would collide with the other role is rejected and
/// the current binding is left untouched (never silently overridden).
///
/// **Validates: Requirements R-SEARCH-004**
void main() {
  group('HotkeyChord', () {
    test('detects a conflict on the same key and modifier set', () {
      const HotkeyChord a = HotkeyChord(
        key: PhysicalKeyboardKey.keyN,
        modifiers: <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.alt},
      );
      const HotkeyChord b = HotkeyChord(
        key: PhysicalKeyboardKey.keyN,
        modifiers: <HotkeyModifier>{HotkeyModifier.alt, HotkeyModifier.control},
      );
      const HotkeyChord c = HotkeyChord(
        key: PhysicalKeyboardKey.keyN,
        modifiers: <HotkeyModifier>{HotkeyModifier.control},
      );

      expect(
        a.conflictsWith(b),
        isTrue,
        reason: 'modifier order is irrelevant',
      );
      expect(a, equals(b));
      expect(a.conflictsWith(c), isFalse);
      expect(a == c, isFalse);
    });
  });

  group('SharedHotkeyRegistry', () {
    test('default toggle and capture chords never conflict', () {
      final SharedHotkeyRegistry registry = SharedHotkeyRegistry();
      expect(
        registry.toggleChord.conflictsWith(registry.captureChord),
        isFalse,
      );
    });

    test('rejects remapping capture onto the toggle combination', () {
      final SharedHotkeyRegistry registry = SharedHotkeyRegistry();
      final HotkeyChord before = registry.captureChord;

      final HotkeyRemapResult result = registry.remapCapture(
        registry.toggleChord,
      );

      expect(result.accepted, isFalse);
      expect(result.status, HotkeyRemapStatus.rejectedConflict);
      expect(result.conflictingRole, HotkeyRole.toggle);
      // The existing binding is untouched — never silently overridden.
      expect(registry.captureChord, before);
    });

    test('rejects remapping toggle onto the capture combination', () {
      final SharedHotkeyRegistry registry = SharedHotkeyRegistry();
      final HotkeyChord before = registry.toggleChord;

      final HotkeyRemapResult result = registry.remapToggle(
        registry.captureChord,
      );

      expect(result.rejected, isTrue);
      expect(result.conflictingRole, HotkeyRole.capture);
      expect(registry.toggleChord, before);
    });

    test('accepts remapping capture to a free combination', () {
      final SharedHotkeyRegistry registry = SharedHotkeyRegistry();
      const HotkeyChord free = HotkeyChord(
        key: PhysicalKeyboardKey.space,
        modifiers: <HotkeyModifier>{HotkeyModifier.control, HotkeyModifier.alt},
      );

      final HotkeyRemapResult result = registry.remap(HotkeyRole.capture, free);

      expect(result.accepted, isTrue);
      expect(registry.captureChord, free);
      // And the two hotkeys still cannot collide afterwards.
      expect(
        registry.captureChord.conflictsWith(registry.toggleChord),
        isFalse,
      );
    });

    test(
      'after a swap, the freed combination is assignable to the other role',
      () {
        final SharedHotkeyRegistry registry = SharedHotkeyRegistry();
        const HotkeyChord free = HotkeyChord(
          key: PhysicalKeyboardKey.space,
          modifiers: <HotkeyModifier>{
            HotkeyModifier.control,
            HotkeyModifier.alt,
          },
        );
        final HotkeyChord originalCapture = registry.captureChord;

        // Move capture away, then the toggle may take capture's old combination.
        expect(registry.remapCapture(free).accepted, isTrue);
        expect(registry.remapToggle(originalCapture).accepted, isTrue);
        expect(registry.toggleChord, originalCapture);
      },
    );
  });
}
