/// The account chrome must update **without a relaunch** when the signed-in
/// account changes (R-SYNC-001).
///
/// ## The defect
///
/// [DriftProfileIdentityReader] declares `readsFrom: {profiles}`, so its stream is
/// supposed to re-emit whenever that table is written. It did not, because
/// [DriftAccountAvatarStore] wrote through `customStatement`, and a raw
/// `customStatement` deliberately does **not** notify Drift's stream queries — it
/// carries no `updates:` set, so Drift has no idea which tables changed.
///
/// The write landed, the database was correct, and the header kept showing the
/// previous account until the app was closed and reopened. Every other raw writer
/// in this codebase already uses `customUpdate(..., updates: {...})` for exactly
/// this reason.
///
/// ## Why the existing tests missed it
///
/// They asserted on a **fresh** subscription (`watchActive().first`) taken after
/// the write. A fresh subscription always runs the query once, so it reports the
/// correct value whether or not change notification works. The bug only exists
/// for a subscription that was already open — which is what the running app has.
///
/// So every test here subscribes **first** and then writes.
///
/// **Validates: Requirement R-SYNC-001**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/account_avatar_store.dart';
import 'package:forge/app/infrastructure/database/profile_identity_reader.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/application/profile_identity.dart';
import 'package:forge/core/domain/id.dart';

import '../helpers/evidence.dart';
import '../helpers/fake_clock.dart';
import 'schema/schema_test_database.dart';

const String _profileId = 'profile-1';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-IDENTITYLIVE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[RequirementId('R-SYNC-001')],
);

void main() {
  late ForgeSchemaDatabase db;
  late DriftAccountAvatarStore store;
  late DriftProfileIdentityReader reader;

  setUp(() async {
    db = openSchemaDatabase();
    await db.customStatement(
      'INSERT INTO profiles '
      '(id, display_name, locale, timezone_id, week_start, hour_format, '
      'is_active, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      <Object?>[_profileId, 'You', 'en', 'UTC', 1, 'h24', 1, 0, 0],
    );
    store = DriftAccountAvatarStore(
      db,
      FakeClock(initialUtc: DateTime.utc(2026, 8, 4)),
    );
    reader = DriftProfileIdentityReader(db);
  });

  tearDown(() => db.close());

  /// Opens a subscription and returns a future for the first emission that
  /// satisfies [accept], so the assertion is about a **push**, not a re-read.
  Future<ProfileIdentity?> nextMatching(
    bool Function(ProfileIdentity? identity) accept,
  ) => reader
      .watchActive()
      .firstWhere(accept)
      .timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail(
          'The already-open identity subscription never re-emitted. The write '
          'landed but Drift was not told which table changed, so the chrome '
          'only updates on relaunch.',
        ),
      );

  group('given an already-open identity subscription', () {
    testWithEvidence(
      _evidence('001'),
      'then recording a display name pushes it to the existing listener',
      () async {
        // Subscribed BEFORE the write, exactly like the running app's header.
        final Future<ProfileIdentity?> pushed = nextMatching(
          (ProfileIdentity? i) => i?.displayName == 'Zeeshan',
        );

        await store.setDisplayName(ProfileId(_profileId), 'Zeeshan');

        expect((await pushed)!.displayName, 'Zeeshan');
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then recording an avatar URL pushes it to the existing listener',
      () async {
        final Future<ProfileIdentity?> pushed = nextMatching(
          (ProfileIdentity? i) => i?.avatarUrl != null,
        );

        await store.setAvatarUrl(
          ProfileId(_profileId),
          'https://cdn.example.test/zeeshan.png',
        );

        expect(
          (await pushed)!.avatarUrl,
          'https://cdn.example.test/zeeshan.png',
        );
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then clearing the avatar on sign-out pushes the cleared value',
      () async {
        await store.setAvatarUrl(
          ProfileId(_profileId),
          'https://cdn.example.test/a.png',
        );
        final Future<ProfileIdentity?> pushed = nextMatching(
          (ProfileIdentity? i) => i != null && i.avatarUrl == null,
        );

        await store.setAvatarUrl(ProfileId(_profileId), null);

        expect((await pushed)!.avatarUrl, isNull);
      },
    );

    testWithEvidence(
      _evidence('004'),
      'then a full account switch pushes both fields to the existing listener',
      () async {
        // The reported journey: account A is on screen, account B signs in.
        await store.setDisplayName(ProfileId(_profileId), 'Arman Mallick');
        await store.setAvatarUrl(
          ProfileId(_profileId),
          'https://cdn.example.test/arman.png',
        );
        final Future<ProfileIdentity?> pushed = nextMatching(
          (ProfileIdentity? i) =>
              i?.displayName == 'Zeeshan' &&
              i?.avatarUrl == 'https://cdn.example.test/zeeshan.png',
        );

        await store.setDisplayName(ProfileId(_profileId), 'Zeeshan');
        await store.setAvatarUrl(
          ProfileId(_profileId),
          'https://cdn.example.test/zeeshan.png',
        );

        final ProfileIdentity shown = (await pushed)!;
        expect(shown.displayName, 'Zeeshan');
        expect(shown.avatarUrl, 'https://cdn.example.test/zeeshan.png');
      },
    );

    testWithEvidence(
      _evidence('005'),
      'then an empty provider name is ignored without disturbing the stream',
      () async {
        await store.setDisplayName(ProfileId(_profileId), 'Arman Mallick');

        // `display_name` is NOT NULL and the chrome derives initials from it, so
        // a blank provider value must leave the existing name alone.
        await store.setDisplayName(ProfileId(_profileId), '   ');

        final ProfileIdentity shown = (await reader.watchActive().first)!;
        expect(shown.displayName, 'Arman Mallick');
      },
    );
  });
}
