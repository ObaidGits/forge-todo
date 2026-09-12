/// Seals and opens the content-bearing values of sync operations
/// (R-SYNC-002, R-SYNC-004, R-SYNC-007).
///
/// This sits between the replication manifest and the transport. The manifest has
/// already decided *which fields cross the wire*; the sealer decides *which of
/// those values the server may read*, and replaces the rest with
/// [SyncContentEnvelope]s.
///
/// ## What survives sealing, and why the merge still works
///
/// Only payload **values** are sealed. Field **names**, entity ids, operation
/// kinds, ordering and the per-field version metadata all stay legible, which is
/// precisely the set `R-SYNC-004`'s disjoint-field merge consumes: two devices
/// that changed different field names still merge server-side without either
/// value being read, and a same-field collision is still resolved by the
/// deterministic version policy. A losing value is still preserved in the durable
/// server-side conflict artifact exactly as required — as ciphertext the client
/// decrypts to present the choice.
///
/// `changedFields` is deliberately left in the clear. Sealing it would break
/// disjoint-field merge outright, since the server would no longer know which
/// fields a patch touched and every concurrent edit would have to be treated as a
/// same-field conflict. The cost is honest and disclosed: the operator learns
/// *which* fields changed, never *what* they became.
///
/// ## Fail-closed on the way in
///
/// [openOperation] throws rather than degrading when a sealed value cannot be
/// opened. A silent fallback to "treat the envelope as plaintext" would write a
/// JSON envelope into a domain field and corrupt the local database — strictly
/// worse than refusing the page and surfacing a conflict the user can act on.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:forge/features/sync/domain/crypto/content_field_policy.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_envelope.dart';
import 'package:forge/features/sync/domain/semantic_group.dart';

/// Raised when an operation cannot be sealed or opened. Distinct from
/// [SyncContentCipherException] so a caller can tell "this payload is not
/// sealable" from "this ciphertext did not authenticate".
final class SyncContentSealerException implements Exception {
  const SyncContentSealerException(this.reason);

  final String reason;

  @override
  String toString() => 'SyncContentSealerException: $reason';
}

/// Seals outbound and opens inbound sync operation payloads.
final class SyncContentSealer {
  const SyncContentSealer({required this.cipher, required this.key});

  final SyncContentCipher cipher;
  final SyncContentKey key;

  /// Seals every content-bearing value in [operation]'s payload.
  ///
  /// A delete carries no payload, so it passes through untouched — a tombstone
  /// reveals only that an id was deleted, which the server must know to apply it.
  SyncOperation sealOperation(SyncOperation operation) {
    if (operation.kind == SyncOperationKind.delete) {
      return operation;
    }
    return _rebuild(
      operation,
      _sealPayload(
        entityType: operation.entityType,
        entityId: operation.entityId,
        payload: operation.payload,
      ),
    );
  }

  /// Opens every sealed value in [operation]'s payload.
  SyncOperation openOperation(SyncOperation operation) {
    if (operation.kind == SyncOperationKind.delete) {
      return operation;
    }
    return _rebuild(
      operation,
      _openPayload(
        entityType: operation.entityType,
        entityId: operation.entityId,
        payload: operation.payload,
      ),
    );
  }

  /// Seals every operation in [group], preserving group structure exactly.
  SemanticGroup sealGroup(SemanticGroup group) => SemanticGroup(
    groupId: group.groupId,
    snapshotEpoch: group.snapshotEpoch,
    operations: group.operations.map(sealOperation).toList(growable: false),
  );

  /// Opens every operation in [group].
  SemanticGroup openGroup(SemanticGroup group) => SemanticGroup(
    groupId: group.groupId,
    snapshotEpoch: group.snapshotEpoch,
    operations: group.operations.map(openOperation).toList(growable: false),
  );

  Map<String, Object?> _sealPayload({
    required String entityType,
    required String entityId,
    required Map<String, Object?> payload,
  }) {
    if (payload.containsKey(SyncContentEnvelope.sentinelKey)) {
      // A payload that already carries the reserved key is either double-sealed
      // or crafted. Either way, refusing is the only safe answer: sealing it
      // again would produce an envelope indistinguishable from a nested one.
      throw const SyncContentSealerException(
        'Payload already contains the reserved sealed-value key.',
      );
    }
    final Map<String, Object?> out = <String, Object?>{};
    for (final MapEntry<String, Object?> entry in payload.entries) {
      if (ContentFieldPolicy.isStructural(entry.key)) {
        out[entry.key] = entry.value;
        continue;
      }
      if (entry.value == null) {
        // A null carries no content, and sealing it would hide the difference
        // between "cleared" and "unchanged" from the applier while still leaking
        // that the field was touched via changedFields. Left as a plain null.
        out[entry.key] = null;
        continue;
      }
      out[entry.key] = _seal(
        entityType: entityType,
        entityId: entityId,
        field: entry.key,
        // The null case returned above, so the value is non-null here; the local
        // narrows it for the sealer's non-nullable parameter.
        value: entry.value!,
      ).toJson();
    }
    return out;
  }

  Map<String, Object?> _openPayload({
    required String entityType,
    required String entityId,
    required Map<String, Object?> payload,
  }) {
    final Map<String, Object?> out = <String, Object?>{};
    for (final MapEntry<String, Object?> entry in payload.entries) {
      if (!SyncContentEnvelope.isEnvelope(entry.value)) {
        if (ContentFieldPolicy.isSealed(entry.key) && entry.value != null) {
          // A content field arriving in the clear means either a downgrade
          // attempt or a peer that is not sealing. Accepting it would let an
          // operator inject readable content into an account that believes it is
          // sealed, so it is refused.
          throw SyncContentSealerException(
            'Content field "$entry.key" arrived unsealed on $entityType '
            '$entityId. Refusing a downgrade to plaintext.',
          );
        }
        out[entry.key] = entry.value;
        continue;
      }
      out[entry.key] = _open(
        entityType: entityType,
        entityId: entityId,
        field: entry.key,
        envelope: SyncContentEnvelope.fromJson(entry.value),
      );
    }
    return out;
  }

  SyncContentEnvelope _seal({
    required String entityType,
    required String entityId,
    required String field,
    required Object value,
  }) {
    // The value is wrapped before encoding so its JSON *type* survives the round
    // trip. Encoding the bare value would turn the int 5 and the string "5" into
    // the same bytes, and the applier would then write the wrong type into a
    // typed column.
    final List<int> plaintext = utf8.encode(
      jsonEncode(<String, Object?>{'v': value}),
    );
    final ({Uint8List nonce, Uint8List ciphertext}) sealed = cipher.seal(
      key: key,
      plaintext: plaintext,
      associatedData: SyncContentEnvelope.associatedData(
        entityType: entityType,
        entityId: entityId,
        field: field,
        envelopeVersion: SyncContentEnvelope.currentVersion,
      ),
    );
    return SyncContentEnvelope(
      algorithm: SyncContentEnvelope.algorithmA256Gcm,
      keyId: key.keyId,
      nonce: _b64(sealed.nonce),
      ciphertext: _b64(sealed.ciphertext),
    );
  }

  Object? _open({
    required String entityType,
    required String entityId,
    required String field,
    required SyncContentEnvelope envelope,
  }) {
    if (envelope.keyId != key.keyId) {
      throw SyncContentSealerException(
        'Sealed value on $entityType $entityId field "$field" was sealed with '
        'key ${envelope.keyId}, which this device does not hold.',
      );
    }
    final Uint8List plaintext = cipher.open(
      key: key,
      nonce: _unb64(envelope.nonce),
      ciphertext: _unb64(envelope.ciphertext),
      associatedData: SyncContentEnvelope.associatedData(
        entityType: entityType,
        entityId: entityId,
        field: field,
        envelopeVersion: envelope.version,
      ),
    );
    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(plaintext));
    } on FormatException {
      throw const SyncContentSealerException(
        'Opened sealed value is not valid JSON.',
      );
    }
    if (decoded is! Map<String, Object?> || !decoded.containsKey('v')) {
      throw const SyncContentSealerException(
        'Opened sealed value is not a typed value wrapper.',
      );
    }
    return decoded['v'];
  }

  SyncOperation _rebuild(
    SyncOperation operation,
    Map<String, Object?> payload,
  ) => SyncOperation(
    operationId: operation.operationId,
    index: operation.index,
    entityType: operation.entityType,
    entityId: operation.entityId,
    kind: operation.kind,
    payload: payload,
    parentEntityId: operation.parentEntityId,
    baseRowVersion: operation.baseRowVersion,
    baseFieldVersions: operation.baseFieldVersions,
    // Left in the clear: sealing the changed-field NAMES would break
    // disjoint-field merge, since the server could no longer tell which
    // fields a patch touched (R-SYNC-004).
    changedFields: operation.changedFields,
    clientRevision: operation.clientRevision,
    // Preserved through sealing: dropping it here would silently return the whole
    // account to arrival-order conflict resolution the moment sealing is enabled.
    editedAtUtcMicros: operation.editedAtUtcMicros,
  );

  /// base64url without padding, so an envelope stays URL- and JSON-safe.
  static String _b64(List<int> bytes) =>
      base64Url.encode(bytes).replaceAll('=', '');

  static Uint8List _unb64(String value) {
    // Restore the padding base64Url.decode requires.
    final int remainder = value.length % 4;
    final String padded = remainder == 0
        ? value
        : value + '=' * (4 - remainder);
    try {
      return base64Url.decode(padded);
    } on FormatException {
      throw const SyncContentSealerException(
        'Sealed value is not valid base64url.',
      );
    }
  }
}
