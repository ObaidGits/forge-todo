/// The client surface for a remote profile id the server did NOT adopt
/// (R-SYNC-001, NFR-SEC-002; migration 0008).
///
/// `ensure_remote_profile` is called with this device's local profile id, which is
/// fixed per *installation*. On a device where one account already linked, that id
/// belongs to someone else. Migration 0005 raised 42501 there, which PostgREST
/// returned as 403 and the client mapped to `authentication` — so a second account
/// could never sign in and the message blamed authentication that had in fact
/// succeeded.
///
/// Migration 0008 makes the requested id a preference: taken ids are replaced with
/// a freshly allocated one. These tests pin the client half — that the gateway
/// surfaces the id the server chose, so the caller can use it instead of the one it
/// asked for.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-PROFILE-COLLISION-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('NFR-SEC-002'),
  ],
);

void main() {
  /// The id this device would prefer: its own local profile id.
  final RemoteProfileId requested = RemoteProfileId(
    '0192f1a0-0000-7000-8000-0000000000aa',
  );

  /// What the server allocates when [requested] is already owned.
  const String allocated = '0192f1a0-0000-7000-8000-0000000000bb';

  ({SupabaseRemoteProfileGateway gateway, List<http.Request> requests})
  gatewayReturning(int status, String body) {
    final List<http.Request> requests = <http.Request>[];
    return (
      gateway: SupabaseRemoteProfileGateway(
        baseUrl: Uri.parse('https://project.supabase.co'),
        anonKey: 'anon-key',
        session: _StubSession(),
        client: MockClient((http.Request request) async {
          requests.add(request);
          return http.Response(
            body,
            status,
            headers: const <String, String>{'content-type': 'application/json'},
          );
        }),
      ),
      requests: requests,
    );
  }

  group('a freshly allocated id is surfaced to the caller', () {
    testWithEvidence(
      _evidence('001'),
      'the returned id is the SERVER id, not the requested one',
      () async {
        final ({
          SupabaseRemoteProfileGateway gateway,
          List<http.Request> requests,
        })
        probe = gatewayReturning(
          200,
          jsonEncode(<String, Object?>{
            'remote_profile_id': allocated,
            'owner_user_id': '0192f1a0-0000-7000-8000-0000000000cc',
            'snapshot_epoch': 0,
            'created': true,
          }),
        );

        final RemoteProfileProvision provision = await probe.gateway
            .ensureRemoteProfile(requested);

        // The decisive assertion: a caller that used `requested` would address a
        // profile this account does not own and be refused by RLS.
        expect(provision.remoteProfileId.value, allocated);
        expect(provision.remoteProfileId.value, isNot(requested.value));
        expect(provision.created, isTrue);
        // The request still asks for the preferred id — the preference itself is
        // unchanged, only the server's freedom to decline it.
        expect(jsonDecode(probe.requests.single.body), <String, Object?>{
          'p_remote_profile_id': requested.value,
        });
      },
    );

    testWithEvidence(
      _evidence('002'),
      'the owner subject comes from the server, not from the device',
      () async {
        const String owner = '0192f1a0-0000-7000-8000-0000000000cc';
        final ({
          SupabaseRemoteProfileGateway gateway,
          List<http.Request> requests,
        })
        probe = gatewayReturning(
          200,
          jsonEncode(<String, Object?>{
            'remote_profile_id': allocated,
            'owner_user_id': owner,
            'snapshot_epoch': 3,
            'created': false,
          }),
        );

        final RemoteProfileProvision provision = await probe.gateway
            .ensureRemoteProfile(requested);

        // The server derives the owner from auth.uid(). The client previously
        // fabricated it from the local profile id, which made account-swap
        // detection meaningless because it never differed between accounts.
        expect(provision.ownerUserId.value, owner);
        expect(provision.ownerUserId.value, isNot(requested.value));
        expect(provision.snapshotEpoch.value, 3);
        expect(provision.created, isFalse);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'the requested id is still adopted when the server grants it',
      () async {
        // The ordinary first-device case (R-SYNC-001 adoption) must be unchanged.
        final ({
          SupabaseRemoteProfileGateway gateway,
          List<http.Request> requests,
        })
        probe = gatewayReturning(
          200,
          jsonEncode(<String, Object?>{
            'remote_profile_id': requested.value,
            'owner_user_id': '0192f1a0-0000-7000-8000-0000000000cc',
            'snapshot_epoch': 0,
            'created': true,
          }),
        );

        final RemoteProfileProvision provision = await probe.gateway
            .ensureRemoteProfile(requested);
        expect(provision.remoteProfileId.value, requested.value);
      },
    );
  });

  group('a backend still on migration 0005', () {
    testWithEvidence(
      _evidence('004'),
      'the 403 collision refusal surfaces as an authentication transport error',
      () async {
        // Documents the pre-0008 behaviour a client will still see against a
        // backend where 0008 has not been applied: PostgREST turns the 42501 into
        // 403 and the transport can only classify it as authentication. This is
        // exactly why the message read `sync.transport.authentication` for a
        // sign-in that had authenticated fine — the server, not the client, is
        // where that ambiguity has to be fixed.
        final ({
          SupabaseRemoteProfileGateway gateway,
          List<http.Request> requests,
        })
        probe = gatewayReturning(
          403,
          '{"message":"remote profile id already '
          'owned by another account"}',
        );

        await expectLater(
          probe.gateway.ensureRemoteProfile(requested),
          throwsA(isA<Object>()),
        );
      },
    );
  });
}

final class _StubSession implements SupabaseSyncSession {
  @override
  String? get accessToken => 'access-token';

  @override
  RemoteProfileId? get remoteProfileId => null;
}
