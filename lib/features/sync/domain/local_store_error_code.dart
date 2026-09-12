/// Stable, redaction-safe codes for a local-store (SQLite) sync failure.
///
/// Pure Dart on purpose. The codes are named by the presentation layer to pick a
/// user instruction and by the infrastructure layer that classifies a real
/// `SqliteException`, and those two must never see each other directly. Keeping
/// the vocabulary in the domain is what lets both.
///
/// A SQLite message is precise and unusable on a user surface: it names tables
/// and columns, sometimes bound values, and reads as a crash. The first attempt
/// at this collapsed everything except a missing table or column into a single
/// `unavailable`, which hid the actual defect — a legacy store missing the
/// unique indexes every sync upsert names as its conflict target reported that
/// generic code, so a release shipped a repair aimed at the wrong cause
/// (ADR-0006). Each code below therefore carries one distinct cause with one
/// distinct next step, and the code stays available on the surface — inside the
/// expandable diagnostics region rather than in the status line, so a single
/// screenshot still identifies a fault on a device nobody can attach without a
/// code displacing the plain-language state (bugfix clause 2.7).
///
/// Requirements: R-SYNC-003, R-SYNC-005, NFR-REL-001, NFR-REL-002, NFR-SEC-003.
/// Tasks: 3.2, 9.1, 9.10.
library;

abstract final class LocalStoreErrorCode {
  static const String prefix = 'sync.local_store.';

  /// A table or column the current schema requires is absent.
  static const String schemaDrift = '${prefix}schema_drift';

  /// The objects exist but their shape does not support the statement — an
  /// `ON CONFLICT` target with no matching PRIMARY KEY or UNIQUE index.
  static const String constraintShape = '${prefix}constraint_shape';

  /// A row violated a declared constraint: foreign key, uniqueness, NOT NULL,
  /// or CHECK. Data-level, not schema-level.
  static const String constraintViolation = '${prefix}constraint_violation';

  /// Another writer holds the database. Transient by nature.
  static const String busy = '${prefix}busy';

  /// The file or its directory is not writable.
  static const String readOnly = '${prefix}read_only';

  /// The file is not a database, or is encrypted with a different key.
  static const String unreadable = '${prefix}unreadable';

  /// Structural corruption reported by SQLite.
  static const String corrupt = '${prefix}corrupt';

  /// Disk or filesystem failure, including a full disk.
  static const String io = '${prefix}io';

  /// Classified as a local-store failure, cause not recognised.
  static const String unavailable = '${prefix}unavailable';

  /// Every code. Used by the surface's coverage test so a new code cannot be
  /// added without a user-facing message.
  static const Set<String> all = <String>{
    schemaDrift,
    constraintShape,
    constraintViolation,
    busy,
    readOnly,
    unreadable,
    corrupt,
    io,
    unavailable,
  };
}
