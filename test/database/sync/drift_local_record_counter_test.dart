import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/local_record_counter.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';

/// Backend coverage for the local record count behind the pre-merge link preview
/// (`UXR-SCR-008`, R-SYNC-001).
///
/// Run against the real schema, because the replicated tables are **not uniform**:
/// some carry a `deleted_at_utc` tombstone column and some do not. A count that
/// assumed either shape would be wrong for half of them — a missing column raises
/// and aborts the whole count, while ignoring the column counts deleted records as
/// live and tells the user a merge is bigger than it is.
void main() {
  late ForgeSchemaDatabase db;
  late LocalRecordCounter counter;
  final ProfileId profile = ProfileId('p1');
  final ProfileId other = ProfileId('p2');

  setUp(() async {
    db = ForgeSchemaDatabase(NativeDatabase.memory());
    counter = DriftLocalRecordCounter(db);
    await db.customSelect('SELECT 1').get(); // Force onCreate.
    for (final ProfileId id in <ProfileId>[profile, other]) {
      await db.customStatement(
        'INSERT INTO profiles '
        '(id, display_name, locale, timezone_id, week_start, hour_format, '
        'is_active, created_at_utc, updated_at_utc) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          id.value,
          'Owner',
          'en',
          'UTC',
          1,
          'h24',
          id == profile ? 1 : 0,
          0,
          0,
        ],
      );
    }
  });

  tearDown(() async {
    await db.close();
  });

  Future<void> insertArea(
    ProfileId owner,
    String id, {
    int? deletedAtUtc,
  }) async {
    await db.customStatement(
      'INSERT INTO life_areas '
      '(id, profile_id, name, normalized_name, rank, is_default, '
      'created_at_utc, updated_at_utc, deleted_at_utc) '
      'VALUES (?, ?, ?, ?, ?, 0, 0, 0, ?)',
      <Object?>[id, owner.value, id, id, id, deletedAtUtc],
    );
  }

  /// Inserts a `focus_events` row, which has **no** `deleted_at_utc` column and
  /// is what exercises the runtime shape detection. Its foreign keys require a
  /// life area and a focus session, so those are created too; `focus_sessions` is
  /// not a replicated entity and therefore is not counted, while the life area is.
  Future<void> insertFocusEvent(ProfileId owner, String id) async {
    await insertArea(owner, 'area-$id');
    await db.customStatement(
      'INSERT INTO focus_sessions '
      '(id, profile_id, life_area_id, mode, status, wall_anchor_utc, '
      'monotonic_anchor_micros, boot_session_id, accumulated_duration_sec, '
      'started_at_utc, ended_at_utc, created_at_utc, updated_at_utc) '
      // A completed session must carry an end instant (focus_sessions CHECK).
      "VALUES (?, ?, ?, 'count_up', 'completed', 0, 0, 'boot', 0, 0, 1, 0, 0)",
      <Object?>['s-$id', owner.value, 'area-$id'],
    );
    await db.customStatement(
      'INSERT INTO focus_events '
      '(id, profile_id, session_id, event_kind, wall_at_utc, boot_session_id, '
      'payload_version, occurred_at_utc) '
      "VALUES (?, ?, ?, 'started', 0, 'boot', 1, 0)",
      <Object?>[id, owner.value, 's-$id'],
    );
  }

  group('an empty store', () {
    test('counts zero', () async {
      // A profile row exists but no replicated record does. `profiles` is
      // local-only, so it must not contribute a phantom record.
      expect(await counter.countLiveRecords(profile), 0);
    });
  });

  group('live records are counted', () {
    test('across more than one table', () async {
      await insertArea(profile, 'a1');
      await insertArea(profile, 'a2');
      await insertFocusEvent(profile, 'e1');
      // a1, a2, the focus event's own area, the focus session, and the focus
      // event. `focus_session` is now a replicated entity (schema v17).
      expect(await counter.countLiveRecords(profile), 5);
    });

    test('a table without a deleted_at_utc column is included', () async {
      // focus_events has no tombstone column. Hard-coding the tombstone filter
      // would raise here and abort the entire count.
      await insertFocusEvent(profile, 'e1');
      // The focus session, the focus event, and the life area they require.
      expect(await counter.countLiveRecords(profile), 3);
    });
  });

  group('tombstones are excluded', () {
    test('a soft-deleted row does not count', () async {
      await insertArea(profile, 'a1');
      await insertArea(profile, 'a2', deletedAtUtc: 123);
      // Counting the tombstone would tell someone who cleared their data that
      // they still have records to merge.
      expect(await counter.countLiveRecords(profile), 1);
    });

    test('an all-deleted store counts zero', () async {
      await insertArea(profile, 'a1', deletedAtUtc: 1);
      await insertArea(profile, 'a2', deletedAtUtc: 2);
      expect(await counter.countLiveRecords(profile), 0);
    });
  });

  group('the count is profile-scoped', () {
    test("another profile's records are not counted", () async {
      await insertArea(profile, 'a1');
      await insertArea(other, 'b1');
      await insertArea(other, 'b2');
      await insertFocusEvent(other, 'e-other');
      expect(await counter.countLiveRecords(profile), 1);
      // b1, b2, the focus event's area, the focus session, and the focus event.
      expect(await counter.countLiveRecords(other), 5);
    });
  });

  group('every declared table is real and profile-scoped', () {
    test('each counted table exists with a profile_id column', () async {
      // The counter skips a table it cannot scope by profile. That is the right
      // runtime behaviour but the wrong thing to discover in production, so the
      // list is verified against the live schema here.
      for (final String table in kReplicatedLocalTables) {
        final List<String> columns = <String>[
          for (final row
              in await db
                  .customSelect(
                    'SELECT name FROM pragma_table_info(?)',
                    variables: <Variable<Object>>[Variable<String>(table)],
                  )
                  .get())
            row.read<String>('name'),
        ];
        expect(columns, isNotEmpty, reason: 'table $table does not exist');
        expect(
          columns,
          contains('profile_id'),
          reason:
              'table $table is not profile-scoped, so it is silently skipped',
        );
      }
    });
  });
}
