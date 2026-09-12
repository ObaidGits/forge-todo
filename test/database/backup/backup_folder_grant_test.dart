/// The persisted backup folder grant (R-BACKUP-003).
///
/// Runs on the host against a fake channel, so the Dart contract is covered without
/// a device. What it proves is the part that decides app behaviour:
///
/// - a revoked grant reports FALSE rather than a remembered true, because claiming
///   a capability the app lost is how automatic backup silently stops happening
/// - "the folder is gone" stays a distinct, typed failure, so the caller re-prompts
///   instead of retrying against a permission it no longer holds
/// - an unsupported platform refuses loudly rather than pretending to write
///
/// The Kotlin side is NOT covered here — it needs an Android build.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/domain/backup_folder_grant.dart';
import 'package:forge/features/backup/infrastructure/platform_backup_folder_grant.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-FOLDER-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.3'),
  requirements: <RequirementId>[RequirementId('R-BACKUP-003')],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const MethodChannel channel = MethodChannel('app.forge.forge/documents');
  final List<MethodCall> calls = <MethodCall>[];
  late Map<String, Object?> replies;
  late Map<String, PlatformException> failures;

  setUp(() {
    calls.clear();
    replies = <String, Object?>{};
    failures = <String, PlatformException>{};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (MethodCall call) async {
          calls.add(call);
          final PlatformException? failure = failures[call.method];
          if (failure != null) {
            throw failure;
          }
          return replies[call.method];
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  PlatformBackupFolderGrant grant({bool supported = true}) =>
      PlatformBackupFolderGrant(isSupported: supported, channel: channel);

  testWithEvidence(
    _evidence('GRANT-IS-REPORTED-FROM-THE-PLATFORM'),
    'a held grant reports true and a withdrawn one reports false',
    () async {
      replies['hasFolder'] = true;
      expect(await grant().isGranted(), isTrue);

      // The user revoked it in system settings; nothing changed on the Dart side.
      replies['hasFolder'] = false;
      expect(await grant().isGranted(), isFalse);
    },
  );

  testWithEvidence(
    _evidence('AN-UNREADABLE-GRANT-IS-NOT-CLAIMED'),
    'a channel failure reports no grant rather than assuming one',
    () async {
      // Claiming a grant exists is the dangerous direction: the caller would skip
      // asking the user and then fail every backup.
      failures['hasFolder'] = PlatformException(code: 'boom');

      expect(await grant().isGranted(), isFalse);
    },
  );

  testWithEvidence(
    _evidence('CANCELLING-THE-CHOOSER-IS-NOT-AN-ERROR'),
    'a cancelled folder request returns null',
    () async {
      replies['requestFolder'] = null;
      expect(await grant().request(), isNull);

      // The user declined a lasting grant. Also a cancel, not a fault.
      failures['requestFolder'] = PlatformException(code: 'denied');
      expect(await grant().request(), isNull);
    },
  );

  testWithEvidence(
    _evidence('A-LOST-FOLDER-IS-A-TYPED-FAILURE'),
    'no_folder surfaces as BackupFolderUnavailable, not a generic error',
    () async {
      // This is the distinction that lets the caller re-prompt instead of retrying
      // forever against a permission it no longer has.
      failures['writeInFolder'] = PlatformException(code: 'no_folder');

      await expectLater(
        grant().write('a.fbc1', Uint8List.fromList(<int>[1])),
        throwsA(isA<BackupFolderUnavailable>()),
      );
    },
  );

  testWithEvidence(
    _evidence('A-TRANSFER-FAILURE-STAYS-DISTINCT'),
    'a write failure is not reported as a lost folder',
    () async {
      // Flattening these together would make the app re-prompt for a folder it
      // still has, every time a write hiccuped.
      failures['writeInFolder'] = PlatformException(code: 'write_failed');

      await expectLater(
        grant().write('a.fbc1', Uint8List.fromList(<int>[1])),
        throwsA(
          allOf(
            isA<PlatformException>(),
            isNot(isA<BackupFolderUnavailable>()),
          ),
        ),
      );
    },
  );

  testWithEvidence(
    _evidence('WRITE-CARRIES-NAME-AND-BYTES'),
    'a write passes the document name and payload through',
    () async {
      await grant().write('forge-1.fbc1', Uint8List.fromList(<int>[7, 8, 9]));

      final MethodCall call = calls.single;
      expect(call.method, 'writeInFolder');
      final Map<Object?, Object?> args =
          call.arguments as Map<Object?, Object?>;
      expect(args['name'], 'forge-1.fbc1');
      expect(args['bytes'], <int>[7, 8, 9]);
    },
  );

  testWithEvidence(
    _evidence('A-MISSING-FILE-READS-AS-NULL'),
    'reading an absent document returns null rather than throwing',
    () async {
      // The caller legitimately asks for files that may not exist yet.
      replies['readInFolder'] = null;

      expect(await grant().read('absent.fbc1'), isNull);
    },
  );

  testWithEvidence(
    _evidence('LISTING-IGNORES-NON-STRINGS'),
    'a malformed list entry is dropped instead of crashing the pass',
    () async {
      // Channel payloads are typed as List<Object?>; one bad entry must not take
      // down the backup listing.
      replies['listFolder'] = <Object?>['a.fbc1', 42, null, 'b.fbc1'];

      expect(await grant().list(), <String>['a.fbc1', 'b.fbc1']);
    },
  );

  testWithEvidence(
    _evidence('DELETE-IS-IDEMPOTENT-AT-THE-PORT'),
    'deleting reports success without inspecting the reply',
    () async {
      replies['deleteInFolder'] = true;
      await grant().delete('a.fbc1');

      expect(calls.single.method, 'deleteInFolder');
    },
  );

  testWithEvidence(
    _evidence('FORGETTING-SURVIVES-A-FAILURE'),
    'releasing a grant that was never held does not throw',
    () async {
      failures['forgetFolder'] = PlatformException(code: 'boom');

      await expectLater(grant().forget(), completes);
    },
  );

  group('an unsupported platform', () {
    testWithEvidence(
      _evidence('REPORTS-NO-CAPABILITY'),
      'reports unsupported and never touches the channel',
      () async {
        final PlatformBackupFolderGrant g = grant(supported: false);

        expect(g.isSupported, isFalse);
        expect(await g.isGranted(), isFalse);
        expect(await g.request(), isNull);
        expect(await g.label(), isNull);
        await g.forget();

        expect(calls, isEmpty, reason: 'nothing should reach the platform');
      },
    );

    testWithEvidence(
      _evidence('REFUSES-LOUDLY'),
      'a write on an unsupported platform throws rather than silently passing',
      () async {
        // A caller that forgot to check gets a loud failure instead of a backup
        // that went nowhere.
        final PlatformBackupFolderGrant g = grant(supported: false);

        await expectLater(
          g.write('a.fbc1', Uint8List.fromList(<int>[1])),
          throwsA(isA<BackupFolderUnavailable>()),
        );
        await expectLater(g.list(), throwsA(isA<BackupFolderUnavailable>()));
      },
    );
  });

  testWithEvidence(
    _evidence('THE-UNSUPPORTED-PORT-IS-CONSISTENT'),
    'the no-op grant reports nothing and refuses every operation',
    () async {
      const UnsupportedBackupFolderGrant g = UnsupportedBackupFolderGrant();

      expect(g.isSupported, isFalse);
      expect(await g.isGranted(), isFalse);
      expect(await g.request(), isNull);
      await expectLater(g.read('a'), throwsA(isA<BackupFolderUnavailable>()));
      await expectLater(g.delete('a'), throwsA(isA<BackupFolderUnavailable>()));
    },
  );
}
