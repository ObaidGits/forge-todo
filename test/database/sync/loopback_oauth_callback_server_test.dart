import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/infrastructure/loopback_oauth_callback_server.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-LOOPBACK-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.10'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-001'),
    RequirementId('NFR-SEC-002'),
  ],
);

/// Backend coverage for the desktop loopback OAuth redirect (R-SYNC-001,
/// RFC 8252 §7.3).
///
/// Two groups of properties matter here, and they pull in opposite directions:
///
///  * **The browser must finish loading.** That is the whole reason this exists —
///    a custom-scheme redirect leaves the tab spinning with nothing to render.
///    So a real HTTP response with real HTML is asserted, not just that the URL
///    was delivered.
///  * **The socket must be as small a target as possible.** It is loopback-only,
///    single-use, closed immediately, and refuses anything that is not the
///    redirect. Each of those is asserted, because "it works" and "it is safe to
///    open a port" are different claims.
void main() {
  final List<LoopbackOAuthCallbackServer> servers =
      <LoopbackOAuthCallbackServer>[];

  LoopbackOAuthCallbackServer server({
    List<int>? ports,
    Duration deadline = const Duration(minutes: 5),
  }) {
    final LoopbackOAuthCallbackServer created = LoopbackOAuthCallbackServer(
      // A distinct high range from the production ports so a test never fights a
      // running app for a socket.
      ports: ports ?? <int>[24101, 24102, 24103],
      deadline: deadline,
    );
    servers.add(created);
    return created;
  }

  tearDown(() async {
    for (final LoopbackOAuthCallbackServer s in servers) {
      await s.dispose();
    }
    servers.clear();
  });

  Future<HttpClientResponse> get(String url) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.getUrl(Uri.parse(url));
      return await request.close();
    } finally {
      client.close();
    }
  }

  group('the browser gets a real page', () {
    testWithEvidence(
      _evidence('001'),
      'a successful callback answers 200 with HTML the tab can render',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();
        expect(redirect, isNotNull);

        final HttpClientResponse response = await get('$redirect?code=abc123');

        // The defect being fixed is a tab that never finishes loading. A 200 with
        // a content-typed body is what makes it finish.
        expect(response.statusCode, 200);
        expect(response.headers.contentType?.mimeType, 'text/html');
        final String body = await response
            .transform(systemEncoding.decoder)
            .join();
        expect(body, contains('Signed in'));
        expect(body, contains('close this tab'));
      },
    );

    testWithEvidence(
      _evidence('002'),
      'a provider error answers 200 and says nothing was changed',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();

        final HttpClientResponse response = await get(
          '$redirect?error=access_denied',
        );

        expect(response.statusCode, 200);
        final String body = await response
            .transform(systemEncoding.decoder)
            .join();
        expect(body, contains('not completed'));
        // Export/sign-in failure is non-destructive; saying so stops the user
        // wondering whether a failed sign-in touched their data.
        expect(body, contains('Nothing on this device was changed'));
      },
    );

    testWithEvidence(
      _evidence('003'),
      'the page never echoes the authorization code',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();

        final HttpClientResponse response = await get(
          '$redirect?code=super-secret-code',
        );
        final String body = await response
            .transform(systemEncoding.decoder)
            .join();

        // Reflecting the code into the page would put a live credential into the
        // rendered DOM and the browser's view-source/history.
        expect(body, isNot(contains('super-secret-code')));
      },
    );

    testWithEvidence(
      _evidence('004'),
      'the response forbids caching and referrer leakage',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();

        final HttpClientResponse response = await get('$redirect?code=abc');

        expect(response.headers.value('cache-control'), 'no-store');
        expect(response.headers.value('referrer-policy'), 'no-referrer');
        expect(response.headers.value('x-content-type-options'), 'nosniff');
      },
    );
  });

  group('the callback URL reaches the auth flow', () {
    testWithEvidence(
      _evidence('005'),
      'the delivered URI is absolute and carries the query verbatim',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();
        // Captured before the request: delivering a callback closes the listener,
        // so `boundPort` is already null by the time the URI arrives.
        final int port = s.boundPort!;
        final Future<Uri> delivered = s.callbacks.first;

        await get('$redirect?code=abc123&state=xyz');

        final Uri uri = await delivered;
        // Absolute, with the bound host and port: the auth machine matches the
        // redirect target byte for byte against its allowlist, and a
        // path-relative URI would canonicalize to something it rejects.
        expect(uri.scheme, 'http');
        expect(uri.host, '127.0.0.1');
        expect(uri.port, port);
        expect(uri.path, kForgeLoopbackCallbackPath);
        expect(uri.queryParameters['code'], 'abc123');
        expect(uri.queryParameters['state'], 'xyz');
      },
    );

    testWithEvidence(
      _evidence('006'),
      'initialCallback is always null on this transport',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        // Unlike a deep link, a loopback callback cannot predate the process that
        // listens for it, so there is no cold-start case to handle.
        expect(await s.initialCallback(), isNull);
      },
    );
  });

  group('the socket is a minimal target', () {
    testWithEvidence(
      _evidence('007'),
      'it binds loopback only, not a routable address',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();
        expect(redirect, startsWith('http://127.0.0.1:'));

        // Bound to 127.0.0.1, so a connection to a non-loopback local address
        // must be refused. Nothing off the host can reach this port.
        final List<NetworkInterface> interfaces = await NetworkInterface.list(
          includeLoopback: false,
          type: InternetAddressType.IPv4,
        );
        if (interfaces.isEmpty || interfaces.first.addresses.isEmpty) {
          return; // No routable IPv4 on this host; nothing to prove against.
        }
        final String routable = interfaces.first.addresses.first.address;
        await expectLater(
          get(
            'http://$routable:${s.boundPort}$kForgeLoopbackCallbackPath?code=x',
          ),
          throwsA(isA<SocketException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('008'),
      'it serves exactly one callback and then stops listening',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();
        final int port = s.boundPort!;

        await get('$redirect?code=first');
        // Closed immediately, so a replayed request cannot reach the auth machine
        // through this transport a second time.
        expect(s.boundPort, isNull);
        await expectLater(
          get('http://127.0.0.1:$port$kForgeLoopbackCallbackPath?code=second'),
          throwsA(isA<SocketException>()),
        );
      },
    );

    testWithEvidence(
      _evidence('009'),
      'a wrong path is refused and delivers nothing',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        await s.start();
        final int port = s.boundPort!;
        Uri? delivered;
        final StreamSubscription<Uri> sub = s.callbacks.listen(
          (Uri uri) => delivered = uri,
        );
        addTearDown(sub.cancel);

        final HttpClientResponse response = await get(
          'http://127.0.0.1:$port/admin?code=abc',
        );

        expect(response.statusCode, 404);
        await response.drain<void>();
        await pumpEventQueue();
        expect(
          delivered,
          isNull,
          reason: 'this port is not a general-purpose local endpoint',
        );
        // Still listening: a stray request must not consume the one real callback.
        expect(s.boundPort, port);
      },
    );

    testWithEvidence(
      _evidence('010'),
      'a request with no code or error is refused',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();
        Uri? delivered;
        final StreamSubscription<Uri> sub = s.callbacks.listen(
          (Uri uri) => delivered = uri,
        );
        addTearDown(sub.cancel);

        final HttpClientResponse response = await get(redirect!);

        expect(response.statusCode, 404);
        await response.drain<void>();
        await pumpEventQueue();
        expect(delivered, isNull);
      },
    );

    testWithEvidence(
      _evidence('011'),
      'the listener closes itself when the deadline passes',
      () async {
        final LoopbackOAuthCallbackServer s = server(
          deadline: const Duration(milliseconds: 50),
        );
        await s.start();
        expect(s.boundPort, isNotNull);

        // An abandoned sign-in must not leave a socket open for the life of the
        // process.
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(s.boundPort, isNull);
      },
    );
  });

  group('port selection', () {
    testWithEvidence(
      _evidence('012'),
      'an occupied port falls through to the next candidate',
      () async {
        final HttpServer squatter = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          24101,
        );
        addTearDown(() => squatter.close(force: true));

        final LoopbackOAuthCallbackServer s = server();
        final String? redirect = await s.start();

        // One unrelated process holding a port must not block sign-in entirely.
        expect(s.boundPort, 24102);
        expect(redirect, 'http://127.0.0.1:24102$kForgeLoopbackCallbackPath');
      },
    );

    testWithEvidence(
      _evidence('013'),
      'start returns null when every candidate is occupied',
      () async {
        final List<HttpServer> squatters = <HttpServer>[
          for (final int port in <int>[24201, 24202])
            await HttpServer.bind(InternetAddress.loopbackIPv4, port),
        ];
        addTearDown(() async {
          for (final HttpServer squatter in squatters) {
            await squatter.close(force: true);
          }
        });

        final LoopbackOAuthCallbackServer s = server(
          ports: <int>[24201, 24202],
        );

        // Null rather than an ephemeral fallback: an unregistered redirect would
        // be refused by the provider anyway, so the caller must surface a real
        // error instead of sending the user to Google for nothing.
        expect(await s.start(), isNull);
        expect(s.boundPort, isNull);
      },
    );

    testWithEvidence(
      _evidence('014'),
      'start is idempotent and does not open a second socket',
      () async {
        final LoopbackOAuthCallbackServer s = server();
        final String? first = await s.start();
        final String? second = await s.start();
        expect(second, first);
        expect(s.boundPort, 24101);
      },
    );
  });

  group('the registered redirect set', () {
    test('every candidate port has a redirect URI', () {
      expect(
        forgeLoopbackRedirectUris.length,
        kForgeLoopbackPorts.length,
        reason: 'each candidate port must be registrable in the allowlist',
      );
      for (final int port in kForgeLoopbackPorts) {
        expect(
          forgeLoopbackRedirectUris,
          contains('http://127.0.0.1:$port$kForgeLoopbackCallbackPath'),
        );
      }
    });

    test('the ports sit below the Linux ephemeral range', () {
      // Above 32768 an unrelated outgoing socket could randomly hold the port,
      // which would look like an intermittent sign-in failure.
      for (final int port in kForgeLoopbackPorts) {
        expect(port, lessThan(32768));
        expect(port, greaterThan(1023), reason: 'must not need root to bind');
      }
    });

    test('loopback is used on desktop only', () {
      // Mobile keeps the custom scheme: the OS returns to the app, so there is no
      // orphaned tab, and a listening socket would be surface with no benefit.
      expect(
        forgeUsesLoopbackRedirect,
        Platform.isLinux || Platform.isWindows || Platform.isMacOS,
      );
    });
  });
}
