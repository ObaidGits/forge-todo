import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/features/sync/domain/remote_change.dart';

// The applier contract owns the inbound change type it must handle, so a
// feature implementing [RemoteApplier] imports only this application contract
// (never the sync feature's domain) and still gets [RemoteChange] and the
// operation-kind vocabulary it needs to apply a change.
export 'package:forge/features/sync/domain/remote_change.dart'
    show RemoteChange;
export 'package:forge/features/sync/domain/semantic_group.dart'
    show SyncOperationKind;

/// Typed remote-applier contract exported by every feature that owns replicated
/// entities (design.md §8/§9, R-SYNC-002/R-SYNC-003).
///
/// The sync feature never imports feature DAOs. Instead, each feature's
/// application boundary exports a [RemoteApplier] for the entity types it owns;
/// the outer app composition root registers the implementations into a
/// [RemoteApplierRegistry]. A pull page is applied through these contracts
/// inside the one pull transaction, parent-before-child.
abstract interface class RemoteApplier {
  /// The entity type this applier owns (e.g. `task`, `note`). One applier per
  /// type.
  String get entityType;

  /// Applies one already-translated [change] within the pull transaction [tx].
  /// Implementations MUST be idempotent (safe to re-apply the same change) and
  /// MUST NOT perform network/file/plugin work inside the transaction.
  Future<void> apply(TransactionSession tx, RemoteChange change);
}

/// Raised when the registry is misconfigured or asked for an unknown type.
final class RemoteApplierException implements Exception {
  const RemoteApplierException(this.reason);

  final String reason;

  @override
  String toString() => 'RemoteApplierException: $reason';
}

/// Carries exact failed-change context across the plugin-free application seam.
///
/// Infrastructure may inspect [cause] to select a stable redacted class, then
/// must discard it. [toString] intentionally emits neither change identifiers,
/// payload content, nor the cause's potentially sensitive message.
final class RemoteChangeApplyException implements Exception {
  const RemoteChangeApplyException({required this.change, required this.cause});

  final RemoteChange change;
  final Object cause;

  /// A redaction-safe descriptor for a diagnostics code: the entity type and the
  /// cause's Dart type name.
  ///
  /// Both are code, not content. The entity type is replication vocabulary
  /// (`task`, `note`, `habit_checkin`) and the type name identifies the failure
  /// class. Neither can carry a payload, an id, or a user string — and the entity
  /// type is character-restricted here rather than trusted, because it arrived
  /// over the wire.
  ///
  /// This exists because [toString] deliberately emits only the class name, so a
  /// device that fails to apply one row reported `RemoteChangeApplyException` and
  /// nothing else: neither which entity type nor which constraint. That is the
  /// difference between a fixable bug report and an unfixable one.
  String get diagnosticDetail {
    final String type =
        RegExp(r'^[a-z][a-z0-9_]{0,39}$').hasMatch(change.entityType)
        ? change.entityType
        : 'unknown_type';
    return '$type.${cause.runtimeType}';
  }

  @override
  String toString() => 'RemoteChangeApplyException';
}

/// Thrown by an applier when the change's strict parent is not present locally
/// yet, so applying it now would violate a foreign key.
///
/// SQLite's `OR IGNORE` conflict algorithm does **not** cover foreign-key
/// constraints. Raising this before mutating lets [RemoteApplierRegistry]
/// retry the child after later rows in the same page have installed its parent.
/// If no pass makes progress, the unresolved rows are returned to the pull
/// coordinator. That return is page-fatal: the coordinator rolls the entire
/// page back and retains the exact pre-page cursor.
final class DeferredParentException implements Exception {
  const DeferredParentException({
    required this.entityType,
    required this.entityId,
    required this.parentDescription,
  });

  final String entityType;
  final String entityId;

  /// A redacted description of the missing parent (never user content).
  final String parentDescription;

  @override
  String toString() =>
      'DeferredParentException: $entityType/$entityId awaits '
      '$parentDescription';
}

/// A registry of typed appliers keyed by entity type. Registered once at the
/// composition root; the pull pipeline routes each change to its owning
/// applier.
final class RemoteApplierRegistry {
  RemoteApplierRegistry(Iterable<RemoteApplier> appliers) {
    for (final RemoteApplier applier in appliers) {
      if (_byType.containsKey(applier.entityType)) {
        throw RemoteApplierException(
          'Duplicate remote applier for entity type ${applier.entityType}.',
        );
      }
      _byType[applier.entityType] = applier;
    }
  }

  final Map<String, RemoteApplier> _byType = <String, RemoteApplier>{};

  /// The registered entity types, sorted for deterministic iteration.
  List<String> get entityTypes => _byType.keys.toList(growable: false)..sort();

  bool supports(String entityType) => _byType.containsKey(entityType);

  RemoteApplier? applierFor(String entityType) => _byType[entityType];

  /// Applies already-translated changes in server order within one transaction.
  /// An unknown entity type aborts the page before any applier runs.
  ///
  /// The wire does not expose semantic-group identity, so this method never
  /// guesses a safe partial prefix. A child that cannot yet satisfy its strict
  /// parent raises [DeferredParentException]. Deferred children are retried in
  /// further ordered passes while another row made progress. Any rows still
  /// unresolved when progress stops are returned to the coordinator, which
  /// must treat a non-empty return as fatal for the whole page.
  ///
  /// All other failures, including local constraints, escape immediately with
  /// exact failed-change context. The infrastructure coordinator owns their
  /// typed retry/bootstrap disposition after the enclosing `remoteApply`
  /// transaction has rolled back.
  Future<List<RemoteChange>> applyAll(
    TransactionSession tx,
    List<RemoteChange> changes,
  ) async {
    for (final RemoteChange change in changes) {
      if (!_byType.containsKey(change.entityType)) {
        throw RemoteApplierException(
          'No remote applier registered for ${change.entityType}; aborting '
          'the page rather than applying it partially.',
        );
      }
    }

    List<RemoteChange> pending = changes;
    while (pending.isNotEmpty) {
      final List<RemoteChange> deferred = <RemoteChange>[];
      for (final RemoteChange change in pending) {
        try {
          await _byType[change.entityType]!.apply(tx, change);
        } on DeferredParentException {
          deferred.add(change);
        } on Object catch (cause) {
          throw RemoteChangeApplyException(change: change, cause: cause);
        }
      }
      if (deferred.isEmpty) {
        return const <RemoteChange>[];
      }
      if (deferred.length == pending.length) {
        return deferred;
      }
      pending = deferred;
    }
    return const <RemoteChange>[];
  }
}
