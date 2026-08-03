import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/redesign_startup_override.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// The deterministic, device-local flag resolver for the behavior-preserving
/// rollout layer (`UXR-ROL-002`, `UXR-ROL-003`, `UXR-ROL-004`).
///
/// Given the checked-in [FoundryReleaseManifest], the decoded stored
/// [RedesignFlagState], and any ephemeral [RedesignStartupOverride], it decides
/// — with no remote config, telemetry, server cohort, account, or network — the
/// [FlagResolution] for one run: whether the new shell is active and which
/// routes render their redesigned body.
///
/// ### Determinism
/// The same manifest + state + override always yields the same resolution. The
/// method reads nothing outside its arguments and performs no I/O.
///
/// ### Channel semantics (`UXR-ROL-002`)
///   * `userPinnedOldOnly` — always old shell/routes; the pin is honored above
///     everything and is never overwritten by resolution.
///   * `releaseDefault` — follows the manifest: the redesign is on for the
///     manifest's default-on routes only, recomputed from the *current*
///     manifest so a manifest migration is respected.
///   * `promoted` — enables only the locally approved routes recorded in the
///     state, **intersected with manifest eligibility**.
///   * `preview` — development/diagnostic only (never a shipped manifest
///     default); resolves like `promoted` for the device that selected it.
///
/// ### Safety (fail-closed)
/// A route can only ever be new when it is on the manifest's eligibility
/// allowlist, so a stored or corrupt payload can never enable an unintended
/// route. The decoding step upstream ([RedesignFlagStateCodec]) already fails a
/// corrupt payload closed to [RedesignFlagState.oldOnly]; this resolver then
/// deterministically renders that as old-only.
///
/// ### Coexistence (`UXR-ROL-003`)
/// The new shell activates only when at least one new route resolves, so the
/// disallowed "old shell / new route" pairing is structurally impossible: any
/// route that is not resolvable as new falls back both to old.
abstract final class RedesignFlagResolver {
  /// Resolves the rollout layer for one run.
  ///
  /// [rawStoredValue] is optional and used only to preserve diagnosable raw
  /// state on the returned [FlagResolution]; it never affects the decision.
  static FlagResolution resolve({
    required FoundryReleaseManifest manifest,
    required RedesignFlagState state,
    RedesignStartupOverride startupOverride = RedesignStartupOverride.none,
    String? rawStoredValue,
  }) {
    final ReleaseChannel channel = state.provenance.channel;
    final bool userPinActive = channel == ReleaseChannel.userPinnedOldOnly;
    final bool overrideActive = startupOverride.forceOldOnly;

    // The user pin and the ephemeral startup override each force old-only for
    // this run. The pin is a durable, never-silently-overwritten choice; the
    // override is transient and changes no stored preference or content.
    if (userPinActive || overrideActive) {
      return FlagResolution.oldOnly(
        channel: channel,
        userPinActive: userPinActive,
        startupOverrideActive: overrideActive,
        rawState: state,
        rawStoredValue: rawStoredValue,
      );
    }

    final Set<RedesignRoute> candidate = switch (channel) {
      ReleaseChannel.releaseDefault => _manifestDefaultRoutes(manifest),
      ReleaseChannel.promoted => state.enabledRoutes,
      ReleaseChannel.preview => state.enabledRoutes,
      // Emergency rollback disables route flags *before* shell selection
      // (`UXR-ROL-005`): it always resolves old-only for this run and never
      // follows the manifest default, regardless of what routes remain
      // eligible. It is not a pin, so it does not short-circuit above.
      ReleaseChannel.emergencyRolledBack => const <RedesignRoute>{},
      // Unreachable: handled by the old-only guard above.
      ReleaseChannel.userPinnedOldOnly => const <RedesignRoute>{},
    };

    // Safety invariant: a route is new only if the manifest still allows it.
    final Set<RedesignRoute> effective = candidate
        .where(manifest.isEligible)
        .toSet();

    return FlagResolution.resolved(
      newRoutes: effective,
      channel: channel,
      rawState: state,
      rawStoredValue: rawStoredValue,
    );
  }

  /// The routes enabled by default for a `releaseDefault` device, recomputed
  /// from the current manifest.
  ///
  /// A release ships dormant until it declares itself promoted: only a manifest
  /// whose own [FoundryReleaseManifest.releaseDefault] is `promoted` turns the
  /// redesign on by default, and then only for its eligible (validated) routes.
  /// Any other manifest default (including `releaseDefault` itself and the
  /// dev-only `preview`) resolves to no default-on routes, keeping Phase 0
  /// behavior-preserving.
  static Set<RedesignRoute> _manifestDefaultRoutes(
    FoundryReleaseManifest manifest,
  ) => switch (manifest.releaseDefault) {
    ReleaseChannel.promoted => manifest.eligibleRoutes.toSet(),
    ReleaseChannel.releaseDefault => const <RedesignRoute>{},
    ReleaseChannel.preview => const <RedesignRoute>{},
    ReleaseChannel.userPinnedOldOnly => const <RedesignRoute>{},
    ReleaseChannel.emergencyRolledBack => const <RedesignRoute>{},
  };
}
