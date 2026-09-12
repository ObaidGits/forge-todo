/// A one-slot indirection that lets the sync engine report progress to the
/// service that owns the observable status (R-SYNC-005).
///
/// The two need each other: the engine produces progress, and the status the UI
/// watches lives on the service — but the service is constructed *with* the
/// engine, so the engine cannot be handed the service's method at build time.
/// Rather than making the engine mutable or the service lazily-injected, the
/// composition root creates this relay first, gives the engine [report], and lets
/// the service attach once it exists.
library;

import 'package:forge/features/sync/domain/sync_state.dart';

/// Forwards [SyncActivity] to whichever observer is currently attached.
final class SyncProgressRelay {
  /// The current observer, or null when nothing is watching.
  void Function(SyncActivity activity)? _sink;

  /// Attaches [sink] as the observer, replacing any previous one.
  void attach(void Function(SyncActivity activity) sink) => _sink = sink;

  /// Detaches the current observer.
  void detach() => _sink = null;

  /// Forwards [activity] to the attached observer, if any.
  ///
  /// A throwing observer is contained: progress reporting is decoration over the
  /// exchange, and a broken indicator must not be able to fail a sync that is
  /// otherwise succeeding.
  void report(SyncActivity activity) {
    final void Function(SyncActivity activity)? sink = _sink;
    if (sink == null) {
      return;
    }
    try {
      sink(activity);
    } on Object {
      // Deliberately swallowed; see the doc comment above.
    }
  }
}
