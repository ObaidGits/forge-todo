/// The Supabase Storage attachment transport (R-NOTE-006, ADR-0008 as amended).
///
/// Two things are pinned here because getting either wrong fails in a way that is
/// hard to attribute later:
///
///  * **The object path.** Migration 0011's row-level security reads the first
///    path segment and requires it to be a remote profile owned by the caller. A
///    wrong path is not a cosmetic bug — it is a 403 that looks like an auth
///    problem.
///  * **Status mapping.** A 404 on download is the normal window between a
///    metadata row arriving and its bytes following, so it must be "not yet",
///    never an error. A 413 must not be retryable, or the queue loops forever on a
///    file that cannot shrink.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/notes/application/attachments/attachment_transport_session.dart';
import 'package:forge/features/notes/infrastructure/supabase_attachment_blob_transport.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-NOTES-BLOBTRANSPORT-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[RequirementId('R-NOTE-006')],
);

final class _Session implements AttachmentTransportSession {
  _Session({this.accessToken = 'token-1', this.ownerPathSegment = 'owner-1'});

  @override
  String? accessToken;

  @override
  String? ownerPathSegment;
}

void main() {
  final List<http.BaseRequest> seen = <http.BaseRequest>[];

  SupabaseAttachmentBlobTransport build({
    required int status,
    List<int> body = const <int>[],
    _Session? session,
  }) {
    seen.clear();
    return SupabaseAttachmentBlobTransport(
      baseUrl: Uri.parse('https://project.supabase.co'),
      anonKey: 'sb_publishable_test',
      session: session ?? _Session(),
      client: MockClient((http.Request request) async {
        seen.add(request);
        return http.Response.bytes(body, status);
      }),
    );
  }

  testWithEvidence(
    _evidence('PATH-IS-OWNER-SCOPED'),
    'every object path starts with the owning remote profile segment',
    () async {
      final SupabaseAttachmentBlobTransport transport = build(status: 200);

      await transport.download('att-1');

      // Row-level security reads this exact first segment, so the path IS the
      // authorization check rather than a naming convention.
      expect(
        seen.single.url.path,
        '/storage/v1/object/forge-attachments/owner-1/att-1',
      );
      expect(seen.single.headers['apikey'], 'sb_publishable_test');
      expect(seen.single.headers['Authorization'], 'Bearer token-1');
    },
  );

  testWithEvidence(
    _evidence('UNLINKED-OR-SIGNED-OUT-IS-UNUSABLE'),
    'no token or no owner segment refuses without a request',
    () async {
      // Reported unusable rather than network, so the queue does not retry a state
      // only sign-in can change.
      final SupabaseAttachmentBlobTransport noToken = build(
        status: 200,
        session: _Session(accessToken: null),
      );
      await expectLater(
        noToken.download('att-1'),
        throwsA(
          isA<AttachmentTransferException>().having(
            (AttachmentTransferException e) => e.reason,
            'reason',
            AttachmentTransferFailure.unusable,
          ),
        ),
      );
      expect(seen, isEmpty, reason: 'a request was sent with no token');

      final SupabaseAttachmentBlobTransport noOwner = build(
        status: 200,
        session: _Session(ownerPathSegment: null),
      );
      await expectLater(
        noOwner.download('att-1'),
        throwsA(isA<AttachmentTransferException>()),
      );
      expect(seen, isEmpty);
    },
  );

  testWithEvidence(
    _evidence('DOWNLOAD-404-IS-NOT-YET-UPLOADED'),
    'a missing object returns null rather than throwing',
    () async {
      final SupabaseAttachmentBlobTransport transport = build(status: 404);

      expect(await transport.download('att-1'), isNull);
    },
  );

  testWithEvidence(
    _evidence('EXISTS-USES-HEAD'),
    'the upload oracle asks the store with a HEAD',
    () async {
      final SupabaseAttachmentBlobTransport present = build(status: 200);
      expect(await present.exists('att-1'), isTrue);
      expect(seen.single.method, 'HEAD');

      final SupabaseAttachmentBlobTransport absent = build(status: 404);
      expect(await absent.exists('att-1'), isFalse);
    },
  );

  testWithEvidence(
    _evidence('UPLOAD-UPSERTS-OPAQUE-BYTES'),
    'an upload declares octet-stream and allows replacement',
    () async {
      final SupabaseAttachmentBlobTransport transport = build(status: 200);

      await transport.upload('att-1', Uint8List.fromList(<int>[1, 2, 3]));

      final http.BaseRequest request = seen.single;
      expect(request.method, 'POST');
      // Upsert so a retry after a lost acknowledgement replaces rather than
      // conflicting.
      expect(request.headers['x-upsert'], 'true');
      expect(request.headers['Content-Type'], 'application/octet-stream');
    },
  );

  testWithEvidence(
    _evidence('OVERSIZED-FAILS-BEFORE-THE-NETWORK'),
    'a blob above the ceiling is refused locally, not after transferring',
    () async {
      final SupabaseAttachmentBlobTransport transport =
          SupabaseAttachmentBlobTransport(
            baseUrl: Uri.parse('https://project.supabase.co'),
            anonKey: 'k',
            session: _Session(),
            maxObjectBytes: 4,
            client: MockClient((http.Request request) async {
              fail('an oversized upload must not reach the network');
            }),
          );

      await expectLater(
        transport.upload('att-1', Uint8List.fromList(<int>[1, 2, 3, 4, 5])),
        throwsA(
          isA<AttachmentTransferException>().having(
            (AttachmentTransferException e) => e.reason,
            'reason',
            AttachmentTransferFailure.tooLarge,
          ),
        ),
      );
    },
  );

  testWithEvidence(
    _evidence('STATUS-MAPPING'),
    'each status maps to the failure class that decides whether to retry',
    () async {
      Future<AttachmentTransferFailure> reasonFor(int status) async {
        try {
          await build(status: status).upload('att-1', Uint8List(1));
          fail('status $status should have failed');
        } on AttachmentTransferException catch (error) {
          return error.reason;
        }
      }

      // 413 is the ceiling: never retried, because a file cannot shrink.
      expect(await reasonFor(413), AttachmentTransferFailure.tooLarge);
      // 401/403 need a state change (expired token, or RLS refused the path).
      expect(await reasonFor(401), AttachmentTransferFailure.unusable);
      expect(await reasonFor(403), AttachmentTransferFailure.unusable);
      // Everything else is indistinguishable from a dropped connection.
      expect(await reasonFor(500), AttachmentTransferFailure.network);
      expect(await reasonFor(429), AttachmentTransferFailure.network);
    },
  );

  testWithEvidence(
    _evidence('DELETE-IS-IDEMPOTENT'),
    'removing an object that is already gone succeeds',
    () async {
      // Removal runs on every pass for a deleted attachment, so a replay must be
      // a no-op rather than an error.
      await build(status: 404).remove('att-1');
      await build(status: 200).remove('att-1');
    },
  );
}
