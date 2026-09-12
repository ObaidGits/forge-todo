import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/infrastructure/http_avatar_image_cache.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Backend coverage for the avatar image cache (R-SYNC-001).
///
/// The behaviour that justifies this class existing at all is **request count**:
/// rendering an avatar straight from a provider URL would contact that provider
/// on every paint of the app chrome, reporting every app-open and navigation.
/// "Fetches once, then serves from disk" is therefore the load-bearing assertion,
/// not an optimisation.
///
/// Everything else is fail-closed: an avatar is decoration, so any doubt about a
/// response resolves to "no image" and the caller renders initials.
void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('forge-avatar-cache-');
  });

  tearDown(() async {
    if (await root.exists()) {
      await root.delete(recursive: true);
    }
  });

  /// A minimal valid PNG header plus filler, enough for the magic-byte check.
  Uint8List png([int size = 64]) => Uint8List.fromList(<int>[
    0x89,
    0x50,
    0x4E,
    0x47,
    ...List<int>.filled(size, 0),
  ]);

  /// Records every request and replies with [respond].
  ({http.Client client, List<Uri> requests}) recordingClient(
    http.Response Function(http.Request request) respond,
  ) {
    final List<Uri> requests = <Uri>[];
    final http.Client client = MockClient((http.Request request) async {
      requests.add(request.url);
      return respond(request);
    });
    return (client: client, requests: requests);
  }

  HttpAvatarImageCache cacheWith(
    http.Client client, {
    String dir = 'avatars',
  }) => HttpAvatarImageCache(
    cacheDirectory: Directory('${root.path}/$dir'),
    client: client,
  );

  group('fetch once, then disk', () {
    test('a repeated load in the same session issues one request', () async {
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient((_) => http.Response.bytes(png(), 200));
      final HttpAvatarImageCache cache = cacheWith(recorder.client);

      const String url = 'https://cdn.example.test/a.png';
      expect(await cache.load(url), isNotNull);
      expect(await cache.load(url), isNotNull);
      expect(await cache.load(url), isNotNull);

      // Three renders, one request. This is the whole point of the class.
      expect(recorder.requests, hasLength(1));
    });

    test('a new instance reads the file instead of refetching', () async {
      const String url = 'https://cdn.example.test/a.png';
      final ({http.Client client, List<Uri> requests}) first = recordingClient(
        (_) => http.Response.bytes(png(), 200),
      );
      expect(await cacheWith(first.client).load(url), isNotNull);
      expect(first.requests, hasLength(1));

      // A fresh instance stands in for the next app launch. It must not go back
      // to the provider, or every launch would still report an app-open.
      final ({http.Client client, List<Uri> requests}) second = recordingClient(
        (_) => http.Response.bytes(png(), 200),
      );
      final Uint8List? reloaded = await cacheWith(second.client).load(url);
      expect(reloaded, isNotNull);
      expect(second.requests, isEmpty);
    });

    test('the cached bytes are the fetched bytes', () async {
      final Uint8List body = png(128);
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient((_) => http.Response.bytes(body, 200));
      final Uint8List? loaded = await cacheWith(
        recorder.client,
      ).load('https://cdn.example.test/a.png');
      expect(loaded, body);
    });

    test('two different URLs are cached separately', () async {
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient(
            (http.Request request) =>
                http.Response.bytes(png(request.url.path.length), 200),
          );
      final HttpAvatarImageCache cache = cacheWith(recorder.client);
      final Uint8List? a = await cache.load('https://cdn.example.test/a.png');
      final Uint8List? b = await cache.load('https://cdn.example.test/bb.png');
      expect(a, isNotNull);
      expect(b, isNotNull);
      expect(a!.length, isNot(b!.length));
      expect(recorder.requests, hasLength(2));
    });
  });

  group('nothing is fetched without a usable URL', () {
    test('a null URL makes no request', () async {
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient((_) => http.Response.bytes(png(), 200));
      expect(await cacheWith(recorder.client).load(null), isNull);
      expect(recorder.requests, isEmpty);
    });

    test('an http URL makes no request', () async {
      // Re-checked here even though extraction already rejected it: the URL
      // reaches this class through the database, so it is not trusted twice.
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient((_) => http.Response.bytes(png(), 200));
      expect(
        await cacheWith(recorder.client).load('http://cdn.example.test/a.png'),
        isNull,
      );
      expect(recorder.requests, isEmpty);
    });

    test('a relative or empty URL makes no request', () async {
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient((_) => http.Response.bytes(png(), 200));
      final HttpAvatarImageCache cache = cacheWith(recorder.client);
      expect(await cache.load(''), isNull);
      expect(await cache.load('/a.png'), isNull);
      expect(recorder.requests, isEmpty);
    });
  });

  group('a doubtful response is never cached', () {
    test(
      'a rotated or expired URL (404) yields null and caches nothing',
      () async {
        final ({http.Client client, List<Uri> requests}) recorder =
            recordingClient((_) => http.Response('missing', 404));
        final HttpAvatarImageCache cache = cacheWith(recorder.client);
        expect(await cache.load('https://cdn.example.test/gone.png'), isNull);

        final Directory dir = Directory('${root.path}/avatars');
        expect(
          dir.existsSync() ? dir.listSync() : const <FileSystemEntity>[],
          isEmpty,
          reason: 'a failed fetch must not leave a cache entry',
        );
      },
    );

    test(
      'a non-image body is refused even with an image content type',
      () async {
        // The header is chosen by the same host that chose the body, so magic
        // bytes are what is checked. An HTML error page saved as an avatar would
        // never render.
        final ({http.Client client, List<Uri> requests}) recorder =
            recordingClient(
              (_) => http.Response(
                '<html>nope</html>',
                200,
                headers: <String, String>{'content-type': 'image/png'},
              ),
            );
        expect(
          await cacheWith(
            recorder.client,
          ).load('https://cdn.example.test/a.png'),
          isNull,
        );
      },
    );

    test('an oversized body is refused', () async {
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient(
            (_) => http.Response.bytes(
              png(HttpAvatarImageCache.maxBytes + 1),
              200,
            ),
          );
      expect(
        await cacheWith(recorder.client).load('https://cdn.example.test/a.png'),
        isNull,
      );
    });

    test('an empty body is refused', () async {
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient((_) => http.Response.bytes(const <int>[], 200));
      expect(
        await cacheWith(recorder.client).load('https://cdn.example.test/a.png'),
        isNull,
      );
    });

    test('a transport failure yields null rather than throwing', () async {
      final http.Client client = MockClient(
        (http.Request request) async => throw const SocketException('offline'),
      );
      // Offline is the ordinary case for a local-first app; it must not surface
      // as an error.
      expect(
        await cacheWith(client).load('https://cdn.example.test/a.png'),
        isNull,
      );
    });
  });

  group('accepted image types', () {
    for (final (String name, List<int> magic) in <(String, List<int>)>[
      ('JPEG', <int>[0xFF, 0xD8, 0xFF]),
      ('PNG', <int>[0x89, 0x50, 0x4E, 0x47]),
      ('GIF', <int>[0x47, 0x49, 0x46]),
      ('WebP/RIFF', <int>[0x52, 0x49, 0x46, 0x46]),
    ]) {
      test('$name is accepted', () async {
        final ({http.Client client, List<Uri> requests}) recorder =
            recordingClient(
              (_) => http.Response.bytes(
                Uint8List.fromList(<int>[...magic, ...List<int>.filled(32, 0)]),
                200,
              ),
            );
        expect(
          await cacheWith(recorder.client).load('https://cdn.example.test/a'),
          isNotNull,
        );
      });
    }
  });

  group('the cache file name', () {
    test('is a hash, not the URL', () async {
      final ({http.Client client, List<Uri> requests}) recorder =
          recordingClient((_) => http.Response.bytes(png(), 200));
      await cacheWith(
        recorder.client,
      ).load('https://cdn.example.test/user-1234/avatar.png?token=abc');

      final List<FileSystemEntity> files = Directory(
        '${root.path}/avatars',
      ).listSync();
      expect(files, hasLength(1));
      final String name = files.single.path.split('/').last;
      // 64 hex characters: a SHA-256 digest. Also means the directory listing
      // does not disclose which account's avatar is cached.
      expect(name, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(name, isNot(contains('user-1234')));
      expect(name, isNot(contains('token')));
    });
  });
}
