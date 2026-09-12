/// The Supabase Storage implementation of [AttachmentBlobTransport]
/// (R-NOTE-006, ADR-0008 as amended).
///
/// The only adapter that talks to the object store, matching how the rest of sync
/// is built: hand-rolled `package:http` against the REST surface, no Supabase SDK.
///
/// ## The object path is owner-scoped, and that is load-bearing
///
/// Every object lives at `<remote_profile_id>/<attachment_id>`. Migration 0011's
/// row-level security reads the FIRST path segment and requires it to be a remote
/// profile owned by `auth.uid()`, so the path is not a naming convention — it is
/// the authorization check. A flat path, or one keyed on anything else, is refused
/// by the server rather than quietly stored in the wrong place.
///
/// That is also why an unlinked session cannot transfer: with no remote profile
/// there is no owner segment to address, and inventing one would be a request the
/// server must reject.
///
/// ## Status codes are mapped, not trusted
///
/// A 404 on download means "not uploaded yet", which is the normal window between
/// a metadata row arriving and its bytes following — so it returns null rather than
/// throwing. A 413 is the size ceiling and is deliberately *not* retryable. Every
/// other non-success maps to a retryable network failure, because from here a 500
/// and a dropped connection are the same thing.
library;

import 'dart:typed_data';

import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/notes/application/attachments/attachment_transport_session.dart';
import 'package:http/http.dart' as http;

/// Moves attachment ciphertext to and from the `forge-attachments` bucket.
final class SupabaseAttachmentBlobTransport implements AttachmentBlobTransport {
  SupabaseAttachmentBlobTransport({
    required this.baseUrl,
    required this.anonKey,
    required this.session,
    http.Client? client,
    this.maxObjectBytes = _defaultMaxObjectBytes,
  }) : _client = client ?? http.Client();

  /// The bucket's own `file_size_limit`, set by migration 0011. Mirrored here so
  /// an oversized upload fails locally with a nameable reason instead of after
  /// transferring most of the file and receiving a server error.
  static const int _defaultMaxObjectBytes = 50 * 1024 * 1024;

  /// The bucket name sanctioned by ADR-0008. Any other `forge-*` bucket is
  /// refused by migration 0003's narrowed guard.
  static const String bucket = 'forge-attachments';

  final Uri baseUrl;
  final String anonKey;
  final AttachmentTransportSession session;
  final http.Client _client;

  @override
  final int maxObjectBytes;

  @override
  Future<bool> exists(String attachmentId) async {
    // A HEAD, because this is the "have I uploaded this" oracle for the derived
    // work list and the answer must come from the store rather than local state.
    final http.Response response = await _send(
      'HEAD',
      attachmentId,
      expectBody: false,
    );
    if (response.statusCode == 404) {
      return false;
    }
    _requireSuccess(response.statusCode);
    return true;
  }

  @override
  Future<void> upload(String attachmentId, Uint8List ciphertext) async {
    if (ciphertext.length > maxObjectBytes) {
      throw const AttachmentTransferException(
        AttachmentTransferFailure.tooLarge,
      );
    }
    // `x-upsert` so a retry after a lost acknowledgement replaces rather than
    // conflicting. The content is addressed by attachment id and is immutable in
    // practice, so replacing is always the right outcome.
    final http.Response response = await _send(
      'POST',
      attachmentId,
      body: ciphertext,
      extraHeaders: const <String, String>{
        'x-upsert': 'true',
        // The bucket only accepts this type (migration 0011), and the blob is
        // opaque ciphertext, so declaring anything else would be a lie the server
        // rejects.
        'Content-Type': 'application/octet-stream',
      },
    );
    _requireSuccess(response.statusCode);
  }

  @override
  Future<Uint8List?> download(String attachmentId) async {
    final http.Response response = await _send('GET', attachmentId);
    if (response.statusCode == 404) {
      // Metadata arrived before its bytes. Not a failure.
      return null;
    }
    _requireSuccess(response.statusCode);
    return response.bodyBytes;
  }

  @override
  Future<void> remove(String attachmentId) async {
    final http.Response response = await _send('DELETE', attachmentId);
    if (response.statusCode == 404) {
      // Already gone is success: removal is idempotent so a replayed pass is a
      // no-op rather than an error.
      return;
    }
    _requireSuccess(response.statusCode);
  }

  /// Builds and sends one request, or throws a classified transfer failure.
  Future<http.Response> _send(
    String method,
    String attachmentId, {
    Uint8List? body,
    Map<String, String> extraHeaders = const <String, String>{},
    bool expectBody = true,
  }) async {
    final String? token = session.accessToken;
    final String? owner = session.ownerPathSegment;
    if (token == null || token.isEmpty || owner == null || owner.isEmpty) {
      // No owner segment means no addressable path, and no token means the
      // server would refuse anyway. Reported as unusable rather than network so
      // the queue does not retry a state only sign-in can change.
      throw const AttachmentTransferException(
        AttachmentTransferFailure.unusable,
      );
    }

    final Uri uri = baseUrl.resolve(
      '/storage/v1/object/$bucket/$owner/$attachmentId',
    );
    final http.Request request = http.Request(method, uri)
      ..headers.addAll(<String, String>{
        'apikey': anonKey,
        'Authorization': 'Bearer $token',
        ...extraHeaders,
      });
    if (body != null) {
      request.bodyBytes = body;
    }

    try {
      final http.StreamedResponse streamed = await _client.send(request);
      // A HEAD carries no body; reading one would hang on some clients.
      return expectBody
          ? await http.Response.fromStream(streamed)
          : http.Response('', streamed.statusCode, headers: streamed.headers);
    } on AttachmentTransferException {
      rethrow;
    } on Object {
      // Never carries the underlying message: a transport error can embed a URL,
      // and the object path contains the account's remote profile id.
      throw const AttachmentTransferException(
        AttachmentTransferFailure.network,
      );
    }
  }

  void _requireSuccess(int statusCode) {
    if (statusCode >= 200 && statusCode < 300) {
      return;
    }
    if (statusCode == 413) {
      // The size ceiling. Not retryable: the file cannot become smaller.
      throw const AttachmentTransferException(
        AttachmentTransferFailure.tooLarge,
      );
    }
    if (statusCode == 401 || statusCode == 403) {
      // Either the token expired or row-level security refused the owner path.
      // Both need a state change rather than a retry.
      throw const AttachmentTransferException(
        AttachmentTransferFailure.unusable,
      );
    }
    // Everything else — 5xx, 429, a proxy error — is indistinguishable from a
    // dropped connection from here, and all of them are worth retrying.
    throw const AttachmentTransferException(AttachmentTransferFailure.network);
  }

  /// Releases the HTTP client when this transport owns one.
  void close() => _client.close();
}
