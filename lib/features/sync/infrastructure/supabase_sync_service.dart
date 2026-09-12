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
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart' as auth_core;
import 'package:forge/features/sync/application/account_avatar_store.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/application/bootstrap/link_adoption_service.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/application/sync_live_hints.dart';
import 'package:forge/features/sync/application/sync_profile_link_holder.dart';
import 'package:forge/features/sync/application/sync_progress_relay.dart';
import 'package:forge/features/sync/application/sync_runtime_host.dart';
import 'package:forge/features/sync/domain/auth/auth_status.dart';
import 'package:forge/features/sync/domain/auth/auth_tokens.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/bootstrap/bootstrap_phase.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/local_store_error.dart';
import 'package:forge/features/sync/infrastructure/provisioned_bootstrap_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// The durable link guard's answer for an incoming account.
enum _AccountGuard {
  /// No link is recorded, or the durable link is for this same account.
  allowed,

  /// A link is recorded for a different account. Refuse.
  differentAccount,

  /// The guard is absent or could not be read, so identity is unproved. Refuse.
  unreadable,
}

/// A redaction-safe identity-settlement failure.
final class _AccountLinkSettlementException implements Exception {
  const _AccountLinkSettlementException(this.code);

  final String code;

  @override
  String toString() => '_AccountLinkSettlementException: $code';
}

/// The first-device ordered bootstrap pull finished without delivering a
/// complete local generation.
///
/// Typed so [SupabaseSyncService._unexpectedCode] can name it. The counts are
/// carried for the diagnostics code only; they are aggregate numbers and contain
/// no user content.
final class _InitialGenerationIncompleteException implements Exception {
  const _InitialGenerationIncompleteException({
    required this.bootstrapRequired,
    required this.deferredChanges,
  });

  final bool bootstrapRequired;
  final int deferredChanges;

  @override
  String toString() =>
      '_InitialGenerationIncompleteException: '
      'bootstrapRequired=$bootstrapRequired deferred=$deferredChanges';
}

/// The outcome of one owner-derived provisioning attempt: either the mapping, or
/// the classified transport failure that prevented it.
///
/// It exists so the classification the gateway already performed survives the
/// call. A nullable [RemoteProfileProvision] alone cannot distinguish "the
/// backend has no Forge schema" from "the network is down", and reporting the
/// first as the second leaves the user with no fixable next step.
final class _IdentityResolution {
  const _IdentityResolution.resolved(RemoteProfileProvision this.provision)
    : failure = null;

  const _IdentityResolution.failed(SupabaseSyncTransportException this.failure)
    : provision = null;

  final RemoteProfileProvision? provision;
  final SupabaseSyncTransportException? failure;

  /// The failure that explains a null [provision]. Exactly one field is set, so
  /// this is total wherever [provision] is null.
  SupabaseSyncTransportException requireFailure() =>
      failure ??
      const SupabaseSyncTransportException(
        SyncTransportErrorKind.network,
        hint: 'remote profile unresolved',
      );
}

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
    required ProfileId localProfileId,
    LocalRecordCounter? localRecords,
    SyncInventoryReader? inventoryReader,
    SyncProgressRelay? progressRelay,
    AccountAvatarStore? avatarStore,
    Future<String?> Function()? prepareRedirect,
    SyncProfileLinkHolder? linkHolder,
    SyncProfileLinkStore? linkStore,
    LinkAdoptionService? linkAdoption,
    ProvisionedSupabaseBootstrapGateway? bootstrapGateway,
    Future<PullSummary> Function()? bootstrapPull,
    SyncRuntimeHost? runtimeHost,
    SyncLiveHints? liveHints,
    Stream<bool>? liveChannelAvailability,
    Future<SyncRunReport> Function()? scheduledManualSync,
  }) : _scheduledManualSync = scheduledManualSync ?? engine.syncNow,
       _runtimeHost = runtimeHost,
       _liveHints = liveHints,
       _liveChannelAvailability = liveChannelAvailability,
       _linkStore = linkStore,
       _linkAdoption = linkAdoption,
       _bootstrapGateway = bootstrapGateway,
       _bootstrapPull = bootstrapPull ?? engine.pullToHead,
       _localProfileId = localProfileId,
       _localRecords = localRecords,
       _inventoryReader = inventoryReader,
       _avatarStore = avatarStore,
       _prepareRedirect = prepareRedirect,
       _linkHolder = linkHolder,
       _auth = auth,
       _authStateMachine = authStateMachine,
       _authorizationLauncher = authorizationLauncher,
       _callbackSource = callbackSource,
       _tokenStore = tokenStore,
       _session = session,
       _profileGateway = profileGateway,
       _engine = engine,
       _clock = clock,
       _backendId = backendId,
       _remoteProfileId = remoteProfileId {
    // Publish engine progress onto the observable status the UI watches, so a
    // running sync shows the stage it has actually reached instead of a spinner
    // that conveys only "something is happening".
    progressRelay?.attach((SyncActivity activity) {
      _status.value = _status.value.copyWith(activity: activity);
    });
    if (_linkAdoption != null &&
        _bootstrapGateway != null &&
        _linkStore != null) {
      _engine.configureLegacyRecovery(
        loadProof: _loadLegacyRecoveryProof,
        bootstrap: _bootstrapLegacyRecovery,
      );
    }
  }

  final GoTrueAuthClient _auth;
  final SupabaseAuthStateMachine _authStateMachine;
  final OAuthAuthorizationLauncher _authorizationLauncher;
  final OAuthCallbackSource _callbackSource;
  final SecureTokenStore _tokenStore;
  final MutableSupabaseSyncSession _session;
  final SupabaseRemoteProfileGateway _profileGateway;
  final SupabaseSyncEngine _engine;

  /// Production routes manual retry through the lifecycle-owned host. Isolated
  /// service tests retain the direct engine default.
  final Future<SyncRunReport> Function() _scheduledManualSync;

  /// Sole timer/subscription owner driving scheduler policy for this service.
  /// App lifecycle adapters bind through it; presentation never owns a timer.
  final SyncRuntimeHost? _runtimeHost;

  /// Optional live inbound-hint channel. Null keeps the pre-realtime
  /// behaviour exactly: convergence never depended on it.
  final SyncLiveHints? _liveHints;

  /// Availability of the live inbound channel, mirrored onto [SyncStatus] so a
  /// surface can report it. Broadcast, so listening here does not compete with
  /// the runtime host's own subscription.
  final Stream<bool>? _liveChannelAvailability;

  StreamSubscription<bool>? _liveChannelSubscription;

  /// Exposed to app composition for Task 3.5 signal adapters and generation
  /// rebinding. The service remains the sole production owner and disposes it.
  SyncRuntimeHost? get runtimeHost => _runtimeHost;

  final Clock _clock;
  final String _backendId;

  /// The remote profile this device links to. For a first device this adopts
  /// the local profile id (R-SYNC-001); the account still owns it server-side
  /// via auth.uid(). Fixed for the life of the service so the engine's identity
  /// translation is stable.
  final RemoteProfileId _remoteProfileId;

  /// This device's local profile, whose live records the preview counts.
  final ProfileId _localProfileId;

  /// Counts local records for the preview. Null leaves the preview unavailable
  /// and linking behaves exactly as it did before — an unwired counter must not
  /// be able to block sign-in.
  final LocalRecordCounter? _localRecords;

  /// Reads the per-category inventory the status surface shows. Null leaves the
  /// surface reporting the empty inventory, which is honest for a build with no
  /// counter wired and never blocks sync.
  final SyncInventoryReader? _inventoryReader;

  /// Records the account avatar URL on the local profile. Null disables the
  /// behaviour entirely, which is the correct state for a build that does not
  /// show an avatar.
  final AccountAvatarStore? _avatarStore;

  /// The one place the wire boundary reads the active link from.
  ///
  /// Bound once the server has settled the remote profile id and the account
  /// subject, and cleared on sign-out. Null only where no wire boundary is wired
  /// (tests), in which case identity translation is simply never exercised.
  final SyncProfileLinkHolder? _linkHolder;

  /// The DURABLE record of which account this device is linked to.
  ///
  /// [_linkHolder] is in-memory and is rebuilt on every sign-in, so on its own it
  /// cannot tell a returning account from a new one. This survives sign-out and
  /// relaunch, which is what makes an account change detectable at all. It is
  /// optional only for service instances that never activate a session; an
  /// activation without this store fails closed as an unreadable guard.
  final SyncProfileLinkStore? _linkStore;

  /// Existing staged adoption path. Production always wires this with the
  /// transactional generation adapters; null keeps isolated legacy tests
  /// source-compatible.
  final LinkAdoptionService? _linkAdoption;

  /// Owner-bound ordered bootstrap snapshot. It only consumes the exact result
  /// returned by `ensureRemoteProfile`; it never provisions independently.
  final ProvisionedSupabaseBootstrapGateway? _bootstrapGateway;

  /// Existing engine pull path used when this local generation is empty.
  final Future<PullSummary> Function() _bootstrapPull;

  /// One account/device activation at a time. Concurrent restore, callback, and
  /// retry callers share the same future, while a different account waits.
  Future<void>? _activationInFlight;
  String? _activationKey;
  bool _activationComplete = false;

  /// Prepares the transport that will receive the redirect and returns the URI to
  /// send the provider, or null when it could not be prepared.
  ///
  /// On desktop this starts the loopback listener, whose port is only known once
  /// it binds — so the redirect cannot be a compile-time constant there. Null on
  /// mobile, where the custom-scheme redirect is registered with the OS and needs
  /// no preparation.
  final Future<String?> Function()? _prepareRedirect;

  final ValueNotifier<SyncStatus> _status = ValueNotifier<SyncStatus>(
    SyncStatus.signedOut(),
  );
  StreamSubscription<Uri>? _callbackSubscription;
  bool _callbackInProgress = false;

  /// Bounds the wait for an OAuth callback after the browser is launched.
  ///
  /// Without it `authenticating` is terminal-by-omission: if the callback never
  /// arrives, the sign-in surface spins forever with no error and no way back.
  /// That happens for reasons entirely outside the app's control — the user
  /// abandons the browser, the redirect is swallowed by another app, or the OS
  /// freezes/kills Forge while it is backgrounded (aggressive vendor power
  /// managers do exactly this, and this project has already documented one such
  /// device). A timer cannot make any of those succeed; it can make the app stop
  /// lying about being busy and offer the user a retry.
  Timer? _callbackTimeout;
  Future<void>? _closeFuture;

  /// How long to wait for the redirect before reporting the attempt as timed out.
  ///
  /// Generous on purpose: it has to cover choosing an account, a password, and a
  /// 2FA prompt in a browser the user may switch away from. It is a backstop for a
  /// flow that never returned, not a deadline for a slow one.
  static const Duration _callbackWaitBudget = Duration(minutes: 5);

  /// The observable sync status the UI renders (R-SYNC-005).
  @override
  ValueListenable<SyncStatus> get status => _status;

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
                error: SyncErrorKind.authentication,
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

    // The catch covers ONLY the cold-start capability probe. It used to wrap
    // `_completeGoogleSignIn` too, so every way a real callback could fail —
    // including a local-store fault during adoption — was relabelled
    // `callback_unavailable` and rendered as the generic "repairs itself"
    // sentence on top of a status that had just been set to a clean signed-out.
    // `_completeGoogleSignIn` classifies its own failures; let it.
    final Uri? initial;
    try {
      initial = await _callbackSource.initialCallback();
    } on Object {
      // Missing/unavailable deep-link capability must not block local startup.
      // It is an authentication problem, not an internal fault that repairs
      // itself: without a redirect receiver, sign-in cannot ever complete here.
      _status.value = _status.value.copyWith(
        error: SyncErrorKind.authentication,
        currentErrorCode: 'sync.auth.callback_unavailable',
      );
      return;
    }
    if (initial != null) {
      await _completeGoogleSignIn(initial);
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
      // The receiver is prepared BEFORE the browser opens. On desktop that binds
      // the loopback listener, so the redirect cannot land on a closed port; and
      // if no port is available the flow stops here rather than sending the user
      // to Google for a redirect nothing will answer.
      final String? redirectUri = await _prepareRedirect?.call();
      if (_prepareRedirect != null && redirectUri == null) {
        return _fail(
          SyncErrorKind.unexpected,
          'sync.auth.redirect_receiver_unavailable',
        );
      }
      final auth_core.Result<AuthorizationRequest> started =
          await _authStateMachine.beginAuthorization(redirectUri: redirectUri);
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
      // Arm the backstop only once the browser is genuinely open, so a failure to
      // launch is reported by its own code above rather than as a timeout.
      _armCallbackTimeout();
      return const Success<void>(null);
    } on Object catch (error) {
      await _authStateMachine.cancelAuthorization();
      return _fail(SyncErrorKind.unexpected, _unexpectedCode(error));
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
      return _fail(SyncErrorKind.unexpected, _unexpectedCode(error));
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
      return _fail(SyncErrorKind.unexpected, _unexpectedCode(error));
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

  /// Serializes session activation for this account/device.
  ///
  /// Auth callback, restore, and manual retry can arrive together. They share
  /// one activation future so provisioning may be retried idempotently, while
  /// local pull/stage activation runs at most once.
  Future<void> _activateStoredSession({required bool provisionProfile}) async {
    final AuthTokens? tokens = await _tokenStore.readTokens();
    if (tokens == null) {
      throw StateError('Authenticated session is missing.');
    }
    final String key =
        '${_localProfileId.value}:${tokens.accountFingerprint.value}';
    final Future<void>? active = _activationInFlight;
    if (active != null) {
      if (_activationKey == key) {
        await active;
        return;
      }
      try {
        await active;
      } on Object {
        // The original caller receives its failure. This different account
        // still gets a serialized attempt and must pass the account guard.
      }
      return _activateStoredSession(provisionProfile: provisionProfile);
    }

    final Future<void> activation = _activateStoredSessionOnce(
      tokens,
      provisionProfile: provisionProfile,
    );
    _activationInFlight = activation;
    _activationKey = key;
    try {
      await activation;
    } finally {
      if (identical(_activationInFlight, activation)) {
        _activationInFlight = null;
        _activationKey = null;
      }
    }
  }

  Future<void> _activateStoredSessionOnce(
    AuthTokens tokens, {
    required bool provisionProfile,
  }) async {
    // Account-change gate, before any identity is bound or placed on the wire.
    final _AccountGuard guard = await _accountGuard(
      tokens.accountFingerprint.value,
    );
    if (guard != _AccountGuard.allowed) {
      await _enterIdentityRecovery(
        guard == _AccountGuard.differentAccount
            ? 'sync.auth.account_changed'
            : 'sync.auth.account_guard_unreadable',
      );
      return;
    }

    _session.accessToken = tokens.accessToken.reveal();
    final _IdentityResolution resolution = await _resolveIdentity();
    final RemoteProfileProvision? provision = resolution.provision;
    if (provision == null) {
      _clearInMemoryIdentityBinding();
      final SupabaseSyncTransportException cause = resolution.requireFailure();
      if (provisionProfile) {
        // Rethrow the CLASSIFIED cause. `_completeGoogleSignIn` maps it through
        // `_errorKindFor`, so a backend with no Forge schema now reaches the
        // surface as `configuration` with its "apply the migrations" next step
        // instead of a flat "could not reach the sync service".
        throw cause;
      }
      _status.value = _status.value.copyWith(
        linkState: SyncLinkState.linked,
        error: _errorKindFor(cause),
        currentErrorCode: 'sync.profile.unresolved: ${cause.kind.name}',
      );
      return;
    }

    // The owner in the provisioning response must equal the subject proven by
    // the authenticated token. Trusting a forged or stale response here would
    // persist and bind another account's wire identity.
    if (provision.ownerUserId.value != tokens.accountFingerprint.value) {
      await _enterIdentityRecovery('sync.auth.provision_owner_mismatch');
      return;
    }

    try {
      await _adoptProvisionedProfile(provision);
    } on _AccountLinkSettlementException catch (error) {
      await _enterIdentityRecovery(error.code);
      return;
    } on Object {
      // Any incomplete adoption stays unable to exchange. The durable pending
      // mapping, when one exists, remains for same-account retry after restart.
      _clearInMemoryIdentityBinding();
      rethrow;
    }
    _activationComplete = true;
    _authStateMachine.bindLinked(true);
    _status.value = _status.value.copyWith(
      linkState: SyncLinkState.linked,
      error: SyncErrorKind.none,
      currentErrorCode: null,
    );
    // Identity and generation adoption are now settled. Only now may the
    // lifecycle-owned scheduler host observe signals or arm a wake.
    final SyncRuntimeHost? runtimeHost = _runtimeHost;
    if (runtimeHost != null) {
      await runtimeHost.resume();
    }
    // Open the live inbound channel now that an account and link exist. It is
    // pure acceleration and never throws into this path: without it the device
    // still converges on the periodic/foreground exchange, just later.
    await _liveHints?.start();
    _observeLiveChannel();
    await _recordDisplayIdentity(tokens.accessToken.reveal());
  }

  /// Reads the account's display name and avatar URL and records them locally.
  ///
  /// Every failure is swallowed. The account is linked at this point and sync
  /// works; a missing avatar only means the chrome shows initials, which is the
  /// same thing it shows for an account that has no picture at all.
  ///
  /// The display name matters as much as the avatar: bootstrap seeds the local
  /// profile with the placeholder `'You'`, so without this a signed-in "Zeeshan"
  /// was shown as `Y` — and stayed that way, because nothing else in the app ever
  /// writes `profiles.display_name`.
  Future<void> _recordDisplayIdentity(String accessToken) async {
    final AccountAvatarStore? store = _avatarStore;
    if (store == null) {
      return;
    }
    try {
      final AccountDisplayIdentity identity = await _auth.fetchDisplayIdentity(
        accessToken,
      );
      final String? name = identity.displayName;
      if (name != null) {
        await store.setDisplayName(_localProfileId, name);
      }
      final String? url = identity.avatarUrl;
      if (url != null) {
        await store.setAvatarUrl(_localProfileId, url);
      }
      // A null field leaves the previously recorded value in place rather than
      // clearing it: a transient lookup failure is indistinguishable from "the
      // provider has none", and dropping a working avatar or name on a flaky
      // network would be a visible regression.
    } on Object {
      // Decoration only.
    }
  }

  /// Runs the sole owner-derived provisioning RPC and returns its exact mapping.
  /// Nothing is bound to the wire until that mapping is durably settled.
  ///
  /// The failure is CARRIED, not discarded. [SupabaseRemoteProfileGateway]
  /// already classifies a missing Forge schema as
  /// [SyncTransportErrorKind.backendNotProvisioned] from PostgREST's own
  /// `PGRST106`/`PGRST202` codes, and a rejected token as
  /// [SyncTransportErrorKind.authentication]. Collapsing all of that into a bare
  /// null made [SyncErrorKind.configuration] unreachable on the sign-in path: a
  /// one-time server setup step was reported as "could not reach the sync
  /// service", which is the one sentence that guarantees the user cannot fix it.
  Future<_IdentityResolution> _resolveIdentity() async {
    try {
      return _IdentityResolution.resolved(
        await _profileGateway.ensureRemoteProfile(_remoteProfileId),
      );
    } on SupabaseSyncTransportException catch (error) {
      return _IdentityResolution.failed(error);
    } on Object catch (error) {
      // Anything else genuinely is a transport-shaped unknown. Keep the type
      // name as the hint so the diagnostics code still names it.
      return _IdentityResolution.failed(
        SupabaseSyncTransportException(
          SyncTransportErrorKind.network,
          hint: error.runtimeType.toString(),
        ),
      );
    }
  }

  Future<LegacyRemoteCheckpointProof> _loadLegacyRecoveryProof() async {
    final RemoteProfileProvision provision = await _refreshRecoveryProvision();
    final ProvisionedSupabaseBootstrapGateway? gateway = _bootstrapGateway;
    if (gateway == null) {
      throw const LegacySyncRecoveryException(
        'sync.recovery.proof_gateway_unavailable',
      );
    }
    return gateway.legacyRecoveryProof(provision.ownerUserId);
  }

  Future<void> _bootstrapLegacyRecovery() async {
    await _refreshRecoveryProvision();
    final LinkAdoptionService? adoption = _linkAdoption;
    if (adoption == null) {
      throw const LegacySyncRecoveryException(
        'sync.recovery.bootstrap_unavailable',
      );
    }
    await adoption.bootstrapStaleEpoch(localProfile: _localProfileId);
  }

  /// Refreshes the owner-derived epoch while proving the durable link remains
  /// the same account/profile. A changed mapping fails closed before recovery
  /// can pull, bootstrap, or push.
  Future<RemoteProfileProvision> _refreshRecoveryProvision() async {
    final SyncProfileLinkStore? store = _linkStore;
    final ProvisionedSupabaseBootstrapGateway? gateway = _bootstrapGateway;
    if (store == null || gateway == null) {
      throw const LegacySyncRecoveryException(
        'sync.recovery.identity_unavailable',
      );
    }
    final SyncProfileLink? link;
    try {
      link = await store.read(_localProfileId);
    } on Object {
      throw const LegacySyncRecoveryException(
        'sync.recovery.identity_unreadable',
      );
    }
    if (link == null || !link.state.canExchange) {
      throw const LegacySyncRecoveryException(
        'sync.recovery.identity_unsettled',
      );
    }

    final RemoteProfileProvision provision = await _profileGateway
        .ensureRemoteProfile(_remoteProfileId);
    if (provision.ownerUserId != link.ownerUserId ||
        provision.remoteProfileId != link.remoteProfileId ||
        (link.accountFingerprint != null &&
            link.accountFingerprint != provision.ownerUserId.value)) {
      throw const LegacySyncRecoveryException('sync.recovery.identity_changed');
    }
    gateway.bindProvision(provision);
    return provision;
  }

  /// Adopts one provisioned owner/profile mapping without upload-first sync.
  Future<void> _adoptProvisionedProfile(
    RemoteProfileProvision provision,
  ) async {
    final SyncProfileLink linked = _linkedFrom(provision);
    final SyncProfileLinkStore? store = _linkStore;
    if (store == null) {
      throw const _AccountLinkSettlementException(
        'sync.auth.account_link_store_unavailable',
      );
    }

    // Re-read after provisioning so a concurrently changed or newly unreadable
    // guard cannot be overwritten by an unconditional upsert.
    final SyncProfileLink? prior = await _readLinkForSettlement(store);
    if (prior != null) {
      if (prior.localProfileId != _localProfileId ||
          prior.backend != _backendId ||
          prior.ownerUserId != provision.ownerUserId ||
          prior.remoteProfileId != provision.remoteProfileId ||
          (prior.accountFingerprint != null &&
              prior.accountFingerprint != provision.ownerUserId.value)) {
        throw const _AccountLinkSettlementException(
          'sync.auth.account_link_ambiguous',
        );
      }
      if (prior.state == SyncLinkState.linked) {
        // Restart after completed activation. Provisioning is intentionally
        // repeated, but local pull/stage activation must not run twice.
        _bindProvisionedIdentity(provision);
        return;
      }
    }

    final LinkAdoptionService? adoption = _linkAdoption;
    final ProvisionedSupabaseBootstrapGateway? bootstrapGateway =
        _bootstrapGateway;
    final LocalRecordCounter? counter = _localRecords;

    // Isolated embedders may omit staging adapters, but never the durable link
    // store. The mapping must commit before it becomes a wire binding.
    if (adoption == null || bootstrapGateway == null || counter == null) {
      await _saveLinkRequired(store, linked);
      _bindProvisionedIdentity(provision);
      return;
    }

    // Persist the exact owner/profile mapping before summary reads, ordered
    // pulls, merge staging, or activation. `linkPreview` is deliberately
    // non-exchangeable and survives interruption as a same-account retry fact.
    final SyncProfileLink pending = linked.copyWith(
      state: SyncLinkState.linkPreview,
    );
    await _saveLinkRequired(store, pending);
    // This binds only the dedicated staged-bootstrap adapter. The ordinary wire
    // session and translator remain closed until the branch has durably written
    // its final linked state, except while a verified stage needs provisional
    // translation against the already-durable pending mapping.
    bootstrapGateway.bindProvision(provision);

    final RemoteProfileSummary remote = await _profileGateway
        .remoteProfileSummary();
    if (!remote.exists ||
        remote.snapshotEpoch != provision.snapshotEpoch.value) {
      throw const LinkAdoptionException(
        'Provisioned remote profile changed before local adoption.',
      );
    }
    final int localCount = await counter.countLiveRecords(_localProfileId);

    if (localCount == 0) {
      // Final persistence precedes the ordered pull. A save fault therefore
      // exposes neither an exchangeable in-memory link nor any pull side effect,
      // and there is no fallible link save after the exchange.
      await _saveLinkRequired(store, linked);
      _bindProvisionedIdentity(provision);
      final PullSummary pulled = await _bootstrapPull();
      if (pulled.bootstrapRequired || pulled.deferredChanges > 0) {
        // Typed, not a bare StateError. `_unexpectedCode` can only name a cause
        // it can recognise, and a `StateError` is indistinguishable from any
        // other programming fault — which is how a first-device bootstrap that
        // never completed came to be reported as a fault that repairs itself.
        throw _InitialGenerationIncompleteException(
          bootstrapRequired: pulled.bootstrapRequired,
          deferredChanges: pulled.deferredChanges,
        );
      }
      return;
    }

    if (remote.recordCount == 0) {
      // Existing local state plus an empty newly provisioned remote profile is
      // only bound. Pending outbox intent remains pending for ordinary sync;
      // there is no upload-first bootstrap.
      await _saveLinkRequired(store, linked);
      _bindProvisionedIdentity(provision);
      return;
    }

    // Staging needs identity translation for owner-bound inbound changes. The
    // non-final mapping is already durable, while `_activationComplete` keeps
    // ordinary exchange closed until the stage and final link commit together.
    _bindProvisionedIdentity(provision);
    final StagedMergeHandle handle = await adoption.stageMerge(
      owner: provision.ownerUserId,
      localProfile: _localProfileId,
      backend: _backendId,
    );
    // Rebased collisions are durable conflict artifacts inside the verified
    // stage. The handle commits those effects and final linked state in one
    // shared local transaction; no fallible link save follows activation.
    try {
      await handle.confirm();
    } on SyncProfileLinkSaveException {
      throw const _AccountLinkSettlementException(
        'sync.auth.account_link_save_failed',
      );
    }
  }

  void _bindProvisionedIdentity(RemoteProfileProvision provision) {
    _session.remoteProfileId = provision.remoteProfileId;
    _bootstrapGateway?.bindProvision(provision);
    _linkHolder?.bind(_linkedFrom(provision));
  }

  SyncProfileLink _linkedFrom(RemoteProfileProvision provision) =>
      SyncProfileLink(
        localProfileId: _localProfileId,
        backend: _backendId,
        ownerUserId: provision.ownerUserId,
        remoteProfileId: provision.remoteProfileId,
        state: SyncLinkState.linked,
        accountFingerprint: provision.ownerUserId.value,
      );

  Future<SyncProfileLink?> _readLinkForSettlement(
    SyncProfileLinkStore store,
  ) async {
    try {
      return await store.read(_localProfileId);
    } on Object {
      throw const _AccountLinkSettlementException(
        'sync.auth.account_guard_unreadable',
      );
    }
  }

  Future<void> _saveLinkRequired(
    SyncProfileLinkStore store,
    SyncProfileLink link,
  ) async {
    try {
      await store.save(link);
    } on Object {
      throw const _AccountLinkSettlementException(
        'sync.auth.account_link_save_failed',
      );
    }
  }

  void _clearInMemoryIdentityBinding() {
    _activationComplete = false;
    _linkHolder?.clear();
    _session.accessToken = null;
    _session.remoteProfileId = null;
    _authStateMachine.bindLinked(false);
  }

  Future<void> _enterIdentityRecovery(String code) async {
    _clearInMemoryIdentityBinding();
    try {
      await _authStateMachine.signOut(retainLocalData: true);
    } on Object {
      // In-memory exchange remains disabled even if secure-token cleanup fails.
    }
    _status.value = _status.value.copyWith(
      linkState: SyncLinkState.accountChanged,
      error: SyncErrorKind.authentication,
      currentErrorCode: code,
    );
  }

  /// Mirrors live-channel availability onto the reported status.
  ///
  /// Idempotent: linking twice must not stack subscriptions. The state is only
  /// ever `connected` or `unavailable` here — `unknown` is reserved for "no
  /// attempt has resolved yet", which is what sign-out restores.
  void _observeLiveChannel() {
    final Stream<bool>? availability = _liveChannelAvailability;
    if (availability == null || _liveChannelSubscription != null) {
      return;
    }
    _liveChannelSubscription = availability.listen(
      (bool available) {
        _status.value = _status.value.copyWith(
          liveChannel: available
              ? SyncLiveChannel.connected
              : SyncLiveChannel.unavailable,
        );
      },
      // A dead availability stream must not take sync down with it: the channel
      // is acceleration, so losing the signal degrades the report, not the sync.
      onError: (Object _) {
        _status.value = _status.value.copyWith(
          liveChannel: SyncLiveChannel.unavailable,
        );
      },
      cancelOnError: false,
    );
  }

  /// What the durable link guard says about [fingerprint].
  ///
  /// A read failure or missing store is reported as [_AccountGuard.unreadable]
  /// rather than folded into "allowed".
  Future<_AccountGuard> _accountGuard(String fingerprint) async {
    final SyncProfileLinkStore? store = _linkStore;
    if (store == null) {
      return _AccountGuard.unreadable;
    }
    try {
      final SyncProfileLink? stored = await store.read(_localProfileId);
      if (stored == null) {
        return _AccountGuard.allowed;
      }
      final String? storedFingerprint = stored.accountFingerprint;
      final bool fingerprintMatches =
          storedFingerprint == null || storedFingerprint == fingerprint;
      return stored.ownerUserId.value == fingerprint && fingerprintMatches
          ? _AccountGuard.allowed
          : _AccountGuard.differentAccount;
    } on Object {
      return _AccountGuard.unreadable;
    }
  }

  @override
  Future<LinkedAccount?> linkedAccount() async {
    final SyncProfileLinkStore? store = _linkStore;
    if (store == null) {
      return null;
    }
    try {
      final SyncProfileLink? stored = await store.read(_localProfileId);
      return stored == null
          ? null
          : LinkedAccount(accountFingerprint: stored.ownerUserId.value);
    } on Object {
      return null;
    }
  }

  @override
  Future<Result<void>> unlinkAccount() async {
    try {
      // Sign out first so no session outlives the link it belonged to.
      await signOut();
      // The cursor and the applied-operation markers are per-account in meaning
      // but not in key. Reset both while the durable owner guard still blocks a
      // different account; only release that guard after cleanup commits.
      await _engine.resetAccountBookkeeping();
      await _linkStore?.delete(_localProfileId);
      _status.value = SyncStatus.signedOut();
      return const Success<void>(null);
    } on Object catch (error) {
      return _fail(SyncErrorKind.unexpected, _unexpectedCode(error));
    }
  }

  /// True only after identity binding and local adoption both completed.
  bool get _isActivationReady =>
      _activationComplete && (_linkHolder == null || _linkHolder.link != null);

  /// Starts (or restarts) the callback backstop.
  void _armCallbackTimeout() {
    _callbackTimeout?.cancel();
    _callbackTimeout = Timer(_callbackWaitBudget, () {
      _callbackTimeout = null;
      // Only act if nothing has resolved in the meantime. A completed sign-in, a
      // reported failure, or a callback still being processed all take precedence.
      if (_callbackInProgress ||
          _status.value.linkState != SyncLinkState.authenticating) {
        return;
      }
      // Drop the pending PKCE authorization: it can no longer be completed, and
      // leaving it stored would let a much later stray callback be accepted.
      unawaited(
        _authStateMachine.cancelAuthorization().then<void>(
          (_) {},
          onError: (Object _, StackTrace _) {},
        ),
      );
      _fail(SyncErrorKind.authentication, 'sync.auth.callback_timed_out');
    });
  }

  /// Stops the backstop once a callback is in hand.
  void _disarmCallbackTimeout() {
    _callbackTimeout?.cancel();
    _callbackTimeout = null;
  }

  Future<void> _completeGoogleSignIn(Uri callback) async {
    if (_callbackInProgress) {
      return;
    }
    // The redirect arrived, so the backstop has done its job either way.
    _disarmCallbackTimeout();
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
      final auth_core.Failure? failure = completed.failureOrNull;
      final String baseCode = failure?.code ?? 'sync.auth.callback_failed';
      final String? redactedCause = failure?.redactedCause;
      final String code = redactedCause == null || redactedCause.isEmpty
          ? baseCode
          : '$baseCode: $redactedCause';
      // A platform can report its cold-start URI on both APIs. Once linked,
      // that duplicate is harmless and must not replace the successful state.
      if (_status.value.linkState == SyncLinkState.linked &&
          (baseCode == 'sync.auth.noPendingAuthorization' ||
              baseCode == 'sync.auth.callbackReplayed')) {
        return;
      }
      _fail(SyncErrorKind.authentication, code);
    } on OAuthGatewayException catch (error) {
      _fail(SyncErrorKind.authentication, _authErrorCode(error));
    } on SupabaseSyncTransportException catch (error) {
      _fail(_errorKindFor(error), 'sync.transport.${error.kind.name}');
    } on Object catch (error) {
      _fail(SyncErrorKind.unexpected, _unexpectedCode(error));
    } finally {
      _callbackInProgress = false;
    }
  }

  Future<SyncConvergenceSnapshot?> _readConvergenceSnapshot() async {
    final SyncInventoryReader? reader = _inventoryReader;
    if (reader == null) {
      return null;
    }
    try {
      return await reader.readConvergenceSnapshot(
        _localProfileId,
        backend: _backendId,
      );
    } on Object {
      // An unreadable fact set can never support convergence. Returning null
      // installs the explicit unknown projection rather than guessing from a
      // partial count.
      return null;
    }
  }

  @override
  Future<SyncInventory> readInventory() async {
    final SyncConvergenceSnapshot? snapshot = await _readConvergenceSnapshot();
    if (snapshot == null) {
      return const SyncInventory.empty();
    }
    final SyncDurableConvergenceFacts facts = snapshot.facts;
    final bool ratioInvalid =
        !facts.isFresh ||
        facts.hasFailedAcknowledgement ||
        facts.hasUnappliedInbound ||
        facts.hasRecoveryWork ||
        facts.hasUserResolvableConflict;
    final SyncInboundCompleteness completeness = ratioInvalid
        ? SyncInboundCompleteness.incomplete
        : _status.value.inboundCompleteness;
    return snapshot.inventory.withInboundCompleteness(completeness);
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
    // A restored/offline or interrupted staged adoption retries through the
    // same serialized activation path. It must not bypass provisioning or run
    // a second merge engine before ordinary push+pull starts.
    if (!_isActivationReady) {
      try {
        await _activateStoredSession(provisionProfile: true);
      } on SupabaseSyncTransportException catch (error) {
        return _failTyped<SyncRunReport>(
          _errorKindFor(error),
          'sync.transport.${error.kind.name}',
        );
      } on Object catch (error) {
        return _failTyped<SyncRunReport>(
          SyncErrorKind.unexpected,
          _unexpectedCode(error),
        );
      }
      if (!_isActivationReady) {
        return _failTyped<SyncRunReport>(
          SyncErrorKind.network,
          'sync.profile.unresolved',
        );
      }
    }
    try {
      final SyncRunReport report = await _scheduledManualSync();
      final SyncConvergenceSnapshot? snapshot =
          await _readConvergenceSnapshot();
      SyncDurableConvergenceFacts facts =
          snapshot?.facts ?? const SyncDurableConvergenceFacts.unknown();

      final pullFailure = report.pullFailureEvidence;
      if (pullFailure != null) {
        facts = facts.copyWith(
          firstUnappliedServerSeq: pullFailure.firstFailedServerSequence,
          recoveryState: report.needsBootstrap
              ? SyncRecoveryState.bootstrapRequired
              : SyncRecoveryState.retryableGap,
        );
      } else if (report.needsBootstrap) {
        facts = facts.copyWith(
          recoveryState: SyncRecoveryState.bootstrapRequired,
        );
      } else if (report.hasDeferred) {
        facts = facts.copyWith(recoveryState: SyncRecoveryState.retryableGap);
      }

      final String? undeliverable = report.hasUndeliverable
          ? 'sync.push.undeliverable: '
                '${report.undeliverable.expand((UndeliverableGroup group) => group.entityTypes).toSet().toList()..sort()}'
          : null;
      final String? incomplete =
          undeliverable ??
          (report.hasDeferred
              ? 'sync.pull.deferred: ${report.deferredChanges}'
              : (!report.reachedHead
                    ? 'sync.pull.incomplete'
                    : (facts.hasFailedAcknowledgement
                          ? 'sync.ack.journal_transition'
                          : (facts.hasRecoveryWork
                                ? 'sync.recovery.${facts.recoveryState.name}'
                                : null))));
      final SyncErrorKind projectedError =
          report.needsBootstrap ||
              facts.recoveryState == SyncRecoveryState.bootstrapRequired
          ? SyncErrorKind.retentionOrEpochReset
          : (facts.hasUserResolvableConflict
                ? SyncErrorKind.conflict
                : (incomplete != null
                      ? SyncErrorKind.unexpected
                      : SyncErrorKind.none));
      final String? projectedCode = facts.hasUserResolvableConflict
          ? 'sync.conflict.open'
          : incomplete;
      final SyncInboundCompleteness inboundCompleteness = report.inboundComplete
          ? SyncInboundCompleteness.complete
          : SyncInboundCompleteness.incomplete;
      final int now = _clock.utcNow().microsecondsSinceEpoch;
      _status.value = _status.value.projectConvergence(
        durableFacts: facts,
        inboundCompleteness: inboundCompleteness,
        connectivity: SyncConnectivity.online,
        activity: const SyncActivity.idle(),
        pendingOperationCount:
            snapshot?.inventory.pendingCount ??
            _status.value.pendingOperationCount,
        error: projectedError,
        currentErrorCode: projectedCode,
        successAtUtcMicros: now,
      );
      return Success<SyncRunReport>(report);
    } on SupabaseSyncTransportException catch (error) {
      return _failRun<SyncRunReport>(
        _errorKindFor(error),
        'sync.transport.${error.kind.name}',
      );
    } on Object catch (error) {
      return _failRun<SyncRunReport>(
        SyncErrorKind.unexpected,
        _unexpectedCode(error),
      );
    }
  }

  /// Projects failures from the lifecycle-owned autosync host onto the same
  /// observable status used by manual sync. Autosync calls the engine directly
  /// (so it can stay policy-owned by [SyncRuntimeHost]); without this bridge a
  /// failed background exchange only changed retry timing and the user saw no
  /// error or retry affordance.
  void reportBackgroundFailure(Object error) {
    final SyncErrorKind kind;
    final String code;
    if (error case final SupabaseSyncTransportException transport) {
      kind = _errorKindFor(transport);
      code = 'sync.transport.${transport.kind.name}';
    } else {
      kind = SyncErrorKind.unexpected;
      code = _unexpectedCode(error);
    }
    _status.value = _status.value.copyWith(
      error: kind,
      currentErrorCode: code,
      activity: const SyncActivity.idle(),
      connectivity: kind == SyncErrorKind.network
          ? SyncConnectivity.offline
          : _status.value.connectivity,
    );
  }

  Future<Result<T>> _failRun<T>(SyncErrorKind kind, String code) async {
    final SyncConvergenceSnapshot? snapshot = await _readConvergenceSnapshot();
    final SyncDurableConvergenceFacts facts =
        snapshot?.facts ?? const SyncDurableConvergenceFacts.unknown();
    _status.value = _status.value.projectConvergence(
      durableFacts: facts,
      inboundCompleteness: SyncInboundCompleteness.unknown,
      connectivity: kind == SyncErrorKind.network
          ? SyncConnectivity.offline
          : _status.value.connectivity,
      activity: const SyncActivity.idle(),
      pendingOperationCount:
          snapshot?.inventory.pendingCount ??
          _status.value.pendingOperationCount,
      error: kind,
      currentErrorCode: code,
    );
    return Failure<T>(code);
  }

  /// Signs out: best-effort server revocation, clears the durable tokens, and
  /// returns to the signed-out state. Local data is never deleted.
  @override
  Future<void> signOut() async {
    // Stop new scheduler work and await the current bounded call before token,
    // link, cursor, or generation-scoped resources are cleared. Unlink delegates
    // through this path, so it receives the same settlement guarantee.
    final SyncRuntimeHost? runtimeHost = _runtimeHost;
    if (runtimeHost != null) {
      await runtimeHost.suspendAndSettle();
    }
    // Stop watching before the credential is revoked, so the socket cannot sit
    // authorised against an account that just signed out.
    await _liveHints?.stop();
    await _liveChannelSubscription?.cancel();
    _liveChannelSubscription = null;
    _status.value = _status.value.copyWith(
      liveChannel: SyncLiveChannel.unknown,
    );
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
    _activationComplete = false;
    // Cleared so the wire boundary stops translating identities for an account
    // that is no longer signed in. A stale link would let a later push serialize
    // against the previous account's remote profile.
    _linkHolder?.clear();
    // Sign-out is the only way this device can end up linked to a *different*
    // account, so it is the one place the previous account's pull position has to
    // be dropped. Leaving it would make the next account's earlier records
    // invisible here rather than loudly wrong — see
    // [SupabaseSyncEngine.resetPullCursor].
    try {
      await _engine.resetPullCursor();
    } on Object {
      // Sign-out must complete regardless; the next pull would then start from a
      // stale position, which `syncNow` can still recover from via bootstrap.
    }
    // Clear the account's face along with the session. Local *data* is retained
    // (R-SYNC-001), but the avatar is not the user's data — it is the identity
    // of an account that is no longer signed in, and leaving it on screen would
    // misrepresent the device as still linked.
    try {
      await _avatarStore?.setAvatarUrl(_localProfileId, null);
    } on Object {
      // Sign-out must complete regardless.
    }
    _status.value = SyncStatus.signedOut();
  }

  /// Asynchronously settles every owned runtime resource.
  ///
  /// Tests and generation-switch owners await this method. Flutter's synchronous
  /// State.dispose path calls [dispose], which starts the same idempotent close.
  Future<void> close() {
    final Future<void>? existing = _closeFuture;
    if (existing != null) {
      return existing;
    }
    final Future<void> closing = _close();
    _closeFuture = closing;
    return closing;
  }

  Future<void> _close() async {
    _disarmCallbackTimeout();
    final StreamSubscription<Uri>? subscription = _callbackSubscription;
    _callbackSubscription = null;
    if (subscription != null) {
      await subscription.cancel();
    }
    final SyncRuntimeHost? runtimeHost = _runtimeHost;
    if (runtimeHost != null) {
      await runtimeHost.dispose();
    }
    await _liveChannelSubscription?.cancel();
    _liveChannelSubscription = null;
    await _liveHints?.dispose();
    _status.dispose();
  }

  void dispose() {
    unawaited(close().then<void>((_) {}, onError: (Object _, StackTrace _) {}));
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
    final SyncLinkState currentLinkState = _status.value.linkState;
    final bool finishedAuthentication =
        kind == SyncErrorKind.authentication ||
        currentLinkState == SyncLinkState.authenticating;
    _status.value = _status.value.copyWith(
      // Every interactive sign-in failure is terminal. Token exchange can
      // succeed before remote-profile resolution fails with a network or
      // protocol error; preserving `authenticating` there left the UI spinning
      // forever despite already having an error (R-SYNC-001/005; task 9.9).
      linkState: finishedAuthentication
          ? SyncLinkState.signedOut
          : currentLinkState,
      error: kind,
      currentErrorCode: code,
    );
    return Failure<void>(code);
  }

  /// The code for an otherwise unclassified failure.
  ///
  /// A local-store failure is classified into a specific `sync.local_store.*`
  /// code (ADR-0006) so the surface can name the cause and its fix. Anything
  /// else falls back to the exception's type name, which carries no user
  /// content and stays greppable in a bug report.
  ///
  /// Applied at EVERY `on Object` boundary in this class, not just the manual
  /// run. A SQLite failure raised while completing staged adoption or sign-in
  /// is the same defect as one raised during a push.
  ///
  /// The adoption failures are named too. They used to arrive here as the bare
  /// type names `LinkAdoptionException` and `StateError`, which no label matched,
  /// so both rendered as "sync hit a problem it repairs itself and will try
  /// again" — false in both cases. Neither repairs itself: one means the remote
  /// profile moved under a first-device bootstrap, the other means the initial
  /// ordered pull did not deliver a complete generation. Both recur on every
  /// attempt until something changes, so the surface has to say so.
  String _unexpectedCode(Object error) => switch (error) {
    final sqlite.SqliteException e => classifyLocalStoreError(e),
    LinkAdoptionException() => 'sync.adoption.remote_changed',
    _InitialGenerationIncompleteException() =>
      'sync.adoption.initial_pull_incomplete',
    // A bootstrap failure carries the phase it died in and the cause it wrapped.
    // Reporting it as the bare name `BootstrapException` threw away both, which
    // made the ten-phase first-device bootstrap a single opaque outcome: the one
    // fact that identifies the defect — WHERE it stopped — never left the device.
    final BootstrapException e => 'sync.bootstrap.${_bootstrapDetail(e)}',
    _ => error.runtimeType.toString(),
  };

  /// `<phase>` or `<phase>.<detail>` for a bootstrap failure.
  ///
  /// Prefers [BootstrapException.detail], which the coordinator built to be
  /// content-free on purpose. Pattern-matching [BootstrapException.reason] is the
  /// fallback for a call site that has not supplied one: `reason` is
  /// `error.toString()` and may quote SQL or user strings, so only a leading Dart
  /// exception *type* is accepted from it. Anything else is dropped and the phase
  /// alone is reported.
  static String _bootstrapDetail(BootstrapException error) {
    final String phase = error.phase.name;
    final String? detail = error.detail;
    if (detail != null &&
        RegExp(r'^[A-Za-z_][A-Za-z0-9_.]{0,79}$').hasMatch(detail)) {
      return '$phase.$detail';
    }
    final Match? token = RegExp(
      r'^([A-Za-z_][A-Za-z0-9_]*(?:Exception|Error))\b',
    ).matchAsPrefix(error.reason);
    if (token != null) {
      return '$phase.${token[1]}';
    }
    if (error.phase == BootstrapPhase.verify &&
        RegExp(r'^[a-z][a-z0-9_]{0,39}$').hasMatch(error.reason)) {
      return '$phase.${error.reason}';
    }
    return phase;
  }

  Result<T> _failTyped<T>(SyncErrorKind kind, String code) {
    _status.value = _status.value.copyWith(
      // A failed run is a finished run. Leaving the activity mid-phase would keep
      // the surface animating "Uploading…" underneath an error message.
      activity: const SyncActivity.idle(),
      error: kind,
      currentErrorCode: code,
    );
    return Failure<T>(code);
  }
}
