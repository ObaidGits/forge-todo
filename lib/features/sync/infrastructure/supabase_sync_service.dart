/// The runtime orchestrator that ties the GoTrue auth adapter, the secure
/// token store, the remote-profile gateway, and the push/pull engine into the
/// actions the "Account & sync" UI drives (R-SYNC-001, R-SYNC-005).
///
/// It is constructed at the composition root ONLY when a backend is configured
/// (two dart-defines present). It exposes a [ValueListenable] of [SyncStatus]
/// the UI observes, plus [signInWithPassword], [signOut] and [syncNow]. Sync is
/// always additive — the local-first store works unchanged whether or not this
/// service exists.
library;

import 'dart:async';

// Named constructor parameters bind to private fields; the initializing-formal
// form would leak underscored parameter names into the public API.
// ignore_for_file: prefer_initializing_formals

import 'package:flutter/foundation.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/result.dart' as auth_core;
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/domain/auth/auth_status.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';

/// Orchestrates sign-in, sign-out, and manual sync for one linked profile.
///
/// Implements the application-layer [AccountSyncFacade] so the "Account & sync"
/// presentation depends only inward on the application contract, never on this
/// Supabase infrastructure adapter (design.md §4/§17).
final class SupabaseSyncService implements AccountSyncFacade {
  SupabaseSyncService({
    required GoTrueAuthClient auth,
    required SupabaseAuthStateMachine authStateMachine,
    required OAuthAuthorizationLauncher authorizationLauncher,
    required OAuthCallbackSource callbackSource,
    required SecureTokenStore tokenStore,
    required MutableSupabaseSyncSession session,
    required SupabaseRemoteProfileGateway profileGateway,
    required SupabaseSyncEngine engine,
    required Clock clock,
    required String backendId,
    required RemoteProfileId remoteProfileId,
  }) : _auth = auth,
       _authStateMachine = authStateMachine,
       _authorizationLauncher = authorizationLauncher,
       _callbackSource = callbackSource,
       _tokenStore = tokenStore,
       _session = session,
       _profileGateway = profileGateway,
       _engine = engine,
       _clock = clock,
       _backendId = backendId,
       _remoteProfileId = remoteProfileId;

  final GoTrueAuthClient _auth;
  final SupabaseAuthStateMachine _authStateMachine;
  final OAuthAuthorizationLauncher _authorizationLauncher;
  final OAuthCallbackSource _callbackSource;
  final SecureTokenStore _tokenStore;
  final MutableSupabaseSyncSession _session;
  final SupabaseRemoteProfileGateway _profileGateway;
  final SupabaseSyncEngine _engine;
  final Clock _clock;
  final String _backendId;

  /// The remote profile this device links to. For a first device this adopts
  /// the local profile id (R-SYNC-001); the account still owns it server-side
  /// via auth.uid(). Fixed for the life of the service so the engine's identity
  /// translation is stable.
  final RemoteProfileId _remoteProfileId;

  final ValueNotifier<SyncStatus> _status = ValueNotifier<SyncStatus>(
    SyncStatus.signedOut(),
  );
  StreamSubscription<Uri>? _callbackSubscription;
  bool _callbackInProgress = false;

  /// The observable sync status the UI renders (R-SYNC-005).
  @override
  ValueListenable<SyncStatus> get status => _status;

  /// The configured backend id (shown in the trust disclosure / diagnostics).
  @override
  String get backendId => _backendId;

  /// The runtime link path adopts/links directly, so no staged preview is
  /// surfaced here; the presentation renders counts only when a preview is
  /// pending (`UXR-SCR-008`).
  @override
  SyncLinkPreview? get linkPreview => null;

  /// Resolves a pending link preview by reusing the existing link path
  /// (`UXR-SCR-008`, R-SYNC-001). Creating/merging activates the already-linked
  /// remote profile — whose ID is the fixed [_remoteProfileId], so local IDs
  /// are never rekeyed — while Cancel signs out and retains all local data.
  @override
  Future<Result<void>> resolveLinkPreview(SyncLinkChoice choice) async {
    switch (choice) {
      case SyncLinkChoice.cancel:
        await signOut();
        return const Success<void>(null);
      case SyncLinkChoice.createRemote:
      case SyncLinkChoice.merge:
        if (_status.value.linkState == SyncLinkState.linked) {
          return const Success<void>(null);
        }
        try {
          await _activateStoredSession(provisionProfile: true);
          return const Success<void>(null);
        } on Object catch (error) {
          return _fail(SyncErrorKind.unexpected, error.runtimeType.toString());
        }
    }
  }

  /// Restores and, when necessary, refreshes the secure session before
  /// accepting cold- or warm-start OAuth callbacks.
  Future<void> restore() async {
    if (_callbackSubscription == null) {
      // Stored on the service and cancelled by dispose().
      // ignore: cancel_subscriptions
      final StreamSubscription<Uri> subscription = _callbackSource.callbacks
          .listen(
            (Uri uri) => unawaited(_completeGoogleSignIn(uri)),
            onError: (Object _) {
              _status.value = _status.value.copyWith(
                error: SyncErrorKind.unexpected,
                currentErrorCode: 'sync.auth.callback_stream',
              );
            },
          );
      _callbackSubscription = subscription;
    }

    AuthStatus restored = await _authStateMachine.restore();
    if (restored.phase == AuthPhase.expired) {
      final auth_core.Result<AuthStatus> refreshed = await _authStateMachine
          .refreshSession();
      restored = refreshed.valueOrNull ?? _authStateMachine.status;
    }
    if (restored.phase == AuthPhase.authenticated) {
      await _activateStoredSession(provisionProfile: false);
    } else if (restored.phase == AuthPhase.expired) {
      _status.value = _status.value.copyWith(
        linkState: SyncLinkState.expired,
        error: SyncErrorKind.authentication,
        currentErrorCode: 'sync.auth.refresh_required',
      );
    } else {
      _status.value = SyncStatus.signedOut();
    }

    try {
      final Uri? initial = await _callbackSource.initialCallback();
      if (initial != null) {
        await _completeGoogleSignIn(initial);
      }
    } on Object {
      // Missing/unavailable deep-link capability must not block local startup.
      _status.value = _status.value.copyWith(
        error: SyncErrorKind.unexpected,
        currentErrorCode: 'sync.auth.callback_unavailable',
      );
    }
  }

  @override
  Future<Result<void>> signInWithGoogle() async {
    _status.value = _status.value.copyWith(
      linkState: SyncLinkState.authenticating,
      error: SyncErrorKind.none,
      currentErrorCode: null,
    );
    try {
      final auth_core.Result<AuthorizationRequest> started =
          await _authStateMachine.beginAuthorization();
      final AuthorizationRequest? request = started.valueOrNull;
      if (request == null) {
        return _fail(
          SyncErrorKind.authentication,
          started.failureOrNull?.code ?? 'sync.auth.start_failed',
        );
      }
      final bool launched = await _authorizationLauncher.launchGoogle(request);
      if (!launched) {
        await _authStateMachine.cancelAuthorization();
        return _fail(
          SyncErrorKind.authentication,
          'sync.auth.browser_launch_failed',
        );
      }
      return const Success<void>(null);
    } on Object catch (error) {
      await _authStateMachine.cancelAuthorization();
      return _fail(SyncErrorKind.unexpected, error.runtimeType.toString());
    }
  }

  /// Signs in with email + password, persists the session behind the secure
  /// token store, provisions the account's remote profile, and links the
  /// device. On success the status becomes `linked`.
  @override
  Future<Result<void>> signInWithPassword({
    required String email,
    required String password,
  }) async {
    _status.value = _status.value.copyWith(
      linkState: SyncLinkState.authenticating,
      error: SyncErrorKind.none,
      currentErrorCode: null,
    );
    try {
      final GoTrueSession gotrue = await _auth.signInWithPassword(
        email: email,
        password: password,
      );
      await _adoptSession(gotrue);
      return const Success<void>(null);
    } on OAuthGatewayException catch (error) {
      return _fail(SyncErrorKind.authentication, _authErrorCode(error));
    } on SupabaseSyncTransportException catch (error) {
      return _fail(_errorKindFor(error), 'sync.transport.${error.kind.name}');
    } on Object catch (error) {
      return _fail(SyncErrorKind.unexpected, error.runtimeType.toString());
    }
  }

  /// Signs up a new account with email + password (used where sign-up is
  /// allowed), then adopts the session exactly like sign-in.
  @override
  Future<Result<void>> signUpWithPassword({
    required String email,
    required String password,
  }) async {
    _status.value = _status.value.copyWith(
      linkState: SyncLinkState.authenticating,
    );
    try {
      final GoTrueSession gotrue = await _auth.signUpWithPassword(
        email: email,
        password: password,
      );
      await _adoptSession(gotrue);
      return const Success<void>(null);
    } on OAuthGatewayException catch (error) {
      return _fail(SyncErrorKind.authentication, _authErrorCode(error));
    } on Object catch (error) {
      return _fail(SyncErrorKind.unexpected, error.runtimeType.toString());
    }
  }

  /// Builds a diagnosable auth error code. The stable `sync.auth.<kind>` prefix
  /// is preserved; when the gateway captured a redaction-safe cause (e.g.
  /// `SocketException`, `HandshakeException`, `TimeoutException`) it is appended
  /// so a bare "network" failure is actionable instead of opaque.
  String _authErrorCode(OAuthGatewayException error) {
    final String base = 'sync.auth.${error.kind.name}';
    final String? cause = error.cause;
    return cause == null || cause.isEmpty ? base : '$base: $cause';
  }

  Future<void> _adoptSession(GoTrueSession gotrue) async {
    final auth_core.Result<AuthStatus> adopted = await _authStateMachine
        .adoptSession(gotrue.toOAuthTokenResponse());
    final AuthStatus? authStatus = adopted.valueOrNull;
    if (authStatus == null) {
      throw StateError(
        adopted.failureOrNull?.code ?? 'sync.auth.session_store_failed',
      );
    }
    if (authStatus.phase == AuthPhase.accountChanged) {
      throw const OAuthGatewayException(
        OAuthGatewayErrorKind.invalidRequest,
        cause: 'account_changed',
      );
    }
    await _activateStoredSession(provisionProfile: true);
  }

  Future<void> _activateStoredSession({required bool provisionProfile}) async {
    final AuthTokens? tokens = await _tokenStore.readTokens();
    if (tokens == null) {
      throw StateError('Authenticated session is missing.');
    }
    _session.accessToken = tokens.accessToken.reveal();
    _session.remoteProfileId = _remoteProfileId;
    if (provisionProfile) {
      await _profileGateway.ensureRemoteProfile(_remoteProfileId);
    }
    _authStateMachine.bindLinked(true);
    _status.value = _status.value.copyWith(
      linkState: SyncLinkState.linked,
      error: SyncErrorKind.none,
      currentErrorCode: null,
    );
  }

  Future<void> _completeGoogleSignIn(Uri callback) async {
    if (_callbackInProgress) {
      return;
    }
    _callbackInProgress = true;
    try {
      final auth_core.Result<AuthStatus> completed = await _authStateMachine
          .handleCallback(callback.toString());
      final AuthStatus? authStatus = completed.valueOrNull;
      if (authStatus?.phase == AuthPhase.authenticated) {
        await _activateStoredSession(provisionProfile: true);
        return;
      }
      if (authStatus?.phase == AuthPhase.accountChanged) {
        _status.value = _status.value.copyWith(
          linkState: SyncLinkState.accountChanged,
          error: SyncErrorKind.authentication,
          currentErrorCode: 'sync.auth.account_changed',
        );
        return;
      }
      final String code =
          completed.failureOrNull?.code ?? 'sync.auth.callback_failed';
      // A platform can report its cold-start URI on both APIs. Once linked,
      // that duplicate is harmless and must not replace the successful state.
      if (_status.value.linkState == SyncLinkState.linked &&
          (code == 'sync.auth.noPendingAuthorization' ||
              code == 'sync.auth.callbackReplayed')) {
        return;
      }
      _fail(SyncErrorKind.authentication, code);
    } on OAuthGatewayException catch (error) {
      _fail(SyncErrorKind.authentication, _authErrorCode(error));
    } on SupabaseSyncTransportException catch (error) {
      _fail(_errorKindFor(error), 'sync.transport.${error.kind.name}');
    } on Object catch (error) {
      _fail(SyncErrorKind.unexpected, error.runtimeType.toString());
    } finally {
      _callbackInProgress = false;
    }
  }

  /// Runs a manual push+pull cycle (R-SYNC-005 "Sync now"). The concrete return
  /// carries the [SyncRunReport]; the [AccountSyncFacade.syncNow] contract only
  /// exposes success/failure, which the UI branches on.
  @override
  Future<Result<SyncRunReport>> syncNow() async {
    if (!_status.value.linkState.canExchange) {
      return _failTyped<SyncRunReport>(
        SyncErrorKind.authentication,
        'sync.not_linked',
      );
    }
    try {
      final SyncRunReport report = await _engine.syncNow();
      _status.value = _status.value.copyWith(
        error: report.needsBootstrap
            ? SyncErrorKind.retentionOrEpochReset
            : SyncErrorKind.none,
        currentErrorCode: null,
        lastSuccessAtUtcMicros: _clock.utcNow().microsecondsSinceEpoch,
        pendingOperationCount: 0,
      );
      return Success<SyncRunReport>(report);
    } on SupabaseSyncTransportException catch (error) {
      return _failTyped<SyncRunReport>(
        _errorKindFor(error),
        'sync.transport.${error.kind.name}',
      );
    } on Object catch (error) {
      return _failTyped<SyncRunReport>(
        SyncErrorKind.unexpected,
        error.runtimeType.toString(),
      );
    }
  }

  /// Signs out: best-effort server revocation, clears the durable tokens, and
  /// returns to the signed-out state. Local data is never deleted.
  @override
  Future<void> signOut() async {
    final String? accessToken = _session.accessToken;
    if (accessToken != null) {
      try {
        await _auth.signOut(accessToken);
      } on Object {
        // Revocation is best-effort; local tokens are cleared regardless.
      }
    }
    await _authStateMachine.signOut(retainLocalData: true);
    _authStateMachine.bindLinked(false);
    _session.accessToken = null;
    _session.remoteProfileId = null;
    _status.value = SyncStatus.signedOut();
  }

  void dispose() {
    final StreamSubscription<Uri>? subscription = _callbackSubscription;
    if (subscription != null) {
      unawaited(subscription.cancel());
    }
    _status.dispose();
  }

  SyncErrorKind _errorKindFor(
    SupabaseSyncTransportException error,
  ) => switch (error.kind) {
    SyncTransportErrorKind.authentication => SyncErrorKind.authentication,
    SyncTransportErrorKind.network => SyncErrorKind.network,
    SyncTransportErrorKind.server => SyncErrorKind.server,
    SyncTransportErrorKind.protocol => SyncErrorKind.unexpected,
    // Not `unexpected`: nothing about it is unexpected once the backend has
    // not been set up. It is a configuration state with a known fix, and the
    // surface renders it with instructions rather than as a fault.
    SyncTransportErrorKind.backendNotProvisioned => SyncErrorKind.configuration,
  };

  Result<void> _fail(SyncErrorKind kind, String code) {
    _status.value = _status.value.copyWith(
      linkState: kind == SyncErrorKind.authentication
          ? SyncLinkState.signedOut
          : _status.value.linkState,
      error: kind,
      currentErrorCode: code,
    );
    return Failure<void>(code);
  }

  Result<T> _failTyped<T>(SyncErrorKind kind, String code) {
    _status.value = _status.value.copyWith(error: kind, currentErrorCode: code);
    return Failure<T>(code);
  }
}
