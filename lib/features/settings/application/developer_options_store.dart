import 'package:forge/core/domain/id.dart';
import 'package:forge/features/settings/domain/developer_options.dart';

/// Durable persistence port for the device-local [DeveloperOptions].
///
/// Mirrors [AppearancePreferencesStore]: a plain settings-table row rather than
/// a sync-eligible command, so it enqueues no outbox group, replicates nothing,
/// and produces no tombstone (R-SYNC-002 local-only class). A missing preference
/// resolves to [DeveloperOptions.defaults] — developer options OFF — so a fresh
/// install, a restored backup, and an unreadable row all land on the
/// layman-friendly surfaces.
abstract interface class DeveloperOptionsStore {
  Future<DeveloperOptions> load(ProfileId profileId);

  Future<void> save(ProfileId profileId, DeveloperOptions options);
}

/// Compact, stable, forward-compatible serialization of [DeveloperOptions].
///
/// Format: `enabled=<true|false>`.
///
/// Decoding is *total* and never throws. An absent, empty, or arbitrarily
/// malformed payload decodes to [DeveloperOptions.defaults], matching the
/// corrupt-value behavior proven for the other typed preference stores. The
/// failure direction matters here: a corrupt row must fall back to OFF, because
/// falling back to ON would show technical codes to someone who never asked for
/// them.
abstract final class DeveloperOptionsCodec {
  static const String _enabledKey = 'enabled';

  static String encode(DeveloperOptions options) =>
      '$_enabledKey=${options.enabled}';

  static DeveloperOptions decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return DeveloperOptions.defaults;
    }
    for (final String part in raw.split(';')) {
      final int eq = part.indexOf('=');
      if (eq < 0) {
        continue;
      }
      if (part.substring(0, eq) != _enabledKey) {
        continue;
      }
      final String value = part.substring(eq + 1).trim().toLowerCase();
      if (value == 'true') {
        return const DeveloperOptions(enabled: true);
      }
      if (value == 'false') {
        return const DeveloperOptions(enabled: false);
      }
      // A recognised key with an unrecognised value is still a corrupt row.
      return DeveloperOptions.defaults;
    }
    return DeveloperOptions.defaults;
  }
}

/// A volatile store used as a safe default and in unit tests. Not durable; the
/// production composition binds the settings-backed store.
final class InMemoryDeveloperOptionsStore implements DeveloperOptionsStore {
  final Map<String, DeveloperOptions> _byProfile = <String, DeveloperOptions>{};

  @override
  Future<DeveloperOptions> load(ProfileId profileId) async =>
      _byProfile[profileId.value] ?? DeveloperOptions.defaults;

  @override
  Future<void> save(ProfileId profileId, DeveloperOptions options) async {
    _byProfile[profileId.value] = options;
  }
}
