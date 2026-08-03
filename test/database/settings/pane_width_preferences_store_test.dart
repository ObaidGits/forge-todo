import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/features/redesign/domain/pane_width_preferences.dart';
import 'package:forge/features/redesign/infrastructure/settings_pane_width_preferences_store.dart';

import '../schema/schema_test_database.dart';

/// Device-local pane width-preference storage proof (`UXR-SHL-006`).
///
/// The [SettingsPaneWidthPreferencesStore] persists the device-local
/// [PaneWidthPreferences] over the profile-owned `settings` table using the
/// same atomic whole-row-upsert pattern proven for the typed preference service
/// and the redesign flag store. These fixtures prove:
///
///   1. **Round-trip** — a saved preference reloads verbatim, and a missing
///      preference resolves to the defaults.
///   2. **Atomic write** — a save is a single whole-row upsert; a reader never
///      sees a duplicate row, and rewrites replace in place.
///   3. **Non-synced / device-local** — the value is written directly to the
///      `settings` table (never through the sync-eligible command bus), stored
///      unencrypted with a plain schema version, so it enqueues no outbox group
///      and is never replicated (R-SYNC-002 local-only class).
///   4. **Corrupt/out-of-range values** — a malformed or out-of-range stored
///      value resolves to a valid, clamped preference instead of throwing.
void main() {
  late ForgeSchemaDatabase db;
  late ProfileId profile;
  late SettingsPaneWidthPreferencesStore store;

  const String settingKey = 'redesign.pane_widths.v1';

  setUp(() async {
    db = openSchemaDatabase();
    profile = ProfileId(await insertProfile(db));
    store = SettingsPaneWidthPreferencesStore(db, const _FixedClock());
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

  group('round-trip', () {
    test('a missing preference resolves to the defaults', () async {
      expect(await store.load(profile), PaneWidthPreferences.defaults);
    });

    test('a saved preference reloads verbatim', () async {
      final PaneWidthPreferences saved = PaneWidthPreferences(
        contextSidebar: 272,
        inspector: 352,
      );
      await store.save(profile, saved);
      expect(await store.load(profile), saved);
    });
  });

  group('atomic write behavior', () {
    test(
      'a save persists exactly one unencrypted, versioned whole row',
      () async {
        await store.save(profile, PaneWidthPreferences.defaults);
        final List<QueryRow> rows = await settingRows(settingKey);
        expect(rows, hasLength(1));
        expect(rows.single.data['value'], isNotNull);
        expect(rows.single.data['schema_version'], 1);
        expect(rows.single.data['is_encrypted'], 0);
        expect(rows.single.data['updated_at_utc'], isNotNull);
      },
    );

    test(
      'a subsequent save replaces the prior value with no duplicate row',
      () async {
        await store.save(profile, PaneWidthPreferences.defaults);
        final PaneWidthPreferences second = PaneWidthPreferences(
          contextSidebar: 288,
          inspector: 400,
        );
        await store.save(profile, second);

        expect(await settingRows(settingKey), hasLength(1));
        expect(await store.load(profile), second);
      },
    );

    test(
      'writes to distinct keys are independent (row-scoped atomicity)',
      () async {
        await store.save(profile, PaneWidthPreferences.defaults);
        await db.customStatement(
          'INSERT INTO settings '
          '(profile_id, setting_key, schema_version, is_encrypted, value, '
          'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
          <Object?>[profile.value, 'other.preference.v1', 'untouched'],
        );
        await store.save(
          profile,
          PaneWidthPreferences(contextSidebar: 260, inspector: 300),
        );

        final List<QueryRow> other = await settingRows('other.preference.v1');
        expect(other, hasLength(1));
        expect(other.single.data['value'], 'untouched');
        expect(await settingRows(settingKey), hasLength(1));
      },
    );
  });

  group('non-synced / device-local', () {
    test('the row is stored unencrypted and carries no sync metadata', () async {
      await store.save(profile, PaneWidthPreferences.defaults);
      final List<QueryRow> rows = await settingRows(settingKey);
      // A plain settings upsert (not a command-bus write) means the value never
      // participates in an outbox group; it is a device-local presentation
      // preference. is_encrypted = 0 because it carries only two widths.
      expect(rows.single.data['is_encrypted'], 0);
    });

    test(
      'the outbox stays empty after a save (no replicated mutation)',
      () async {
        await store.save(
          profile,
          PaneWidthPreferences(contextSidebar: 280, inspector: 360),
        );
        final List<QueryRow> outbox = await db
            .customSelect('SELECT COUNT(*) AS n FROM outbox_mutations')
            .get();
        expect(outbox.single.data['n'], 0);
      },
    );
  });

  group('corrupt / out-of-range behavior', () {
    test('a malformed stored value resolves to the defaults', () async {
      await db.customStatement(
        'INSERT INTO settings '
        '(profile_id, setting_key, schema_version, is_encrypted, value, '
        'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
        <Object?>[profile.value, settingKey, '\u0000{not=valid;;'],
      );
      expect(await store.load(profile), PaneWidthPreferences.defaults);
    });

    test('an out-of-range stored value is clamped on load', () async {
      await db.customStatement(
        'INSERT INTO settings '
        '(profile_id, setting_key, schema_version, is_encrypted, value, '
        'updated_at_utc) VALUES (?, ?, 1, 0, ?, 0)',
        <Object?>[profile.value, settingKey, 'context=9999;inspector=1'],
      );
      final PaneWidthPreferences loaded = await store.load(profile);
      expect(loaded.contextSidebar, ForgePaneTokens.contextSidebarMax);
      expect(loaded.inspector, ForgePaneTokens.inspectorMin);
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
