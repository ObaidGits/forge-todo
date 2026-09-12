/// A reset the user asked for, carried out on the next launch (R-BACKUP-004).
///
/// ## Why this is deferred rather than immediate
///
/// Erasing the local database while it is OPEN is unsafe in a way that is hard to
/// recover from: connections hold file handles, a write can land between the delete
/// and the close, and on some platforms a deleted-but-open file lingers until the
/// last handle drops — so the app can finish "reset" still serving the data it just
/// erased, then recreate parts of it on shutdown.
///
/// So a reset is recorded as an intent, the app restarts, and the erase happens in
/// `bootstrapForge` BEFORE anything is opened. That ordering makes the dangerous
/// step trivial: at that moment nothing holds a handle and there is nothing to race.
///
/// The cost is one restart, which is honest — the user asked to erase everything,
/// and a surface that pretended otherwise would be lying about when it happened.
///
/// ## Scopes are never implicit
///
/// Each scope is a separate, separately-confirmed decision. "Erase my local data"
/// must not silently also destroy the backups that could undo it, and it must not
/// silently reach into the cloud copy that another device is still using. A request
/// with no scope selected does nothing.
library;

import 'dart:convert';

/// What a pending reset is allowed to destroy.
final class ResetScopes {
  const ResetScopes({
    this.localData = false,
    this.localBackups = false,
    this.cloudCopy = false,
  });

  /// The encrypted database and every record in it.
  final bool localData;

  /// The automatic backup archives and their key escrow (a crypto-shred: copies
  /// the user moved elsewhere survive as files, but nothing can open them).
  final bool localBackups;

  /// This account's rows on the server, so other devices converge on empty
  /// instead of pushing the data back.
  final bool cloudCopy;

  /// True when at least one scope was chosen. A request with none is a no-op, and
  /// treating "nothing selected" as "erase everything" is the exact mistake this
  /// type exists to prevent.
  bool get isAnything => localData || localBackups || cloudCopy;

  Map<String, Object?> toJson() => <String, Object?>{
    'localData': localData,
    'localBackups': localBackups,
    'cloudCopy': cloudCopy,
  };

  /// Decodes conservatively: anything not explicitly `true` is false.
  ///
  /// A corrupted or partially-written marker must not widen what gets destroyed,
  /// so an unreadable field means "not this scope" rather than a default.
  static ResetScopes fromJson(Map<String, Object?> json) => ResetScopes(
    localData: json['localData'] == true,
    localBackups: json['localBackups'] == true,
    cloudCopy: json['cloudCopy'] == true,
  );

  @override
  String toString() =>
      'ResetScopes(localData: $localData, localBackups: $localBackups, '
      'cloudCopy: $cloudCopy)';
}

/// Reads and writes the pending-reset marker.
abstract interface class PendingResetStore {
  /// The pending request, or null when none is recorded.
  ///
  /// Must never throw. A marker that cannot be read is reported as "none": the
  /// alternative is an app that cannot start because of a file describing an
  /// erase, which would be a self-inflicted denial of the user's own data.
  Future<ResetScopes?> read();

  /// Records [scopes] to be carried out on the next launch.
  Future<void> write(ResetScopes scopes);

  /// Clears the marker. Called after the erase, and idempotent.
  Future<void> clear();
}

/// Serializes a request to the marker file's contents.
String encodePendingReset(ResetScopes scopes) => jsonEncode(scopes.toJson());

/// Parses marker contents, returning null for anything unreadable.
ResetScopes? decodePendingReset(String contents) {
  try {
    final Object? decoded = jsonDecode(contents);
    if (decoded is! Map<String, Object?>) {
      return null;
    }
    final ResetScopes scopes = ResetScopes.fromJson(decoded);
    // A marker that decodes to "destroy nothing" is treated as absent, so a
    // truncated write cannot leave the app permanently trying to reset.
    return scopes.isAnything ? scopes : null;
  } on FormatException {
    return null;
  }
}
