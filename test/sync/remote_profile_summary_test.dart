import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Client coverage for the `forge.remote_profile_summary` RPC added by migration
/// 0007 (R-SYNC-001, `UXR-SCR-008`).
///
/// The summary is what makes the pre-merge link preview possible without pulling
/// the account's data first — which would be the exact transfer the preview exists
/// to let a user decline. Two properties are asserted:
///
///  * it is called with **no arguments**, because the server keys the lookup by
///    `auth.uid()`. A parameter would be a way to name another account's profile;
///  * an account with no remote profile is a normal answer (`exists: false`), not
///    an error, since that is the state of every first device.
void main() {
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

  String summaryBody({
    required bool exists,
    int records = 0,
    int epoch = 0,
    String? profileId,
  }) => jsonEncode(<String, Object?>{
    'exists': exists,
    'remote_profile_id': profileId,
    'snapshot_epoch': epoch,
    'record_count': records,
  });

  group('the call carries no account-selecting parameter', () {
    test('it posts an empty body to the summary RPC', () async {
      final ({
        SupabaseRemoteProfileGateway gateway,
        List<http.Request> requests,
      })
      probe = gatewayReturning(200, summaryBody(exists: false));

      await probe.gateway.remoteProfileSummary();

      final http.Request request = probe.requests.single;
      expect(request.url.path, '/rest/v1/rpc/remote_profile_summary');
      // No arguments at all: the server derives the owner from auth.uid(), so
      // there is nothing here through which another account could be named.
      expect(jsonDecode(request.body), <String, Object?>{});
      expect(request.headers['Content-Profile'], 'forge');
    });
  });

  group('a populated remote profile', () {
    test('reports the live record count and epoch', () async {
      final ({
        SupabaseRemoteProfileGateway gateway,
        List<http.Request> requests,
      })
      probe = gatewayReturning(
        200,
        summaryBody(
          exists: true,
          records: 50,
          epoch: 3,
          profileId: '0192f1a0-0000-7000-8000-000000000001',
        ),
      );

      final RemoteProfileSummary summary = await probe.gateway
          .remoteProfileSummary();

      expect(summary.exists, isTrue);
      expect(summary.recordCount, 50);
      expect(summary.snapshotEpoch, 3);
    });
  });

  group('no remote profile is a normal answer', () {
    test('exists false with zeros, not an error', () async {
      // Every first device is in this state. Treating it as a failure would make
      // a normal sign-in look broken.
      final ({
        SupabaseRemoteProfileGateway gateway,
        List<http.Request> requests,
      })
      probe = gatewayReturning(200, summaryBody(exists: false));

      final RemoteProfileSummary summary = await probe.gateway
          .remoteProfileSummary();

      expect(summary.exists, isFalse);
      expect(summary.recordCount, 0);
      expect(summary.snapshotEpoch, 0);
    });

    test('an empty account reports exists true with zero records', () async {
      final ({
        SupabaseRemoteProfileGateway gateway,
        List<http.Request> requests,
      })
      probe = gatewayReturning(
        200,
        summaryBody(
          exists: true,
          profileId: '0192f1a0-0000-7000-8000-000000000001',
        ),
      );

      final RemoteProfileSummary summary = await probe.gateway
          .remoteProfileSummary();

      expect(summary.exists, isTrue);
      expect(summary.recordCount, 0);
    });
  });

  group('malformed and failing responses', () {
    test(
      'missing numeric fields default to zero rather than throwing',
      () async {
        final ({
          SupabaseRemoteProfileGateway gateway,
          List<http.Request> requests,
        })
        probe = gatewayReturning(
          200,
          jsonEncode(<String, Object?>{'exists': true}),
        );

        final RemoteProfileSummary summary = await probe.gateway
            .remoteProfileSummary();

        expect(summary.exists, isTrue);
        expect(summary.recordCount, 0);
        expect(summary.snapshotEpoch, 0);
      },
    );

    test(
      'an unauthenticated response surfaces as an authentication error',
      () async {
        final ({
          SupabaseRemoteProfileGateway gateway,
          List<http.Request> requests,
        })
        probe = gatewayReturning(401, '{}');

        await expectLater(
          probe.gateway.remoteProfileSummary(),
          throwsA(
            isA<SupabaseSyncTransportException>().having(
              (SupabaseSyncTransportException e) => e.kind,
              'kind',
              SyncTransportErrorKind.authentication,
            ),
          ),
        );
      },
    );

    test('an unprovisioned backend is diagnosed as such', () async {
      // Migration 0007 may not be applied on a project that has 0001..0006.
      // That is a one-time server setup step, not a protocol fault.
      final ({
        SupabaseRemoteProfileGateway gateway,
        List<http.Request> requests,
      })
      probe = gatewayReturning(
        404,
        jsonEncode(<String, Object?>{'code': 'PGRST202'}),
      );

      await expectLater(
        probe.gateway.remoteProfileSummary(),
        throwsA(
          isA<SupabaseSyncTransportException>().having(
            (SupabaseSyncTransportException e) => e.kind,
            'kind',
            SyncTransportErrorKind.backendNotProvisioned,
          ),
        ),
      );
    });
  });
}

final class _StubSession implements SupabaseSyncSession {
  @override
  String? get accessToken => 'access-token';

  @override
  RemoteProfileId? get remoteProfileId => null;
}
