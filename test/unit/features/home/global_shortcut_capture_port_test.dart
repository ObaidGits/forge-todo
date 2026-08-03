import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/home/domain/inbound_capture.dart';
import 'package:forge/features/home/infrastructure/global_shortcut_capture_port.dart';

/// Unit tests for the desktop [GlobalShortcutCapturePort] (task 14.8;
/// R-SEARCH-004, design.md §17 / R13).
///
/// The port is the global-shortcut adapter behind [InboundCapturePort]: each
/// press opens+focuses quick capture (R13.2) and emits exactly one
/// [CaptureSource.globalShortcut] request with a per-press-unique delivery id
/// (R13.3). These exercise the plugin-free emission contract directly.
///
/// **Validates: Requirements R-SEARCH-004**
void main() {
  group('GlobalShortcutCapturePort', () {
    test(
      'given_n_presses_when_pressed_then_emits_exactly_n_global_shortcut_requests_with_unique_ids',
      () async {
        final GlobalShortcutCapturePort port = GlobalShortcutCapturePort();
        addTearDown(port.dispose);
        final List<InboundCaptureRequest> emitted = <InboundCaptureRequest>[];
        final StreamSubscription<InboundCaptureRequest> sub = port.captures
            .listen(emitted.add);
        addTearDown(sub.cancel);

        const int presses = 5;
        for (int i = 0; i < presses; i++) {
          await port.press();
        }
        await pumpEventQueue();

        expect(emitted, hasLength(presses));
        expect(
          emitted.every(
            (InboundCaptureRequest r) =>
                r.source == CaptureSource.globalShortcut,
          ),
          isTrue,
        );
        // Every press is a fresh intent to capture: delivery ids never repeat,
        // so two presses can never fold into one idempotent command.
        final Set<String> ids = emitted
            .map((InboundCaptureRequest r) => r.deliveryId)
            .toSet();
        expect(ids, hasLength(presses));
        // A global-shortcut press carries no payload; content is typed later.
        expect(
          emitted.every((InboundCaptureRequest r) => r.sharedText == null),
          isTrue,
        );
      },
    );

    test(
      'given_bound_open_when_pressed_then_opens_surface_per_press',
      () async {
        int opened = 0;
        final GlobalShortcutCapturePort port = GlobalShortcutCapturePort(
          onOpen: () async => opened++,
        );
        addTearDown(port.dispose);

        await port.press();
        await port.press();

        expect(opened, 2);
      },
    );

    test(
      'given_failing_open_when_pressed_then_still_emits_and_never_throws',
      () async {
        final GlobalShortcutCapturePort port = GlobalShortcutCapturePort(
          onOpen: () async => throw StateError('surface unavailable'),
        );
        addTearDown(port.dispose);
        final List<InboundCaptureRequest> emitted = <InboundCaptureRequest>[];
        final StreamSubscription<InboundCaptureRequest> sub = port.captures
            .listen(emitted.add);
        addTearDown(sub.cancel);

        await expectLater(port.press(), completes);
        await pumpEventQueue();

        expect(emitted, hasLength(1));
      },
    );

    test('given_disposed_when_pressed_then_does_not_throw', () async {
      final GlobalShortcutCapturePort port = GlobalShortcutCapturePort();
      await port.dispose();

      await expectLater(port.press(), completes);
    });

    test('bindOpen_rebinds_the_surface_open_callback', () async {
      int opened = 0;
      final GlobalShortcutCapturePort port = GlobalShortcutCapturePort();
      addTearDown(port.dispose);
      port.bindOpen(() async => opened++);

      await port.press();

      expect(opened, 1);
    });
  });
}
