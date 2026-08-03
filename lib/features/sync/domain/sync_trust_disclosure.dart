/// The user-facing sync trust-model disclosure (R-SYNC-007, NFR-SEC-002;
/// design.md §13 "Network sync is TLS-protected, not E2EE").
///
/// Forge's optional sync is honest about its trust model. Before a user links a
/// device to any backend — hosted Supabase, self-hosted Supabase, or a
/// compatible future service — the client SHALL disclose that:
///
///   * data in transit is protected by TLS;
///   * sync is **not** end-to-end encrypted; and
///   * an authenticated server operator can read synced content.
///
/// It also states the two guarantees that bound that trust (NFR-SEC-002): every
/// synced row is restricted to its owner by row-level security, and no
/// service-role secret ever ships in the client.
///
/// This is a pure domain value: no Drift/Flutter/Supabase imports, so the
/// disclosure content and the "must be acknowledged before linking" rule can be
/// reasoned about and tested independently of any UI or backend.
library;

/// One atomic fact in the trust disclosure. Each point has a stable [code] so a
/// test (or an accessibility layer) can assert a specific fact is present
/// without matching on human copy.
enum SyncTrustFact {
  /// Data in transit is protected by TLS.
  tlsInTransit('tls-in-transit'),

  /// Sync is not end-to-end encrypted.
  notEndToEndEncrypted('not-end-to-end-encrypted'),

  /// An authenticated server operator can read synced content.
  operatorCanReadContent('operator-can-read-content'),

  /// Every synced row is restricted to its owner by row-level security.
  rowLevelSecurity('row-level-security'),

  /// No service-role secret ships in the client.
  noServiceRoleSecretInClient('no-service-role-secret-in-client'),

  // --- Facts specific to the sealed-content trust model (R-SYNC-007) -------

  /// Content field values are sealed on the device before upload.
  contentSealedOnDevice('content-sealed-on-device'),

  /// The content key never leaves the device unwrapped.
  contentKeyNeverLeavesDevice('content-key-never-leaves-device'),

  /// The operator cannot read sealed content values.
  operatorCannotReadContent('operator-cannot-read-content'),

  /// The operator can still see structural metadata: ids, timestamps, which
  /// field names changed, and sizes.
  ///
  /// Mandatory in the sealed model. Sealing content without saying what remains
  /// visible would overstate the protection, which is the same dishonesty the
  /// TLS-only disclosure exists to prevent — just pointing the other way.
  operatorSeesMetadata('operator-sees-metadata'),

  /// Losing every unwrap path makes the server's copy unreadable; local data is
  /// unaffected.
  keyLossAffectsServerCopyOnly('key-loss-affects-server-copy-only'),

  /// A recovery code is issued once and must be stored by the user.
  recoveryCodeIssuedOnce('recovery-code-issued-once');

  const SyncTrustFact(this.code);

  /// Stable machine-readable identifier for the fact.
  final String code;
}

/// Which trust model a disclosure describes.
///
/// The two models make **contradictory** claims — one states the operator can
/// read content, the other that it cannot — so they cannot share one fact list.
/// Making the model explicit means [SyncTrustDisclosure.isComplete] can require
/// the right honesty facts for the model actually in force, instead of a single
/// global set that would be wrong for one of them.
enum SyncTrustModel {
  /// Transport encryption only: the operator can read synced content.
  tlsOnly('tls-only'),

  /// Content field values are sealed on the device before upload; structural
  /// metadata remains visible to the operator.
  sealedContent('sealed-content');

  const SyncTrustModel(this.code);

  final String code;
}

/// The canonical, versioned trust disclosure the client presents before
/// linking. Immutable value; the presentation layer renders [title], [summary]
/// and one line per [SyncTrustFact], and the link flow requires a matching
/// [SyncTrustDisclosureAcknowledgement].
final class SyncTrustDisclosure {
  const SyncTrustDisclosure._({
    required this.version,
    required this.title,
    required this.summary,
    required this.facts,
    required this.factCopy,
    this.model = SyncTrustModel.tlsOnly,
  });

  /// Which trust model this disclosure describes.
  final SyncTrustModel model;

  /// The current disclosure. Bumping [version] invalidates prior
  /// acknowledgements so a materially changed trust model must be re-shown.
  static const SyncTrustDisclosure current = SyncTrustDisclosure._(
    version: 1,
    title: 'How Forge sync protects your data',
    summary:
        'Sync is optional. Forge works fully offline without it. If you link '
        'a device, here is exactly how your synced data is protected — and '
        'what it is not protected from.',
    facts: <SyncTrustFact>[
      SyncTrustFact.tlsInTransit,
      SyncTrustFact.notEndToEndEncrypted,
      SyncTrustFact.operatorCanReadContent,
      SyncTrustFact.rowLevelSecurity,
      SyncTrustFact.noServiceRoleSecretInClient,
    ],
    factCopy: <SyncTrustFact, String>{
      SyncTrustFact.tlsInTransit:
          'Your data is encrypted in transit with TLS between this device and '
          'the backend.',
      SyncTrustFact.notEndToEndEncrypted:
          'Sync is NOT end-to-end encrypted. Your data is stored so the '
          'backend can process it.',
      SyncTrustFact.operatorCanReadContent:
          'An authenticated operator of the backend can read your synced '
          'content. Only link a backend you trust.',
      SyncTrustFact.rowLevelSecurity:
          'Row-level security restricts every synced row to your account so '
          'other users cannot read it.',
      SyncTrustFact.noServiceRoleSecretInClient:
          'Forge never ships a service-role secret in the app; the client can '
          'only act as your authenticated account.',
    },
  );

  /// The disclosure version. Acknowledgements are bound to this value.
  final int version;

  /// Human-readable heading.
  final String title;

  /// Human-readable summary shown above the individual facts.
  final String summary;

  /// The ordered facts the disclosure asserts. Always includes the mandatory
  /// TLS and non-E2EE honesty facts.
  final List<SyncTrustFact> facts;

  final Map<SyncTrustFact, String> factCopy;

  /// The sealed-content disclosure, presented instead of [current] when the
  /// account seals content before upload (R-SYNC-007).
  ///
  /// It is a **separate version** rather than an edit of [current] because the two
  /// make contradictory claims: an acknowledgement of "the operator can read your
  /// content" must not silently carry over to a model where it cannot, and vice
  /// versa. A user switching models therefore re-acknowledges, which is correct —
  /// the obligations differ, and only this model asks the user to keep a recovery
  /// code.
  static const SyncTrustDisclosure sealedContent = SyncTrustDisclosure._(
    version: 2,
    model: SyncTrustModel.sealedContent,
    title: 'How Forge sync protects your data',
    summary:
        'Sync is optional. Forge works fully offline without it. With content '
        'encryption on, your content is sealed on this device before it is '
        'uploaded — here is exactly what that protects, and what it does not.',
    facts: <SyncTrustFact>[
      SyncTrustFact.tlsInTransit,
      SyncTrustFact.contentSealedOnDevice,
      SyncTrustFact.contentKeyNeverLeavesDevice,
      SyncTrustFact.operatorCannotReadContent,
      SyncTrustFact.operatorSeesMetadata,
      SyncTrustFact.recoveryCodeIssuedOnce,
      SyncTrustFact.keyLossAffectsServerCopyOnly,
      SyncTrustFact.rowLevelSecurity,
      SyncTrustFact.noServiceRoleSecretInClient,
    ],
    factCopy: <SyncTrustFact, String>{
      SyncTrustFact.tlsInTransit:
          'Your data is encrypted in transit with TLS between this device and '
          'the backend.',
      SyncTrustFact.contentSealedOnDevice:
          'Your content — titles, notes, descriptions and measurements — is '
          'encrypted on this device before it is uploaded.',
      SyncTrustFact.contentKeyNeverLeavesDevice:
          'The key that unlocks your content never leaves your devices '
          'unencrypted. The backend only ever stores it wrapped by your '
          'passphrase or recovery code.',
      SyncTrustFact.operatorCannotReadContent:
          'An operator of the backend cannot read your content, even with full '
          'database access.',
      SyncTrustFact.operatorSeesMetadata:
          'An operator CAN still see structure: which items exist, when they '
          'changed, which fields changed, and how large they are. Content '
          'encryption hides what your data says, not that it exists.',
      SyncTrustFact.recoveryCodeIssuedOnce:
          'You get a recovery code once. Store it somewhere safe — it is the '
          'only way back in if you forget your passphrase.',
      SyncTrustFact.keyLossAffectsServerCopyOnly:
          'If you lose both your passphrase and your recovery code, the data on '
          'this device is still fine — it is protected by a separate key. You '
          'would re-upload from this device, and only data that reached the '
          'backend from a device you no longer have would be lost.',
      SyncTrustFact.rowLevelSecurity:
          'Row-level security restricts every synced row to your account so '
          'other users cannot read it.',
      SyncTrustFact.noServiceRoleSecretInClient:
          'Forge never ships a service-role secret in the app; the client can '
          'only act as your authenticated account.',
    },
  );

  /// The mandatory honesty facts every disclosure must present (R-SYNC-007,
  /// NFR-SEC-002). A disclosure omitting any of these is invalid.
  ///
  /// This is the TLS-only set; [mandatoryFactsFor] selects per model, and
  /// [requiredFacts] is what [isComplete] actually checks.
  static const List<SyncTrustFact> mandatoryFacts = <SyncTrustFact>[
    SyncTrustFact.tlsInTransit,
    SyncTrustFact.notEndToEndEncrypted,
    SyncTrustFact.operatorCanReadContent,
  ];

  /// The mandatory honesty facts for the sealed-content model.
  ///
  /// [SyncTrustFact.operatorSeesMetadata] is mandatory here on purpose. A
  /// disclosure that claims content is unreadable without admitting the operator
  /// still sees ids, timestamps, field names and sizes would overstate the
  /// protection — the same failure the TLS-only disclosure guards against, in the
  /// opposite direction.
  static const List<SyncTrustFact> mandatorySealedContentFacts =
      <SyncTrustFact>[
        SyncTrustFact.tlsInTransit,
        SyncTrustFact.contentSealedOnDevice,
        SyncTrustFact.operatorCannotReadContent,
        SyncTrustFact.operatorSeesMetadata,
        SyncTrustFact.recoveryCodeIssuedOnce,
      ];

  /// The mandatory facts for [model].
  static List<SyncTrustFact> mandatoryFactsFor(SyncTrustModel model) =>
      switch (model) {
        SyncTrustModel.tlsOnly => mandatoryFacts,
        SyncTrustModel.sealedContent => mandatorySealedContentFacts,
      };

  /// The canonical disclosure for [model].
  static SyncTrustDisclosure forModel(SyncTrustModel model) => switch (model) {
    SyncTrustModel.tlsOnly => current,
    SyncTrustModel.sealedContent => sealedContent,
  };

  /// The mandatory facts this disclosure must present, given its [model].
  List<SyncTrustFact> get requiredFacts => mandatoryFactsFor(model);

  /// Facts a disclosure must NEVER present, because they contradict its model.
  ///
  /// Without this, a sealed-content disclosure could pass [isComplete] while also
  /// carrying "the operator can read your content" — technically complete, and
  /// flatly self-contradictory.
  List<SyncTrustFact> get contradictoryFacts => switch (model) {
    SyncTrustModel.tlsOnly => const <SyncTrustFact>[
      SyncTrustFact.operatorCannotReadContent,
      SyncTrustFact.contentSealedOnDevice,
    ],
    SyncTrustModel.sealedContent => const <SyncTrustFact>[
      SyncTrustFact.notEndToEndEncrypted,
      SyncTrustFact.operatorCanReadContent,
    ],
  };

  /// Whether this disclosure presents [fact].
  bool discloses(SyncTrustFact fact) => facts.contains(fact);

  /// The rendered copy for [fact], or throws if the fact is not disclosed.
  String copyFor(SyncTrustFact fact) {
    final String? copy = factCopy[fact];
    if (copy == null || !discloses(fact)) {
      throw ArgumentError.value(fact, 'fact', 'Fact is not disclosed.');
    }
    return copy;
  }

  /// True when the disclosure presents every mandatory honesty fact for its
  /// model, presents no fact contradicting that model, and has copy for every
  /// fact it presents. A disclosure that is not complete must never be used to
  /// gate linking.
  bool get isComplete =>
      requiredFacts.every(discloses) &&
      !contradictoryFacts.any(discloses) &&
      facts.every((SyncTrustFact fact) => factCopy.containsKey(fact));

  /// Produces an acknowledgement bound to this disclosure's [version]. The
  /// caller records this once the user has seen and accepted the disclosure.
  SyncTrustDisclosureAcknowledgement acknowledge() =>
      SyncTrustDisclosureAcknowledgement(disclosureVersion: version);
}

/// A durable record that the user was shown and accepted a specific disclosure
/// version. An acknowledgement only satisfies the link gate when its
/// [disclosureVersion] matches the disclosure currently in force, so a bumped
/// disclosure forces a fresh acknowledgement.
final class SyncTrustDisclosureAcknowledgement {
  const SyncTrustDisclosureAcknowledgement({required this.disclosureVersion});

  final int disclosureVersion;

  /// Whether this acknowledgement matches [disclosure] and may gate linking.
  bool isCurrentFor(SyncTrustDisclosure disclosure) =>
      disclosureVersion == disclosure.version;

  @override
  bool operator ==(Object other) =>
      other is SyncTrustDisclosureAcknowledgement &&
      other.disclosureVersion == disclosureVersion;

  @override
  int get hashCode => disclosureVersion.hashCode;

  @override
  String toString() =>
      'SyncTrustDisclosureAcknowledgement(v$disclosureVersion)';
}
