/// The attachment transfer runner and its trigger (R-NOTE-006, R-SYNC-002).
///
/// These exist because sync carries an attachment's metadata but not its bytes, so
/// a row lands on a device before the file does. What matters is that the gap gets
/// closed WITHOUT the failure modes that make background transfer worse than none:
/// overlapping passes that download the same object twice, a transfer failure that
/// surfaces as a sync failure, and re-triggering on status noise that reports no new
/// progress.
///
/// Driven through the REAL [AttachmentTransferQueue] with fake ports rather than a
/// stubbed queue — the queue is `final` and, more importantly, the interesting
/// behaviour is the combination: which rows become which transfer decision.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_driver.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_runner.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-NOTES-ATTACHXFER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-NOTE-006'),
    RequirementId('R-SYNC-002'),
  ],
);

Attachment _row({
  required String id,
  String wrappedDek = 'wrapped',
  AttachmentState state = AttachmentState.published,
  int byteSize = 8,
}) => Attachment(
  id: id,
  profileId: 'p1',
  noteId: 'n1',
  displayName: 'file.bin',
  declaredMime: 'application/octet-stream',
  detectedMime: 'application/octet-stream',
  byteSize: byteSize,
  contentHash: 'a' * 64,
  wrappedDek: wrappedDek,
  cipherVersion: 'forge-attach-aes256gcm-v1',
  pathToken: 'managed/$id',
  state: state,
  createdAtUtc: 1,
  updatedAtUtc: 1,
  deletedAtUtc: state == AttachmentState.deleted ? 2 : null,
);

final class _FakeTransport implements AttachmentBlobTransport {
  final List<String> downloaded = <String>[];
  final List<String> uploaded = <String>[];
  final List<String> removed = <String>[];

  /// Objects the server already holds.
  Set<String> present = <String>{};

  /// Held open to create an overlapping pass.
  Completer<void>? gate;

  /// Makes every download throw, to prove failure is counted not propagated.
  bool failDownloads = false;

  @override
  int get maxObjectBytes => 1024;

  @override
  Future<bool> exists(String attachmentId) async =>
      present.contains(attachmentId);

  @override
  Future<Uint8List?> download(String attachmentId) async {
    downloaded.add(attachmentId);
    final Completer<void>? held = gate;
    if (held != null) {
      await held.future;
    }
    if (failDownloads) {
      throw const AttachmentTransferException(
        AttachmentTransferFailure.network,
      );
    }
    return Uint8List.fromList(<int>[1, 2, 3]);
  }

  @override
  Future<void> upload(String attachmentId, Uint8List ciphertext) async {
    uploaded.add(attachmentId);
  }

  @override
  Future<void> remove(String attachmentId) async {
    removed.add(attachmentId);
  }
}

final class _FakeBlobs implements AttachmentBlobStore {
  final Map<String, Uint8List> local = <String, Uint8List>{};
  final List<String> deleted = <String>[];

  @override
  Future<bool> hasLocal(String pathToken) async => local.containsKey(pathToken);

  @override
  Future<Uint8List> readLocal(String pathToken) async => local[pathToken]!;

  @override
  Future<void> writeLocal(String pathToken, Uint8List ciphertext) async {
    local[pathToken] = ciphertext;
  }

  @override
  Future<void> deleteLocal(String pathToken) async {
    local.remove(pathToken);
    deleted.add(pathToken);
  }
}

final class _FakeVerifier implements AttachmentIntegrityVerifier {
  bool intact = true;

  @override
  Future<bool> verify({
    required String attachmentId,
    required Uint8List ciphertext,
    required String expectedContentHash,
  }) async => intact;
}

final class _Harness {
  _Harness() {
    queue = AttachmentTransferQueue(
      transport: transport,
      blobs: blobs,
      verifier: verifier,
    );
  }

  final _FakeTransport transport = _FakeTransport();
  final _FakeBlobs blobs = _FakeBlobs();
  final _FakeVerifier verifier = _FakeVerifier();
  late final AttachmentTransferQueue queue;

  List<Attachment> rows = <Attachment>[];
  int enumerations = 0;
  bool failEnumeration = false;

  AttachmentTransferRunner runner() => AttachmentTransferRunner(
    queue: queue,
    profileId: 'p1',
    candidates: (String profileId) async {
      enumerations += 1;
      if (failEnumeration) {
        throw StateError('database closed');
      }
      expect(profileId, 'p1');
      return rows;
    },
  );
}

void main() {
  group('AttachmentTransferRunner', () {
    testWithEvidence(
      _evidence('MISSING-FILE-IS-DOWNLOADED'),
      'a row with no local file downloads, verifies, then writes',
      () async {
        final _Harness h = _Harness()..rows = <Attachment>[_row(id: 'a1')];

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(h.transport.downloaded, <String>['a1']);
        expect(h.blobs.local['managed/a1'], isNotNull);
        expect(report!.downloaded, 1);
      },
    );

    testWithEvidence(
      _evidence('LOCAL-FILE-IS-UPLOADED'),
      'a local file with no remote object is uploaded',
      () async {
        final _Harness h = _Harness()..rows = <Attachment>[_row(id: 'a1')];
        h.blobs.local['managed/a1'] = Uint8List.fromList(<int>[9]);

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(h.transport.uploaded, <String>['a1']);
        expect(report!.uploaded, 1);
      },
    );

    testWithEvidence(
      _evidence('ALREADY-PRESENT-IS-SKIPPED'),
      'a file both sides already hold is left alone',
      () async {
        // The derived work list means this case is visited on every pass, so it
        // has to be cheap and must not re-upload.
        final _Harness h = _Harness()..rows = <Attachment>[_row(id: 'a1')];
        h.blobs.local['managed/a1'] = Uint8List.fromList(<int>[9]);
        h.transport.present = <String>{'a1'};

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(h.transport.uploaded, isEmpty);
        expect(report!.skipped, 1);
      },
    );

    testWithEvidence(
      _evidence('EMPTY-KEY-MEANS-NO-DOWNLOAD'),
      'a row whose wrapped key is the empty sentinel is not downloaded',
      () async {
        // `wrapped_dek` is NOT NULL, so a row that arrived while the keystore was
        // locked carries '' rather than null. Reading that as "has a key" would
        // spend bandwidth on bytes that could be neither verified nor opened.
        final _Harness h = _Harness()
          ..rows = <Attachment>[_row(id: 'a1', wrappedDek: '')];

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(h.transport.downloaded, isEmpty);
        expect(h.blobs.local, isEmpty);
        expect(report!.skipped, 1);
      },
    );

    testWithEvidence(
      _evidence('DELETED-ROW-COLLECTS-THE-OBJECT'),
      'a deleted row removes the remote object and the local file',
      () async {
        // Without carrying deleted rows the bytes would stay in cloud storage
        // after every device had forgotten the row.
        final _Harness h = _Harness()
          ..rows = <Attachment>[
            _row(id: 'gone', state: AttachmentState.deleted),
          ];
        h.blobs.local['managed/gone'] = Uint8List.fromList(<int>[9]);

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(h.transport.removed, <String>['gone']);
        expect(h.blobs.deleted, <String>['managed/gone']);
        expect(report!.removed, 1);
      },
    );

    testWithEvidence(
      _evidence('UNVERIFIED-BYTES-ARE-NEVER-WRITTEN'),
      'a blob failing verification is not written locally',
      () async {
        // Publishing an unverified blob is how a corrupted file becomes a
        // permanent one.
        final _Harness h = _Harness()..rows = <Attachment>[_row(id: 'a1')];
        h.verifier.intact = false;

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(h.blobs.local, isEmpty);
        expect(report!.failed, 1);
        expect(report.downloaded, 0);
      },
    );

    testWithEvidence(
      _evidence('OVERSIZE-UPLOAD-FAILS-LOCALLY'),
      'a file past the object ceiling fails without contacting the server',
      () async {
        final _Harness h = _Harness()
          ..rows = <Attachment>[_row(id: 'big', byteSize: 999999)];
        h.blobs.local['managed/big'] = Uint8List.fromList(<int>[9]);

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(h.transport.uploaded, isEmpty);
        expect(report!.failed, 1);
      },
    );

    testWithEvidence(
      _evidence('ONE-FAILURE-DOES-NOT-STOP-THE-PASS'),
      'a failing transfer is counted and the remaining files still move',
      () async {
        // One unreachable object must not stop every other file from arriving.
        final _Harness h = _Harness()
          ..rows = <Attachment>[_row(id: 'a1'), _row(id: 'a2')];
        h.blobs.local['managed/a2'] = Uint8List.fromList(<int>[9]);
        h.transport.failDownloads = true;

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(report!.failed, 1, reason: 'the download failed');
        expect(report.uploaded, 1, reason: 'the upload still happened');
      },
    );

    testWithEvidence(
      _evidence('OVERLAP-IS-SUPPRESSED'),
      'a second pass started while one is running does nothing',
      () async {
        // Two concurrent passes would both observe the same "no local file"
        // condition and download the same object twice.
        final _Harness h = _Harness()..rows = <Attachment>[_row(id: 'a1')];
        h.transport.gate = Completer<void>();
        final AttachmentTransferRunner runner = h.runner();

        final Future<AttachmentTransferReport?> first = runner.runOnce();
        await Future<void>.delayed(Duration.zero);
        final AttachmentTransferReport? second = await runner.runOnce();

        expect(second, isNull, reason: 'the overlapping call must not run');
        expect(h.transport.downloaded, <String>['a1']);

        h.transport.gate!.complete();
        await first;

        await runner.runOnce();
        expect(
          h.transport.downloaded.length,
          1,
          reason: 'the file is now local, so no second download',
        );
      },
    );

    testWithEvidence(
      _evidence('NO-WORK-IS-NOT-A-PASS'),
      'an empty candidate list reports an empty result',
      () async {
        final _Harness h = _Harness();

        final AttachmentTransferReport? report = await h.runner().runOnce();

        expect(report, isNotNull);
        expect(report!.downloaded, 0);
        expect(h.transport.downloaded, isEmpty);
      },
    );

    testWithEvidence(
      _evidence('ENUMERATION-FAILURE-IS-SWALLOWED'),
      'a failing candidate query returns null instead of throwing',
      () async {
        // A database closed during shutdown is the realistic cause. This runs from
        // a background trigger with nowhere to report, and throwing would surface
        // as an unhandled async error.
        final _Harness h = _Harness()..failEnumeration = true;
        final AttachmentTransferRunner runner = h.runner();

        await expectLater(runner.runOnce(), completion(isNull));
        expect(runner.lastReport, isNull);
      },
    );

    testWithEvidence(
      _evidence('INCOMPLETE-PASS-IS-VISIBLE'),
      'a pass that left work behind is reported as incomplete',
      () async {
        final _Harness h = _Harness()..rows = <Attachment>[_row(id: 'a1')];
        h.transport.failDownloads = true;
        final AttachmentTransferRunner runner = h.runner();

        await runner.runOnce();

        expect(runner.lastPassIncomplete, isTrue);
        expect(runner.lastReport!.failed, 1);
      },
    );
  });

  group('AttachmentTransferDriver', () {
    testWithEvidence(
      _evidence('STARTUP-RUNS-ONE-PASS'),
      'starting triggers an immediate pass',
      () async {
        // A device that received metadata then closed before the bytes arrived
        // would otherwise show an attachment with no file until something else
        // happened to trigger a pass.
        final _Harness h = _Harness()..rows = <Attachment>[_row(id: 'a1')];
        final AttachmentTransferDriver driver = AttachmentTransferDriver(
          runner: h.runner(),
        );

        driver.start();
        await Future<void>.delayed(Duration.zero);

        expect(h.transport.downloaded, <String>['a1']);
        await driver.dispose();
      },
    );

    testWithEvidence(
      _evidence('ONLY-ADVANCING-SUCCESS-TRIGGERS'),
      'a repeated, older or absent success instant triggers nothing',
      () async {
        // Sync emits status often. Re-triggering on an instant that reports no new
        // progress would turn a reconnect storm into a transfer storm.
        final _Harness h = _Harness();
        final AttachmentTransferDriver driver = AttachmentTransferDriver(
          runner: h.runner(),
        );

        driver.start();
        await Future<void>.delayed(Duration.zero);
        expect(h.enumerations, 1, reason: 'the startup pass');

        driver.onSyncSucceeded(1000);
        await Future<void>.delayed(Duration.zero);
        expect(h.enumerations, 2, reason: 'first real success');

        driver.onSyncSucceeded(1000);
        driver.onSyncSucceeded(999);
        driver.onSyncSucceeded(null);
        await Future<void>.delayed(Duration.zero);
        expect(h.enumerations, 2, reason: 'no advance means no new pass');

        driver.onSyncSucceeded(1001);
        await Future<void>.delayed(Duration.zero);
        expect(h.enumerations, 3, reason: 'an advance triggers');

        await driver.dispose();
      },
    );

    testWithEvidence(
      _evidence('DISPOSE-STOPS-THE-SWEEP'),
      'the periodic sweep runs and stops when disposed',
      () {
        // The sweep exists because bytes can be outstanding with no sync pass in
        // sight; leaking it would keep a timer alive after teardown.
        fakeAsync((FakeAsync async) {
          final _Harness h = _Harness();
          final AttachmentTransferDriver driver = AttachmentTransferDriver(
            runner: h.runner(),
            sweepInterval: const Duration(minutes: 1),
          );

          driver.start();
          async.elapse(const Duration(minutes: 3));
          final int before = h.enumerations;
          expect(before, greaterThan(1), reason: 'the sweep ran');

          unawaited(driver.dispose());
          async.elapse(const Duration(minutes: 10));

          expect(h.enumerations, before, reason: 'no pass after dispose');
        });
      },
    );
  });
}
