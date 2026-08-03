import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Backend-provisioning diagnosis for the remote-profile gateway (R-SYNC-001).
///
/// A fresh Supabase project has no `forge` schema until the migrations under
/// `supabase/migrations/` are applied and the schema is added to the project's
/// exposed-schemas list. PostgREST reports that as `406 PGRST106`, not `404`,
/// so a status-code-only check classified it as a generic protocol fault. The
/// sign-in surface then showed `sync.transport.protocol` — an opaque code for
/// what was really a one-time server setup step, and it hid the fact that Google
/// sign-in itself had already succeeded.
///
/// These tests pin the distinction in both directions, because the value of the
/// new error kind is entirely in it *not* firing for ordinary protocol faults.
void main() {
  final RemoteProfileId profileId = RemoteProfileId(
    '0192f1a0-0000-7000-8000-000000000001',
  );

  SupabaseRemoteProfileGateway gatewayReturning(int status, String body) =>
      SupabaseRemoteProfileGateway(
        baseUrl: Uri.parse('https://project.supabase.co'),
        anonKey: 'anon-key',
        session: _StubSession(),
        client: MockClient(
          (http.Request _) async => http.Response(
            body,
            status,
            headers: const <String, String>{'content-type': 'application/json'},
          ),
        ),
      );

  Future<SupabaseSyncTransportException> captureFailure(
    SupabaseRemoteProfileGateway gateway,
  ) async {
    try {
      await gateway.ensureRemoteProfile(profileId);
    } on SupabaseSyncTransportException catch (error) {
      return error;
    }
    fail('expected the gateway to throw');
  }

  group('an unprovisioned backend is diagnosed, not reported as a fault', () {
    test('PGRST106 (schema not exposed) maps to backendNotProvisioned', () async {
      // The exact body a fresh project returns, captured from a real Supabase
      // project with no migrations applied.
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(
          406,
          jsonEncode(<String, Object?>{
            'code': 'PGRST106',
            'details': null,
            'hint':
                'Only the following schemas are exposed: public, graphql_public',
            'message': 'Invalid schema: forge',
          }),
        ),
      );

      expect(error.kind, SyncTransportErrorKind.backendNotProvisioned);
      expect(error.statusCode, 406);
    });

    test('PGRST202 (function absent) maps to backendNotProvisioned', () async {
      // The schema is exposed but the RPC migration has not run.
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(
          404,
          jsonEncode(<String, Object?>{
            'code': 'PGRST202',
            'message':
                'Could not find the function forge.ensure_remote_profile',
          }),
        ),
      );

      expect(error.kind, SyncTransportErrorKind.backendNotProvisioned);
    });

    test('it is not retryable — retrying cannot install a schema', () async {
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(
          406,
          jsonEncode(<String, Object?>{'code': 'PGRST106'}),
        ),
      );

      expect(error.retryable, isFalse);
    });
  });

  group('ordinary failures keep their existing classification', () {
    test('a 4xx with a different PostgREST code stays protocol', () async {
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(
          400,
          jsonEncode(<String, Object?>{
            'code': 'PGRST100',
            'message': 'unparseable filter',
          }),
        ),
      );

      expect(error.kind, SyncTransportErrorKind.protocol);
    });

    test('a 4xx with an unparseable body stays protocol', () async {
      // Defensive: a body that is not JSON is not a provisioning diagnosis.
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(400, '<html>gateway</html>'),
      );

      expect(error.kind, SyncTransportErrorKind.protocol);
    });

    test('a 4xx with an empty body stays protocol', () async {
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(400, ''),
      );

      expect(error.kind, SyncTransportErrorKind.protocol);
    });

    test('401 stays authentication, ahead of any body inspection', () async {
      // Ordering matters: an expired token on an unprovisioned backend must
      // still read as an auth problem, because that is the one the user can act
      // on first.
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(
          401,
          jsonEncode(<String, Object?>{'code': 'PGRST106'}),
        ),
      );

      expect(error.kind, SyncTransportErrorKind.authentication);
    });

    test('5xx stays server and remains retryable', () async {
      final SupabaseSyncTransportException error = await captureFailure(
        gatewayReturning(503, '{}'),
      );

      expect(error.kind, SyncTransportErrorKind.server);
      expect(error.retryable, isTrue);
    });
  });

  test('a provisioned backend returns the profile unchanged', () async {
    // The success path, so the error plumbing above cannot be satisfied by a
    // gateway that fails everything.
    final SupabaseRemoteProfileGateway gateway = gatewayReturning(
      200,
      jsonEncode(<String, Object?>{
        'remote_profile_id': profileId.value,
        'owner_user_id': 'owner-1',
        'snapshot_epoch': 7,
        'created': true,
      }),
    );

    final RemoteProfileProvision provision = await gateway.ensureRemoteProfile(
      profileId,
    );

    expect(provision.remoteProfileId.value, profileId.value);
    expect(provision.ownerUserId.value, 'owner-1');
    expect(provision.snapshotEpoch.value, 7);
    expect(provision.created, isTrue);
  });
}

/// A session that always presents an access token, so these tests exercise the
/// HTTP status/body classification rather than the missing-token guard.
final class _StubSession implements SupabaseSyncSession {
  @override
  String? get accessToken => 'access-token';

  @override
  RemoteProfileId? get remoteProfileId => null;
}
