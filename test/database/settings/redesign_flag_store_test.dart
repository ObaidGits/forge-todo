import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/redesign/domain/flag_provenance.dart';
import 'package:forge/features/redesign/domain/foundry_release_manifest.dart';
import 'package:forge/features/redesign/domain/redesign_flag_state.dart';
import 'package:forge/features/redesign/domain/redesign_route.dart';
import 'package:forge/features/redesign/infrastructure/settings_redesign_flag_store.dart';

import '../schema/schema_test_database.dart';

/// Device-local rollback-foundation storage proof (`UXR-ROL-002`).
///
/// The dormant [SettingsRedesignFlagStore] persists the atomic device-local
/// [RedesignFlagState] over the profile-owned `settings` table, reusing the
/// atomic/versioned/corrupt-value guarantees proven for the typed preference
/// service in `UXR-ROL-006`. These fixtures prove the flag store inherits those
/// guarantees and participates in no remote/network exchange:
///
///   1. **Atomic write** — a save is a single whole-row upsert; a reader never
///      sees a blended/partial or duplicated flag row, and writes to distinct
///      keys are independent.
///   2. **Versioned schema handling** — every row carries the manifest's
///      declared preference schema version, preserved across rewrites.
///   3. **Corrupt-value behavior** — a null, empty, or malformed stored value
///      fails closed to the behavior-preserving [RedesignFlagState.oldOnly]
///      instead of throwing or enabling an unintended route.
///
/// **Validates: Requirements UXR-ROL-002**
void main() {
  late ForgeSchemaDatabase db;
  late ProfileId profile;
  late SettingsRedesignFlagStore store;

  const String settingKey = 'redesign.flags.v1';
  final int declaredSchemaVersion =
      FoundryReleaseManifest.checkedIn.preferenceSchemaVersion;

  setUp(() async {
    db = openSchemaDatabase();
    profile = ProfileId(await insertProfile(db));
    store = SettingsRedesignFlagStore(db, const _FixedClock());
  });

  tearDown(() async {
    await db.close();
  });

  Future<List<QueryRow>> settingRows(String key) => db
      .customSelect(
        'SELECT schema_version, is_encrypted, value, updated_at_utc '
        'FROM settings WHERE profile_id = ? AND setting_key = ?',
        variables: <Variable<Object>>[
          Variable<String>(profile.value),
          Variable<String>(key),
        ],
      )
      .get();

  RedesignFlagState enabled(String route) => RedesignFlagState(
    appliedVersion: 1,
    enabledRoutes: <RedesignRoute>{RedesignRoute(route)},
    provenance: FlagProvenance.promoted,
  );

  group('atomic write behavior', () {
    test('a save persists exactly one whole row for the key', () async {
      await store.save(profile, enabled('/today'));

      final List<QueryRow> rows = await settingRows(settingKey);
      expect(rows, hasLength(1));
      expect(rows.single.data['value'], isNotNull);
      expect(rows.single.data['schema_version'], declaredSchemaVersion);
      expect(rows.single.data['is_encrypted'], 0);
      expect(rows.single.data['updated_at_utc'], isNotNull);
    });

    test(
      'a subsequent save replaces the prior value in place with no duplicate '
      'row, so a reader sees the whole prior or whole new value',
      () async {
        await store.save(profile, enabled('/today'));
        final RedesignFlagState second = RedesignFlagState(
          appliedVersion: 2,
          enabledRoutes: <RedesignRoute>{
            RedesignRoute('/today'),
            RedesignRoute('/tasks'),
          },
          provenance: FlagProvenance.promoted,
        );
        await store.save(profile, second);

        expect(await settingRows(settingKey), hasLength(1));
        expect(await store.load(profile), second);
      },
    );

    test(
      'writes to distinct keys are independent (row-scoped atomicity)',
      () async {
        await store.save(profile, enabled('/today'));

        await db.customStatement(
          'INSERT INTO settings '
          '(profile_id, setting_key, schema_version, is_encrypted, value, '
          'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
          <Object?>[profile.value, 'other.preference.v1', 'untouched'],
        );

        await store.save(profile, enabled('/tasks'));

        final List<QueryRow> other = await settingRows('other.preference.v1');
        expect(other, hasLength(1));
        expect(other.single.data['value'], 'untouched');
        expect(await settingRows(settingKey), hasLength(1));
      },
    );
  });

  group('versioned schema handling', () {
    test('every written row carries the declared schema version', () async {
      await store.save(profile, enabled('/today'));
      final List<QueryRow> rows = await settingRows(settingKey);
      expect(rows.single.data['schema_version'], declaredSchemaVersion);
    });

    test('the schema version is preserved across rewrites', () async {
      await store.save(profile, enabled('/today'));
      await store.save(profile, enabled('/tasks'));
      final List<QueryRow> rows = await settingRows(settingKey);
      expect(rows, hasLength(1));
      expect(rows.single.data['schema_version'], declaredSchemaVersion);
    });
  });

  group('corrupt-value behavior (fail-closed / old-only)', () {
    test('a missing preference resolves to old-only', () async {
      expect(await store.load(profile), RedesignFlagState.oldOnly);
    });

    test('an empty stored value resolves to old-only', () async {
      await db.customStatement(
        'INSERT INTO settings '
        '(profile_id, setting_key, schema_version, is_encrypted, value, '
        'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
        <Object?>[profile.value, settingKey, ''],
      );
      expect(await store.load(profile), RedesignFlagState.oldOnly);
    });

    test('a NULL stored value resolves to old-only', () async {
      await db.customStatement(
        'INSERT INTO settings '
        '(profile_id, setting_key, schema_version, is_encrypted, value, '
        'updated_at_utc) VALUES (?, ?, 1, 0, NULL, 0)',
        <Object?>[profile.value, settingKey],
      );
      expect(await store.load(profile), RedesignFlagState.oldOnly);
    });

    test(
      'a malformed stored value fails closed without enabling routes',
      () async {
        await db.customStatement(
          'INSERT INTO settings '
          '(profile_id, setting_key, schema_version, is_encrypted, value, '
          'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
          <Object?>[profile.value, settingKey, '\u0000{not=a valid;;state,,,'],
        );

        final RedesignFlagState loaded = await store.load(profile);
        expect(loaded.isOldOnly, isTrue);
        expect(loaded.enabledRoutes, isEmpty);
      },
    );
  });
}

final class _FixedClock implements Clock {
  const _FixedClock();
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 15, 9);
  @override
  String timezoneId() => 'UTC';
}
