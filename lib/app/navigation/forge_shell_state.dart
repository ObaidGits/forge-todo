/// The gating state of the application shell (`UXR-CMP-003`, `UXR-STA-006`).
///
/// `ForgeScaffold` renders its normal navigation surfaces only in [normal].
/// In [locked] and [maintenance] it presents a focused gate that states the
/// reason and a safe next step while leaving durable work encrypted/intact and
/// never discarding in-flight edits (`UXR-STA-006`). The state is a pure input
/// to the shell — resolving *when* the app is locked or under maintenance lives
/// in the security/lifecycle layers, not in presentation.
enum ForgeShellState {
  /// The shell operates normally: bottom bar / rail / extended rail by the
  /// adaptive algorithm, with the route body interactive.
  normal,

  /// The shell is locked to protect data. A focused gate states the reason and
  /// the safe next step (unlock); the underlying content stays mounted but is
  /// non-interactive so no edit or draft is discarded (`UXR-STA-006`).
  locked,

  /// The shell is completing maintenance. A focused gate states the reason and
  /// the safe next step (wait / try again shortly); durable work is intact and
  /// no edit is discarded (`UXR-STA-006`).
  maintenance,
}
