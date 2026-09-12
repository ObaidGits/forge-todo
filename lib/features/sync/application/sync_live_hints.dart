/// The lifecycle of an optional live inbound-hint channel (R-SYNC-003,
/// R-SYNC-005; data-model.md §6 "Realtime is only a pull hint").
///
/// A live channel is pure acceleration. It tells a device "there may be new
/// server changes"; the ordered pull through the cursor remains the only thing
/// that decides what is actually applied. So this port carries no data and has no
/// success signal: a channel that never connects degrades to periodic sync, which
/// is why every method is best-effort and none of them may throw into the caller.
///
/// It lives in `application` so the sync service can own the channel's lifecycle
/// — start it exactly when the runtime resumes, stop it when the runtime
/// suspends — without importing a concrete socket or Supabase type.
library;

/// An optional live channel that emits IDs-free pull hints.
abstract interface class SyncLiveHints {
  /// Opens the channel if there is a signed-in, linked account to watch.
  ///
  /// Must be safe to call repeatedly and must not throw: a refused connection is
  /// a latency problem, not a sync failure.
  Future<void> start();

  /// Closes the channel. Idempotent.
  Future<void> stop();

  /// Re-authorizes the open channel after the account token was refreshed, so an
  /// expiring credential does not silently end the subscription.
  void tokenRefreshed();

  /// Permanently releases the channel's resources.
  Future<void> dispose();
}
