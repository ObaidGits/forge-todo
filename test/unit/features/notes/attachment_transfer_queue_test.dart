/// The attachment transfer queue (R-NOTE-006, R-SYNC-002).
///
/// The load-bearing case is that **nothing unverified is ever published locally**.
/// A file that opens to garbage is worse than a missing one: the user cannot tell
/// it is broken until they need it, and by then the good copy may be gone.
///
/// The rest is about a derived work list behaving under partial failure — an
/// unreachable object must not stop other files arriving, and every outcome must
/// be retryable on the next pass rather than needing reconciliation.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-NOTES-ATTACHTRANSFER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-NOTE-006'),
    RequirementId('R-SYNC-002'),
  ],
);

final class _FakeTransport implements AttachmentBlobTransport {
  /// Flipped by the tests that need a failing network, rather than passed in: the
  /// failure has to start mid-pass in one case.
  bool failNetwork = false;
  final Map<String, Uint8List> objects = <String, Uint8List>{};
  final List<String> uploaded = <String>[];
  final List<String> removed = <String>[];

  @override
  int get maxObjectBytes => 50 * 1024 * 1024;

  @override
  Future<bool> exists(String attachmentId) async {
    if (failNetwork) {
      throw const AttachmentTransferException(
        AttachmentTransferFailure.network,
      );
    }
    return objects.containsKey(attachmentId);
  }

  @override
  Future<void> upload(String attachmentId, Uint8List ciphertext) async {
    if (failNetwork) {
      throw const AttachmentTransferException(
        AttachmentTransferFailure.network,
      );
    }
    objects[attachmentId] = ciphertext;
    uploaded.add(attachmentId);
  }

  @override
  Future<Uint8List?> download(String attachmentId) async {
    if (failNetwork) {
      throw const AttachmentTransferException(
        AttachmentTransferFailure.network,
      );
    }
    return objects[attachmentId];
  }

  @override
  Future<void> remove(String attachmentId) async {
    objects.remove(attachmentId);
    removed.add(attachmentId);
  }
}

final class _FakeBlobs implements AttachmentBlobStore {
  final Map<String, Uint8List> files = <String, Uint8List>{};
  final List<String> written = <String>[];
  final List<String> deleted = <String>[];

  @override
  Future<bool> hasLocal(String pathToken) async => files.containsKey(pathToken);

  @override
  Future<Uint8List> readLocal(String pathToken) async => files[pathToken]!;

  @override
  Future<void> writeLocal(String pathToken, Uint8List ciphertext) async {
    files[pathToken] = ciphertext;
    written.add(pathToken);
  }

  @override
  Future<void> deleteLocal(String pathToken) async {
    files.remove(pathToken);
    deleted.add(pathToken);
  }
}

final class _FakeVerifier implements AttachmentIntegrityVerifier {
  bool result = true;
  int calls = 0;

  @override
  Future<bool> verify({
    required String attachmentId,
    required Uint8List ciphertext,
    required String expectedContentHash,
  }) async {
    calls++;
    return result;
  }
}

AttachmentTransferCandidate _candidate({
  String id = 'att-1',
  int byteSize = 100,
  bool hasLocalKey = true,
  bool isDeleted = false,
}) => AttachmentTransferCandidate(
  id: id,
  pathToken: 'remote/$id',
  byteSize: byteSize,
  contentHash: 'hash-$id',
  hasLocalKey: hasLocalKey,
  isDeleted: isDeleted,
);

void main() {
  late _FakeTransport transport;
  late _FakeBlobs blobs;
  late _FakeVerifier verifier;
  late AttachmentTransferQueue queue;

  setUp(() {
    transport = _FakeTransport();
    blobs = _FakeBlobs();
    verifier = _FakeVerifier();
    queue = AttachmentTransferQueue(
      transport: transport,
      blobs: blobs,
      verifier: verifier,
    );
  });

  testWithEvidence(
    _evidence('UPLOADS-A-LOCAL-FILE-THE-SERVER-LACKS'),
    'a file present locally and absent remotely is uploaded verbatim',
    () async {
      final Uint8List bytes = Uint8List.fromList(<int>[1, 2, 3]);
      blobs.files['remote/att-1'] = bytes;

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate()],
      );

      expect(report.uploaded, 1);
      // Verbatim: the blob is already ciphertext, so nothing is re-encrypted.
      expect(transport.objects['att-1'], bytes);
    },
  );

  testWithEvidence(
    _evidence('ALREADY-UPLOADED-IS-SKIPPED'),
    'an object already present is not re-uploaded',
    () async {
      blobs.files['remote/att-1'] = Uint8List.fromList(<int>[1]);
      transport.objects['att-1'] = Uint8List.fromList(<int>[1]);

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate()],
      );

      expect(report.skipped, 1);
      expect(transport.uploaded, isEmpty);
    },
  );

  testWithEvidence(
    _evidence('DOWNLOADS-AND-VERIFIES-BEFORE-PUBLISHING'),
    'a remote object is verified before it becomes a local file',
    () async {
      transport.objects['att-1'] = Uint8List.fromList(<int>[9, 9]);

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate()],
      );

      expect(report.downloaded, 1);
      expect(verifier.calls, 1);
      expect(blobs.files['remote/att-1'], isNotNull);
    },
  );

  testWithEvidence(
    _evidence('A-FAILED-VERIFY-PUBLISHES-NOTHING'),
    'a blob that fails its hash check is never written locally',
    () async {
      // The case this whole design exists for: a truncated or tampered object must
      // become a retry, not a local file that opens to garbage.
      transport.objects['att-1'] = Uint8List.fromList(<int>[9]);
      verifier.result = false;

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate()],
      );

      expect(report.failed, 1);
      expect(report.downloaded, 0);
      expect(
        blobs.files,
        isEmpty,
        reason: 'an unverified blob was published locally',
      );
      expect(blobs.written, isEmpty);
    },
  );

  testWithEvidence(
    _evidence('OVERSIZED-IS-NOT-RETRIED-FOREVER'),
    'a file above the object ceiling fails as tooLarge, which is not retryable',
    () async {
      blobs.files['remote/att-1'] = Uint8List.fromList(<int>[1]);

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[
          _candidate(byteSize: transport.maxObjectBytes + 1),
        ],
      );

      expect(report.failed, 1);
      expect(transport.uploaded, isEmpty);
      // The classification matters: a file cannot become smaller, so retrying is
      // a loop that burns bandwidth forever.
      expect(
        const AttachmentTransferException(
          AttachmentTransferFailure.tooLarge,
        ).isRetryable,
        isFalse,
      );
      expect(
        const AttachmentTransferException(
          AttachmentTransferFailure.network,
        ).isRetryable,
        isTrue,
      );
    },
  );

  testWithEvidence(
    _evidence('NO-KEY-MEANS-DO-NOT-SPEND-BANDWIDTH'),
    'metadata that arrived without a usable key is skipped, not downloaded',
    () async {
      transport.objects['att-1'] = Uint8List.fromList(<int>[9]);

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate(hasLocalKey: false)],
      );

      expect(report.skipped, 1);
      expect(report.downloaded, 0);
      expect(verifier.calls, 0);
    },
  );

  testWithEvidence(
    _evidence('MISSING-OBJECT-IS-NOT-A-FAILURE'),
    'metadata whose bytes have not been uploaded yet is skipped quietly',
    () async {
      // The normal window between a metadata row arriving and its file following.
      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate()],
      );

      expect(report.skipped, 1);
      expect(report.failed, 0);
    },
  );

  testWithEvidence(
    _evidence('A-DELETION-REMOVES-BOTH-COPIES'),
    'a deleted attachment drops the object and the local file',
    () async {
      blobs.files['remote/att-1'] = Uint8List.fromList(<int>[1]);
      transport.objects['att-1'] = Uint8List.fromList(<int>[1]);

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate(isDeleted: true)],
      );

      expect(report.removed, 1);
      expect(transport.objects, isEmpty);
      expect(blobs.files, isEmpty);
    },
  );

  testWithEvidence(
    _evidence('ONE-FAILURE-DOES-NOT-STOP-THE-PASS'),
    'an unreachable object does not prevent other files from transferring',
    () async {
      // Three candidates, the middle one unusable. The derived work list means a
      // missed one is simply retried next pass, so the pass must keep going.
      blobs.files['remote/att-1'] = Uint8List.fromList(<int>[1]);
      // att-2 must have a local file for the size check to apply: the ceiling is
      // enforced on the UPLOAD path, and a row with no local file is a download.
      blobs.files['remote/att-2'] = Uint8List.fromList(<int>[2]);
      blobs.files['remote/att-3'] = Uint8List.fromList(<int>[3]);

      final AttachmentTransferReport report = await queue
          .runOnce(<AttachmentTransferCandidate>[
            _candidate(),
            _candidate(id: 'att-2', byteSize: transport.maxObjectBytes + 1),
            _candidate(id: 'att-3'),
          ]);

      // Both usable candidates transferred; only the oversized one failed. If the
      // pass aborted on the first exception, att-3 would still be missing.
      expect(report.uploaded, 2);
      expect(report.failed, 1);
      expect(transport.uploaded, containsAll(<String>['att-1', 'att-3']));
      expect(transport.objects.containsKey('att-2'), isFalse);
    },
  );

  testWithEvidence(
    _evidence('RUN-ONCE-NEVER-THROWS'),
    'a transport that fails every call yields a report, not an exception',
    () async {
      blobs.files['remote/att-1'] = Uint8List.fromList(<int>[1]);
      transport.failNetwork = true;

      final AttachmentTransferReport report = await queue.runOnce(
        <AttachmentTransferCandidate>[_candidate()],
      );

      expect(report.failed, 1);
      expect(report.didWork, isFalse);
    },
  );
}
