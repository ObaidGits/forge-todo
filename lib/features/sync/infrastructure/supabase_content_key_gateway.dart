/// Publishes and fetches the wrapped-key envelope set over PostgREST
/// (R-SYNC-007).
///
/// This is what makes a **second device** possible. Without it the wrapped content
/// key exists only on the device that enabled sealing, so the recovery code has
/// nothing to unwrap anywhere else and the "two independent recovery paths"
/// promise holds on exactly one machine.
///
/// It mirrors [SupabaseRemoteProfileGateway]: two reviewed `SECURITY DEFINER` RPCs
/// (migration 0006) rather than table writes, so the owner is always derived from
/// `auth.uid()` and never trusted from the client. `package:http` stays behind
/// infrastructure.
///
/// ## What the server is trusted with, and what it is not
///
/// The server stores an opaque blob. Every member of the set is ciphertext under a
/// KEK derived from a secret the server never receives, and the set carries no
/// verifier — so there is nothing an operator can test a passphrase guess against
/// more cheaply than running the full Argon2id derivation.
///
/// The row is still scoped to its owner by row-level security. Not because the blob
/// is readable, but because letting any account fetch any other account's set would
/// hand an attacker an unlimited supply of offline targets. That is enforced in SQL,
/// not here.
library;

// Named constructor parameters bind to private fields; the initializing-formal
// form would leak underscored parameter names into the public API.
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';

import 'package:forge/features/sync/domain/crypto/content_key_ports.dart';
import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:http/http.dart' as http;

final class SupabaseContentKeyGateway implements ContentKeyEnvelopeGateway {
  SupabaseContentKeyGateway({
    required Uri baseUrl,
    required String anonKey,
    required SupabaseSyncSession session,
    http.Client? client,
    String schema = 'forge',
  }) : _baseUrl = baseUrl,
       _anonKey = anonKey,
       _session = session,
       _client = client ?? http.Client(),
       _schema = schema;

  final Uri _baseUrl;
  final String _anonKey;
  final SupabaseSyncSession _session;
  final http.Client _client;
  final String _schema;

  @override
  Future<void> publish(ContentKeyEnvelopeSet envelopes) async {
    await _rpc('put_content_key_envelopes', <String, Object?>{
      // The whole set travels as one opaque document. Splitting it into columns
      // would tempt the server into interpreting parts of it, and there is nothing
      // in it the server has any business reading.
      'p_envelopes': envelopes.encode(),
    });
  }

  @override
  Future<ContentKeyEnvelopeSet?> fetch() async {
    final Map<String, Object?> json = await _rpc(
      'get_content_key_envelopes',
      const <String, Object?>{},
    );
    final Object? raw = json['envelopes'];
    if (raw == null) {
      return null; // the account has never enabled sealing
    }
    if (raw is! String) {
      throw const ContentKeyGatewayException(
        'The backend returned a malformed content key envelope set.',
      );
    }
    // Decoding here rather than in the caller so a corrupt server document fails
    // as a gateway error instead of surfacing later as an unlock failure, which
    // would look to the user like a wrong passphrase.
    try {
      return ContentKeyEnvelopeSet.decode(raw);
    } on ContentKeyWrapException catch (error) {
      throw ContentKeyGatewayException(
        'The stored content key envelope set could not be read: ${error.reason}',
      );
    }
  }

  @override
  Future<void> delete() async {
    await _rpc('delete_content_key_envelopes', const <String, Object?>{});
  }

  Future<Map<String, Object?>> _rpc(
    String fn,
    Map<String, Object?> body,
  ) async {
    final String? token = _session.accessToken;
    if (token == null || token.isEmpty) {
      throw const ContentKeyGatewayException(
        'Not signed in, so the content key envelope set cannot be reached.',
      );
    }
    final Uri uri = _baseUrl.resolve('/rest/v1/rpc/$fn');
    final http.Response response;
    try {
      response = await _client.post(
        uri,
        headers: <String, String>{
          'apikey': _anonKey,
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
          'Content-Profile': _schema,
          'Accept-Profile': _schema,
        },
        body: jsonEncode(body),
      );
    } on Object catch (error) {
      throw ContentKeyGatewayException('Network failure: $error');
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      // The body is not echoed: an error page can contain request context, and
      // this class handles key material adjacent data.
      throw ContentKeyGatewayException(
        'The backend rejected $fn with status ${response.statusCode}.',
      );
    }
    if (response.body.isEmpty) {
      return const <String, Object?>{};
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(response.body);
    } on FormatException {
      throw const ContentKeyGatewayException(
        'The backend returned a non-JSON response.',
      );
    }
    if (decoded is Map<String, Object?>) {
      return decoded;
    }
    // PostgREST returns a single-element array for some RPC shapes.
    if (decoded is List && decoded.length == 1) {
      final Object? first = decoded.first;
      if (first is Map<String, Object?>) {
        return first;
      }
    }
    if (decoded == null) {
      return const <String, Object?>{};
    }
    throw const ContentKeyGatewayException(
      'The backend returned an unexpected response shape.',
    );
  }
}
