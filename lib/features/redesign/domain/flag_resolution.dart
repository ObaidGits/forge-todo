import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/domain/release_channel.dart';

/// Which presentation the rollout layer resolved for a single route.
enum RoutePresentation {
  /// The existing (baseline) shell/route body is shown.
  old,

  /// The redesigned (Foundry) shell hosts the redesigned route body.
  newDesign,
}

/// The deterministic outcome of resolving the rollout layer for one start
/// (`UXR-ROL-002`, `UXR-ROL-003`, `UXR-ROL-004`).
///
/// A resolution is a pure snapshot for the current run: given the checked-in
/// manifest, the stored [RedesignFlagState], and any ephemeral startup
/// override, it states whether the new shell is active and exactly which routes
/// render their redesigned body. It also carries diagnosable raw state (the
/// stored value and channel) so a corrupt/unknown payload that failed closed to
/// old-only still preserves *why* for support, per `UXR-ROL-002`.
///
/// The result is constructed only by the resolver and is guaranteed to satisfy
/// the coexistence rules of `UXR-ROL-003`:
///
///   * Old shell / Old route — allowed.
///   * New shell / Old route — allowed (the new shell hosts unchanged bodies).
///   * New shell / New route — allowed.
///   * Old shell / New route — **impossible**: a route can only be new while
///     the new shell is active; otherwise it falls back both to old.
final class FlagResolution {
  const FlagResolution._({
    required this.shellIsNew,
    required this.newRoutes,
    required this.channel,
    required this.userPinActive,
    required this.startupOverrideActive,
    required this.rawState,
    required this.rawStoredValue,
  });

  /// Builds the behavior-preserving old-only resolution (old shell, no new
  /// route), preserving diagnosable raw state.
  factory FlagResolution.oldOnly({
    required ReleaseChannel channel,
    required bool userPinActive,
    required bool startupOverrideActive,
    required RedesignFlagState rawState,
    String? rawStoredValue,
  }) => FlagResolution._(
    shellIsNew: false,
    newRoutes: const <RedesignRoute>{},
    channel: channel,
    userPinActive: userPinActive,
    startupOverrideActive: startupOverrideActive,
    rawState: rawState,
    rawStoredValue: rawStoredValue,
  );

  /// Builds a resolution where the new shell is active for the given
  /// [newRoutes] (already intersected with manifest eligibility).
  ///
  /// Enforces the coexistence invariant: an empty [newRoutes] set can never be
  /// paired with a new shell, and a non-empty set always is.
  factory FlagResolution.resolved({
    required Set<RedesignRoute> newRoutes,
    required ReleaseChannel channel,
    required RedesignFlagState rawState,
    String? rawStoredValue,
  }) {
    final Set<RedesignRoute> snapshot = Set<RedesignRoute>.unmodifiable(
      newRoutes,
    );
    return FlagResolution._(
      shellIsNew: snapshot.isNotEmpty,
      newRoutes: snapshot,
      channel: channel,
      userPinActive: false,
      startupOverrideActive: false,
      rawState: rawState,
      rawStoredValue: rawStoredValue,
    );
  }

  /// Whether the redesigned shell is active for this run. When false, every
  /// route resolves to its old presentation.
  final bool shellIsNew;

  /// The routes whose redesigned body is shown this run. Always a subset of the
  /// manifest-eligible routes and always empty when [shellIsNew] is false.
  final Set<RedesignRoute> newRoutes;

  /// The device-local channel that produced this resolution.
  final ReleaseChannel channel;

  /// Whether the user pin (`userPinnedOldOnly`) is in effect this run.
  final bool userPinActive;

  /// Whether an ephemeral packaged startup argument forced old-only this run.
  /// This never reflects a persisted change.
  final bool startupOverrideActive;

  /// Whether this run resolved old-only because an emergency rollback disabled
  /// the route flags (`UXR-ROL-005`). Diagnosable metadata: unlike
  /// [userPinActive] this is a re-promotable device-local state, not a pin.
  bool get emergencyRollbackActive =>
      channel == ReleaseChannel.emergencyRolledBack;

  /// The decoded stored state that produced this resolution (diagnosable).
  final RedesignFlagState rawState;

  /// The exact raw stored payload, when available, preserved for diagnostics
  /// even when it failed closed to old-only (`UXR-ROL-002`).
  final String? rawStoredValue;

  /// The deterministic presentation for [route].
  RoutePresentation presentationFor(RedesignRoute route) =>
      shellIsNew && newRoutes.contains(route)
      ? RoutePresentation.newDesign
      : RoutePresentation.old;

  /// Whether [route] renders its redesigned body this run.
  bool isRouteNew(RedesignRoute route) =>
      presentationFor(route) == RoutePresentation.newDesign;

  /// The coexistence oracle of `UXR-ROL-003`: the only disallowed pairing is an
  /// old shell hosting a new route. Every resolver output satisfies this.
  static bool isCoexistenceAllowed({
    required bool shellIsNew,
    required bool routeIsNew,
  }) => shellIsNew || !routeIsNew;

  @override
  String toString() =>
      'FlagResolution(shellIsNew: $shellIsNew, '
      'channel: ${channel.wire}, '
      'userPinActive: $userPinActive, '
      'startupOverrideActive: $startupOverrideActive, '
      'newRoutes: ${newRoutes.map((RedesignRoute r) => r.value).toList()})';
}
