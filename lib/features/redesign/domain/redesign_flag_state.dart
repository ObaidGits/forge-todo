import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';

/// The atomic, device-local record of which redesign routes are enabled
/// (`UXR-ROL-002`).
///
/// This is the durable preference the rollback layer reads at startup. It is
/// written as a *single whole-row upsert* over the profile-owned `settings`
/// table (see `SettingsRedesignFlagStore`), inheriting the atomic, versioned,
/// corrupt-value-safe guarantees proven in `UXR-ROL-006` — a reader never
/// observes a blended/partial state. It holds nothing but presentation flags
/// and diagnosable provenance; it never syncs and never touches the network.
///
/// It carries three fields:
///
///   * [appliedVersion] — the [FoundryReleaseManifest.manifestVersion] this
///     state was last applied against, so a later resolver can detect a
///     manifest migration.
///   * [enabledRoutes] — the set of allowlisted route shapes currently enabled
///     (opaque route IDs only; never content). An empty set means "old only":
///     the behavior-preserving dormant default.
///   * [provenance] — diagnosable metadata for *why* this state holds.
///
/// This value performs no resolution and no eligibility intersection; the
/// deterministic resolver against the manifest is task 1.4. The value only
/// guarantees it is well-formed and totally decodable.
final class RedesignFlagState {
  RedesignFlagState({
    required this.appliedVersion,
    required Set<RedesignRoute> enabledRoutes,
    required this.provenance,
  }) : enabledRoutes = Set<RedesignRoute>.unmodifiable(enabledRoutes) {
    if (appliedVersion < 0) {
      throw ArgumentError.value(
        appliedVersion,
        'appliedVersion',
        'Must be >= 0.',
      );
    }
  }

  final int appliedVersion;
  final Set<RedesignRoute> enabledRoutes;
  final FlagProvenance provenance;

  /// The behavior-preserving default when nothing durable has been written:
  /// no routes enabled (old shell/routes everywhere), applied against no
  /// manifest yet, attributed to the manifest default.
  static RedesignFlagState get oldOnly => RedesignFlagState(
    appliedVersion: 0,
    enabledRoutes: const <RedesignRoute>{},
    provenance: FlagProvenance.manifestDefault,
  );

  /// The atomic **Use previous interface** pin (`UXR-ROL-004`).
  ///
  /// This resolves the old shell/routes exactly like [oldOnly], but records
  /// [FlagProvenance.userPinnedOldOnly] so the resolver (task 1.4) knows the
  /// old interface was *chosen by the user* and MUST NEVER be silently
  /// overwritten by an install, update, or manifest migration; leaving it
  /// requires explicit user opt-in. It is written as a single atomic whole-row
  /// upsert by the settings-backed store, so a reader never observes a partial
  /// pin. [appliedVersion] may carry the manifest version the pin was written
  /// against for diagnostics; it does not affect resolution.
  static RedesignFlagState pinnedOldOnly({int appliedVersion = 0}) =>
      RedesignFlagState(
        appliedVersion: appliedVersion,
        enabledRoutes: const <RedesignRoute>{},
        provenance: FlagProvenance.userPinnedOldOnly,
      );

  /// Whether this state is the atomic user pin to the previous interface.
  bool get isUserPinnedOldOnly =>
      provenance == FlagProvenance.userPinnedOldOnly;

  /// Whether no redesign route is enabled — i.e. the old interface is shown
  /// everywhere. This is a structural fact about the stored state, not a
  /// resolution decision.
  bool get isOldOnly => enabledRoutes.isEmpty;

  /// Whether [route] is currently flagged on in this state.
  bool isRouteEnabled(RedesignRoute route) => enabledRoutes.contains(route);

  RedesignFlagState copyWith({
    int? appliedVersion,
    Set<RedesignRoute>? enabledRoutes,
    FlagProvenance? provenance,
  }) => RedesignFlagState(
    appliedVersion: appliedVersion ?? this.appliedVersion,
    enabledRoutes: enabledRoutes ?? this.enabledRoutes,
    provenance: provenance ?? this.provenance,
  );

  @override
  bool operator ==(Object other) =>
      other is RedesignFlagState &&
      other.appliedVersion == appliedVersion &&
      other.provenance == provenance &&
      _setEquals(other.enabledRoutes, enabledRoutes);

  @override
  int get hashCode => Object.hash(
    appliedVersion,
    provenance,
    Object.hashAllUnordered(enabledRoutes),
  );

  @override
  String toString() =>
      'RedesignFlagState(applied=$appliedVersion, '
      'provenance=${provenance.wire}, '
      'enabled=${enabledRoutes.map((RedesignRoute r) => r.value).toList()})';

  static bool _setEquals(Set<RedesignRoute> a, Set<RedesignRoute> b) =>
      a.length == b.length && a.containsAll(b);
}
