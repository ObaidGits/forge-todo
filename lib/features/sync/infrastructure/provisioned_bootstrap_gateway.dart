/// Ordered bootstrap gateway bound to an owner-derived provision result.
///
/// `ensureRemoteProfile` remains the sole provisioning operation. This adapter
/// only consumes its returned owner/profile mapping, snapshots that profile's
/// ordered feed, and exposes it through the existing bootstrap ports
/// (R-SYNC-001, R-SYNC-003, R-SYNC-006; tasks 9.1, 9.2, 9.5).
library;

// Public named constructor parameters intentionally differ from private fields.
// ignore_for_file: prefer_initializing_formals

import 'dart:convert';

import 'package:forge/features/sync/application/bootstrap/bootstrap_ports.dart';
import 'package:forge/features/sync/application/legacy_sync_recovery.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/application/sync_transport.dart';
import 'package:forge/features/sync/domain/bootstrap/link_preview.dart';
import 'package:forge/features/sync/domain/remote_change.dart';
import 'package:forge/features/sync/domain/sync_cursor.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_protocol.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';

/// A redaction-safe failure while preparing an owner-bound bootstrap snapshot.
final class ProvisionedBootstrapException implements Exception {
  const ProvisionedBootstrapException(this.reason);

  final String reason;

  @override
  String toString() => 'ProvisionedBootstrapException: $reason';
}

/// Adapts the ordinary ordered pull transport to [RemoteBootstrapGateway].
///
/// [bindProvision] must be called with the exact result returned by
/// `ensureRemoteProfile`. No requested/profile guess is accepted here.
final class ProvisionedSupabaseBootstrapGateway
    implements RemoteBootstrapGateway {
  ProvisionedSupabaseBootstrapGateway({
    required SupabaseRemoteProfileGateway profileGateway,
    required SyncTransport transport,
    required PullTranslator translator,
    this.maxPages = 64,
  }) : _profileGateway = profileGateway,
       _transport = transport,
       _translator = translator {
    if (maxPages <= 0) {
      throw ArgumentError.value(maxPages, 'maxPages', 'Must be positive.');
    }
  }

  final SupabaseRemoteProfileGateway _profileGateway;
  final SyncTransport _transport;
  final PullTranslator _translator;
  final int maxPages;

  RemoteProfileProvision? _provision;
  List<RemoteChange> _stagedBaseChanges = const <RemoteChange>[];
  SyncCursor? _stagedCursor;

  /// Binds the exact authoritative mapping returned by provisioning.
  ///
  /// Rebinding the same mapping is idempotent. A changed mapping clears any
  /// cached snapshot so data from one account/profile can never seed another.
  void bindProvision(RemoteProfileProvision provision) {
    final RemoteProfileProvision? current = _provision;
    final bool unchanged =
        current?.ownerUserId == provision.ownerUserId &&
        current?.remoteProfileId == provision.remoteProfileId &&
        current?.snapshotEpoch == provision.snapshotEpoch;
    _provision = provision;
    if (!unchanged) {
      _stagedBaseChanges = const <RemoteChange>[];
      _stagedCursor = null;
    }
  }

  /// Remote changes captured at the lookup watermark. A staged-generation
  /// builder consumes this immutable list as its unexposed remote base.
  List<RemoteChange> get stagedBaseChanges => _stagedBaseChanges;

  /// Latest ordered cursor reached while preparing or extending the snapshot.
  SyncCursor get stagedCursor {
    final SyncCursor? cursor = _stagedCursor;
    if (cursor == null) {
      throw const ProvisionedBootstrapException(
        'Remote bootstrap snapshot has not been prepared.',
      );
    }
    return cursor;
  }

  /// Builds a complete owner-bound checkpoint proof from the same ordered
  /// snapshot used by verified bootstrap.
  ///
  /// Starting at sequence zero in the provisioned current epoch proves retained
  /// continuity. A retention/epoch gap throws before a proof is returned, so the
  /// caller can only rewind from a complete inventory.
  Future<LegacyRemoteCheckpointProof> legacyRecoveryProof(
    OwnerUserId owner,
  ) async {
    final RemoteProfileProvision provision = _requireProvision(owner);
    try {
      final RemoteProfileSnapshot? remote = await lookupRemoteProfile(owner);
      if (remote == null) {
        throw const ProvisionedBootstrapException(
          'Legacy recovery requires an existing owner profile.',
        );
      }
      final SyncCursor cursor = stagedCursor;
      return LegacyRemoteCheckpointProof(
        epoch: remote.epoch,
        headServerSeq: cursor.serverSeq.value,
        protocolVersion: remote.digest.protocolVersion,
        minimumSchemaVersion: 1,
        completeFromGenesis: true,
        inventoryFingerprint: remote.digest.rootHash,
        changes: <LegacyRemoteChangeProof>[
          for (final RemoteChange change in stagedBaseChanges)
            LegacyRemoteChangeProof(
              operationId: change.changeId,
              serverSeq: change.serverSeq.value,
              entityType: change.entityType,
            ),
        ],
      );
    } on ProvisionedBootstrapException {
      // Starting at sequence zero is the only rewind proof. A retention gap,
      // changed epoch, or bounded-snapshot failure is therefore evidence for
      // verified bootstrap, not an exception that may leave push unguarded.
      return LegacyRemoteCheckpointProof(
        epoch: provision.snapshotEpoch.value,
        headServerSeq: 0,
        protocolVersion: kSyncProtocolVersion,
        minimumSchemaVersion: 1,
        completeFromGenesis: false,
        inventoryFingerprint: _fnv1a(
          'unproved:${provision.snapshotEpoch.value}',
        ),
        changes: const <LegacyRemoteChangeProof>[],
      );
    }
  }

  @override
  Future<RemoteProfileSnapshot?> lookupRemoteProfile(OwnerUserId owner) async {
    final RemoteProfileProvision provision = _requireProvision(owner);
    final RemoteProfileSummary summary = await _profileGateway
        .remoteProfileSummary();
    if (!summary.exists) {
      throw const ProvisionedBootstrapException(
        'Provisioning returned a profile that the owner summary cannot read.',
      );
    }
    if (summary.snapshotEpoch != provision.snapshotEpoch.value) {
      throw const ProvisionedBootstrapException(
        'Remote profile epoch changed while adoption was being prepared.',
      );
    }

    final SyncCursor start = SyncCursor(
      epoch: provision.snapshotEpoch,
      serverSeq: ServerSeq.zero,
    );
    final _OrderedPullSnapshot snapshot = await _pullFrom(start);
    _stagedBaseChanges = List<RemoteChange>.unmodifiable(snapshot.changes);
    _stagedCursor = snapshot.cursor;

    return RemoteProfileSnapshot(
      remoteProfileId: provision.remoteProfileId,
      ownerUserId: provision.ownerUserId,
      epoch: provision.snapshotEpoch.value,
      watermark: snapshot.cursor.serverSeq.value,
      digest: ManifestDigest(
        protocolVersion: kSyncProtocolVersion,
        entityCount: summary.recordCount,
        rootHash: _snapshotFingerprint(snapshot.changes, snapshot.cursor),
      ),
    );
  }

  @override
  Future<List<RemoteChange>> pullPostWatermark({
    required RemoteProfileId remoteProfileId,
    required int epoch,
    required int watermark,
  }) async {
    final RemoteProfileProvision provision = _requireBoundProvision();
    final SyncCursor cursor = stagedCursor;
    if (remoteProfileId != provision.remoteProfileId ||
        epoch != provision.snapshotEpoch.value ||
        watermark != cursor.serverSeq.value) {
      throw const ProvisionedBootstrapException(
        'Bootstrap watermark does not match the provisioned owner snapshot.',
      );
    }

    final _OrderedPullSnapshot snapshot = await _pullFrom(cursor);
    _stagedCursor = snapshot.cursor;
    return List<RemoteChange>.unmodifiable(snapshot.changes);
  }

  RemoteProfileProvision _requireProvision(OwnerUserId owner) {
    final RemoteProfileProvision provision = _requireBoundProvision();
    if (provision.ownerUserId != owner) {
      throw const ProvisionedBootstrapException(
        'Bootstrap owner differs from the provisioned owner.',
      );
    }
    return provision;
  }

  RemoteProfileProvision _requireBoundProvision() {
    final RemoteProfileProvision? provision = _provision;
    if (provision == null) {
      throw const ProvisionedBootstrapException(
        'Bootstrap attempted before owner-derived provisioning.',
      );
    }
    return provision;
  }

  Future<_OrderedPullSnapshot> _pullFrom(SyncCursor start) async {
    SyncCursor cursor = start;
    final List<RemoteChange> changes = <RemoteChange>[];

    for (int pageIndex = 0; pageIndex < maxPages; pageIndex += 1) {
      final PullPage page = await _transport.pull(cursor);
      final TranslatedPullPage translated = _translator.translate(
        page: page,
        cursor: cursor,
      );
      switch (translated.decision) {
        case CursorAdvanceDecision.bootstrap:
          throw const ProvisionedBootstrapException(
            'Ordered bootstrap pull encountered an epoch or sequence gap.',
          );
        case CursorAdvanceDecision.duplicate:
          if (page.hasMore) {
            throw const ProvisionedBootstrapException(
              'Ordered bootstrap pull made no progress before another page.',
            );
          }
          return _OrderedPullSnapshot(changes: changes, cursor: cursor);
        case CursorAdvanceDecision.apply:
          changes.addAll(translated.changes);
          cursor = page.nextCursor;
      }
      if (!page.hasMore) {
        return _OrderedPullSnapshot(changes: changes, cursor: cursor);
      }
    }

    throw ProvisionedBootstrapException(
      'Ordered bootstrap pull exceeded the $maxPages-page bound.',
    );
  }

  static String _snapshotFingerprint(
    List<RemoteChange> changes,
    SyncCursor cursor,
  ) {
    final String canonical = jsonEncode(<String, Object?>{
      'epoch': cursor.epoch.value,
      'serverSeq': cursor.serverSeq.value,
      'changes': <Object?>[
        for (final RemoteChange change in changes)
          <String, Object?>{
            'changeId': change.changeId,
            'entityType': change.entityType,
            'entityId': change.entityId,
            'serverVersion': change.serverVersion,
            'tombstone': change.tombstone,
          },
      ],
    });
    return _fnv1a(canonical);
  }

  static String _fnv1a(String input) {
    const int offsetBasis = 0xcbf29ce484222325;
    const int prime = 0x100000001b3;
    int hash = offsetBasis;
    for (final int unit in utf8.encode(input)) {
      hash ^= unit;
      hash = (hash * prime) & 0xFFFFFFFFFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(16, '0');
  }
}

final class _OrderedPullSnapshot {
  const _OrderedPullSnapshot({required this.changes, required this.cursor});

  final List<RemoteChange> changes;
  final SyncCursor cursor;
}
