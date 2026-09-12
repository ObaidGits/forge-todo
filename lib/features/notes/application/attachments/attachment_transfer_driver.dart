/// Triggers attachment byte transfers when a sync pass succeeds (R-NOTE-006).
///
/// ## Why this listens instead of being called
///
/// The obvious wiring is "call the runner at the end of `syncNow`". That would
/// couple the sync service to attachments and, worse, make a transfer failure part
/// of a sync result — a sync that pushed and pulled every row correctly would
/// report failure because one 40 MB file did not finish. They are separate
/// concerns with separate retries, so this observes the outcome instead.
///
/// `lastSuccessAtUtcMicros` advancing is the signal: it moves only when a pass
/// actually succeeded, so a failed or skipped pass triggers nothing, and a
/// reconnect storm cannot trigger repeatedly without real progress.
///
/// It is notified with a timestamp rather than subscribing to sync's status type on
/// purpose: this feature may not depend on another feature's domain, and it
/// genuinely needs one number — not sync's link state, cursor, or conflict counts.
/// The composition root observes sync and calls [onSyncSucceeded]. That also avoids
/// a stream bridge whose only job would be carrying an int.
///
/// A periodic sweep backs it up. Bytes can be outstanding with no sync pass in
/// sight — an upload interrupted by a dropped connection, a file whose key was not
/// yet unlocked, a download that failed once — and without a sweep those wait for
/// the user's next edit. The work list is derived and every step is idempotent, so
/// an extra pass that finds nothing costs one query.
library;

import 'dart:async';

import 'package:forge/features/notes/application/attachments/attachment_transfer_runner.dart';

final class AttachmentTransferDriver {
  AttachmentTransferDriver({
    required this.runner,
    this.sweepInterval = const Duration(minutes: 5),
  });

  final AttachmentTransferRunner runner;

  /// How often to sweep for work no sync pass announced.
  final Duration sweepInterval;

  Timer? _sweep;
  int? _lastSeenSuccess;
  bool _started = false;

  /// Begins observing. Idempotent, so a second call is harmless.
  void start() {
    if (_started) {
      return;
    }
    _started = true;
    _sweep = Timer.periodic(sweepInterval, (Timer _) => _trigger());
    // One pass at startup: a device that was signed in, received metadata, then
    // closed before the bytes arrived would otherwise show an attachment with no
    // file until something else happened to trigger a pass.
    _trigger();
  }

  /// Called by the composition root when sync reports a successful pass.
  ///
  /// [successAtUtcMicros] is sync's own "last success" instant. A pass is triggered
  /// only when it ADVANCES, so a repeated status emission, a failed pass, or a
  /// reconnect storm does nothing.
  void onSyncSucceeded(int? successAtUtcMicros) {
    final int? success = successAtUtcMicros;
    if (success == null) {
      return;
    }
    final int? previous = _lastSeenSuccess;
    _lastSeenSuccess = success;
    if (previous == null || success > previous) {
      _trigger();
    }
  }

  void _trigger() {
    // Deliberately not awaited: this is a fire-and-forget background pass, and
    // the runner both suppresses overlap and swallows its own failures.
    unawaited(runner.runOnce());
  }

  Future<void> dispose() async {
    _sweep?.cancel();
    _sweep = null;
    _started = false;
  }
}
