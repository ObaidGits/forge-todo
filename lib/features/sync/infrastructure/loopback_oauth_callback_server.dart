/// A single-use loopback HTTP listener that receives the OAuth redirect on
/// desktop (RFC 8252 §7.3, R-SYNC-001).
///
/// ## Why this exists
///
/// The custom-scheme redirect (`forge://auth/callback`) works — the OS hands the
/// URL to the app and sign-in completes — but the browser is left on a navigation
/// it cannot render, so the tab spins forever. The user is given no confirmation
/// and reasonably assumes it failed.
///
/// A loopback redirect fixes that at the source: the browser lands on a URL the
/// app itself answers, so it receives a real page saying the sign-in is done and
/// the tab finishes loading. This is the redirect type RFC 8252 recommends for
/// native desktop apps, for exactly this reason.
///
/// ## Security posture
///
/// Opening a listening socket inside the app is real attack surface, so it is
/// deliberately as small as possible:
///
///  * bound to `127.0.0.1` **only** — never `0.0.0.0`, so nothing off-host can
///    reach it, and it is not visible on the LAN;
///  * started **on demand** when a sign-in begins and closed as soon as the
///    callback arrives, is refused, or the deadline passes. It is not a
///    background service and it is not listening while the app merely runs;
///  * answers exactly **one** callback. The first accepted request closes the
///    server, so a replayed request cannot reach the auth machine twice;
///  * serves a fixed, self-contained HTML page. No user content, no reflected
///    query parameters — the authorization code is never echoed back into the
///    page where the browser would keep it in history;
///  * any other path, method, or a request with no `code`/`error` gets 404 and
///    does **not** emit. The URL is not a general-purpose local endpoint.
///
/// PKCE, `state`, `nonce`, and one-use receipt checks are unchanged: they still
/// happen in the auth state machine after this delivers the URL. This class only
/// changes *how the URL arrives*.
library;

import 'dart:async';
import 'dart:io';

import 'package:forge/features/sync/application/auth/auth_ports.dart';

/// The loopback ports Forge will try, in order.
///
/// A fixed set rather than an ephemeral port because the redirect URL has to be
/// registered in the provider's redirect allowlist ahead of time, and a port that
/// changes every run cannot be registered. Three are offered so a single occupied
/// port does not block sign-in entirely.
///
/// Chosen below Linux's default ephemeral range (32768–60999) so an unrelated
/// outgoing socket cannot randomly be holding one, and outside the well-known
/// ranges to avoid colliding with a development server.
const List<int> kForgeLoopbackPorts = <int>[21937, 21938, 21939];

/// The path the redirect lands on. Kept identical in shape to the custom-scheme
/// callback so the two are recognisably the same endpoint.
const String kForgeLoopbackCallbackPath = '/auth/callback';

/// The redirect URI for [port].
String forgeLoopbackRedirectUri(int port) =>
    'http://127.0.0.1:$port$kForgeLoopbackCallbackPath';

/// Every loopback redirect URI Forge may use, for the app-side exact allowlist
/// and for the provider dashboard.
List<String> get forgeLoopbackRedirectUris => <String>[
  for (final int port in kForgeLoopbackPorts) forgeLoopbackRedirectUri(port),
];

/// Whether this platform uses the loopback redirect.
///
/// Desktop only. Mobile keeps the custom scheme: the OS switches back to the app,
/// so the orphaned-tab problem is not visible there, and a listening socket on a
/// phone is surface with no benefit.
bool get forgeUsesLoopbackRedirect =>
    Platform.isLinux || Platform.isWindows || Platform.isMacOS;

/// Receives the OAuth redirect on a loopback port.
///
/// Implements [OAuthCallbackSource] so it drops into the existing sign-in flow
/// unchanged. [initialCallback] always returns null: a loopback redirect cannot
/// arrive before the process is running, unlike a cold-start deep link.
final class LoopbackOAuthCallbackServer implements OAuthCallbackSource {
  LoopbackOAuthCallbackServer({
    List<int> ports = kForgeLoopbackPorts,
    this.deadline = const Duration(minutes: 5),
  }) : _ports = List<int>.unmodifiable(ports);

  final List<int> _ports;

  /// How long the listener waits before giving up.
  ///
  /// Bounded so an abandoned sign-in cannot leave a socket open for the life of
  /// the process. Generous enough for a user who has to find a password manager
  /// or complete two-factor.
  final Duration deadline;

  final StreamController<Uri> _callbacks = StreamController<Uri>.broadcast();

  HttpServer? _server;
  Timer? _deadlineTimer;

  /// The port currently bound, or null when not listening.
  int? get boundPort => _server?.port;

  /// The redirect URI to send the provider, or null when not listening.
  String? get redirectUri {
    final int? port = boundPort;
    return port == null ? null : forgeLoopbackRedirectUri(port);
  }

  @override
  Stream<Uri> get callbacks => _callbacks.stream;

  /// Never used on this transport: a loopback callback cannot predate the process
  /// that listens for it.
  @override
  Future<Uri?> initialCallback() async => null;

  /// Binds the first available port and begins listening.
  ///
  /// Returns the redirect URI to hand the provider, or null when every port is
  /// occupied — in which case the caller must surface a real error rather than
  /// fall back to an unregistered port, because an unregistered redirect would be
  /// refused by the provider anyway.
  ///
  /// Idempotent: calling it while already listening returns the existing URI
  /// instead of opening a second socket.
  Future<String?> start() async {
    if (_server != null) {
      return redirectUri;
    }
    for (final int port in _ports) {
      try {
        // loopbackIPv4, never anyIPv4: the socket must not be reachable from off
        // the host.
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          port,
        );
        _server = server;
        // Stored and cancelled in _shutdown().
        // ignore: cancel_subscriptions
        server.listen(
          _handle,
          onError: (Object _) => unawaited(_shutdown()),
          cancelOnError: true,
        );
        _deadlineTimer = Timer(deadline, () => unawaited(_shutdown()));
        return redirectUri;
      } on SocketException {
        // Port taken; try the next one.
        continue;
      }
    }
    return null;
  }

  Future<void> _handle(HttpRequest request) async {
    final Uri uri = request.uri;
    final bool isCallback =
        request.method == 'GET' &&
        uri.path == kForgeLoopbackCallbackPath &&
        (uri.queryParameters.containsKey('code') ||
            uri.queryParameters.containsKey('error') ||
            uri.queryParameters.containsKey('error_code') ||
            uri.queryParameters.containsKey('error_description'));

    if (!isCallback) {
      // Not the redirect. Refused without emitting, so this port cannot be used
      // as a general local endpoint or to inject a forged callback shape.
      await _respond(request, HttpStatus.notFound, _notFoundHtml);
      return;
    }

    final bool failed =
        uri.queryParameters.containsKey('error') ||
        uri.queryParameters.containsKey('error_code');
    await _respond(
      request,
      HttpStatus.ok,
      failed ? _failureHtml : _successHtml,
    );

    // Rebuilt with the loopback host and port so the redirect target matches the
    // registered allowlist entry byte for byte. `request.uri` is path-relative,
    // so it would otherwise canonicalize to a schemeless value the exact
    // allowlist rejects.
    final Uri absolute = uri.replace(
      scheme: 'http',
      host: '127.0.0.1',
      port: _server?.port,
    );
    if (!_callbacks.isClosed) {
      _callbacks.add(absolute);
    }

    // One callback only: close immediately so a replay cannot reach the auth
    // machine a second time through this transport.
    await _shutdown();
  }

  Future<void> _respond(HttpRequest request, int status, String html) async {
    try {
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.html
        // The page is self-contained and must not be cached or indexed; the
        // browser has no reason to keep it.
        ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
        ..headers.set('Referrer-Policy', 'no-referrer')
        ..headers.set('X-Content-Type-Options', 'nosniff')
        ..write(html);
      await request.response.close();
    } on Object {
      // The browser may have already gone away; nothing to recover.
    }
  }

  Future<void> _shutdown() async {
    _deadlineTimer?.cancel();
    _deadlineTimer = null;
    final HttpServer? server = _server;
    _server = null;
    if (server != null) {
      try {
        await server.close(force: true);
      } on Object {
        // Already closed.
      }
    }
  }

  /// Closes the listener and the callback stream. Safe to call more than once.
  Future<void> dispose() async {
    await _shutdown();
    if (!_callbacks.isClosed) {
      await _callbacks.close();
    }
  }
}

/// Shared page chrome. Inline styles only — the page must render with no network
/// access at all, since it is served by the app itself.
String _page({required String title, required String body}) =>
    '<!DOCTYPE html>'
    '<html lang="en"><head>'
    '<meta charset="utf-8">'
    '<meta name="viewport" content="width=device-width,initial-scale=1">'
    '<meta name="robots" content="noindex,nofollow">'
    '<title>$title</title>'
    '</head>'
    '<body style="margin:0;min-height:100vh;display:flex;align-items:center;'
    'justify-content:center;background:#141218;color:#e6e0e9;'
    "font:16px/1.5 system-ui,-apple-system,'Segoe UI',sans-serif\">"
    '<main style="max-width:24rem;padding:2rem;text-align:center">$body</main>'
    '</body></html>';

final String _successHtml = _page(
  title: 'Forge — signed in',
  body:
      '<h1 style="font-size:1.25rem;margin:0 0 .5rem">Signed in</h1>'
      '<p style="margin:0;opacity:.8">You can close this tab and return to '
      'Forge.</p>',
);

final String _failureHtml = _page(
  title: 'Forge — sign-in not completed',
  body:
      '<h1 style="font-size:1.25rem;margin:0 0 .5rem">Sign-in not '
      'completed</h1>'
      '<p style="margin:0;opacity:.8">You can close this tab and try again in '
      'Forge. Nothing on this device was changed.</p>',
);

final String _notFoundHtml = _page(
  title: 'Forge',
  body:
      '<p style="margin:0;opacity:.8">Nothing here. This port only receives '
      "Forge's sign-in redirect.</p>",
);
