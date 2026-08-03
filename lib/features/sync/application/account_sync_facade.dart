/// Application-layer contract for the optional "Account & sync" surface
/// (R-SYNC-001, R-SYNC-005, R-SYNC-007).
///
/// The presentation layer (`account_sync_screen.dart`) and the Settings tile
/// drive this contract; the infrastructure `SupabaseSyncService` implements it
/// and is wired in at the composition root only when a backend is configured.
/// Exposing the surface as an application contract keeps the dependency
/// direction correct: presentation depends inward on application, never on the
/// Supabase infrastructure adapter (ARCHITECTURE.md, design.md §4/§17).
library;

import 'package:flutter/foundation.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

/// The account/sync actions the UI drives and the status it observes. Sync is
/// always additive — the local-first store is unaffected whether or not a
/// concrete facade is wired.
abstract interface class AccountSyncFacade {
  /// The observable sync status the UI renders (R-SYNC-005).
  ValueListenable<SyncStatus> get status;

  /// The configured backend id (shown in the trust disclosure / diagnostics).
  String get backendId;

  /// The link-preview details compared before adoption/merge, or null when no
  /// preview is pending (`UXR-SCR-008`). It carries the local/remote record
  /// counts the UI shows so a user can choose between creating a remote profile
  /// and merging into an existing one; resolving it never rekeys local IDs.
  SyncLinkPreview? get linkPreview;

  /// Resolves the pending link preview by [choice] — create a remote profile,
  /// merge into the existing one, or cancel (`UXR-SCR-008`). It reuses the
  /// existing link path and NEVER rekeys local profile/entity IDs; Cancel
  /// signs out without deleting any local data.
  Future<Result<void>> resolveLinkPreview(SyncLinkChoice choice);

  /// Starts Google OAuth in the system browser. Completion arrives through
  /// the registered app callback and is reflected by [status].
  Future<Result<void>> signInWithGoogle();

  /// Signs in with email + password and links this device.
  Future<Result<void>> signInWithPassword({
    required String email,
    required String password,
  });

  /// Signs up a new account with email + password, then links this device.
  Future<Result<void>> signUpWithPassword({
    required String email,
    required String password,
  });

  /// Runs a manual push+pull cycle (R-SYNC-005 "Sync now").
  Future<Result<void>> syncNow();

  /// Signs out; local data is never deleted.
  Future<void> signOut();
}

/// The user's decision when reviewing a link preview (`UXR-SCR-008`). Each
/// choice maps onto the existing link path; none rekeys a local ID.
enum SyncLinkChoice {
  /// Create a new remote profile for this account and link this device.
  createRemote,

  /// Merge this device into the account's existing remote profile.
  merge,

  /// Abandon linking; sign out without deleting any local data.
  cancel,
}

/// An immutable, presentation-safe snapshot of what a link preview compares
/// before adoption/merge (`UXR-SCR-008`, R-SYNC-001). It exposes the local and
/// remote record counts the UI shows and whether a remote profile already
/// exists (which determines whether the natural choice is "create remote" or
/// "merge"). It intentionally carries no opaque profile/entity IDs, and
/// resolving a preview never rekeys them.
@immutable
final class SyncLinkPreview {
  const SyncLinkPreview({
    required this.localRecordCount,
    required this.remoteRecordCount,
    required this.remoteProfileExists,
  });

  /// The number of local records staged on this device.
  final int localRecordCount;

  /// The number of records already present in the account's remote profile.
  final int remoteRecordCount;

  /// Whether the account already owns a remote profile. When false the only
  /// safe choice is to create one; when true the device may merge.
  final bool remoteProfileExists;
}

/// A tiny result type the UI branches on without leaking transport detail. It
/// lives in the application layer so both the presentation surface and the
/// infrastructure implementation share one vocabulary.
sealed class Result<T> {
  const Result();

  bool get isSuccess => this is Success<T>;

  String? get errorCode => switch (this) {
    Success<T>() => null,
    Failure<T>(code: final String code) => code,
  };
}

/// A successful result carrying an optional [value].
final class Success<T> extends Result<T> {
  const Success(this.value);
  final T value;
}

/// A failed result carrying a stable, redaction-safe [code].
final class Failure<T> extends Result<T> {
  const Failure(this.code);
  final String code;
}
