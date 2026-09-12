/// The payload is the contract the producer and the applier both depend on, and
/// the classification check inside the applier is a security boundary: a settings
/// row holding wrapped key material exists, so "the server said so" must not be
/// enough to write one.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/settings/application/portable_settings_payload.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SETTINGS-PORTABLE-PAYLOAD-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SEC-002'),
  ],
);

void main() {
  testWithEvidence(
    _evidence('ROUND-TRIP'),
    'a change survives encode and decode intact',
    () {
      const PortableSettingChange original = PortableSettingChange(
        settingKey: 'settings.appearance.v1',
        schemaVersion: 3,
        value: '{"theme":"dark"}',
      );

      final PortableSettingChange? decoded = PortableSettingsPayload.decode(
        PortableSettingsPayload.encode(original),
        fallbackKey: 'ignored',
      );

      expect(decoded, isNotNull);
      expect(decoded!.settingKey, original.settingKey);
      expect(decoded.schemaVersion, original.schemaVersion);
      expect(decoded.value, original.value);
    },
  );

  testWithEvidence(
    _evidence('IDENTITY-IS-NOT-A-CHANGED-FIELD'),
    'the key is excluded from changedFields so conflict merge cannot move a row',
    () {
      // Declaring identity as a changed field would let per-field resolution try
      // to merge two different keys into one row.
      expect(
        PortableSettingsPayload.changedFields,
        isNot(contains(PortableSettingsPayload.keyField)),
      );
      expect(
        PortableSettingsPayload.changedFields,
        containsAll(<String>[
          PortableSettingsPayload.valueField,
          PortableSettingsPayload.schemaVersionField,
        ]),
      );
    },
  );

  testWithEvidence(
    _evidence('ENTITY-ID-IS-THE-FALLBACK-KEY'),
    'a payload with no key uses the entity id, which carries the same value',
    () {
      final PortableSettingChange? decoded = PortableSettingsPayload.decode(
        <String, Object?>{'schema_version': 1, 'value': 'v'},
        fallbackKey: 'home.layout.v1',
      );

      expect(decoded, isNotNull);
      expect(decoded!.settingKey, 'home.layout.v1');
    },
  );

  testWithEvidence(
    _evidence('MALFORMED-YIELDS-NULL'),
    'every unusable payload decodes to null rather than throwing',
    () {
      final Map<String, Map<String, Object?>> bad =
          <String, Map<String, Object?>>{
            'no value': <String, Object?>{'schema_version': 1},
            'null value': <String, Object?>{'schema_version': 1, 'value': null},
            'non-string value': <String, Object?>{
              'schema_version': 1,
              'value': 42,
            },
            'unparseable schema version': <String, Object?>{
              'schema_version': 'not-a-number',
              'value': 'v',
            },
            'negative schema version': <String, Object?>{
              'schema_version': -5,
              'value': 'v',
            },
            'empty everything': <String, Object?>{},
          };

      for (final MapEntry<String, Map<String, Object?>> entry in bad.entries) {
        expect(
          PortableSettingsPayload.decode(entry.value, fallbackKey: 'k.v1'),
          isNull,
          reason: '${entry.key} must decode to null',
        );
      }
    },
  );

  testWithEvidence(
    _evidence('EMPTY-FALLBACK-IS-NOT-ADDRESSABLE'),
    'a payload with neither key nor entity id is unusable',
    () {
      expect(
        PortableSettingsPayload.decode(<String, Object?>{
          'schema_version': 1,
          'value': 'v',
        }, fallbackKey: ''),
        isNull,
      );
    },
  );

  testWithEvidence(
    _evidence('WIDENED-NUMBER-IS-TOLERATED'),
    'a schema version widened to a double by a JSON transport still decodes',
    () {
      // The discriminator for the tolerance branch: without it, this would be
      // rejected and the setting silently dropped.
      final PortableSettingChange? decoded = PortableSettingsPayload.decode(
        <String, Object?>{'schema_version': 2.0, 'value': 'v'},
        fallbackKey: 'home.layout.v1',
      );

      expect(decoded, isNotNull);
      expect(decoded!.schemaVersion, 2);
    },
  );
}
