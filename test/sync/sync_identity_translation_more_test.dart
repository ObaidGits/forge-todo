/// Additional identity coverage: the SyncProfileLink backend guard and
/// copyWith, plus the SyncIdentityException rendering (R-SYNC-001, design.md
/// §8).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-IDENTITY-MORE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-SYNC-001')],
);

SyncProfileLink _link({
  SyncLinkState state = SyncLinkState.linked,
  String? accountFingerprint,
}) => SyncProfileLink(
  localProfileId: ProfileId('profile-a'),
  backend: 'supabase',
  ownerUserId: OwnerUserId('owner-1'),
  remoteProfileId: RemoteProfileId('profile-a'),
  state: state,
  accountFingerprint: accountFingerprint,
);

void main() {
  group('SyncProfileLink', () {
    testWithEvidence(
      _evidence('REJECTS-EMPTY-BACKEND'),
      'a link with an empty backend id is rejected',
      () {
        expect(
          () => SyncProfileLink(
            localProfileId: ProfileId('profile-a'),
            backend: '',
            ownerUserId: OwnerUserId('owner-1'),
            remoteProfileId: RemoteProfileId('profile-a'),
            state: SyncLinkState.signedOut,
          ),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    testWithEvidence(
      _evidence('COPYWITH-OVERRIDES-STATE-AND-FINGERPRINT'),
      'copyWith overrides the provided fields and keeps the rest',
      () {
        final SyncProfileLink base = _link();
        final SyncProfileLink updated = base.copyWith(
          state: SyncLinkState.expired,
          accountFingerprint: 'fp-1',
        );
        expect(updated.state, SyncLinkState.expired);
        expect(updated.accountFingerprint, 'fp-1');
        expect(updated.backend, base.backend);
        expect(updated.localProfileId, base.localProfileId);
        expect(updated.remoteProfileId, base.remoteProfileId);

        // Omitting arguments preserves the originals.
        final SyncProfileLink unchanged = base.copyWith();
        expect(unchanged.state, base.state);
        expect(unchanged.accountFingerprint, base.accountFingerprint);
      },
    );

    testWithEvidence(
      _evidence('CAN-EXCHANGE-ONLY-WHEN-LINKED'),
      'only the linked state can exchange identity',
      () {
        expect(SyncLinkState.linked.canExchange, isTrue);
        expect(SyncLinkState.expired.canExchange, isFalse);
        expect(SyncLinkState.signedOut.canExchange, isFalse);
      },
    );
  });

  group('SyncIdentityException', () {
    testWithEvidence(
      _evidence('TOSTRING-CARRIES-REASON'),
      'the exception renders its reason',
      () {
        const SyncIdentityException exception = SyncIdentityException(
          'no link',
        );
        expect(exception.reason, 'no link');
        expect(exception.toString(), 'SyncIdentityException: no link');
      },
    );
  });
}
