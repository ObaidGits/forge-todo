/// Sealed-content trust disclosure and field policy tests
/// (R-SYNC-002, R-SYNC-004, R-SYNC-007, NFR-SEC-002).
///
/// Sealing content changes what Forge may truthfully tell the user, in **both**
/// directions. It removes the obligation to say "an operator can read your
/// content" and adds the obligation to say "an operator can still see which
/// items exist, when they changed, and which fields changed". Claiming
/// unreadable content while quietly omitting the metadata that remains visible
/// would overstate the protection — the same dishonesty the original TLS-only
/// disclosure exists to prevent, pointed the other way.
///
/// So these tests assert not only that the required facts are present, but that
/// the **contradictory** ones are absent: a disclosure must not be able to claim
/// both that the operator can and cannot read content.
///
/// **Validates: Requirements R-SYNC-004, R-SYNC-007, NFR-SEC-002**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/crypto/content_field_policy.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-SEALED-TRUST-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

void main() {
  group('the sealed-content disclosure is honest', () {
    testWithEvidence(
      _evidence('COMPLETE', <String>['R-SYNC-007', 'NFR-SEC-002']),
      'the sealed disclosure is complete and has copy for every fact',
      () {
        final SyncTrustDisclosure disclosure =
            SyncTrustDisclosure.sealedContent;

        expect(disclosure.isComplete, isTrue);
        expect(disclosure.model, SyncTrustModel.sealedContent);
        for (final SyncTrustFact fact in disclosure.facts) {
          expect(disclosure.copyFor(fact), isNotEmpty);
        }
      },
    );

    testWithEvidence(
      _evidence('DISCLOSES-METADATA', <String>['R-SYNC-007', 'NFR-SEC-002']),
      'it states that the operator still sees structural metadata',
      () {
        final SyncTrustDisclosure disclosure =
            SyncTrustDisclosure.sealedContent;

        expect(
          disclosure.discloses(SyncTrustFact.operatorSeesMetadata),
          isTrue,
          reason:
              'Sealing content without admitting what remains visible would '
              'overstate the protection.',
        );
        expect(
          SyncTrustDisclosure.mandatorySealedContentFacts,
          contains(SyncTrustFact.operatorSeesMetadata),
          reason: 'This honesty fact must be mandatory, not optional.',
        );
        final String copy = disclosure.copyFor(
          SyncTrustFact.operatorSeesMetadata,
        );
        expect(copy.toLowerCase(), contains('see'));
      },
    );

    testWithEvidence(
      _evidence('DISCLOSES-RECOVERY-DUTY', <String>['R-SYNC-007']),
      'it tells the user a recovery code is issued once and must be kept',
      () {
        final SyncTrustDisclosure disclosure =
            SyncTrustDisclosure.sealedContent;

        expect(
          disclosure.discloses(SyncTrustFact.recoveryCodeIssuedOnce),
          isTrue,
        );
        expect(
          SyncTrustDisclosure.mandatorySealedContentFacts,
          contains(SyncTrustFact.recoveryCodeIssuedOnce),
        );
      },
    );

    testWithEvidence(
      _evidence('LOSS-COPY-NOT-ALARMIST', <String>['R-SYNC-007']),
      'the key-loss copy says local data survives, rather than implying total '
      'loss',
      () {
        final String copy = SyncTrustDisclosure.sealedContent.copyFor(
          SyncTrustFact.keyLossAffectsServerCopyOnly,
        );

        expect(copy.toLowerCase(), contains('still fine'));
        expect(copy.toLowerCase(), contains('separate key'));
      },
    );

    testWithEvidence(
      _evidence('NO-CONTRADICTION', <String>['R-SYNC-007', 'NFR-SEC-002']),
      'the sealed disclosure never claims the operator can read content',
      () {
        final SyncTrustDisclosure disclosure =
            SyncTrustDisclosure.sealedContent;

        expect(
          disclosure.discloses(SyncTrustFact.operatorCanReadContent),
          isFalse,
        );
        expect(
          disclosure.discloses(SyncTrustFact.notEndToEndEncrypted),
          isFalse,
        );
        for (final SyncTrustFact fact in disclosure.contradictoryFacts) {
          expect(disclosure.discloses(fact), isFalse);
        }
      },
    );

    testWithEvidence(
      _evidence('TLS-DISCLOSURE-UNCHANGED', <String>['R-SYNC-007']),
      'the TLS-only disclosure keeps its original facts and stays complete',
      () {
        final SyncTrustDisclosure tlsOnly = SyncTrustDisclosure.current;

        expect(tlsOnly.model, SyncTrustModel.tlsOnly);
        expect(tlsOnly.version, 1);
        expect(tlsOnly.isComplete, isTrue);
        expect(tlsOnly.discloses(SyncTrustFact.notEndToEndEncrypted), isTrue);
        expect(tlsOnly.discloses(SyncTrustFact.operatorCanReadContent), isTrue);
        expect(
          tlsOnly.discloses(SyncTrustFact.operatorCannotReadContent),
          isFalse,
        );
      },
    );

    testWithEvidence(
      _evidence('SEPARATE-VERSION', <String>['R-SYNC-007']),
      'the two models are separate versions, so an acknowledgement cannot carry '
      'across them',
      () {
        expect(
          SyncTrustDisclosure.sealedContent.version,
          isNot(SyncTrustDisclosure.current.version),
        );
        final SyncTrustDisclosureAcknowledgement tlsAck = SyncTrustDisclosure
            .current
            .acknowledge();
        expect(
          tlsAck.isCurrentFor(SyncTrustDisclosure.sealedContent),
          isFalse,
          reason:
              'Accepting "the operator can read your content" must not silently '
              'stand in for accepting the sealed model, which carries a recovery '
              'obligation the other does not.',
        );
      },
    );

    testWithEvidence(
      _evidence('MODEL-LOOKUP', <String>['R-SYNC-007']),
      'every model resolves to a complete disclosure',
      () {
        for (final SyncTrustModel model in SyncTrustModel.values) {
          final SyncTrustDisclosure disclosure = SyncTrustDisclosure.forModel(
            model,
          );
          expect(disclosure.model, model);
          expect(disclosure.isComplete, isTrue);
          expect(
            disclosure.requiredFacts,
            SyncTrustDisclosure.mandatoryFactsFor(model),
          );
        }
      },
    );
  });

  group('field policy keeps the merge inputs legible', () {
    testWithEvidence(
      _evidence('STRUCTURAL-FIELDS', <String>['R-SYNC-004']),
      'ids, versions, timestamps and ordering are structural',
      () {
        for (final String field in <String>[
          'id',
          'profile_id',
          'life_area_id',
          'parent_id',
          'row_version',
          'client_revision',
          'created_at_utc',
          'updated_at_utc',
          'completed_at_utc_micros',
          'position',
          'sort_order',
        ]) {
          expect(
            ContentFieldPolicy.isStructural(field),
            isTrue,
            reason:
                '"$field" feeds disjoint-field merge or referential integrity, '
                'so sealing it would break the server-side merge R-SYNC-004 '
                'requires.',
          );
          expect(ContentFieldPolicy.structuralReason(field), isNotNull);
        }
      },
    );

    testWithEvidence(
      _evidence('CONTENT-FIELDS', <String>['R-SYNC-007']),
      'user-authored values are sealed',
      () {
        for (final String field in <String>[
          'title',
          'notes',
          'description',
          'body',
          'label',
          'status',
          'amount',
          'weight',
        ]) {
          expect(
            ContentFieldPolicy.isSealed(field),
            isTrue,
            reason: '"$field" carries user content and must be sealed.',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('FAIL-CLOSED-DEFAULT', <String>['R-SYNC-007']),
      'an unknown field defaults to sealed, so a new column cannot leak by '
      'omission',
      () {
        expect(
          ContentFieldPolicy.isSealed('some_future_column'),
          isTrue,
          reason:
              'Enumerating content fields instead would leak a newly added '
              'column until someone remembered to classify it.',
        );
        expect(ContentFieldPolicy.classOf(''), ContentFieldClass.sealed);
      },
    );

    testWithEvidence(
      _evidence('CONTENT-DESPITE-SUFFIX', <String>['R-SYNC-007']),
      'a user-authored reference ending in _id is still sealed',
      () {
        for (final String field
            in ContentFieldPolicy.contentDespiteStructuralSuffix) {
          expect(
            ContentFieldPolicy.isSealed(field),
            isTrue,
            reason:
                '"$field" ends in a structural suffix but can name a person, a '
                'private host, or a document title.',
          );
        }
      },
    );

    testWithEvidence(
      _evidence('PARTITION-DETERMINISTIC', <String>['R-SYNC-002']),
      'partitioning sorts both sides for a deterministic wire ordering',
      () {
        final ({List<String> sealed, List<String> structural}) split =
            ContentFieldPolicy.partition(<String>[
              'title',
              'id',
              'notes',
              'position',
              'created_at_utc',
            ]);

        expect(split.sealed, <String>['notes', 'title']);
        expect(split.structural, <String>['created_at_utc', 'id', 'position']);
      },
    );

    testWithEvidence(
      _evidence('CLASSES-DISJOINT', <String>['R-SYNC-007']),
      'no field is both sealed and structural',
      () {
        final Iterable<String> everyKnownField = <String>{
          ...ContentFieldPolicy.exactStructuralFields.keys,
          ...ContentFieldPolicy.contentDespiteStructuralSuffix,
          'title',
          'notes',
          'unknown_column',
        };
        for (final String field in everyKnownField) {
          expect(
            ContentFieldPolicy.isSealed(field),
            isNot(ContentFieldPolicy.isStructural(field)),
            reason: '"$field" must fall in exactly one class.',
          );
        }
      },
    );
  });
}
