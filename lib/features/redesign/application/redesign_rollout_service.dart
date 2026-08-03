import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/application/redesign_flag_store.dart';
import 'package:forge/features/redesign/domain/emergency_rollback.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/flag_resolution.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_resolver.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/redesign_startup_override.dart';

/// Device-local application service that drives the behavior-preserving rollout
/// layer (`UXR-ROL-002`, `UXR-ROL-003`, `UXR-ROL-004`).
///
/// It composes the durable [RedesignFlagStore] with the checked-in
/// [FoundryReleaseManifest] and the pure [RedesignFlagResolver] to answer, for
/// one start, which presentation each route receives. It also owns the two
/// device-local write intents this task introduces:
///
///   * **Use previous interface** — atomically pins `userPinnedOldOnly`.
///   * **Leave previous interface** — requires explicit user opt-in.
///
/// Everything here is strictly device-local: it reads and writes only the
/// injected store and performs no network, sync, or remote-config exchange. The
/// ephemeral startup override never writes anything.
final class RedesignRolloutService {
  RedesignRolloutService(this._store, {FoundryReleaseManifest? manifest})
    : _manifest = manifest ?? FoundryReleaseManifest.checkedIn;

  final RedesignFlagStore _store;
  final FoundryReleaseManifest _manifest;

  /// The manifest this service resolves against.
  FoundryReleaseManifest get manifest => _manifest;

  /// Resolves the rollout layer for the current start.
  ///
  /// The stored payload is decoded fail-closed by the store, and any
  /// [startupOverride] can only weaken the result toward old-only for this run
  /// without persisting. The returned [FlagResolution] preserves diagnosable
  /// raw state.
  Future<FlagResolution> resolveForStart(
    ProfileId profileId, {
    RedesignStartupOverride startupOverride = RedesignStartupOverride.none,
  }) async {
    final RedesignFlagState state = await _store.load(profileId);
    return RedesignFlagResolver.resolve(
      manifest: _manifest,
      state: state,
      startupOverride: startupOverride,
    );
  }

  /// Whether the device is currently pinned to the previous interface.
  Future<bool> isPinnedToPreviousInterface(ProfileId profileId) async {
    final RedesignFlagState state = await _store.load(profileId);
    return state.isUserPinnedOldOnly;
  }

  /// The **Use previous interface** action (`UXR-ROL-004`).
  ///
  /// Atomically writes a `userPinnedOldOnly` pin as a single whole-row upsert.
  /// The manifest version applied at the time is recorded for diagnostics only;
  /// it does not affect resolution. This is idempotent: pinning an already
  /// pinned device rewrites the same pin.
  Future<void> usePreviousInterface(ProfileId profileId) async {
    final RedesignFlagState current = await _store.load(profileId);
    await _store.save(
      profileId,
      RedesignFlagState.pinnedOldOnly(appliedVersion: current.appliedVersion),
    );
  }

  /// Leaves the **Use previous interface** pin (`UXR-ROL-004`).
  ///
  /// Leaving the pin requires explicit user opt-in: [confirmedByUser] MUST be
  /// true, otherwise this throws and the pin is preserved. When the device is
  /// not pinned this is a no-op. On success the state returns to the release
  /// default so resolution follows the manifest again.
  Future<void> leavePreviousInterface(
    ProfileId profileId, {
    required bool confirmedByUser,
  }) async {
    if (!confirmedByUser) {
      throw StateError(
        'Leaving "Use previous interface" requires explicit user opt-in '
        '(UXR-ROL-004).',
      );
    }
    final RedesignFlagState current = await _store.load(profileId);
    if (!current.isUserPinnedOldOnly) {
      return;
    }
    await _store.save(
      profileId,
      RedesignFlagState(
        appliedVersion: _manifest.manifestVersion,
        enabledRoutes: const <RedesignRoute>{},
        provenance: FlagProvenance.manifestDefault,
      ),
    );
  }

  /// Triggers an emergency rollback (`UXR-ROL-001`, `UXR-ROL-005`).
  ///
  /// Disables the redesigned route flags so the next safe frame/startup selects
  /// the old shell before shell selection. It is device-local and
  /// presentation-only: it writes only the flag-state row and touches no route,
  /// record, draft, filter, selection, scroll, or content. A pre-existing
  /// **Use previous interface** pin is never cleared — [EmergencyRollback.rollBackState]
  /// returns the pin unchanged, so the persisted write is the same atomic pin.
  ///
  /// Returns the presentation-only [EmergencyRollbackOutcome], including the
  /// deterministic [CreationAreaResolution] for the given [timing]. Unlike a
  /// user pin, the resulting emergency-rollback state can be re-promoted later
  /// via [applyChannelState] without explicit opt-in.
  Future<EmergencyRollbackOutcome> emergencyRollback(
    ProfileId profileId, {
    RollbackTiming timing = RollbackTiming.nextStartup,
    LifeAreaId? parentAreaId,
    LifeAreaId? draftAreaId,
    LifeAreaId? sessionExplicitAreaId,
  }) async {
    final RedesignFlagState current = await _store.load(profileId);
    final EmergencyRollbackOutcome outcome = EmergencyRollback.apply(
      current: current,
      timing: timing,
      parentAreaId: parentAreaId,
      draftAreaId: draftAreaId,
      sessionExplicitAreaId: sessionExplicitAreaId,
    );
    await _store.save(profileId, outcome.nextState);
    return outcome;
  }

  /// Applies a non-pin channel write (release default or promotion) while
  /// guaranteeing a user pin is **never silently overwritten** (`UXR-ROL-002`,
  /// `UXR-ROL-004`).
  ///
  /// If the device is pinned to the previous interface and [next] is not itself
  /// a pin, this throws instead of clobbering the user's choice; leaving the
  /// pin must go through [leavePreviousInterface] with explicit opt-in. Writing
  /// a pin (or rewriting over a non-pinned state) is permitted.
  Future<void> applyChannelState(
    ProfileId profileId,
    RedesignFlagState next,
  ) async {
    final RedesignFlagState current = await _store.load(profileId);
    if (current.isUserPinnedOldOnly && !next.isUserPinnedOldOnly) {
      throw StateError(
        'Refusing to overwrite the "Use previous interface" pin without '
        'explicit user opt-in (UXR-ROL-004).',
      );
    }
    await _store.save(profileId, next);
  }
}
