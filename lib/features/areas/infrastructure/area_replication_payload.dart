/// The wire payload codec for replicated area-feature entities (R-SYNC-002).
///
/// One codec shared by the producer and the applier so the two cannot drift.
/// Every reader is defensive about types rather than trusting the wire: a payload
/// arrives from a server that a different app version may have written, so a
/// missing or wrongly-typed field must degrade to a usable value instead of
/// throwing inside the pull transaction and aborting the whole page.
library;

/// Decoded `life_area` fields, as the producer emits them
/// (`life_area_command_service_drift.dart` `_payload`).
final class LifeAreaReplicationRow {
  const LifeAreaReplicationRow({
    required this.id,
    required this.name,
    required this.normalizedName,
    required this.rank,
    required this.isDefault,
    required this.archivedAtUtc,
  });

  final String id;
  final String name;
  final String normalizedName;
  final String rank;
  final bool isDefault;
  final int? archivedAtUtc;
}

/// Reads replicated area payloads off the wire.
abstract final class AreaReplicationPayload {
  /// The wire field names, kept in one place so the producer and the applier
  /// reference the same strings.
  static const String fieldId = 'id';
  static const String fieldName = 'name';
  static const String fieldNormalizedName = 'normalized_name';
  static const String fieldRank = 'rank';
  static const String fieldIsDefault = 'is_default';
  static const String fieldArchivedAtUtc = 'archived_at_utc';

  /// Decodes a `life_area` payload.
  ///
  /// [fallbackId] is used when the payload omits `id`; the change's entity id is
  /// authoritative anyway, so a payload/envelope disagreement resolves to the
  /// envelope rather than creating a row under an id the server does not know.
  static LifeAreaReplicationRow lifeAreaFrom(
    Map<String, Object?> payload, {
    required String fallbackId,
  }) {
    final String name = asString(payload[fieldName]) ?? '';
    return LifeAreaReplicationRow(
      id: asString(payload[fieldId]) ?? fallbackId,
      name: name,
      // Recomputed when absent rather than left blank: `normalized_name` is NOT
      // NULL and backs the lookup index, so an older producer that omitted it
      // must still yield a searchable row.
      normalizedName:
          asString(payload[fieldNormalizedName]) ?? normalizeName(name),
      // A rank is a lexical ordering key; an absent one sorts last rather than
      // failing the row.
      rank: asString(payload[fieldRank]) ?? 'zz',
      isDefault: asBool(payload[fieldIsDefault]),
      archivedAtUtc: asInt(payload[fieldArchivedAtUtc]),
    );
  }

  /// The case-insensitive uniqueness key, mirroring `LifeArea.normalizeName`.
  ///
  /// Duplicated deliberately: the domain type validates and would throw on an
  /// empty name, and a pull must never fail because another device sent
  /// something this version considers invalid.
  static String normalizeName(String name) =>
      name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  /// A wire string, or null when absent or of the wrong type.
  static String? asString(Object? value) => value is String ? value : null;

  /// A wire integer. Accepts a numeric string because JSON producers differ on
  /// whether large integers are quoted.
  static int? asInt(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value);
    }
    return null;
  }

  /// A wire boolean. SQLite stores booleans as 0/1 and some encoders emit those
  /// verbatim, so both spellings are accepted; anything unrecognised is false,
  /// which is the safe default for every flag replicated here.
  static bool asBool(Object? value) {
    if (value is bool) {
      return value;
    }
    if (value is num) {
      return value != 0;
    }
    if (value is String) {
      return value == 'true' || value == '1';
    }
    return false;
  }
}
