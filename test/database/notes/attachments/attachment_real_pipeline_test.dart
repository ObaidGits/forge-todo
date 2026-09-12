/// Attachment import against the REAL filesystem, cipher and database
/// (R-NOTE-006, R-SEC-002).
///
/// ## Why this file exists
///
/// Every previous attachment test used `FakeManagedFileSystem` and
/// `FakeAttachmentCrypto`. The pipeline was therefore fully covered and still
/// failed on a device with *"Forge couldn't import that attachment"*, because
/// nothing exercised the parts a fake replaces: real directory creation, a real
/// staging-then-rename publish, real AES-GCM sealing, and the real type policy
/// against real magic bytes.
///
/// So this test wires `IoManagedFileSystem` and `PointyCastleAttachmentCrypto`
/// against a temp directory and a real database. If import can break, it breaks
/// here rather than in someone's hands.
library;

import 'dart:io' as io;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/application/attachments/attachment_store.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';
import 'package:forge/features/notes/domain/attachments/attachment_content_type.dart';
import 'package:forge/features/notes/domain/attachments/attachment_quota.dart';
import 'package:forge/features/notes/domain/attachments/attachment_rejection.dart';
import 'package:forge/features/notes/infrastructure/io_managed_file_system.dart';
import 'package:forge/features/notes/infrastructure/pointycastle_attachment_crypto.dart';

import 'attachment_test_support.dart';

/// A minimal valid PNG header plus filler, so magic-byte detection is real.
Uint8List _png([int filler = 64]) => Uint8List.fromList(<int>[
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  ...List<int>.filled(filler, 0x21),
]);

/// Bytes matching no known signature — a .txt, .docx, .zip or .mp4 in practice.
Uint8List _unknown(int size) =>
    Uint8List.fromList(List<int>.generate(size, (int i) => (i * 7) & 0xff));

void main() {
  late io.Directory root;
  late RealAttachmentHarness harness;
  late IoManagedFileSystem files;

  setUp(() async {
    root = await io.Directory.systemTemp.createTemp('forge-att-real');
    files = IoManagedFileSystem(
      // A path that does NOT exist yet, which is the real first-run condition:
      // the very first import must create its own directories.
      managedRoot: io.Directory('${root.path}/data/attachments'),
    );
    harness = await RealAttachmentHarness.open(
      fileSystem: files,
      crypto: PointyCastleAttachmentCrypto(),
    );
  });

  tearDown(() async {
    await harness.close();
    if (root.existsSync()) {
      await root.delete(recursive: true);
    }
  });

  /// Writes [bytes] to a source file the picker would have handed us.
  Future<String> sourceFile(Uint8List bytes, {String name = 'pick.bin'}) async {
    final io.File file = io.File('${root.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }

  group('the first import on a fresh install', () {
    test('creates its directories and publishes the file', () async {
      // The first-run case a fake filesystem cannot fail: nothing exists yet.
      final Attachment saved = await harness.store.importAttachment(
        AttachmentImportRequest(
          attachmentId: 'a1',
          profileId: harness.profileId,
          noteId: harness.noteId,
          sourcePath: await sourceFile(_png()),
          displayName: 'shot.png',
          declaredMime: 'image/png',
        ),
      );

      expect(saved.detectedMime, 'image/png');
      expect(saved.state, AttachmentState.published);
      expect(
        io.Directory('${root.path}/data/attachments').existsSync(),
        isTrue,
        reason: 'the pipeline must create its own managed root',
      );
    });

    test('the published bytes are encrypted at rest', () async {
      final Uint8List plaintext = _png();
      await harness.store.importAttachment(
        AttachmentImportRequest(
          attachmentId: 'a1',
          profileId: harness.profileId,
          noteId: harness.noteId,
          sourcePath: await sourceFile(plaintext),
          displayName: 'shot.png',
          declaredMime: 'image/png',
        ),
      );

      final io.File stored = io.File('${root.path}/data/attachments/a1.att');
      expect(stored.existsSync(), isTrue);
      final Uint8List onDisk = await stored.readAsBytes();
      // The PNG signature must NOT survive to disk, or the file is not encrypted.
      expect(
        onDisk.sublist(0, 8),
        isNot(plaintext.sublist(0, 8)),
        reason: 'stored bytes must be ciphertext',
      );
    });

    test('the file round-trips back to the original bytes', () async {
      final Uint8List plaintext = _png(200);
      await harness.store.importAttachment(
        AttachmentImportRequest(
          attachmentId: 'a1',
          profileId: harness.profileId,
          noteId: harness.noteId,
          sourcePath: await sourceFile(plaintext),
          displayName: 'shot.png',
          declaredMime: 'image/png',
        ),
      );

      final AttachmentReadResult read = await harness.store.readForPreview(
        profileId: harness.profileId,
        attachmentId: 'a1',
      );
      expect(read.bytes, plaintext);
    });
  });

  group('any file may be attached', () {
    test('bytes matching no signature are accepted', () async {
      // The reported bug: only PNG/JPEG/GIF/WEBP/PDF were accepted, so a text
      // file, spreadsheet, video or zip could not be attached at all.
      final Attachment saved = await harness.store.importAttachment(
        AttachmentImportRequest(
          attachmentId: 'a1',
          profileId: harness.profileId,
          noteId: harness.noteId,
          sourcePath: await sourceFile(_unknown(4096), name: 'notes.txt'),
          displayName: 'notes.txt',
          declaredMime: 'text/plain',
        ),
      );

      expect(saved.state, AttachmentState.published);
      // The picker's type is recorded so the row does not read "unknown file"...
      expect(saved.detectedMime, 'text/plain');
    });

    test(
      'an unidentified file is never marked safe to preview inline',
      () async {
        // Storing arbitrary bytes is fine; RENDERING them is the actual risk.
        final Attachment saved = await harness.store.importAttachment(
          AttachmentImportRequest(
            attachmentId: 'a1',
            profileId: harness.profileId,
            noteId: harness.noteId,
            sourcePath: await sourceFile(_unknown(512), name: 'thing.bin'),
            displayName: 'thing.bin',
            declaredMime: '',
          ),
        );

        expect(saved.detectedMime, AttachmentTypePolicy.unknownMime);
        expect(
          AttachmentTypePolicy.previewAllowlist.contains(saved.detectedMime),
          isFalse,
        );
      },
    );

    test('a vague declared type does not veto a valid file', () async {
      // The Android bug: the OS reports application/octet-stream for files it has
      // not indexed, and that disagreement used to REFUSE the import — so a
      // perfectly good PNG failed because the picker was unhelpful.
      final Attachment saved = await harness.store.importAttachment(
        AttachmentImportRequest(
          attachmentId: 'a1',
          profileId: harness.profileId,
          noteId: harness.noteId,
          sourcePath: await sourceFile(_png()),
          displayName: 'shot.png',
          declaredMime: 'application/octet-stream',
        ),
      );

      expect(
        saved.detectedMime,
        'image/png',
        reason: 'the bytes decide, not the picker',
      );
    });

    test('a wrong declared type also does not veto it', () async {
      // Same principle, stronger case: the picker says PDF, the bytes say PNG.
      // Trusting the bytes is both safer and more useful than refusing.
      final Attachment saved = await harness.store.importAttachment(
        AttachmentImportRequest(
          attachmentId: 'a1',
          profileId: harness.profileId,
          noteId: harness.noteId,
          sourcePath: await sourceFile(_png()),
          displayName: 'mislabelled.pdf',
          declaredMime: 'application/pdf',
        ),
      );

      expect(saved.detectedMime, 'image/png');
    });
  });

  group('limits', () {
    test('a file at the 50 MiB ceiling is described by the quota', () {
      expect(
        AttachmentQuota.defaults.maxFileBytes,
        50 * 1024 * 1024,
        reason:
            'matches the Storage bucket ceiling, so a local accept can sync',
      );
    });

    test('an oversized file is refused with a nameable reason', () async {
      // Refused, but specifically: the user needs to know it was the size, not a
      // mystery. Uses a tiny quota so the test does not write 50 MiB.
      final RealAttachmentHarness small = await RealAttachmentHarness.open(
        fileSystem: files,
        crypto: PointyCastleAttachmentCrypto(),
        quota: AttachmentQuota(
          maxFileBytes: 1024,
          maxProfileBytes: 1024 * 1024,
          maxFileCount: 100,
        ),
      );
      addTearDown(small.close);

      await expectLater(
        small.store.importAttachment(
          AttachmentImportRequest(
            attachmentId: 'big',
            profileId: small.profileId,
            noteId: small.noteId,
            sourcePath: await sourceFile(_unknown(4096), name: 'big.bin'),
            displayName: 'big.bin',
            declaredMime: '',
          ),
        ),
        throwsA(
          isA<AttachmentRejected>().having(
            (AttachmentRejected e) => e.reason,
            'reason',
            AttachmentRejectionReason.perFileTooLarge,
          ),
        ),
      );
    });
  });

  group('failure leaves nothing behind', () {
    test('a missing source file does not create an attachment', () async {
      await expectLater(
        harness.store.importAttachment(
          AttachmentImportRequest(
            attachmentId: 'a1',
            profileId: harness.profileId,
            noteId: harness.noteId,
            sourcePath: '${root.path}/does-not-exist.png',
            displayName: 'ghost.png',
            declaredMime: '',
          ),
        ),
        throwsA(anything),
      );

      final List<Attachment> listed = await harness.reads.publishedForNote(
        profileId: harness.profileId,
        noteId: harness.noteId,
      );
      expect(listed, isEmpty, reason: 'the note must be unchanged');
    });

    test('a directory chosen instead of a file is refused', () async {
      await expectLater(
        harness.store.importAttachment(
          AttachmentImportRequest(
            attachmentId: 'a1',
            profileId: harness.profileId,
            noteId: harness.noteId,
            sourcePath: root.path,
            displayName: 'a-folder',
            declaredMime: '',
          ),
        ),
        throwsA(anything),
      );
    });
  });

  group('deletion', () {
    test('deleting removes the file from disk', () async {
      await harness.store.importAttachment(
        AttachmentImportRequest(
          attachmentId: 'a1',
          profileId: harness.profileId,
          noteId: harness.noteId,
          sourcePath: await sourceFile(_png()),
          displayName: 'shot.png',
          declaredMime: 'image/png',
        ),
      );
      final io.File stored = io.File('${root.path}/data/attachments/a1.att');
      expect(stored.existsSync(), isTrue);

      await harness.store.deleteAttachment(
        profileId: harness.profileId,
        attachmentId: 'a1',
      );

      expect(
        stored.existsSync(),
        isFalse,
        reason: 'a deleted attachment must not leave its ciphertext behind',
      );
    });
  });

  group('several attachments', () {
    test('three files on one note all publish', () async {
      for (final String id in <String>['a1', 'a2', 'a3']) {
        await harness.store.importAttachment(
          AttachmentImportRequest(
            attachmentId: id,
            profileId: harness.profileId,
            noteId: harness.noteId,
            sourcePath: await sourceFile(_png(), name: '$id.png'),
            displayName: '$id.png',
            declaredMime: 'image/png',
          ),
        );
      }

      final List<Attachment> listed = await harness.reads.publishedForNote(
        profileId: harness.profileId,
        noteId: harness.noteId,
      );
      expect(listed, hasLength(3));
    });
  });
}
