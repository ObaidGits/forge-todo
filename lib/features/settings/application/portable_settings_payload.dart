/// The `settings_portable` wire payload, shared by the producer and the applier
/// (R-SYNC-002).
///
/// One codec rather than two hand-written shapes, for the reason the sync work
/// keeps re-learning: when the push serializer and the pull applier each own their
/// own idea of a payload, they agree until one changes, and the failure is a
/// setting that silently stops arriving. Keeping the shape in one place makes that
/// drift impossible to introduce in a single edit.
///
/// Decoding is **total**: any malformed payload yields null. A settings change
/// from a newer app version must not abort a pull page carrying unrelated
/// entities.
library;

/// A decoded portable settings change.
final class PortableSettingChange {
  const PortableSettingChange({
    required this.settingKey,
    required this.schemaVersion,
    required this.value,
  });

  /// The settings key, which is also the wire entity id.
  final String settingKey;

  /// The value's own schema version, carried so an older build can recognise a
  /// value it cannot parse instead of storing it and breaking the reader.
  final int schemaVersion;

  /// The opaque encoded value, exactly as the local store wrote it. Replication
  /// does not interpret it — the owning feature's codec does.
  final String value;
}

/// Encodes and decodes the `settings_portable` payload.
abstract final class PortableSettingsPayload {
  static const String keyField = 'setting_key';
  static const String schemaVersionField = 'schema_version';
  static const String valueField = 'value';

  /// The field list a patch declares as changed.
  ///
  /// `setting_key` is deliberately absent: it is the entity's identity, not one of
  /// its fields, and declaring identity as a changed field would let per-field
  /// conflict resolution try to merge two different keys into one row.
  static const List<String> changedFields = <String>[
    schemaVersionField,
    valueField,
  ];

  static Map<String, Object?> encode(PortableSettingChange change) =>
      <String, Object?>{
        keyField: change.settingKey,
        schemaVersionField: change.schemaVersion,
        valueField: change.value,
      };

  /// Decodes [payload], or null when it is not a usable settings change.
  ///
  /// [fallbackKey] is used when the payload omits the key — the entity id carries
  /// the same value, so a payload written by a build that only set the id is still
  /// applicable.
  static PortableSettingChange? decode(
    Map<String, Object?> payload, {
    required String fallbackKey,
  }) {
    final Object? rawKey = payload[keyField];
    final String settingKey = rawKey is String && rawKey.isNotEmpty
        ? rawKey
        : fallbackKey;
    if (settingKey.isEmpty) {
      return null;
    }

    final Object? rawValue = payload[valueField];
    if (rawValue is! String) {
      // A null or non-string value is not "clear the setting" — there is no such
      // operation — so it is unusable rather than meaningful.
      return null;
    }

    final Object? rawSchema = payload[schemaVersionField];
    final int schemaVersion = switch (rawSchema) {
      final int v => v,
      // Tolerated because JSON transports sometimes widen an integer, and a
      // settings value is worth applying rather than dropping over a numeric type.
      final num v => v.toInt(),
      final String v => int.tryParse(v) ?? -1,
      _ => -1,
    };
    if (schemaVersion < 0) {
      return null;
    }

    return PortableSettingChange(
      settingKey: settingKey,
      schemaVersion: schemaVersion,
      value: rawValue,
    );
  }
}
