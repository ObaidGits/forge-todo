/// End-to-end coverage of the sign-in step that settles the wire identity
/// (R-SYNC-001, NFR-SEC-002).
///
/// ## The reported defect
///
/// A second Google account signing in on an already-linked installation failed
/// with `sync.transport.authentication` — an authentication error for a sign-in
/// whose authentication had succeeded. Two causes, both here:
///
///  1. `ensure_remote_profile` is asked to adopt this device's **local** profile
///     id, which is fixed per installation. On a device where another account
///     already linked, that id is taken; migration 0005 raised 42501, PostgREST
///     returned 403, and the client mapped 403 to `authentication`.
///     Migration 0008 makes the server allocate a fresh id instead.
///  2. The client then **discarded** the id the server returned and kept using the
///     one it asked for, so every push would address a profile the account does
///     not own and be refused by RLS.
///
/// These tests drive the real `SupabaseSyncService` against a stubbed backend and
/// assert the identity the client ends up using.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/sync/application/account_avatar_store.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart'
    show Result;
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_profile_link_holder.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_service.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/fake_auth_ports.dart';
import '../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-IDENTITY-RESOLVE-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('NFR-SEC-002'),
  ],
);

/// A transport that records pushes and never returns a page.
final class _InertTransport implements SyncTransport {
  @override
  Future<PushResponse> push(PushBatch batch) async =>
      throw UnimplementedError('push is not exercised here');

  @override
  Future<PullPage> pull(SyncCursor cursor) async =>
      throw UnimplementedError('pull is not exercised here');
}

final class _NoopLauncher implements OAuthAuthorizationLauncher {
  @override
  Future<bool> launchGoogle(AuthorizationRequest request) async => true;
}

final class _NoCallbacks implements OAuthCallbackSource {
  @override
  Future<Uri?> initialCallback() async => null;

  @override
  Stream<Uri> get callbacks => const Stream<Uri>.empty();
}

final class _MemoryLinkStore implements SyncProfileLinkStore {
  final Map<String, SyncProfileLink> _links = <String, SyncProfileLink>{};

  @override
  Future<SyncProfileLink?> read(ProfileId localProfile) async =>
      _links[localProfile.value];

  @override
  Future<void> save(SyncProfileLink link) async {
    _links[link.localProfileId.value] = link;
  }

  @override
  Future<void> delete(ProfileId localProfile) async {
    _links.remove(localProfile.value);
  }
}

/// Records what was written onto the local profile.
final class _RecordingAccountStore implements AccountAvatarStore {
  String? displayName;
  String? avatarUrl;
  int avatarWrites = 0;

  @override
  Future<void> setAvatarUrl(ProfileId profileId, String? url) async {
    avatarUrl = url;
    avatarWrites++;
  }

  @override
  Future<void> setDisplayName(ProfileId profileId, String name) async {
    displayName = name;
  }
}

void main() {
  final ProfileId localProfile = ProfileId(
    '0192f1a0-0000-7000-8000-0000000000aa',
  );

  /// What the server allocates because the requested id is already taken.
  const String allocatedRemote = '0192f1a0-0000-7000-8000-0000000000bb';
  const String ownerSubject = '0192f1a0-0000-7000-8000-0000000000cc';

  /// Builds a service whose backend answers `ensure_remote_profile` with
  /// [remoteId], and whose `/auth/v1/user` reports [providerName]/[providerPicture].
  ({
    SupabaseSyncService service,
    SyncProfileLinkHolder holder,
    MutableSupabaseSyncSession session,
    _RecordingAccountStore store,
  })
  buildService({
    String remoteId = allocatedRemote,
    String? providerName = 'Arman Mallick',
    String? providerPicture = 'https://cdn.example.test/a.png',
    // 500 stands in for an unreachable backend: the device is signed in but the
    // wire identity cannot be settled.
    int provisionStatus = 200,
    Stream<bool>? liveChannelAvailability,
  }) {
    final MockClient client = MockClient((http.Request request) async {
      final String path = request.url.path;
      if (path.endsWith('/rpc/ensure_remote_profile')) {
        if (provisionStatus != 200) {
          return http.Response('{}', provisionStatus);
        }
        return http.Response(
          '{"remote_profile_id":"$remoteId",'
          '"owner_user_id":"$ownerSubject",'
          '"snapshot_epoch":0,"created":true}',
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      }
      if (path.endsWith('/rpc/remote_profile_summary')) {
        // No remote records, so no link preview is raised.
        return http.Response(
          '{"exists":true,"remote_profile_id":"$remoteId",'
          '"snapshot_epoch":0,"record_count":0}',
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      }
      if (path == '/auth/v1/token') {
        // Email+password sign-in reaches the same `_activateStoredSession` path
        // the Google callback does, which is the code under test here.
        return http.Response(
          '{"access_token":"at-1","refresh_token":"rt-1",'
          '"token_type":"bearer","expires_in":3600,'
          '"user":{"id":"$ownerSubject"}}',
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      }
      if (path == '/auth/v1/user') {
        final StringBuffer meta = StringBuffer('{');
        if (providerName != null) {
          meta.write('"name":"$providerName"');
        }
        if (providerPicture != null) {
          if (providerName != null) {
            meta.write(',');
          }
          meta.write('"picture":"$providerPicture"');
        }
        meta.write('}');
        return http.Response(
          '{"id":"$ownerSubject","user_metadata":$meta}',
          200,
          headers: const <String, String>{'content-type': 'application/json'},
        );
      }
      return http.Response('{}', 404);
    });

    final Uri baseUrl = Uri.parse('https://project.supabase.co');
    final GoTrueAuthClient auth = GoTrueAuthClient(
      baseUrl: baseUrl,
      anonKey: 'anon',
      client: client,
    );
    final InMemorySecureTokenStore tokenStore = InMemorySecureTokenStore();
    final SupabaseAuthStateMachine machine = SupabaseAuthStateMachine(
      clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 4)),
      ids: FakeIdGenerator.sequential(),
      pkce: PkceFactory(
        random: FakeSecureRandomSource(),
        hasher: const RealSha256Hasher(),
      ),
      antiForgery: AntiForgeryFactory(FakeSecureRandomSource(seed: 7)),
      gateway: auth,
      store: tokenStore,
      deviceId: DeviceId('device-1'),
      config: AuthFlowConfig(
        redirectUri: 'forge://auth/callback',
        allowlist: RedirectUriAllowlist(const <String>[
          'forge://auth/callback',
        ]),
        callbackProof: OAuthCallbackProof.supabaseHostedPkce,
      ),
    );

    final MutableSupabaseSyncSession session = MutableSupabaseSyncSession();
    final SyncProfileLinkHolder holder = SyncProfileLinkHolder();
    final SyncIdentityTranslator identity = SyncIdentityTranslator.resolving(
      () => holder.link,
    );
    final UnitOfWork unitOfWork = FakeUnitOfWork(
      repositories: const <Type, Object>{},
    );
    final _RecordingAccountStore store = _RecordingAccountStore();

    final SupabaseSyncService service = SupabaseSyncService(
      localProfileId: localProfile,
      linkHolder: holder,
      linkStore: _MemoryLinkStore(),
      avatarStore: store,
      auth: auth,
      authStateMachine: machine,
      authorizationLauncher: _NoopLauncher(),
      callbackSource: _NoCallbacks(),
      tokenStore: tokenStore,
      session: session,
      profileGateway: SupabaseRemoteProfileGateway(
        baseUrl: baseUrl,
        anonKey: 'anon',
        session: session,
        client: client,
      ),
      engine: SupabaseSyncEngine(
        unitOfWork: unitOfWork,
        transport: _InertTransport(),
        pullApply: PullApplyCoordinator(
          unitOfWork: unitOfWork,
          appliers: RemoteApplierRegistry(const <RemoteApplier>[]),
          clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 4)),
        ),
        acknowledgements: SyncAcknowledgementService(
          unitOfWork: unitOfWork,
          clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 4)),
        ),
        envelopeBuilder: PushEnvelopeBuilder(
          translator: identity,
          manifest: buildForgeReplicationManifestV1(),
        ),
        pullTranslator: PullTranslator(identity),
        clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 4)),
        profileId: localProfile,
        deviceId: DeviceId('device-1'),
      ),
      clock: FakeClock(initialUtc: DateTime.utc(2026, 8, 4)),
      backendId: 'forge-hosted-supabase',
      liveChannelAvailability: liveChannelAvailability,
      // The PREFERRED id: this device's local profile id.
      remoteProfileId: RemoteProfileId(localProfile.value),
    );
    return (service: service, holder: holder, session: session, store: store);
  }

  /// Signs in with email+password, which reaches the same
  /// `_activateStoredSession` path the Google callback does.
  Future<void> signIn(SupabaseSyncService service) async {
    await service.signInWithPassword(
      email: 'a@example.test',
      password: 'password-1234',
    );
  }

  group('the wire identity comes from the server', () {
    testWithEvidence(
      _evidence('001'),
      'the session uses the allocated id, not the requested one',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService();

        await signIn(h.service);

        expect(h.service.status.value.linkState, SyncLinkState.linked);
        // The decisive assertion. Before the fix this was the local profile id,
        // so a second account pushed at the first account's remote profile.
        expect(h.session.remoteProfileId?.value, allocatedRemote);
        expect(h.session.remoteProfileId?.value, isNot(localProfile.value));
      },
    );

    testWithEvidence(
      _evidence('002'),
      'the bound link carries the allocated id and the real account subject',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService();

        await signIn(h.service);

        final SyncProfileLink link = h.holder.link!;
        expect(link.remoteProfileId.value, allocatedRemote);
        // Previously fabricated from the local profile id, which made
        // account-swap detection meaningless.
        expect(link.ownerUserId.value, ownerSubject);
        expect(link.localProfileId, localProfile);
        expect(link.state, SyncLinkState.linked);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'push serialization translates to the allocated id',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService();

        await signIn(h.service);

        // The wire boundary reads the link through the resolving translator, so
        // this is what a push would actually address.
        final SyncIdentityTranslator translator =
            SyncIdentityTranslator.resolving(() => h.holder.link);
        expect(translator.localToRemote(localProfile).value, allocatedRemote);
      },
    );

    testWithEvidence(
      _evidence('004'),
      'the requested id is still used when the server grants it',
      () async {
        // First-device adoption (R-SYNC-001) must be unchanged.
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService(remoteId: localProfile.value);

        await signIn(h.service);

        expect(h.session.remoteProfileId?.value, localProfile.value);
        expect(h.holder.link!.remoteProfileId.value, localProfile.value);
      },
    );
  });

  group('the account display identity is recorded', () {
    testWithEvidence(
      _evidence('005'),
      'the provider name replaces the seeded placeholder',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService();

        await signIn(h.service);

        // Without this the chrome rendered `Y` — initials of the seeded 'You' —
        // for every signed-in account, forever.
        expect(h.store.displayName, 'Arman Mallick');
        expect(h.store.avatarUrl, 'https://cdn.example.test/a.png');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'a provider with no picture still records the name',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService(providerPicture: null);

        await signIn(h.service);

        expect(h.store.displayName, 'Arman Mallick');
        // A missing picture must not be written as a clear; the previous value
        // (if any) stays and the chrome falls back to initials.
        expect(h.store.avatarWrites, 0);
      },
    );
  });

  group('an unreachable backend', () {
    testWithEvidence(
      _evidence('009'),
      'interactive sign-in fails when the identity cannot be settled',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService(provisionStatus: 500);

        final Result<void> result = await h.service.signInWithPassword(
          email: 'a@example.test',
          password: 'password-1234',
        );

        // The user is waiting on an answer, so an unsettled identity has to
        // surface as a failure rather than a half-linked state.
        expect(result.isSuccess, isFalse);
        expect(h.holder.link, isNull);
        expect(h.service.status.value.linkState, isNot(SyncLinkState.linked));
      },
    );

    testWithEvidence(
      _evidence('010'),
      'syncNow retries the resolve and reports a network failure until it works',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService(provisionStatus: 500);
        await h.service.signInWithPassword(
          email: 'a@example.test',
          password: 'password-1234',
        );

        // Exchange must not proceed on an unresolved identity: the wire boundary
        // would have nothing to translate against.
        final Result<void> synced = await h.service.syncNow();
        expect(synced.isSuccess, isFalse);
        expect(h.holder.link, isNull);
      },
    );
  });

  group('sign-out', () {
    testWithEvidence(
      _evidence('007'),
      'the link is cleared and the avatar dropped, the name kept',
      () async {
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        h = buildService();
        await signIn(h.service);
        expect(h.holder.link, isNotNull);

        await h.service.signOut();

        // A stale link would let a later push serialize against the account that
        // just signed out.
        expect(h.holder.link, isNull);
        expect(h.session.remoteProfileId, isNull);
        expect(h.store.avatarUrl, isNull);
        expect(h.store.displayName, 'Arman Mallick');
        expect(h.service.status.value.linkState, SyncLinkState.signedOut);
      },
    );

    testWithEvidence(
      _evidence('008'),
      'a second account rebinds the wire identity after sign-out',
      () async {
        const String secondRemote = '0192f1a0-0000-7000-8000-0000000000dd';
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        first = buildService();
        await signIn(first.service);
        expect(first.holder.link!.remoteProfileId.value, allocatedRemote);
        await first.service.signOut();

        // The reported scenario: a different account on the same installation.
        final ({
          SupabaseSyncService service,
          SyncProfileLinkHolder holder,
          MutableSupabaseSyncSession session,
          _RecordingAccountStore store,
        })
        second = buildService(remoteId: secondRemote, providerName: 'Zeeshan');
        await signIn(second.service);

        expect(second.service.status.value.linkState, SyncLinkState.linked);
        expect(second.holder.link!.remoteProfileId.value, secondRemote);
        expect(second.session.remoteProfileId?.value, secondRemote);
        expect(second.store.displayName, 'Zeeshan');
      },
    );
  });

  group('the live inbound channel is reported, not left silent', () {
    testWithEvidence(
      _evidence('LIVE-CHANNEL-MIRRORED'),
      'a connected then lost live channel is reflected on the reported status',
      () async {
        final StreamController<bool> availability =
            StreamController<bool>.broadcast();
        addTearDown(availability.close);
        final h = buildService(liveChannelAvailability: availability.stream);
        addTearDown(h.service.dispose);

        // Before any signal, "unknown" — never reported as a fault.
        expect(h.service.status.value.liveChannel, SyncLiveChannel.unknown);

        await signIn(h.service);

        availability.add(true);
        await pumpEventQueue();
        expect(
          h.service.status.value.liveChannel,
          SyncLiveChannel.connected,
          reason: 'a confirmed subscription must be observable',
        );

        // Losing the channel is the case that used to be invisible: sync still
        // converges on the periodic exchange, so nothing else changes and
        // nothing else would have told anyone.
        availability.add(false);
        await pumpEventQueue();
        expect(h.service.status.value.liveChannel, SyncLiveChannel.unavailable);
      },
    );

    testWithEvidence(
      _evidence('LIVE-CHANNEL-ERROR-IS-NOT-FATAL'),
      'an error on the availability stream degrades the report, not the sync',
      () async {
        final StreamController<bool> availability =
            StreamController<bool>.broadcast();
        addTearDown(availability.close);
        final h = buildService(liveChannelAvailability: availability.stream);
        addTearDown(h.service.dispose);
        await signIn(h.service);
        availability.add(true);
        await pumpEventQueue();

        availability.addError(StateError('socket died'));
        await pumpEventQueue();

        // Reported unavailable, and the link itself is untouched: the channel is
        // acceleration, so losing it must not look like a sync failure.
        expect(h.service.status.value.liveChannel, SyncLiveChannel.unavailable);
        expect(h.service.status.value.error, SyncErrorKind.none);
      },
    );

    testWithEvidence(
      _evidence('LIVE-CHANNEL-NOT-MIRRORED-WITHOUT-A-SOURCE'),
      'with no availability source the state stays unknown, never a false claim',
      () async {
        // The discriminator: if the service invented a value the assertions above
        // would pass even with the subscription removed.
        final h = buildService();
        addTearDown(h.service.dispose);
        await signIn(h.service);
        await pumpEventQueue();

        expect(h.service.status.value.liveChannel, SyncLiveChannel.unknown);
      },
    );
  });
}
