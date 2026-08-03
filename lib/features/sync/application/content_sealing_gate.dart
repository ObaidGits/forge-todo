/// The live on/off state of content sealing for the current session
/// (R-SYNC-007).
///
/// Sealing cannot be decided once at composition time. The content key only
/// becomes available when the user unlocks it — with a passphrase or a recovery
/// code — which may happen well after bootstrap, or not at all in a session, or be
/// revoked when the account is unlinked. So the push and pull paths consult this
/// gate on every operation rather than capturing a sealer at construction.
///
/// ## Locked is not the same as off
///
/// The distinction this type exists to preserve:
///
///  * **off** — the account never enabled sealing. Pushing cleartext is correct.
///  * **locked** — the account *has* enabled sealing but the key is not in memory
///    yet. Pushing cleartext here would silently downgrade the account and hand
///    the operator content the user believes is protected.
///
/// Collapsing those two into one nullable sealer is precisely how that bug gets
/// written, so [isEnabledButLocked] is explicit and [blocksPush] answers the only
/// question the push path actually needs.
library;

import 'package:forge/features/sync/application/sync_content_sealer.dart';

final class ContentSealingGate {
  ContentSealingGate({this.enabledAtConstruction = false})
    : _enabledForAccount = enabledAtConstruction;

  /// Whether the account was already known to be sealed when this gate was built
  /// (a stored envelope set was found at bootstrap). Retained for diagnostics: it
  /// distinguishes "sealed before this session started" from "sealed during it".
  final bool enabledAtConstruction;

  /// A gate that is already sealing. Convenience for composition and tests.
  factory ContentSealingGate.active(SyncContentSealer sealer) =>
      ContentSealingGate(enabledAtConstruction: true)..unlock(sealer);

  /// A gate for an account that never enabled sealing.
  factory ContentSealingGate.off() => ContentSealingGate();

  bool _enabledForAccount;
  SyncContentSealer? _sealer;

  /// Whether the account has content sealing enabled at all.
  bool get isEnabledForAccount => _enabledForAccount;

  /// The live sealer, or null when sealing is off or still locked.
  SyncContentSealer? get sealer => _sealer;

  /// Sealing is on and the key is available.
  bool get isSealing => _enabledForAccount && _sealer != null;

  /// Sealing is on but the key has not been unlocked in this session.
  bool get isEnabledButLocked => _enabledForAccount && _sealer == null;

  /// Whether the push path must refuse to send.
  ///
  /// Pushing while enabled-but-locked would upload cleartext for an account that
  /// believes it is sealed. Refusing is the only safe answer, and it surfaces as a
  /// blocked sync the user can act on rather than a silent downgrade.
  bool get blocksPush => isEnabledButLocked;

  /// Records that the account has sealing enabled, without a key yet.
  ///
  /// Called at bootstrap when a stored envelope set is found: the account is known
  /// to be sealed long before the key can be unlocked.
  void markEnabledForAccount() {
    _enabledForAccount = true;
  }

  /// Supplies the unlocked key's sealer, making sealing live.
  void unlock(SyncContentSealer sealer) {
    _enabledForAccount = true;
    _sealer = sealer;
  }

  /// Drops the in-memory sealer but keeps the account marked as sealed.
  ///
  /// Used on app lock or session teardown: the key should not linger, and the next
  /// push must block rather than downgrade.
  void lock() {
    _sealer = null;
  }

  /// Turns sealing off for the account entirely.
  ///
  /// Only correct once the server no longer holds sealed rows; otherwise those rows
  /// become unreadable. `ContentSealTransition.mustRetainKeyDespiteDisable` is the
  /// check that governs this.
  void disableForAccount() {
    _enabledForAccount = false;
    _sealer = null;
  }
}
