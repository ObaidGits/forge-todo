import 'package:forge/features/redesign/domain/release_channel.dart';

/// Records *why* a persisted [RedesignFlagState] holds the value it does.
///
/// Provenance is diagnosable device-local metadata (`UXR-ROL-002` requires a
/// corrupt/unknown payload to "preserve diagnosable raw state"). It never
/// participates in any network, telemetry, or remote-config exchange.
///
/// The values mirror the resolution modes in [ReleaseChannel] so a stored
/// state records the origin that produced it. Additional transitions
/// (emergency rollback, ephemeral startup-argument override) are introduced by
/// tasks 1.4 and 1.5; this enum is the stable, forward-compatible foundation
/// they build on.
enum FlagProvenance {
  /// Applied from the checked-in manifest's release default.
  manifestDefault('manifest_default'),

  /// Applied because specific routes were locally promoted.
  promoted('promoted'),

  /// Applied because the user chose "Use previous interface".
  userPinnedOldOnly('user_pinned_old_only'),

  /// Applied through a development/diagnostic preview selection.
  preview('preview'),

  /// Applied because an emergency rollback disabled the route flags for the
  /// next safe frame/startup (`UXR-ROL-005`). This resolves old-only exactly
  /// like a pin, but is *not* a user pin: it can be re-promoted locally without
  /// explicit opt-in, and an emergency rollback never clears an existing pin.
  emergencyRolledBack('emergency_rolled_back');

  const FlagProvenance(this.wire);

  /// Stable persistence value used by the codec.
  final String wire;

  /// The device-local resolution [ReleaseChannel] this provenance selects.
  ///
  /// Provenance and channel are two views of the same device-local decision:
  /// provenance records *why* the stored state holds its value, and the channel
  /// is the *strategy* the deterministic resolver (task 1.4) applies for that
  /// value. The mapping is total and 1:1 so resolution can never encounter an
  /// unhandled origin.
  ReleaseChannel get channel => switch (this) {
    FlagProvenance.manifestDefault => ReleaseChannel.releaseDefault,
    FlagProvenance.promoted => ReleaseChannel.promoted,
    FlagProvenance.userPinnedOldOnly => ReleaseChannel.userPinnedOldOnly,
    FlagProvenance.preview => ReleaseChannel.preview,
    FlagProvenance.emergencyRolledBack => ReleaseChannel.emergencyRolledBack,
  };

  /// Decodes a stored [wire] value, or null when unknown (fail-closed: an
  /// unrecognized provenance is treated as absent rather than throwing).
  static FlagProvenance? fromWireOrNull(String wire) {
    for (final FlagProvenance provenance in FlagProvenance.values) {
      if (provenance.wire == wire) {
        return provenance;
      }
    }
    return null;
  }
}
