import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';

/// Durable persistence port for the device-local [RedesignFlagState]
/// (`UXR-ROL-002`).
///
/// The stored value is a device-local presentation preference: it is never
/// synced, never leaves the device, and reads/writes involve no network. A
/// missing preference resolves to the behavior-preserving [RedesignFlagState.oldOnly]
/// default.
abstract interface class RedesignFlagStore {
  Future<RedesignFlagState> load(ProfileId profileId);

  Future<void> save(ProfileId profileId, RedesignFlagState state);
}

/// Compact, stable, fail-closed serialization of a [RedesignFlagState].
///
/// Format: `applied=<int>;provenance=<wire>;routes=<route,route,...>`.
///
/// Decoding is *total* and never throws: an absent, empty, or arbitrarily
/// malformed payload decodes to [RedesignFlagState.oldOnly], and any unknown
/// route or provenance token is dropped. This mirrors the corrupt-value
/// behavior proven for the preference service in `UXR-ROL-006` and keeps the
/// rollout layer fail-closed to the old interface (the storage half of the
/// `UXR-ROL-002` "fail closed to old-only" obligation; the resolution half is
/// task 1.4).
abstract final class RedesignFlagStateCodec {
  static const String _appliedKey = 'applied';
  static const String _provenanceKey = 'provenance';
  static const String _routesKey = 'routes';

  static String encode(RedesignFlagState state) {
    final String routes = state.enabledRoutes
        .map((RedesignRoute r) => r.value)
        .join(',');
    return '$_appliedKey=${state.appliedVersion};'
        '$_provenanceKey=${state.provenance.wire};'
        '$_routesKey=$routes';
  }

  static RedesignFlagState decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return RedesignFlagState.oldOnly;
    }

    int? applied;
    FlagProvenance? provenance;
    Set<RedesignRoute> routes = <RedesignRoute>{};

    for (final String part in raw.split(';')) {
      final int eq = part.indexOf('=');
      if (eq < 0) {
        continue;
      }
      final String key = part.substring(0, eq);
      final String value = part.substring(eq + 1);
      switch (key) {
        case _appliedKey:
          final int? parsed = int.tryParse(value);
          if (parsed != null && parsed >= 0) {
            applied = parsed;
          }
        case _provenanceKey:
          provenance = FlagProvenance.fromWireOrNull(value);
        case _routesKey:
          routes = value
              .split(',')
              .where((String s) => s.isNotEmpty)
              .map(RedesignRoute.tryParse)
              .whereType<RedesignRoute>()
              .toSet();
      }
    }

    // Any missing/unparseable field falls back to the safe old-only value:
    // a corrupt payload can only ever weaken the redesign toward the old
    // interface, never enable an unintended route.
    return RedesignFlagState(
      appliedVersion: applied ?? 0,
      enabledRoutes: routes,
      provenance: provenance ?? FlagProvenance.manifestDefault,
    );
  }
}

/// A volatile store used as a safe default and in unit tests. Not durable; the
/// production composition binds the settings-backed store.
final class InMemoryRedesignFlagStore implements RedesignFlagStore {
  final Map<String, RedesignFlagState> _byProfile =
      <String, RedesignFlagState>{};

  @override
  Future<RedesignFlagState> load(ProfileId profileId) async =>
      _byProfile[profileId.value] ?? RedesignFlagState.oldOnly;

  @override
  Future<void> save(ProfileId profileId, RedesignFlagState state) async {
    _byProfile[profileId.value] = state;
  }
}
