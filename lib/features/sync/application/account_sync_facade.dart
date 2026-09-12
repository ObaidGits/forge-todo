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
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

/// The account/sync actions the UI drives and the status it observes. Sync is
/// always additive — the local-first store is unaffected whether or not a
/// concrete facade is wired.
abstract interface class AccountSyncFacade {
  /// The observable sync status the UI renders (R-SYNC-005).
  ValueListenable<SyncStatus> get status;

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

  /// Per-category record counts and how much of each is still queued
  /// (R-SYNC-005).
  ///
  /// Read on demand rather than pushed through [status] because it is a
  /// several-table count: recomputing it on every status tick would run 40
  /// aggregate queries for a field the surface only shows while the screen is
  /// open. Returns the empty inventory when no counter is wired.
  Future<SyncInventory> readInventory();

  /// Signs out; local data is never deleted.
  Future<void> signOut();

  /// The account this device is durably linked to, or null when it has never
  /// linked (R-SYNC-001).
  ///
  /// Survives sign-out on purpose. It is what lets the app tell "signed out of
  /// account A" apart from "never linked", and therefore what lets a **different**
  /// account signing in be recognised as an account change rather than silently
  /// adopting this device's data.
  Future<LinkedAccount?> linkedAccount();

  /// Forgets the durable link to the current account, so a different account may
  /// link this device (R-SYNC-001 `account_changed`).
  ///
  /// Signs out first, then clears the link and every piece of per-account sync
  /// bookkeeping (pull cursor, applied-operation dedupe markers). **Local data is
  /// never deleted** — but note that data already uploaded to the previous account
  /// is not re-uploaded to the next one, so this is a deliberate, confirmed action
  /// rather than something the app should do on its own.
  Future<Result<void>> unlinkAccount();
}

/// A presentation-safe description of the durably linked account.
///
/// Carries no tokens and no remote profile id — only what a surface needs to say
/// *which* account this device is bound to.
@immutable
final class LinkedAccount {
  const LinkedAccount({required this.accountFingerprint});

  /// The opaque account subject the server derived from authentication.
  final String accountFingerprint;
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
