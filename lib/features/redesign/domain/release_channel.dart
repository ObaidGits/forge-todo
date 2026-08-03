/// The device-local resolution modes named by `UXR-ROL-002`.
///
/// A channel is the *strategy* by which the redesign flag state is chosen for a
/// start. It is always resolved device-locally with no remote config,
/// telemetry, server cohort, account, or network involvement:
///
///   * [releaseDefault] — follow the checked-in [FoundryReleaseManifest].
///   * [preview] — development/diagnostic only; never a shipped default.
///   * [promoted] — enable only locally approved routes, intersected with
///     manifest eligibility.
///   * [userPinnedOldOnly] — always resolve the old shell/routes; never
///     overwritten by install, update, or manifest migration.
///   * [emergencyRolledBack] — always resolve the old shell/routes because an
///     emergency rollback disabled the route flags for the next safe
///     frame/startup (`UXR-ROL-005`). Unlike [userPinnedOldOnly] this is not a
///     user pin: it may be re-promoted locally without explicit opt-in, and it
///     never clears an existing pin.
///
/// The concrete resolution/coexistence algorithm that consumes these modes is
/// implemented in task 1.4; the emergency-rollback transition that produces
/// [emergencyRolledBack] is task 1.5. This enum is the shared, stable
/// vocabulary the manifest's *release default* and later resolution both
/// reference.
enum ReleaseChannel {
  releaseDefault('release_default'),
  preview('preview'),
  promoted('promoted'),
  userPinnedOldOnly('user_pinned_old_only'),
  emergencyRolledBack('emergency_rolled_back');

  const ReleaseChannel(this.wire);

  /// Stable persistence value used in the checked-in manifest and the codec.
  final String wire;

  /// Decodes a stored [wire] value, or null when unknown (forward-compatible /
  /// fail-closed: an unrecognized channel is treated as absent rather than
  /// throwing).
  static ReleaseChannel? fromWireOrNull(String wire) {
    for (final ReleaseChannel channel in ReleaseChannel.values) {
      if (channel.wire == wire) {
        return channel;
      }
    }
    return null;
  }
}
