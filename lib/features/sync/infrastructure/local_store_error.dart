/// Classifies a real `SqliteException` into one [LocalStoreErrorCode].
///
/// Lives in infrastructure because it is the only place allowed to know the
/// SQLite exception type; the code vocabulary it returns is domain-level so the
/// presentation layer can name the codes without depending on this file.
///
/// Requirements: R-SYNC-003, R-SYNC-005, NFR-REL-001, NFR-REL-002, NFR-SEC-003.
/// Tasks: 3.2, 9.1, 9.10.
library;

import 'package:forge/features/sync/domain/local_store_error_code.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

/// Maps [error] to exactly one [LocalStoreErrorCode].
///
/// Matching is on message text rather than result code because SQLite reuses
/// `SQLITE_ERROR` (1) for every schema and conflict-target failure that matters
/// here — the numeric code cannot separate "no such table" from "ON CONFLICT
/// clause does not match any PRIMARY KEY or UNIQUE constraint", and those two
/// need different repairs.
String classifyLocalStoreError(sqlite.SqliteException error) {
  // Deliberately excludes `causingStatement`. The SQL text contains the same
  // keywords the patterns below look for ("unique index", "on conflict"), so
  // matching against it would read a healthy statement's own text as a
  // diagnosis of the failure.
  final String text = '${error.message} ${error.explanation ?? ''}'
      .toLowerCase();

  // Order matters: a conflict-target mismatch also mentions constraints, so the
  // more specific structural causes are tested before the data-level ones.
  if (text.contains('no such table') ||
      text.contains('no such column') ||
      text.contains('has no column named') ||
      text.contains('no such index') ||
      text.contains('no such view')) {
    return LocalStoreErrorCode.schemaDrift;
  }
  if (text.contains('on conflict clause does not match') ||
      text.contains('does not match any primary key or unique constraint') ||
      text.contains('no unique index')) {
    return LocalStoreErrorCode.constraintShape;
  }
  if (text.contains('constraint failed') ||
      text.contains('constraint violation') ||
      text.contains('datatype mismatch')) {
    return LocalStoreErrorCode.constraintViolation;
  }
  if (text.contains('database is locked') ||
      text.contains('database table is locked') ||
      text.contains('is busy')) {
    return LocalStoreErrorCode.busy;
  }
  if (text.contains('readonly') || text.contains('read-only')) {
    return LocalStoreErrorCode.readOnly;
  }
  if (text.contains('file is not a database') ||
      text.contains('file is encrypted')) {
    return LocalStoreErrorCode.unreadable;
  }
  if (text.contains('malformed') || text.contains('corrupt')) {
    return LocalStoreErrorCode.corrupt;
  }
  if (text.contains('disk i/o error') ||
      text.contains('database or disk is full') ||
      text.contains('unable to open database')) {
    return LocalStoreErrorCode.io;
  }
  return LocalStoreErrorCode.unavailable;
}
