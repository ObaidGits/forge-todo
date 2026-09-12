/// A failed avatar lookup must be remembered, but not forever (R-SYNC-001).
///
/// ## The defect
///
/// The in-memory cache was `Map<String, Uint8List?>` and `load` short-circuited on
/// `containsKey`. So a failure stored `null` and every later call in that session
/// returned it without retrying. Being offline for the one second the avatar was
/// first requested — or a single throttled response from the provider — pinned the
/// account to initials until the app was **relaunched**.
///
/// That is the same "only a restart fixes it" symptom as the missing Drift stream
/// notification in `DriftAccountAvatarStore`, reached through a different path, so
/// fixing one without the other would have left the complaint half-answered.
///
/// ## Why it cannot simply cache nothing
///
/// A rotated provider URL answers 403 forever. Retrying that on every rebuild of
/// the app chrome would contact the provider constantly, which is the exact
/// behaviour this cache exists to prevent. So failures are remembered for a
/// bounded window instead of permanently.
///
/// **Validates: Requirement R-SYNC-001**
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/infrastructure/http_avatar_image_cache.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../helpers/evidence.dart';

const String _url = 'https://cdn.example.test/late.png';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-AVATARRETRY-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[RequirementId('R-SYNC-001')],
);

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('forge-avatar-retry-');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  /// A PNG magic-byte header plus filler, enough to pass the image check.
  Uint8List png() => Uint8List.fromList(<int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    ...List<int>.filled(64, 0),
  ]);

  group('given a lookup that fails', () {
    testWithEvidence(
      _evidence('001'),
      'then a dead URL is not refetched on every render',
      () async {
        int requests = 0;
        final HttpAvatarImageCache cache = HttpAvatarImageCache(
          cacheDirectory: Directory('${root.path}/avatars'),
          client: MockClient((http.Request _) async {
            requests++;
            // What a rotated provider URL returns, permanently.
            return http.Response('nope', 403);
          }),
          retryFailedAfter: const Duration(minutes: 2),
          now: () => DateTime.utc(2026, 8, 4, 12),
        );

        expect(await cache.load(_url), isNull);
        expect(await cache.load(_url), isNull);
        expect(await cache.load(_url), isNull);

        expect(requests, 1);
      },
    );

    testWithEvidence(
      _evidence('002'),
      'then it recovers once the window passes, with no relaunch',
      () async {
        int requests = 0;
        DateTime clock = DateTime.utc(2026, 8, 4, 12);
        final HttpAvatarImageCache cache = HttpAvatarImageCache(
          cacheDirectory: Directory('${root.path}/avatars'),
          client: MockClient((http.Request _) async {
            requests++;
            // Offline for the first attempt only: signing in on a flaky
            // connection, which is an ordinary situation rather than an edge case.
            return requests == 1
                ? http.Response('offline', 503)
                : http.Response.bytes(png(), 200);
          }),
          retryFailedAfter: const Duration(minutes: 2),
          now: () => clock,
        );

        expect(await cache.load(_url), isNull);
        expect(requests, 1);

        clock = clock.add(const Duration(minutes: 3));

        // The decisive assertion. Before the fix this stayed null for the life of
        // the process.
        expect(await cache.load(_url), isNotNull);
        expect(requests, 2);
      },
    );

    testWithEvidence(
      _evidence('003'),
      'then the failure is forgotten once a fetch succeeds',
      () async {
        int requests = 0;
        DateTime clock = DateTime.utc(2026, 8, 4, 12);
        final HttpAvatarImageCache cache = HttpAvatarImageCache(
          cacheDirectory: Directory('${root.path}/avatars'),
          client: MockClient((http.Request _) async {
            requests++;
            return requests == 1
                ? http.Response('offline', 503)
                : http.Response.bytes(png(), 200);
          }),
          retryFailedAfter: const Duration(minutes: 2),
          now: () => clock,
        );

        expect(await cache.load(_url), isNull);
        clock = clock.add(const Duration(minutes: 3));
        expect(await cache.load(_url), isNotNull);
        clock = clock.add(const Duration(hours: 5));

        // A cached success must not re-enter the retry path later.
        expect(await cache.load(_url), isNotNull);
        expect(requests, 2);
      },
    );
  });
}
