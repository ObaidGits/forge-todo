import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/account_avatar_store.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/account_avatar_store.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-ACCOUNT-STORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('R-SEC-001'),
  ],
);

/// The narrow write port that records the signed-in account's display identity on
/// the local profile (R-SYNC-001).
///
/// Two invariants are load-bearing and easy to break:
///
///  * it may only ever UPDATE — inventing a `profiles` row here would produce one
///    with no locale or timezone, and mask a bootstrap failure;
///  * `display_name` is NOT NULL and the chrome derives initials from it, so a
///    blank provider name must leave the existing value alone rather than empty
///    the profile.
void main() {
  late ForgeSchemaDatabase db;
  late AccountAvatarStore store;
  final ProfileId profile = ProfileId('p1');
  final ProfileId other = ProfileId('p2');

  setUp(() async {
    db = ForgeSchemaDatabase(NativeDatabase.memory());
    store = DriftAccountAvatarStore(
      db,
      FakeClock(initialUtc: DateTime.utc(2026, 8, 4, 12)),
    );
    await db.customSelect('SELECT 1').get(); // Force onCreate.
    for (final ProfileId id in <ProfileId>[profile, other]) {
      await db.customStatement(
        'INSERT INTO profiles '
        '(id, display_name, locale, timezone_id, week_start, hour_format, '
        'is_active, created_at_utc, updated_at_utc) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        <Object?>[
          id.value,
          'You',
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

  Future<({String name, String? avatar})> read(ProfileId id) async {
    final rows = await db
        .customSelect(
          'SELECT display_name, avatar_url FROM profiles WHERE id = ?',
          variables: <Variable<Object>>[Variable<String>(id.value)],
        )
        .get();
    return (
      name: rows.single.read<String>('display_name'),
      avatar: rows.single.readNullable<String>('avatar_url'),
    );
  }

  Future<int> profileCount() async {
    final rows = await db
        .customSelect('SELECT count(*) AS c FROM profiles')
        .get();
    return rows.single.read<int>('c');
  }

  group('display name', () {
    testWithEvidence(
      _evidence('001'),
      'a provider name replaces the seeded placeholder',
      () async {
        // The whole point: without this the chrome showed `Y` (initials of the
        // seeded 'You') for every signed-in account, forever.
        expect((await read(profile)).name, 'You');
        await store.setDisplayName(profile, 'Arman Mallick');
        expect((await read(profile)).name, 'Arman Mallick');
      },
    );

    testWithEvidence(
      _evidence('002'),
      'a name is trimmed before it is stored',
      () async {
        await store.setDisplayName(profile, '   Zeeshan   ');
        expect((await read(profile)).name, 'Zeeshan');
      },
    );

    testWithEvidence(
      _evidence('003'),
      'a blank name leaves the existing value alone',
      () async {
        await store.setDisplayName(profile, 'Zeeshan');
        // `display_name` is NOT NULL and initials come from it; blanking it would
        // render an empty avatar that reads as a rendering fault.
        await store.setDisplayName(profile, '   ');
        expect((await read(profile)).name, 'Zeeshan');
        await store.setDisplayName(profile, '');
        expect((await read(profile)).name, 'Zeeshan');
      },
    );
  });

  group('avatar url', () {
    testWithEvidence(
      _evidence('004'),
      'a url is stored and can be cleared',
      () async {
        expect((await read(profile)).avatar, isNull);
        await store.setAvatarUrl(profile, 'https://cdn.example.test/a.png');
        expect((await read(profile)).avatar, 'https://cdn.example.test/a.png');

        // Sign-out clears the face of an account that is no longer signed in.
        await store.setAvatarUrl(profile, null);
        expect((await read(profile)).avatar, isNull);
      },
    );

    testWithEvidence(
      _evidence('005'),
      'clearing the avatar keeps the display name',
      () async {
        await store.setDisplayName(profile, 'Arman Mallick');
        await store.setAvatarUrl(profile, 'https://cdn.example.test/a.png');

        await store.setAvatarUrl(profile, null);

        // The two have different lifetimes on purpose: the avatar identifies an
        // account, the name is what this device remembers about its own user.
        // Blanking the name on sign-out would look like data loss.
        expect((await read(profile)).name, 'Arman Mallick');
        expect((await read(profile)).avatar, isNull);
      },
    );
  });

  group('it can only ever update', () {
    testWithEvidence(
      _evidence('006'),
      'writing for an unknown profile creates no row',
      () async {
        final int before = await profileCount();
        await store.setDisplayName(ProfileId('ghost'), 'Nobody');
        await store.setAvatarUrl(ProfileId('ghost'), 'https://x.example/a.png');
        // An upsert here would invent a profile with no locale or timezone and
        // mask a bootstrap failure.
        expect(await profileCount(), before);
      },
    );

    testWithEvidence(
      _evidence('007'),
      'it touches only the addressed profile',
      () async {
        await store.setDisplayName(profile, 'Arman Mallick');
        await store.setAvatarUrl(profile, 'https://cdn.example.test/a.png');

        final ({String name, String? avatar}) untouched = await read(other);
        expect(untouched.name, 'You');
        expect(untouched.avatar, isNull);
      },
    );
  });
}
