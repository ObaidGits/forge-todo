/// The dynamically-resolved account/profile link at the wire boundary
/// (R-SYNC-001, NFR-SEC-002).
///
/// ## The defect these tests pin
///
/// The remote profile id was baked into the wire boundary at composition time,
/// built from this device's **local** profile id plus a fabricated `ownerUserId`,
/// and marked `linked` before any sign-in had happened.
///
/// The local profile id is fixed per *installation*, not per account. So on a
/// device where one account had already linked, a second account's sign-in:
///
///   * asked `ensure_remote_profile` to adopt an id another account already
///     owned, which the server refused with 42501 -> 403 -> the sign-in surface
///     reported `sync.transport.authentication` for a sign-in whose
///     authentication had actually succeeded; and
///   * even once the server allocated a fresh id, the client kept translating
///     against the old one, so every push addressed a profile the account did not
///     own and was refused by RLS.
///
/// The fix makes the link a runtime value the server settles. These tests assert
/// the wire boundary follows it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/sync_profile_link_holder.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';

import '../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-LINK-HOLDER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('NFR-SEC-002'),
  ],
);

void main() {
  final ProfileId local = ProfileId('0192f1a0-0000-7000-8000-00000000local');
  final RemoteProfileId firstAccountRemote = RemoteProfileId(
    '0192f1a0-0000-7000-8000-000000000001',
  );
  final RemoteProfileId secondAccountRemote = RemoteProfileId(
    '0192f1a0-0000-7000-8000-000000000002',
  );

  SyncProfileLink linkTo(RemoteProfileId remote, String owner) =>
      SyncProfileLink(
        localProfileId: local,
        backend: 'forge-hosted-supabase',
        ownerUserId: OwnerUserId(owner),
        remoteProfileId: remote,
        state: SyncLinkState.linked,
      );

  group('an unbound holder cannot translate', () {
    testWithEvidence(
      _evidence('001'),
      'a resolving translator refuses before the server has settled the link',
      () async {
        final SyncProfileLinkHolder holder = SyncProfileLinkHolder();
        final SyncIdentityTranslator translator =
            SyncIdentityTranslator.resolving(() => holder.link);

        // Composition can no longer assert an identity. Nothing may reach the
        // wire until the server has said who we are.
        expect(holder.link, isNull);
        expect(
          () => translator.localToRemote(local),
          throwsA(isA<SyncIdentityException>()),
        );
      },
    );
  });

  group('the translator follows the bound link', () {
    testWithEvidence(
      _evidence('002'),
      'it translates to the id the SERVER returned, not the requested one',
      () async {
        final SyncProfileLinkHolder holder = SyncProfileLinkHolder();
        final SyncIdentityTranslator translator =
            SyncIdentityTranslator.resolving(() => holder.link);

        // The server allocated an id that is deliberately NOT the local profile
        // id — the collision case migration 0008 produces for a second account.
        holder.bind(linkTo(secondAccountRemote, 'owner-2'));

        expect(translator.localToRemote(local), secondAccountRemote);
        expect(
          translator.localToRemote(local).value,
          isNot(local.value),
          reason: 'the wire id must not fall back to the local profile id',
        );
      },
    );

    testWithEvidence(
      _evidence('003'),
      'inbound pages from the bound remote profile map to the local profile',
      () async {
        final SyncProfileLinkHolder holder = SyncProfileLinkHolder()
          ..bind(linkTo(secondAccountRemote, 'owner-2'));
        final SyncIdentityTranslator translator =
            SyncIdentityTranslator.resolving(() => holder.link);

        expect(translator.remoteToLocal(secondAccountRemote), local);
      },
    );

    testWithEvidence(
      _evidence('004'),
      'a page from another remote profile is still rejected',
      () async {
        final SyncProfileLinkHolder holder = SyncProfileLinkHolder()
          ..bind(linkTo(secondAccountRemote, 'owner-2'));
        final SyncIdentityTranslator translator =
            SyncIdentityTranslator.resolving(() => holder.link);

        // Making the link dynamic must not weaken the foreign-reference guard.
        expect(
          () => translator.remoteToLocal(firstAccountRemote),
          throwsA(isA<SyncIdentityException>()),
        );
      },
    );
  });

  group('a second account on the same installation', () {
    testWithEvidence(
      _evidence('005'),
      'rebinding switches the wire identity without touching the local profile',
      () async {
        final SyncProfileLinkHolder holder = SyncProfileLinkHolder();
        final SyncIdentityTranslator translator =
            SyncIdentityTranslator.resolving(() => holder.link);

        holder.bind(linkTo(firstAccountRemote, 'owner-1'));
        expect(translator.localToRemote(local), firstAccountRemote);

        // Second account signs in on the same device. The local profile id is
        // unchanged — local IDs are never rekeyed (R-SYNC-001) — but the wire
        // identity is now the second account's own remote profile.
        holder.bind(linkTo(secondAccountRemote, 'owner-2'));
        expect(translator.localToRemote(local), secondAccountRemote);
        expect(translator.remoteToLocal(secondAccountRemote), local);
        expect(holder.link!.localProfileId, local);

        // And the first account's profile is now foreign.
        expect(
          () => translator.remoteToLocal(firstAccountRemote),
          throwsA(isA<SyncIdentityException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('006'),
      'the bound owner is the account subject, not a device-local value',
      () async {
        final SyncProfileLinkHolder holder = SyncProfileLinkHolder()
          ..bind(linkTo(secondAccountRemote, 'owner-2'));

        // Previously this was `OwnerUserId(profileId.value)` — the local profile
        // id dressed up as an account subject, which made account-swap detection
        // meaningless because it never changed between accounts.
        expect(holder.link!.ownerUserId.value, 'owner-2');
        expect(holder.link!.ownerUserId.value, isNot(local.value));
      },
    );
  });

  group('sign-out', () {
    testWithEvidence(
      _evidence('007'),
      'clearing the link stops the wire boundary translating',
      () async {
        final SyncProfileLinkHolder holder = SyncProfileLinkHolder()
          ..bind(linkTo(firstAccountRemote, 'owner-1'));
        final SyncIdentityTranslator translator =
            SyncIdentityTranslator.resolving(() => holder.link);
        expect(translator.localToRemote(local), firstAccountRemote);

        holder.clear();

        // A stale link would let a later push serialize against the account that
        // just signed out.
        expect(holder.link, isNull);
        expect(
          () => translator.localToRemote(local),
          throwsA(isA<SyncIdentityException>()),
        );
      },
    );
  });

  group('the value constructor is unchanged', () {
    testWithEvidence(
      _evidence('008'),
      'a translator built from a value still translates that value',
      () async {
        // The existing call sites and tests use the value form; adding the
        // resolving form must not alter it.
        final SyncIdentityTranslator translator = SyncIdentityTranslator(
          linkTo(firstAccountRemote, 'owner-1'),
        );
        expect(translator.localToRemote(local), firstAccountRemote);
        expect(translator.current, isNotNull);

        const SyncIdentityTranslator unlinked = SyncIdentityTranslator(null);
        expect(unlinked.current, isNull);
        expect(
          () => unlinked.localToRemote(local),
          throwsA(isA<SyncIdentityException>()),
        );
      },
    );
  });
}
