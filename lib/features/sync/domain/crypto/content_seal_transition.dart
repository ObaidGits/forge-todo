/// What must happen to already-synced data when sealing is switched on or off
/// (R-SYNC-006, R-SYNC-007).
///
/// Enabling sealing does not retroactively seal anything. Rows already on the
/// server were uploaded in cleartext and stay that way until they are re-uploaded,
/// so an account that flips the switch and does nothing else is in a **mixed**
/// state: new writes sealed, history readable. Presenting that as "your data is
/// encrypted" would be the most damaging possible overstatement, because the user
/// would believe exactly the wrong thing about the data they care about most.
///
/// ## Re-sealing is a bootstrap, not a bespoke migration
///
/// The operation needed is: take the local generation as the source of truth,
/// build a fresh remote generation from it, and activate atomically. That is
/// precisely what `R-SYNC-006` bootstrap already specifies — including the
/// exclusive maintenance gate, the pending-command rebase, the receipt import and
/// the atomic activation.
///
/// So this file deliberately does **not** introduce a second migration engine. It
/// models the *requirement* and gates the push path until it is satisfied; the
/// work itself is delegated to bootstrap. Writing a parallel re-seal walker would
/// duplicate the most intricate and best-tested machinery in the feature, and it
/// would be the copy without the maintenance gate.
///
/// Pure domain: no Drift, no transport, no scheduler.
library;

/// Whether the server's copy is consistent with the account's chosen trust model.
enum ContentSealConsistency {
  /// Sealing is off and the server holds cleartext. Consistent with the
  /// transport-only model.
  consistentUnsealed,

  /// Sealing is on and every server row was written sealed. Consistent.
  consistentSealed,

  /// Sealing is on but the server still holds rows written before it was
  /// enabled. The account must not be described as sealed while this holds.
  mixedNeedsReseal,

  /// Sealing was turned off while the server still holds sealed rows. They remain
  /// unreadable to anything without the key, so the key must not be discarded
  /// until they are replaced.
  mixedNeedsUnsealReupload,
}

/// The transition an account is in, and what it is therefore allowed to claim.
final class ContentSealTransition {
  const ContentSealTransition({
    required this.sealingEnabled,
    required this.serverHasUnsealedRows,
    required this.serverHasSealedRows,
  });

  /// An account that has never synced: nothing on the server either way.
  static const ContentSealTransition freshAccount = ContentSealTransition(
    sealingEnabled: false,
    serverHasUnsealedRows: false,
    serverHasSealedRows: false,
  );

  final bool sealingEnabled;
  final bool serverHasUnsealedRows;
  final bool serverHasSealedRows;

  ContentSealConsistency get consistency {
    if (sealingEnabled) {
      return serverHasUnsealedRows
          ? ContentSealConsistency.mixedNeedsReseal
          : ContentSealConsistency.consistentSealed;
    }
    return serverHasSealedRows
        ? ContentSealConsistency.mixedNeedsUnsealReupload
        : ContentSealConsistency.consistentUnsealed;
  }

  /// Whether a bootstrap is required to bring the server in line with the chosen
  /// model (`R-SYNC-006`).
  bool get requiresBootstrap =>
      consistency == ContentSealConsistency.mixedNeedsReseal ||
      consistency == ContentSealConsistency.mixedNeedsUnsealReupload;

  /// Whether the UI may state that synced content is protected from the operator.
  ///
  /// False in the mixed state even though sealing is technically "on", because the
  /// history is still readable and the user would otherwise be told something
  /// false about the data they most likely care about.
  bool get mayClaimContentProtected =>
      consistency == ContentSealConsistency.consistentSealed;

  /// Whether the content key must be retained even though sealing is off.
  ///
  /// Discarding it while sealed rows remain on the server would make that data
  /// permanently unreadable for no benefit — the switch was meant to reduce
  /// protection, not destroy data.
  bool get mustRetainKeyDespiteDisable =>
      !sealingEnabled && serverHasSealedRows;

  ContentSealTransition copyWith({
    bool? sealingEnabled,
    bool? serverHasUnsealedRows,
    bool? serverHasSealedRows,
  }) => ContentSealTransition(
    sealingEnabled: sealingEnabled ?? this.sealingEnabled,
    serverHasUnsealedRows: serverHasUnsealedRows ?? this.serverHasUnsealedRows,
    serverHasSealedRows: serverHasSealedRows ?? this.serverHasSealedRows,
  );

  @override
  bool operator ==(Object other) =>
      other is ContentSealTransition &&
      other.sealingEnabled == sealingEnabled &&
      other.serverHasUnsealedRows == serverHasUnsealedRows &&
      other.serverHasSealedRows == serverHasSealedRows;

  @override
  int get hashCode =>
      Object.hash(sealingEnabled, serverHasUnsealedRows, serverHasSealedRows);
}
