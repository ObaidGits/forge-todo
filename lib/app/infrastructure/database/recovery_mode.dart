/// Why the runtime could not open a trustworthy active generation.
///
/// Every reason is non-destructive: Recovery Mode preserves existing ciphertext
/// and key material untouched (`R-SEC-001`). The user is offered restore/repair,
/// never a silent reset.
enum RecoveryReason {
  /// Ciphertext exists but its key could not be released.
  keyUnavailable,

  /// The active-generation pointer is present but unreadable.
  pointerCorrupt,

  /// The encrypted store could not be opened (I/O, cipher, or isolate error).
  openFailed,

  /// The store opened but failed the mandatory verification sequence.
  verificationFailed,
}

/// Minimal, content-free description of a Recovery-Mode entry.
final class RecoveryModeInfo {
  const RecoveryModeInfo({
    required this.reason,
    this.detail,
    this.isLikelyStaleInstall = false,
  });

  final RecoveryReason reason;

  /// A short, redaction-safe qualifier (e.g. the first failing verification
  /// check). Never contains user content.
  final String? detail;

  /// True when a platform-specific heuristic suggests that the encrypted store
  /// was left over from a previous install whose key was subsequently cleared by
  /// the OS (the common Android reinstall scenario). When true the Recovery
  /// screen surfaces an explicit "Start fresh" option with a clear disclosure
  /// that all local data will be erased. This is never automatic — it requires
  /// an explicit user confirmation.
  final bool isLikelyStaleInstall;

  @override
  String toString() =>
      'RecoveryModeInfo(${reason.name}'
      '${detail == null ? '' : ', $detail'}'
      '${isLikelyStaleInstall ? ', likelyStale' : ''})';
}
