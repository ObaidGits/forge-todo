/// The desktop global-shortcut adapter behind the [InboundCapturePort]
/// (task 14.8; R-SEARCH-004, design.md §17 / R13).
///
/// A single, remappable global keyboard shortcut opens quick capture from
/// anywhere. Unlike the mobile share-intent adapter — whose delivery is
/// content-derived and therefore idempotent — a global-shortcut press carries
/// no payload: it is a fresh *intent to capture*. Each press therefore emits
/// exactly one [InboundCaptureRequest] tagged [CaptureSource.globalShortcut]
/// with a per-press-unique [InboundCaptureRequest.deliveryId], and (best-effort)
/// opens+focuses the quick-capture surface. The content is typed by the user in
/// that surface and only persisted on confirm through the existing
/// [InboundCaptureService] commit path; a cancel/dismiss persists nothing
/// (R13.2–R13.5).
///
/// The port is plugin-free: the hotkey plumbing lives in the desktop bindings,
/// and the surface open is an injected callback, so the exactly-once emission
/// contract is fully unit-testable without any native channel.
library;

import 'dart:async';

import 'package:forge/features/home/domain/inbound_capture.dart';

/// Emits one [InboundCaptureRequest] per global-shortcut press and, best-effort,
/// opens+focuses the quick-capture surface.
final class GlobalShortcutCapturePort implements InboundCapturePort {
  GlobalShortcutCapturePort({Future<void> Function()? onOpen})
    : _onOpen = onOpen ?? _noOpen;

  static Future<void> _noOpen() async {}

  /// Opens+focuses the quick-capture surface on each press (R13.2). Defaults to
  /// a no-op so the port is usable headless; wired to the desktop widget's
  /// quick-add focus intent at the composition root via [bindOpen].
  Future<void> Function() _onOpen;

  final StreamController<InboundCaptureRequest> _controller =
      StreamController<InboundCaptureRequest>.broadcast();

  /// Monotonic per-press counter that makes every delivery id unique, so two
  /// presses never fold into one idempotent command (each press is a distinct
  /// intent to capture; R13.3).
  int _sequence = 0;

  @override
  Stream<InboundCaptureRequest> get captures => _controller.stream;

  /// Rebinds the surface-open callback after the ProviderScope is available.
  /// Kept mutable so the port can be constructed at the desktop composition
  /// root (before the widget tree) and wired to the live controller later.
  // ignore: use_setters_to_change_properties
  void bindOpen(Future<void> Function() onOpen) => _onOpen = onOpen;

  /// Handles one global-shortcut press: opens+focuses quick capture (R13.2) and
  /// emits exactly one [CaptureSource.globalShortcut] request (R13.3).
  ///
  /// Both steps are best-effort and never throw: a failed surface open or a
  /// closed stream must never crash the single-engine desktop app.
  Future<void> press() async {
    final InboundCaptureRequest request = InboundCaptureRequest(
      source: CaptureSource.globalShortcut,
      deliveryId: _nextDeliveryId(),
    );
    if (!_controller.isClosed) {
      _controller.add(request);
    }
    try {
      await _onOpen();
    } on Object {
      // Opening the surface is best-effort; the request was still emitted.
    }
  }

  /// A per-press-unique, id-safe delivery id. The monotonic sequence guarantees
  /// uniqueness within a session so each press maps to its own command id.
  String _nextDeliveryId() {
    final int n = _sequence++;
    return 'key-${n.toRadixString(16).padLeft(8, '0')}';
  }

  /// Releases the broadcast stream. Safe to call more than once.
  Future<void> dispose() async {
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}
