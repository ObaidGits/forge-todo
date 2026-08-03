import 'dart:math';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/home/application/home_layout_store.dart';
import 'package:forge/features/home/domain/home_layout.dart';
import 'package:forge/features/home/domain/home_section.dart';
import 'package:forge/features/home/infrastructure/settings_home_layout_store.dart';

import '../schema/schema_test_database.dart';

/// Preference-store proof (`UXR-ROL-006`).
///
/// These fixtures establish the three storage guarantees the device-local
/// rollback layer (`RedesignFlagState`, task 1.3+) depends on, proven against
/// the existing typed preference service: the profile-owned `settings` table
/// and a representative typed store over it ([SettingsHomeLayoutStore], the
/// "safe device preference … existing typed local settings; versioned" class
/// in design.md's UI-state classification).
///
/// This task is behavior-preserving evidence only: it adds no production code
/// and changes no stored value or schema. It proves:
///
///   1. **Atomic write** — a save is a single whole-row upsert; a reader never
///      observes a blended/partial or duplicated preference row, and writes to
///      distinct keys are independent.
///   2. **Versioned schema handling** — every row carries the store's declared
///      `schema_version`, an older-version raw row still decodes
///      (forward-compatible), and the version is preserved across rewrites.
///   3. **Corrupt-value behavior** — a null, empty, or arbitrarily malformed
///      stored value fails closed to a safe, total default instead of throwing
///      or crashing the surface that reads it.
///
/// **Validates: Requirements UXR-ROL-006**
void main() {
  late ForgeSchemaDatabase db;
  late ProfileId profile;
  late SettingsHomeLayoutStore store;

  const String settingKey = 'home.layout.v1';
  const int declaredSchemaVersion = 1;

  setUp(() async {
    db = openSchemaDatabase();
    profile = ProfileId(await insertProfile(db));
    store = SettingsHomeLayoutStore(db, const _FixedClock());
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

  group('atomic write behavior', () {
    test('a save persists exactly one whole row for the key', () async {
      await store.save(profile, HomeLayout.defaultLayout);

      final List<QueryRow> rows = await settingRows(settingKey);
      expect(rows, hasLength(1));
      // The whole row is present and coherent: value, version, and timestamp
      // are all committed together, never partially.
      expect(rows.single.data['value'], isNotNull);
      expect(rows.single.data['schema_version'], declaredSchemaVersion);
      expect(rows.single.data['updated_at_utc'], isNotNull);
    });

    test(
      'a subsequent save replaces the prior value in place with no duplicate '
      'row, so a reader sees the whole prior or whole new value',
      () async {
        final HomeLayout first = HomeLayout.defaultLayout.moveUp(
          HomeSectionKind.progress,
        );
        final HomeLayout second = HomeLayout.defaultLayout
            .moveUp(HomeSectionKind.focus)
            .hide(HomeSectionKind.habits);

        await store.save(profile, first);
        await store.save(profile, second);

        // Idempotent upsert keeps a single row per key.
        expect(await settingRows(settingKey), hasLength(1));

        // The reader observes the whole new layout, never a blend of both.
        final HomeLayout loaded = await store.load(profile);
        expect(loaded.order, second.order);
        expect(loaded.hidden, second.hidden);
      },
    );

    test(
      'writes to distinct keys are independent (row-scoped atomicity)',
      () async {
        await store.save(profile, HomeLayout.defaultLayout);

        // A foreign preference row for the same profile under a different key.
        await db.customStatement(
          'INSERT INTO settings '
          '(profile_id, setting_key, schema_version, is_encrypted, value, '
          'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
          <Object?>[profile.value, 'other.preference.v1', 'untouched'],
        );

        // Rewriting the layout key must not touch the unrelated row.
        await store.save(
          profile,
          HomeLayout.defaultLayout.moveUp(HomeSectionKind.progress),
        );

        final List<QueryRow> other = await settingRows('other.preference.v1');
        expect(other, hasLength(1));
        expect(other.single.data['value'], 'untouched');
        expect(await settingRows(settingKey), hasLength(1));
      },
    );
  });

  group('versioned schema handling', () {
    test('every written row carries the declared schema version', () async {
      await store.save(profile, HomeLayout.defaultLayout);
      final List<QueryRow> rows = await settingRows(settingKey);
      expect(rows.single.data['schema_version'], declaredSchemaVersion);
    });

    test('the schema version is preserved across rewrites', () async {
      await store.save(profile, HomeLayout.defaultLayout);
      await store.save(
        profile,
        HomeLayout.defaultLayout.hide(HomeSectionKind.focus),
      );
      final List<QueryRow> rows = await settingRows(settingKey);
      expect(rows, hasLength(1));
      expect(rows.single.data['schema_version'], declaredSchemaVersion);
    });

    test(
      'an older-version raw row still decodes (forward-compatible read)',
      () async {
        // Simulate a preference written by an earlier build: a valid but
        // partial value stored under an older schema_version. It must still
        // resolve to a usable, total layout rather than being rejected.
        await db.customStatement(
          'INSERT INTO settings '
          '(profile_id, setting_key, schema_version, is_encrypted, value, '
          'updated_at_utc) VALUES (?, ?, 0, 0, ?, 0)',
          <Object?>[profile.value, settingKey, 'order=progress;hidden='],
        );

        final HomeLayout loaded = await store.load(profile);
        expect(loaded.order.first, HomeSectionKind.progress);
        // Missing sections are appended so the value stays total.
        expect(loaded.order.toSet(), HomeSectionKind.values.toSet());
      },
    );
  });

  group('corrupt-value behavior (fail-closed / safe defaults)', () {
    test('a missing preference resolves to the safe default', () async {
      final HomeLayout loaded = await store.load(profile);
      expect(loaded.isDefault, isTrue);
    });

    test('an empty stored value resolves to the safe default', () async {
      await db.customStatement(
        'INSERT INTO settings '
        '(profile_id, setting_key, schema_version, is_encrypted, value, '
        'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
        <Object?>[profile.value, settingKey, ''],
      );
      final HomeLayout loaded = await store.load(profile);
      expect(loaded.isDefault, isTrue);
    });

    test('a NULL stored value resolves to the safe default', () async {
      await db.customStatement(
        'INSERT INTO settings '
        '(profile_id, setting_key, schema_version, is_encrypted, value, '
        'updated_at_utc) VALUES (?, ?, 1, 0, NULL, 0)',
        <Object?>[profile.value, settingKey],
      );
      final HomeLayout loaded = await store.load(profile);
      expect(loaded.isDefault, isTrue);
    });

    test(
      'a malformed stored value fails closed to a safe total layout',
      () async {
        await db.customStatement(
          'INSERT INTO settings '
          '(profile_id, setting_key, schema_version, is_encrypted, value, '
          'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
          <Object?>[profile.value, settingKey, '\u0000{not=a valid;;layout,,,'],
        );

        final HomeLayout loaded = await store.load(profile);
        // The reader never throws and always gets a total, usable layout.
        expect(loaded.order.toSet(), HomeSectionKind.values.toSet());
        expect(loaded.hidden.every(HomeSectionKind.values.contains), isTrue);
      },
    );

    test('arbitrary corrupt payloads never throw and always decode to a total '
        'layout (generative fail-closed fixture)', () async {
      final Random random = Random(1206);
      const List<String> fragments = <String>[
        'order=',
        'hidden=',
        'progress',
        'not_a_section',
        'ghost',
        ';',
        ',',
        '=',
        '{',
        '}',
        '\u0000',
        'überраскладка',
        '   ',
        'order=order=order',
      ];

      for (int i = 0; i < 300; i += 1) {
        final int parts = random.nextInt(8);
        final StringBuffer buffer = StringBuffer();
        for (int p = 0; p < parts; p += 1) {
          buffer.write(fragments[random.nextInt(fragments.length)]);
        }
        final String payload = buffer.toString();

        // Decode must never throw for any payload...
        final HomeLayout decoded = HomeLayoutCodec.decode(payload);
        // ...and must always be a total, well-formed layout.
        expect(
          decoded.order.toSet(),
          HomeSectionKind.values.toSet(),
          reason: 'payload="$payload" did not decode to a total layout',
        );
        expect(
          decoded.hidden.every(HomeSectionKind.values.contains),
          isTrue,
          reason: 'payload="$payload" produced an unknown hidden section',
        );
      }
    });
  });
}

final class _FixedClock implements Clock {
  const _FixedClock();
  @override
  DateTime utcNow() => DateTime.utc(2024, 6, 15, 9);
  @override
  String timezoneId() => 'UTC';
}
