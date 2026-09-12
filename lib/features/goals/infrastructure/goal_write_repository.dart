import 'package:drift/drift.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/transaction/transaction_scope.dart';
import 'package:forge/features/goals/domain/goal.dart';
import 'package:forge/features/goals/domain/goal_rank.dart';
import 'package:forge/features/goals/domain/milestone.dart';
import 'package:forge/features/goals/infrastructure/goal_mapper.dart';
import 'package:forge/features/goals/infrastructure/milestone_mapper.dart';

/// Transaction-scoped write access to `goals`, `milestones`, and the goal's
/// `entity_tags`.
///
/// Created per transaction by the unit of work and resolved from the session
/// repository set inside a command body (design.md §5). The shared [scope]
/// rejects any use after the owning transaction completes.
final class GoalWriteRepository {
  GoalWriteRepository(this.db, this.scope);

  final ForgeSchemaDatabase db;
  final TransactionScope scope;

  // ---- goals --------------------------------------------------------------

  Future<Goal?> find(String profileId, String goalId) async {
    scope.ensureActive();
    final GoalRow? row =
        await (db.select(db.goals)..where(
              (Goals t) => t.profileId.equals(profileId) & t.id.equals(goalId),
            ))
            .getSingleOrNull();
    return row == null ? null : GoalMapper.fromRow(row);
  }

  Future<void> insert(Goal goal) async {
    scope.ensureActive();
    await db.into(db.goals).insert(GoalMapper.toInsert(goal));
  }

  Future<void> update(Goal goal) async {
    scope.ensureActive();
    await (db.update(db.goals)..where(
          (Goals t) =>
              t.profileId.equals(goal.profileId.value) &
              t.id.equals(goal.id.value),
        ))
        .write(GoalMapper.toUpdate(goal));
  }

  /// The highest existing goal rank for [profileId] among live goals, used to
  /// append a new goal at the end.
  Future<GoalRank?> lastGoalRank(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT rank FROM goals WHERE profile_id = ? '
          'AND deleted_at_utc IS NULL ORDER BY rank DESC, id DESC LIMIT 1',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows.isEmpty ? null : GoalRank(rows.single.data['rank'] as String);
  }

  /// The ids of every non-deleted goal for [profileId], for the search rebuild
  /// path.
  Future<List<String>> activeIds(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id FROM goals WHERE profile_id = ? '
          'AND deleted_at_utc IS NULL ORDER BY id ASC',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows
        .map((QueryRow r) => r.data['id'] as String)
        .toList(growable: false);
  }

  // ---- milestones ---------------------------------------------------------

  Future<Milestone?> findMilestone(String profileId, String milestoneId) async {
    scope.ensureActive();
    final MilestoneRow? row =
        await (db.select(db.milestones)..where(
              (Milestones t) =>
                  t.profileId.equals(profileId) & t.id.equals(milestoneId),
            ))
            .getSingleOrNull();
    return row == null ? null : MilestoneMapper.fromRow(row);
  }

  Future<void> insertMilestone(Milestone milestone) async {
    scope.ensureActive();
    await db.into(db.milestones).insert(MilestoneMapper.toInsert(milestone));
  }

  Future<void> updateMilestone(Milestone milestone) async {
    scope.ensureActive();
    await (db.update(db.milestones)..where(
          (Milestones t) =>
              t.profileId.equals(milestone.profileId.value) &
              t.id.equals(milestone.id.value),
        ))
        .write(MilestoneMapper.toUpdate(milestone));
  }

  /// The highest existing milestone rank under [goalId] among live milestones.
  Future<GoalRank?> lastMilestoneRank(String profileId, String goalId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT rank FROM milestones WHERE profile_id = ? AND goal_id = ? '
          'AND deleted_at_utc IS NULL ORDER BY rank DESC, id DESC LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(goalId),
          ],
        )
        .get();
    return rows.isEmpty ? null : GoalRank(rows.single.data['rank'] as String);
  }

  // ---- tags ---------------------------------------------------------------

  /// Attaches [tagId] to a goal through `entity_tags`. Idempotent per the
  /// composite primary key.
  Future<void> attachTag({
    required String profileId,
    required String goalId,
    required String tagId,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT OR IGNORE INTO entity_tags '
      '(profile_id, entity_type, entity_id, tag_id, created_at_utc) '
      'VALUES (?, ?, ?, ?, ?)',
      <Object?>[profileId, 'goal', goalId, tagId, nowUtc],
    );
  }

  /// True when a live (non-deleted) note [noteId] exists under [profileId],
  /// used to reject a canonical-note reference that does not resolve locally
  /// (R-GEN-002). Returns false when the notes table is absent in a given
  /// generation, so goals remain usable before the notes wave in isolation.
  Future<bool> liveNoteExists(String profileId, String noteId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM notes WHERE profile_id = ? AND id = ? '
          'AND deleted_at_utc IS NULL',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(noteId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }

  Future<int> currentEpoch(String profileId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT COALESCE(MAX(epoch), 0) AS e FROM sync_cursors '
          'WHERE profile_id = ?',
          variables: <Variable<Object>>[Variable<String>(profileId)],
        )
        .get();
    return rows.single.data['e'] as int;
  }

  // ---- replication writers -----------------------------------------------

  /// Upserts a replicated goal row (last-writer-wins).
  Future<void> upsertReplicated({
    required String profileId,
    required String id,
    required String lifeAreaId,
    required String title,
    required String? outcomeMd,
    required String status,
    required String? targetDate,
    required String progressMode,
    required double? manualProgress,
    required String? noteId,
    required int? archivedAtUtc,
    required String rank,
    required int revision,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT INTO goals '
      '(id, profile_id, life_area_id, title, outcome_md, status, '
      'target_date, progress_mode, manual_progress, note_id, '
      'archived_at_utc, rank, revision, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'life_area_id = excluded.life_area_id, '
      'title = excluded.title, '
      'outcome_md = excluded.outcome_md, '
      'status = excluded.status, '
      'target_date = excluded.target_date, '
      'progress_mode = excluded.progress_mode, '
      'manual_progress = excluded.manual_progress, '
      'note_id = excluded.note_id, '
      'archived_at_utc = excluded.archived_at_utc, '
      'rank = excluded.rank, '
      'revision = excluded.revision, '
      'updated_at_utc = excluded.updated_at_utc, '
      'deleted_at_utc = NULL',
      <Object?>[
        id,
        profileId,
        lifeAreaId,
        title,
        outcomeMd ?? '',
        status,
        targetDate,
        progressMode,
        manualProgress,
        noteId,
        archivedAtUtc,
        rank,
        revision,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Soft-deletes a replicated goal. Idempotent.
  Future<void> tombstoneReplicated({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'UPDATE goals SET deleted_at_utc = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[deletedAtUtc, deletedAtUtc, profileId, id],
    );
  }

  /// Upserts a replicated milestone row (last-writer-wins).
  Future<void> upsertReplicatedMilestone({
    required String profileId,
    required String id,
    required String goalId,
    required String title,
    required String? targetDate,
    required int? completedAtUtc,
    required String rank,
    required int revision,
    required int nowUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'INSERT INTO milestones '
      '(id, profile_id, goal_id, title, target_date, completed_at_utc, '
      'rank, revision, created_at_utc, updated_at_utc) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET '
      'goal_id = excluded.goal_id, '
      'title = excluded.title, '
      'target_date = excluded.target_date, '
      'completed_at_utc = excluded.completed_at_utc, '
      'rank = excluded.rank, '
      'revision = excluded.revision, '
      'updated_at_utc = excluded.updated_at_utc, '
      'deleted_at_utc = NULL',
      <Object?>[
        id,
        profileId,
        goalId,
        title,
        targetDate,
        completedAtUtc,
        rank,
        revision,
        nowUtc,
        nowUtc,
      ],
    );
  }

  /// Soft-deletes a replicated milestone. Idempotent.
  Future<void> tombstoneMilestone({
    required String profileId,
    required String id,
    required int deletedAtUtc,
  }) async {
    scope.ensureActive();
    await db.customStatement(
      'UPDATE milestones SET deleted_at_utc = ?, updated_at_utc = ? '
      'WHERE profile_id = ? AND id = ?',
      <Object?>[deletedAtUtc, deletedAtUtc, profileId, id],
    );
  }

  /// True when the owning life area exists locally.
  ///
  /// Composite FK onto `life_areas (profile_id, id)`, which SQLite's `OR IGNORE`
  /// conflict algorithm does not cover — so a row that outran its area raises a
  /// bare `SqliteException` and rolls back the whole page instead of deferring one
  /// row. In a first-device staged merge that aborts the entire bootstrap
  /// permanently, because the same row replays on every retry.
  Future<bool> lifeAreaExists(String profileId, String lifeAreaId) async {
    scope.ensureActive();
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT 1 FROM life_areas WHERE profile_id = ? AND id = ? LIMIT 1',
          variables: <Variable<Object>>[
            Variable<String>(profileId),
            Variable<String>(lifeAreaId),
          ],
        )
        .get();
    return rows.isNotEmpty;
  }
}
