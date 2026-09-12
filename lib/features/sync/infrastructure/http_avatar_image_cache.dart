/// The concrete [AvatarImageCache]: one HTTPS fetch per URL, then disk.
///
/// It lives under `features/sync/infrastructure/` because that is where
/// `package:http` is confined. The port it implements is in `core/application`,
/// so `core/ui` can render an avatar without any feature dependency and the
/// composition root binds this implementation.
library;

// Named constructor parameters bind to private fields; the initializing-formal
// form would leak underscored parameter names into the public API.
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:forge/core/domain/avatar_image_cache.dart';
import 'package:http/http.dart' as http;
import 'package:pointycastle/digests/sha256.dart';

/// Fetches an avatar once per URL and serves the bytes from disk afterwards.
final class HttpAvatarImageCache implements AvatarImageCache {
  HttpAvatarImageCache({
    required Directory cacheDirectory,
    http.Client? client,
    Duration retryFailedAfter = const Duration(minutes: 2),
    DateTime Function()? now,
  }) : _cacheDirectory = cacheDirectory,
       _client = client ?? http.Client(),
       _retryFailedAfter = retryFailedAfter,
       _now = now ?? DateTime.now;

  final Directory _cacheDirectory;
  final http.Client _client;

  /// How long a failed lookup is remembered before another attempt is allowed.
  ///
  /// A failure must not be remembered for the whole session. Being offline at the
  /// moment of sign-in, or a single throttled response, would otherwise pin the
  /// account to initials until the app was relaunched — the same "only a restart
  /// fixes it" shape as the missing stream notification in
  /// `DriftAccountAvatarStore`.
  ///
  /// It is not zero either: a genuinely dead URL (a rotated provider link answers
  /// 403 forever) must not be refetched on every rebuild of the chrome.
  final Duration _retryFailedAfter;

  final DateTime Function() _now;

  /// Successful in-memory hits for the current session, so repeated paints of the
  /// chrome do not re-read the file on every rebuild. Only ever holds real bytes.
  final Map<String, Uint8List> _memory = <String, Uint8List>{};

  /// When each URL last failed to resolve, for the bounded negative cache.
  final Map<String, DateTime> _failedAt = <String, DateTime>{};

  /// Ceiling on a cached avatar. An avatar is a small square image; anything
  /// larger is either not an avatar or is a response that should not be written
  /// to disk on the strength of a URL that came from a third party.
  static const int maxBytes = 512 * 1024;

  /// Image types accepted, by leading magic bytes.
  ///
  /// Checked instead of trusting `Content-Type`, because the header is chosen by
  /// the same remote host that chose the body. Only these decode as images in
  /// Flutter, so admitting anything else would write a file that can never render.
  static const List<List<int>> _magics = <List<int>>[
    <int>[0xFF, 0xD8, 0xFF], // JPEG
    <int>[0x89, 0x50, 0x4E, 0x47], // PNG
    <int>[0x47, 0x49, 0x46], // GIF
    <int>[0x52, 0x49, 0x46, 0x46], // RIFF container (WebP)
  ];

  @override
  Future<Uint8List?> load(String? url) async {
    if (url == null || url.isEmpty) {
      return null;
    }
    final Uint8List? hit = _memory[url];
    if (hit != null) {
      return hit;
    }
    final DateTime? failedAt = _failedAt[url];
    if (failedAt != null && _now().difference(failedAt) < _retryFailedAfter) {
      return null;
    }
    final Uint8List? resolved = await _resolve(url);
    if (resolved == null) {
      _failedAt[url] = _now();
      return null;
    }
    _memory[url] = resolved;
    _failedAt.remove(url);
    return resolved;
  }

  Future<Uint8List?> _resolve(String url) async {
    final Uri? uri = Uri.tryParse(url);
    // HTTPS only. The URL originates from the identity provider, but it reaches
    // here through the database, so it is re-checked rather than trusted: an
    // avatar is not worth a cleartext request.
    if (uri == null || !uri.isAbsolute || uri.scheme != 'https') {
      return null;
    }

    final File file = _fileFor(url);
    try {
      if (file.existsSync()) {
        return await file.readAsBytes();
      }
    } on FileSystemException {
      // An unreadable cache entry falls through to a fetch.
    }

    final Uint8List? fetched = await _fetch(uri);
    if (fetched == null) {
      return null;
    }
    try {
      await _cacheDirectory.create(recursive: true);
      // Written to a temp file and renamed: rename is atomic within a
      // filesystem, so an interrupted write can never leave a truncated file
      // that a later run would read as a complete cached avatar.
      final File temp = File('${file.path}.tmp');
      await temp.writeAsBytes(fetched, flush: true);
      await temp.rename(file.path);
    } on FileSystemException {
      // The bytes are still returned for this session; only persistence failed.
    }
    return fetched;
  }

  Future<Uint8List?> _fetch(Uri uri) async {
    try {
      final http.Response response = await _client
          .get(uri)
          .timeout(const Duration(seconds: 10));
      if (response.statusCode < 200 || response.statusCode >= 300) {
        // Includes the expected 403/404 from a rotated or expired provider URL.
        return null;
      }
      final Uint8List body = response.bodyBytes;
      if (body.isEmpty || body.length > maxBytes || !_looksLikeImage(body)) {
        return null;
      }
      return body;
    } on Object {
      // Offline, TLS failure, timeout, malformed response: all "no image".
      return null;
    }
  }

  static bool _looksLikeImage(Uint8List bytes) {
    for (final List<int> magic in _magics) {
      if (bytes.length < magic.length) {
        continue;
      }
      bool matches = true;
      for (int i = 0; i < magic.length; i++) {
        if (bytes[i] != magic[i]) {
          matches = false;
          break;
        }
      }
      if (matches) {
        return true;
      }
    }
    return false;
  }

  /// A content-free, filesystem-safe cache file name.
  ///
  /// The URL is hashed rather than sanitised: a provider URL can carry path
  /// segments, query parameters, and characters that are illegal in filenames, and
  /// a hash sidesteps all of that while keeping one stable file per URL. It also
  /// means the cache directory listing does not disclose which account's avatar is
  /// cached.
  File _fileFor(String url) {
    final Uint8List digest = SHA256Digest().process(
      Uint8List.fromList(utf8.encode(url)),
    );
    final StringBuffer hex = StringBuffer();
    for (final int byte in digest) {
      hex.write(byte.toRadixString(16).padLeft(2, '0'));
    }
    return File('${_cacheDirectory.path}/$hex');
  }
}
