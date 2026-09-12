import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/application/daily_activity.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/fitness/application/fitness_activity_contract.dart';
import 'package:forge/features/fitness/domain/body_measurement.dart';
import 'package:forge/features/fitness/domain/water_event.dart';
import 'package:forge/features/fitness/domain/workout_session.dart';
import 'package:forge/features/fitness/domain/workout_template.dart';
import 'package:forge/features/fitness/infrastructure/fitness_mapper.dart';

/// Read-side projections for fitness history (R-FIT-001, R-FIT-002, R-FIT-004).
///
/// The read repository reads the active local generation directly (it is not
/// transaction-scoped). It returns immutable domain aggregates so callers see
/// the exact entered values behind any chart, honoring the non-medical,
/// records-exposed presentation policy (R-FIT-004).
///
/// It also implements the [FitnessActivityContract] so Home can project per-day
/// workout activity over a planning-day window without reaching into the fitness
/// domain or infrastructure (R-HOME-001).
final class FitnessReadRepository implements FitnessActivityContract {
  FitnessReadRepository(this.db);

  final ForgeSchemaDatabase db;

  /// Active (non-deleted) workout templates for [profileId], rank-ordered.
  Future<List<WorkoutTemplate>> templates(String profileId) async {
    final List<WorkoutTemplateRow> rows =
        await (db.select(db.workoutTemplates)
              ..where(
                (WorkoutTemplates t) =>
                    t.profileId.equals(profileId) & t.deletedAtUtc.isNull(),
              )
              ..orderBy(<OrderClauseGenerator<WorkoutTemplates>>[
                (WorkoutTemplates t) => OrderingTerm.asc(t.rank),
                (WorkoutTemplates t) => OrderingTerm.asc(t.id),
              ]))
            .get();
    return rows.map(FitnessMapper.templateFromRow).toList(growable: false);
  }

  /// Workout-session history for [profileId] within the inclusive UTC-micros
  /// window `[fromUtc, toUtc]`, newest first.
  Future<List<WorkoutSession>> sessionHistory(
    String profileId, {
    required int fromUtc,
    required int toUtc,
  }) async {
    final List<WorkoutSessionRow> rows =
        await (db.select(db.workoutSessions)
              ..where(
                (WorkoutSessions s) =>
                    s.profileId.equals(profileId) &
                    s.deletedAtUtc.isNull() &
                    s.startedAtUtc.isBiggerOrEqualValue(fromUtc) &
                    s.startedAtUtc.isSmallerOrEqualValue(toUtc),
              )
              ..orderBy(<OrderClauseGenerator<WorkoutSessions>>[
                (WorkoutSessions s) => OrderingTerm.desc(s.startedAtUtc),
                (WorkoutSessions s) => OrderingTerm.asc(s.id),
              ]))
            .get();
    return rows.map(FitnessMapper.sessionFromRow).toList(growable: false);
  }

  /// The single active (non-deleted) workout session [sessionId] for
  /// [profileId], or null when absent. Exposes the underlying record behind a
  /// `/fitness/<id>` deep link (R-FIT-001, R-FIT-004).
  Future<WorkoutSession?> findSession(
    String profileId,
    String sessionId,
  ) async {
    final WorkoutSessionRow? row =
        await (db.select(db.workoutSessions)..where(
              (WorkoutSessions s) =>
                  s.profileId.equals(profileId) &
                  s.id.equals(sessionId) &
                  s.deletedAtUtc.isNull(),
            ))
            .getSingleOrNull();
    return row == null ? null : FitnessMapper.sessionFromRow(row);
  }

  /// The planned exercises of [templateId], rank-ordered (R-FIT-001).
  ///
  /// Soft-deleted rows are excluded: a removed exercise must not reappear in the
  /// plan, and a tombstone is still a row until it is purged.
  Future<List<TemplateExercise>> templateExercises(
    String profileId,
    String templateId,
  ) async {
    final List<TemplateExerciseRow> rows =
        await (db.select(db.templateExercises)
              ..where(
                (TemplateExercises e) =>
                    e.profileId.equals(profileId) &
                    e.templateId.equals(templateId),
              )
              ..orderBy(<OrderClauseGenerator<TemplateExercises>>[
                (TemplateExercises e) => OrderingTerm.asc(e.rank),
                (TemplateExercises e) => OrderingTerm.asc(e.id),
              ]))
            .get();
    return rows
        .map(FitnessMapper.templateExerciseFromRow)
        .toList(growable: false);
  }

  /// The exercises performed in [sessionId], rank-ordered. Exposes the
  /// underlying records behind any session summary (R-FIT-004).
  Future<List<ExerciseLog>> exerciseLogs(
    String profileId,
    String sessionId,
  ) async {
    final List<ExerciseLogRow> rows =
        await (db.select(db.exerciseLogs)
              ..where(
                (ExerciseLogs e) =>
                    e.profileId.equals(profileId) &
                    e.workoutId.equals(sessionId),
              )
              ..orderBy(<OrderClauseGenerator<ExerciseLogs>>[
                (ExerciseLogs e) => OrderingTerm.asc(e.rank),
                (ExerciseLogs e) => OrderingTerm.asc(e.id),
              ]))
            .get();
    return rows.map(FitnessMapper.exerciseLogFromRow).toList(growable: false);
  }

  /// The sets performed in [exerciseLogId], rank-ordered. Each set preserves
  /// its entered weight/distance unit (R-FIT-002, R-FIT-004).
  Future<List<SetLog>> setLogs(String profileId, String exerciseLogId) async {
    final List<SetLogRow> rows =
        await (db.select(db.setLogs)
              ..where(
                (SetLogs s) =>
                    s.profileId.equals(profileId) &
                    s.exerciseLogId.equals(exerciseLogId),
              )
              ..orderBy(<OrderClauseGenerator<SetLogs>>[
                (SetLogs s) => OrderingTerm.asc(s.rank),
                (SetLogs s) => OrderingTerm.asc(s.id),
              ]))
            .get();
    return rows.map(FitnessMapper.setLogFromRow).toList(growable: false);
  }

  /// Body-weight measurement history for [profileId] within the inclusive
  /// UTC-micros window `[fromUtc, toUtc]`, newest first. Each measurement
  /// preserves its entered value/unit (R-FIT-002).
  Future<List<BodyMeasurement>> measurementHistory(
    String profileId, {
    required int fromUtc,
    required int toUtc,
    BodyMeasurementKind kind = BodyMeasurementKind.weight,
  }) async {
    final List<BodyMeasurementRow> rows =
        await (db.select(db.bodyMeasurements)
              ..where(
                (BodyMeasurements m) =>
                    m.profileId.equals(profileId) &
                    m.deletedAtUtc.isNull() &
                    m.kind.equals(kind.wire) &
                    m.measuredAtUtc.isBiggerOrEqualValue(fromUtc) &
                    m.measuredAtUtc.isSmallerOrEqualValue(toUtc),
              )
              ..orderBy(<OrderClauseGenerator<BodyMeasurements>>[
                (BodyMeasurements m) => OrderingTerm.desc(m.measuredAtUtc),
                (BodyMeasurements m) => OrderingTerm.asc(m.id),
              ]))
            .get();
    return rows.map(FitnessMapper.measurementFromRow).toList(growable: false);
  }

  /// Optional water-event history for [profileId] within the inclusive
  /// UTC-micros window `[fromUtc, toUtc]`, newest first. Each event preserves
  /// its entered value/unit (R-FIT-003). History is returned regardless of the
  /// current water-tracking preference so re-enabling never loses records.
  Future<List<WaterEvent>> waterEventHistory(
    String profileId, {
    required int fromUtc,
    required int toUtc,
  }) async {
    final List<WaterEventRow> rows =
        await (db.select(db.waterEvents)
              ..where(
                (WaterEvents w) =>
                    w.profileId.equals(profileId) &
                    w.deletedAtUtc.isNull() &
                    w.occurredAtUtc.isBiggerOrEqualValue(fromUtc) &
                    w.occurredAtUtc.isSmallerOrEqualValue(toUtc),
              )
              ..orderBy(<OrderClauseGenerator<WaterEvents>>[
                (WaterEvents w) => OrderingTerm.desc(w.occurredAtUtc),
                (WaterEvents w) => OrderingTerm.asc(w.id),
              ]))
            .get();
    return rows.map(FitnessMapper.waterEventFromRow).toList(growable: false);
  }

  /// The per-day fitness activity over [window]: one count per window day of
  /// the workout sessions started that day (R-HOME-001, R-FIT-001). A pure
  /// read: it never mutates any fitness row (R-HOME-005).
  ///
  /// Only logged workout sessions count. Body-weight measurements and water
  /// events are deliberately excluded — see [FitnessActivityContract] for why.
  @override
  Future<DailyActivity> dailyActivity(
    ProfileId profileId, {
    required ActivityWindow window,
    LifeAreaId? lifeAreaId,
  }) async {
    // One query for the whole window: only the durable start instant is read,
    // then bucketed onto the caller's planning-day grid.
    final StringBuffer sql = StringBuffer(
      'SELECT started_at_utc AS start_at FROM workout_sessions '
      'WHERE profile_id = ? AND deleted_at_utc IS NULL '
      'AND started_at_utc >= ? AND started_at_utc < ?',
    );
    final List<Variable<Object>> vars = <Variable<Object>>[
      Variable<String>(profileId.value),
      Variable<int>(window.startUtcMicros),
      Variable<int>(window.endUtcMicros),
    ];
    if (lifeAreaId != null) {
      sql.write(' AND life_area_id = ?');
      vars.add(Variable<String>(lifeAreaId.value));
    }
    final List<QueryRow> rows = await db
        .customSelect(sql.toString(), variables: vars)
        .get();

    final List<int> counts = List<int>.filled(window.length, 0);
    for (final QueryRow row in rows) {
      final int index = window.indexOfInstant(row.data['start_at'] as int);
      if (index >= 0) {
        counts[index] += 1;
      }
    }

    String? lastActive;
    for (int i = counts.length - 1; i >= 0; i -= 1) {
      if (counts[i] > 0) {
        lastActive = window.days[i].dateIso;
        break;
      }
    }
    if (lastActive == null) {
      final int? older = await _lastWorkoutInstantBefore(
        profileId,
        beforeUtcMicros: window.startUtcMicros,
        lifeAreaId: lifeAreaId,
      );
      lastActive = older == null ? null : window.dateIsoAt(older);
    }

    return DailyActivity(
      window: window,
      counts: counts,
      lastActiveDateIso: lastActive,
    );
  }

  /// The most recent workout start strictly before [beforeUtcMicros], or null
  /// when no workout was ever logged before it. The unbounded lookback that
  /// keeps "never trained" distinct from "not trained lately".
  Future<int?> _lastWorkoutInstantBefore(
    ProfileId profileId, {
    required int beforeUtcMicros,
    LifeAreaId? lifeAreaId,
  }) async {
    final StringBuffer sql = StringBuffer(
      'SELECT MAX(started_at_utc) AS last_at FROM workout_sessions '
      'WHERE profile_id = ? AND deleted_at_utc IS NULL '
      'AND started_at_utc < ?',
    );
    final List<Variable<Object>> vars = <Variable<Object>>[
      Variable<String>(profileId.value),
      Variable<int>(beforeUtcMicros),
    ];
    if (lifeAreaId != null) {
      sql.write(' AND life_area_id = ?');
      vars.add(Variable<String>(lifeAreaId.value));
    }
    final List<QueryRow> rows = await db
        .customSelect(sql.toString(), variables: vars)
        .get();
    return rows.single.data['last_at'] as int?;
  }
}
