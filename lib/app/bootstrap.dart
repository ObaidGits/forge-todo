import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:forge/app/composition/first_run_provisioning.dart';
import 'package:forge/app/composition/forge_search_projectors.dart';
import 'package:forge/app/infrastructure/database/account_avatar_store.dart';
import 'package:forge/app/infrastructure/database/active_generation_pointer.dart';
import 'package:forge/app/infrastructure/database/command/after_commit_dispatcher.dart';
import 'package:forge/app/infrastructure/database/command/command_bus.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/database_runtime.dart';
import 'package:forge/app/infrastructure/database/deletion/deletion_maintenance.dart';
import 'package:forge/app/infrastructure/database/deletion/deletion_service.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/app/infrastructure/database/deletion/trashable_entity.dart';
import 'package:forge/app/infrastructure/database/encrypted/sqlite3mc_encrypted_store.dart';
import 'package:forge/app/infrastructure/database/local_record_counter.dart';
import 'package:forge/app/infrastructure/database/migration/encrypted_migration_connection.dart';
import 'package:forge/app/infrastructure/database/migration/generation_migrator.dart'
    show MigrationLayout;
import 'package:forge/app/infrastructure/database/profile_identity_reader.dart';
import 'package:forge/app/infrastructure/database/recovery_mode.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/app/infrastructure/database/settings/portable_settings_writers.dart';
import 'package:forge/app/infrastructure/database/sync/acknowledgement_service.dart';
import 'package:forge/app/infrastructure/database/sync/entity_link_remote_applier.dart';
import 'package:forge/app/infrastructure/database/sync/pull_apply_coordinator.dart';
import 'package:forge/app/infrastructure/database/sync/settings_portable_remote_applier.dart';
import 'package:forge/app/infrastructure/database/sync/transactional_bootstrap_adapters.dart';
import 'package:forge/app/infrastructure/database/sync_inventory_reader.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/app/infrastructure/id/uuid_v7_generator.dart';
import 'package:forge/app/infrastructure/security/flutter_secure_key_store.dart';
import 'package:forge/app/infrastructure/security/local_file_key_vault.dart';
import 'package:forge/app/infrastructure/security/secure_storage_key_vault.dart';
import 'package:forge/app/infrastructure/system_clock.dart';
import 'package:forge/app/infrastructure/system_monotonic_clock.dart';
import 'package:forge/app/infrastructure/time/timezone_resolver.dart';
import 'package:forge/config/app_config.dart';
import 'package:forge/core/application/profile_identity.dart';
import 'package:forge/core/application/unit_of_work.dart';
import 'package:forge/core/database/runtime.dart';
import 'package:forge/core/domain/avatar_image_cache.dart';
import 'package:forge/core/domain/clock.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/time_zone.dart';
import 'package:forge/core/security/key_vault.dart';
import 'package:forge/core/security/redacting_log.dart';
import 'package:forge/core/security/secure_key_store.dart';
import 'package:forge/features/areas/application/life_area_command_service.dart';
import 'package:forge/features/areas/application/life_area_query_service.dart';
import 'package:forge/features/areas/infrastructure/area_remote_appliers.dart';
import 'package:forge/features/areas/infrastructure/area_repository_factories.dart';
import 'package:forge/features/areas/infrastructure/life_area_command_service_drift.dart';
import 'package:forge/features/areas/infrastructure/life_area_read_repository.dart';
import 'package:forge/features/backup/application/automatic_backup.dart';
import 'package:forge/features/backup/application/automatic_backup_scheduler.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/application/recovery_center.dart';
import 'package:forge/features/backup/domain/backup_folder_grant.dart';
import 'package:forge/features/backup/domain/backup_key_escrow.dart';
import 'package:forge/features/backup/domain/pending_reset.dart';
import 'package:forge/features/backup/infrastructure/backup_export_service.dart';
import 'package:forge/features/backup/infrastructure/fbc1_container.dart';
import 'package:forge/features/backup/infrastructure/file_backup_key_escrow_store.dart';
import 'package:forge/features/backup/infrastructure/folder_backup_stores.dart';
import 'package:forge/features/backup/infrastructure/pending_reset_executor.dart';
import 'package:forge/features/backup/infrastructure/platform_backup_folder_grant.dart';
import 'package:forge/features/backup/infrastructure/point_in_time_export.dart';
import 'package:forge/features/backup/infrastructure/pointycastle_backup_crypto.dart';
import 'package:forge/features/backup/infrastructure/recovery_center.dart'
    as backup_infra;
import 'package:forge/features/backup/infrastructure/staged_restore.dart';
import 'package:forge/features/fitness/application/fitness_activity_contract.dart';
import 'package:forge/features/fitness/application/fitness_command_service.dart';
import 'package:forge/features/fitness/application/fitness_query_service.dart';
import 'package:forge/features/fitness/infrastructure/fitness_command_service_drift.dart';
import 'package:forge/features/fitness/infrastructure/fitness_query_service_drift.dart';
import 'package:forge/features/fitness/infrastructure/fitness_read_repository.dart';
import 'package:forge/features/fitness/infrastructure/fitness_remote_appliers.dart';
import 'package:forge/features/fitness/infrastructure/fitness_repository_factories.dart';
import 'package:forge/features/fitness/infrastructure/settings_water_tracking_store.dart';
import 'package:forge/features/focus/application/focus_activity_contract.dart';
import 'package:forge/features/focus/application/focus_command_service.dart';
import 'package:forge/features/focus/application/focus_resume_reconciler.dart';
import 'package:forge/features/focus/application/focus_session_read_contract.dart';
import 'package:forge/features/focus/application/focus_today_contract.dart';
import 'package:forge/features/focus/infrastructure/focus_command_service_drift.dart';
import 'package:forge/features/focus/infrastructure/focus_read_repository.dart';
import 'package:forge/features/focus/infrastructure/focus_remote_appliers.dart';
import 'package:forge/features/focus/infrastructure/focus_repository_factories.dart';
import 'package:forge/features/goals/application/goal_command_service.dart';
import 'package:forge/features/goals/application/goal_progress_contract.dart';
import 'package:forge/features/goals/application/goal_progress_read_service.dart';
import 'package:forge/features/goals/application/roadmap_command_service.dart';
import 'package:forge/features/goals/domain/goal_repository.dart';
import 'package:forge/features/goals/domain/roadmap_repository.dart';
import 'package:forge/features/goals/infrastructure/goal_command_service_drift.dart';
import 'package:forge/features/goals/infrastructure/goal_read_repository.dart';
import 'package:forge/features/goals/infrastructure/goal_remote_appliers.dart';
import 'package:forge/features/goals/infrastructure/goal_repository_factories.dart';
import 'package:forge/features/goals/infrastructure/roadmap_command_service_drift.dart';
import 'package:forge/features/goals/infrastructure/roadmap_read_repository.dart';
import 'package:forge/features/goals/infrastructure/roadmap_repository_factories.dart';
import 'package:forge/features/habits/application/habit_command_service.dart';
import 'package:forge/features/habits/application/habit_query_service.dart';
import 'package:forge/features/habits/infrastructure/habit_command_service_drift.dart';
import 'package:forge/features/habits/infrastructure/habit_query_service_drift.dart';
import 'package:forge/features/habits/infrastructure/habit_remote_appliers.dart';
import 'package:forge/features/habits/infrastructure/habit_repository_factories.dart';
import 'package:forge/features/home/application/home_layout_store.dart';
import 'package:forge/features/home/infrastructure/settings_home_layout_store.dart';
import 'package:forge/features/insights/application/combined_time_metrics_service.dart';
import 'package:forge/features/insights/application/goal_progress_metrics_service.dart';
import 'package:forge/features/insights/application/period_insights_service.dart';
import 'package:forge/features/insights/infrastructure/drift_aggregate_cache_store.dart';
import 'package:forge/features/learning/application/learning_activity_contract.dart';
import 'package:forge/features/learning/application/learning_command_service.dart';
import 'package:forge/features/learning/application/learning_resume_contract.dart';
import 'package:forge/features/learning/domain/learning_repository.dart';
import 'package:forge/features/learning/infrastructure/learning_command_service_drift.dart';
import 'package:forge/features/learning/infrastructure/learning_read_repository.dart';
import 'package:forge/features/learning/infrastructure/learning_remote_appliers.dart';
import 'package:forge/features/learning/infrastructure/learning_repository_factories.dart';
import 'package:forge/features/notes/application/attachments/attachment_crypto.dart';
import 'package:forge/features/notes/application/attachments/attachment_store.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_driver.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_queue.dart';
import 'package:forge/features/notes/application/attachments/attachment_transfer_runner.dart';
import 'package:forge/features/notes/application/attachments/attachment_transport_session.dart';
import 'package:forge/features/notes/application/attachments/managed_file_system.dart';
import 'package:forge/features/notes/application/note_command_service.dart';
import 'package:forge/features/notes/application/note_draft_journal.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';
import 'package:forge/features/notes/domain/note_repository.dart';
import 'package:forge/features/notes/infrastructure/aead_note_draft_cipher.dart';
import 'package:forge/features/notes/infrastructure/attachment_outbox_enqueuer.dart';
import 'package:forge/features/notes/infrastructure/attachment_remote_applier.dart';
import 'package:forge/features/notes/infrastructure/attachment_repository.dart';
import 'package:forge/features/notes/infrastructure/attachment_transfer_adapters.dart';
import 'package:forge/features/notes/infrastructure/io_managed_file_system.dart';
import 'package:forge/features/notes/infrastructure/note_command_service_drift.dart';
import 'package:forge/features/notes/infrastructure/note_draft_journal_drift.dart';
import 'package:forge/features/notes/infrastructure/note_link_deletion_maintenance.dart';
import 'package:forge/features/notes/infrastructure/note_link_read_repository.dart';
import 'package:forge/features/notes/infrastructure/note_read_repository.dart';
import 'package:forge/features/notes/infrastructure/note_remote_appliers.dart';
import 'package:forge/features/notes/infrastructure/note_repository_factories.dart';
import 'package:forge/features/notes/infrastructure/pointycastle_attachment_crypto.dart';
import 'package:forge/features/notes/infrastructure/staged_attachment_store.dart';
import 'package:forge/features/notes/infrastructure/supabase_attachment_blob_transport.dart';
import 'package:forge/features/notifications/application/notification_settings_writer.dart';
import 'package:forge/features/notifications/application/notification_transport.dart';
import 'package:forge/features/notifications/application/reminder_command_service.dart';
import 'package:forge/features/notifications/application/reminder_read_service.dart';
import 'package:forge/features/notifications/application/reminder_service.dart';
import 'package:forge/features/notifications/infrastructure/desktop_timer_notification_transport.dart';
import 'package:forge/features/notifications/infrastructure/horizon_reminder_scheduler.dart';
import 'package:forge/features/notifications/infrastructure/in_app_reminder_transport.dart';
import 'package:forge/features/notifications/infrastructure/local_notifications_transport.dart';
import 'package:forge/features/notifications/infrastructure/reminder_command_service_drift.dart';
import 'package:forge/features/notifications/infrastructure/reminder_read_service_drift.dart';
import 'package:forge/features/notifications/infrastructure/reminder_remote_appliers.dart';
import 'package:forge/features/notifications/infrastructure/reminder_repositories.dart';
import 'package:forge/features/notifications/infrastructure/reminder_repository_factories.dart';
import 'package:forge/features/notifications/infrastructure/settings_notification_settings_store.dart';
import 'package:forge/features/planner/application/planner_command_service.dart';
import 'package:forge/features/planner/domain/planner_repository.dart';
import 'package:forge/features/planner/infrastructure/planner_command_service_drift.dart';
import 'package:forge/features/planner/infrastructure/planner_read_repository.dart';
import 'package:forge/features/planner/infrastructure/planner_remote_appliers.dart';
import 'package:forge/features/planner/infrastructure/planner_repository_factories.dart';
import 'package:forge/features/planner/infrastructure/planner_summary_repository.dart';
import 'package:forge/features/search/application/saved_filters_store.dart';
import 'package:forge/features/search/application/search_filter_engine.dart';
import 'package:forge/features/search/application/search_filter_options.dart';
import 'package:forge/features/search/application/search_service.dart';
import 'package:forge/features/search/infrastructure/search_filter_options_repository.dart';
import 'package:forge/features/search/infrastructure/search_read_repository.dart';
import 'package:forge/features/search/infrastructure/search_repository_factories.dart';
import 'package:forge/features/search/infrastructure/settings_saved_filters_store.dart';
import 'package:forge/features/settings/application/appearance_preferences_store.dart';
import 'package:forge/features/settings/application/developer_options_store.dart';
import 'package:forge/features/settings/infrastructure/settings_appearance_preferences_store.dart';
import 'package:forge/features/settings/infrastructure/settings_developer_options_store.dart';
import 'package:forge/features/sync/application/account_avatar_store.dart';
import 'package:forge/features/sync/application/auth/auth_ports.dart';
import 'package:forge/features/sync/application/auth/supabase_auth_state_machine.dart';
import 'package:forge/features/sync/application/bootstrap/command_quiescence_gate.dart';
import 'package:forge/features/sync/application/bootstrap/journal_replay_rebaser.dart';
import 'package:forge/features/sync/application/bootstrap/link_adoption_service.dart';
import 'package:forge/features/sync/application/bootstrap/supabase_auth_session_controller.dart';
import 'package:forge/features/sync/application/bootstrap/sync_bootstrap_coordinator.dart';
import 'package:forge/features/sync/application/content_sealing_gate.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';
import 'package:forge/features/sync/application/remote_applier.dart';
import 'package:forge/features/sync/application/sync_content_key_service.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/application/sync_profile_link_holder.dart';
import 'package:forge/features/sync/application/sync_progress_relay.dart';
import 'package:forge/features/sync/application/sync_runtime_host.dart';
import 'package:forge/features/sync/application/sync_scheduler.dart';
import 'package:forge/features/sync/application/sync_serialization.dart';
import 'package:forge/features/sync/domain/auth/oauth_flow.dart';
import 'package:forge/features/sync/domain/auth/pkce.dart';
import 'package:forge/features/sync/domain/sync_backend_config.dart';
import 'package:forge/features/sync/domain/sync_backoff.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_trigger.dart';
import 'package:forge/features/sync/infrastructure/gotrue_auth_client.dart';
import 'package:forge/features/sync/infrastructure/http_avatar_image_cache.dart';
import 'package:forge/features/sync/infrastructure/loopback_oauth_callback_server.dart';
import 'package:forge/features/sync/infrastructure/network_interface_sync_connectivity.dart';
import 'package:forge/features/sync/infrastructure/oauth_crypto.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_content_key_wrapper.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_sync_content_cipher.dart';
import 'package:forge/features/sync/infrastructure/provisioned_bootstrap_gateway.dart';
import 'package:forge/features/sync/infrastructure/secure_storage_content_key_cache.dart';
import 'package:forge/features/sync/infrastructure/secure_token_store.dart';
import 'package:forge/features/sync/infrastructure/settings_sync_content_key_store.dart';
import 'package:forge/features/sync/infrastructure/supabase_content_key_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_oauth.dart';
import 'package:forge/features/sync/infrastructure/supabase_realtime_hints.dart';
import 'package:forge/features/sync/infrastructure/supabase_remote_profile_gateway.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_engine.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_environment.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_service.dart';
import 'package:forge/features/sync/infrastructure/supabase_sync_transport.dart';
import 'package:forge/features/tasks/application/recurrence_command_service.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';
import 'package:forge/features/tasks/infrastructure/drift_task_query_service.dart';
import 'package:forge/features/tasks/infrastructure/recurrence_command_service_drift.dart';
import 'package:forge/features/tasks/infrastructure/task_command_service_drift.dart';
import 'package:forge/features/tasks/infrastructure/task_read_repository.dart';
import 'package:forge/features/tasks/infrastructure/task_remote_appliers.dart';
import 'package:forge/features/tasks/infrastructure/task_repository_factories.dart';
import 'package:forge/features/widgets/application/widget_preferences_store.dart';
import 'package:forge/features/widgets/infrastructure/settings_widget_preferences_store.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:pointycastle/export.dart' as pc;

/// The core-schema version this build supports. It MUST equal
/// [ForgeSchemaDatabase.schemaVersion]; it is duplicated here only so the
/// bootstrap can describe the initial generation before any database is opened.
const int kForgeSchemaVersion = 19;

/// The outcome of [bootstrapForge]: either a fully wired, ready runtime, or a
/// non-destructive Recovery-Mode entry the UI must surface (R-SEC-001).
sealed class BootstrapResult {
  const BootstrapResult();
}

/// A ready runtime with all feature services constructed and the active profile
/// resolved/seeded.
final class BootstrapReady extends BootstrapResult {
  const BootstrapReady({
    required this.runtime,
    required this.runtimeFactory,
    required this.clock,
    required this.afterCommit,
    required this.profileId,
    required this.profileIdentity,
    required this.avatarImageCache,
    required this.quickCaptureAreaId,
    this.wasSeeded = false,
    required this.layoutStore,
    required this.appearanceStore,
    required this.developerOptionsStore,
    required this.taskQuery,
    required this.taskCommands,
    required this.learningResume,
    required this.learningActivity,
    required this.learningRepository,
    required this.learningCommands,
    required this.habitQuery,
    required this.habitCommands,
    required this.focusContract,
    required this.focusResumeReconciler,
    required this.focusActivity,
    required this.focusSessionRead,
    required this.focusCommands,
    // Tasks feature (list, detail, recurrence, trash + purge).
    required this.taskRecurrence,
    required this.taskDeletion,
    required this.taskPurgePreview,
    // Goals + roadmap feature.
    required this.goalRepository,
    required this.roadmapRepository,
    required this.goalCommands,
    required this.roadmapCommands,
    // Planner feature (daily planning record read + durable commands).
    required this.plannerRepository,
    required this.plannerCommands,
    // Notes feature (read, commands, trash). The encrypted draft journal is
    // wired only when a production draft cipher is available; see below.
    required this.noteRepository,
    required this.noteCommands,
    required this.noteDeletion,
    required this.noteLinkReads,
    this.noteDraftJournal,
    // Search feature.
    required this.searchService,
    required this.searchFilterEngine,
    required this.searchFilterOptions,
    required this.savedFilters,
    // Life Areas feature.
    required this.areaQuery,
    required this.areaCommands,
    // Fitness feature (workout templates, sessions, body-weight measurements).
    required this.fitnessQuery,
    required this.fitnessCommands,
    required this.fitnessActivity,
    // Insights feature (weekly/monthly comparisons).
    required this.insightsService,
    required this.goalProgressMetricsService,
    required this.goalProgressRead,
    required this.widgetPreferencesStore,
    // Notifications feature (rolling-horizon OS reminder reconciliation).
    required this.reminderService,
    required this.reminderCommands,
    required this.reminderReadService,
    required this.notificationSettingsStore,
    // Backup / recovery feature (recovery center over staged restore).
    this.recoveryCenter,
    this.backupExporter,
    this.backupExport,
    this.automaticBackup,
    this.automaticBackupScheduler,
    this.attachmentStore,
    this.attachmentReads,
    this.attachmentTransfers,
    this.pendingResets,
    this.backupFolder,
    this.resetOutcome,
    // Optional cloud sync (R-SYNC-001/005/007). Null unless a backend is
    // configured via dart-define; the default local-first build is unchanged.
    this.syncService,
    required this.contentKeyService,
    required this.sealingGate,
  });

  final DatabaseRuntime runtime;
  final DatabaseRuntimeFactory runtimeFactory;
  final Clock clock;

  /// Post-commit hint fan-out (design.md §5).
  ///
  /// Exposed so the composition root can attach acceleration work the bootstrap
  /// itself must not know about — specifically the home-screen widget republish.
  /// Widgets previously refreshed only on launch, on resume, and when the user
  /// found the "Refresh widgets now" button, so completing a task in the app left
  /// the widget showing it until the app was backgrounded and reopened.
  ///
  /// Handlers registered here MUST stay idempotent and MUST NOT perform
  /// authoritative writes; a failure is logged and swallowed.
  final AfterCommitDispatcher afterCommit;

  final ProfileId profileId;

  /// Reactive read of the active profile's display name, for the account chrome.
  /// Read-only: it owns no write path, so it cannot bypass the command bus.
  final ProfileIdentityReader profileIdentity;

  /// Resolves the account avatar URL to bytes cached on disk, so the chrome shows
  /// a photo without contacting the identity provider on every paint.
  final AvatarImageCache avatarImageCache;

  final LifeAreaId quickCaptureAreaId;

  /// True when this run created the profile and seeded the default Life Areas
  /// (a genuine first launch), so the app can present the retained
  /// first-run/onboarding flow (`UXR-SCR-010`). False on every later launch.
  final bool wasSeeded;

  final HomeLayoutStore layoutStore;

  /// The durable device-local appearance preference store: theme mode
  /// (Light/Dark/System, `G1`) and visual intensity (Calm/Forge, `G2`). Written
  /// as one row in the profile-owned `settings` table and never synced.
  final AppearancePreferencesStore appearanceStore;

  /// Device-local developer-options preference (what the UI may show).
  final DeveloperOptionsStore developerOptionsStore;

  final TaskQueryService taskQuery;
  final TaskCommandService taskCommands;
  final LearningResumeContract learningResume;

  /// The learning per-day study-activity contract behind the Study dimension's
  /// cooling-down reading and the heat streak strip (R-HOME-001).
  final LearningActivityContract learningActivity;

  /// The learning read contract (domain repository) backing the Learn tab
  /// (R-LEARN-001..004).
  final LearningRepository learningRepository;

  /// The durable learning command contract backing the Learn tab
  /// (R-LEARN-001..002, R-LEARN-004).
  final LearningCommandService learningCommands;

  final HabitQueryService habitQuery;
  final HabitCommandService habitCommands;
  final FocusTodayContract focusContract;

  /// Reconciles the open focus session's live elapsed time against a fresh clock
  /// reading on launch and on resume (R-FOCUS-002).
  ///
  /// A running session stores anchored timer truth rather than a ticking value,
  /// so after process death, a reboot, or a clock change the segment has to be
  /// re-resolved. When it cannot be resolved the presentation layer explains the
  /// ambiguity instead of recording a fabricated duration. This was implemented
  /// but never constructed, so the explanation could never appear.
  final FocusResumeReconciler focusResumeReconciler;

  /// The focus per-day activity contract contributing logged sessions to the
  /// heat streak strip (R-HOME-001).
  final FocusActivityContract focusActivity;

  /// The focus per-session read contract backing the `/focus/<id>` detail
  /// surface (R-FOCUS-003).
  final FocusSessionReadContract focusSessionRead;

  final FocusCommandService focusCommands;

  // Tasks feature.
  final RecurrenceCommandService taskRecurrence;
  final DeletionService taskDeletion;
  final PurgePreviewService taskPurgePreview;

  // Goals + roadmap feature.
  final GoalRepository goalRepository;
  final RoadmapRepository roadmapRepository;
  final GoalCommandService goalCommands;
  final RoadmapCommandService roadmapCommands;

  // Planner feature.
  /// The planner read contract (domain repository) backing the Planner tab's
  /// daily record (R-PLAN-001, R-PLAN-004).
  final PlannerRepository plannerRepository;

  /// The durable planner command contract backing the daily record save
  /// (R-PLAN-001, R-PLAN-004).
  final PlannerCommandService plannerCommands;

  // Notes feature.
  final NoteRepository noteRepository;
  final NoteCommandService noteCommands;
  final DeletionService noteDeletion;

  /// The additive read facade for a note's outgoing entity links and an
  /// entity's backlinks (R-NOTE-002).
  final NoteLinkReadService noteLinkReads;

  /// The encrypted draft journal (R-NOTE-005). Null when no production draft
  /// cipher is available in this build; note create/edit/list still work, only
  /// crash-recovery drafts are unavailable.
  final NoteDraftJournal? noteDraftJournal;

  // Search feature.
  final SearchService searchService;
  final SearchFilterEngine searchFilterEngine;
  final SearchFilterOptionsSource searchFilterOptions;
  final SavedFiltersStore savedFilters;

  // Life Areas feature.
  final LifeAreaQueryService areaQuery;
  final LifeAreaCommandService areaCommands;

  // Fitness feature.
  /// The fitness read contract backing the Fitness screen (R-FIT-001,
  /// R-FIT-002, R-FIT-004).
  final FitnessQueryService fitnessQuery;

  /// The durable fitness command contract backing create/log/record flows
  /// (R-FIT-001, R-FIT-002).
  final FitnessCommandService fitnessCommands;

  /// The fitness per-day activity contract behind the Fitness dimension's
  /// cooling-down reading and its contribution to the heat streak strip
  /// (R-HOME-001, R-FIT-001).
  final FitnessActivityContract fitnessActivity;

  // Insights feature.
  /// The weekly/monthly Insight compute service backing the Insights screen
  /// (R-INSIGHT-001, R-INSIGHT-002, R-INSIGHT-004).
  final PeriodInsightsService insightsService;

  /// The derived goal-progress metrics service backing the Dashboard
  /// (R-INSIGHT-006). Computes reproducible goal progress from the user's own
  /// goal/roadmap records under the pure derived-progress policy, cached in
  /// `aggregate_cache` keyed by `(window, policy-version, source-watermark)`.
  final GoalProgressMetricsService goalProgressMetricsService;

  /// Durable per-surface home-screen widget preferences.
  final WidgetPreferencesStore widgetPreferencesStore;

  /// Derived per-goal progress, uncached, for glanceable consumers.
  ///
  /// Exposed separately from [goalProgressMetricsService] because the home-screen
  /// Roadmap Progress widget needs the raw per-goal reading, not a cached period
  /// aggregate. Without it that surface had no projection at all and its widget
  /// could only ever show "open Forge".
  final GoalProgressReadContract goalProgressRead;

  // Notifications feature.
  /// The unified reminder scheduling service backing real OS reminders
  /// (R-NOTIFY-001..006). It owns the rolling-horizon reconciliation loop over
  /// the production [LocalNotificationsTransport]; `main.dart` drives it on
  /// launch and on app resume (R-NOTIFY-004). Plugin-free by construction — all
  /// OS notification work stays behind the [NotificationTransport] port.
  final ReminderService reminderService;

  /// The durable reminder command surface backing the reminder create/edit/
  /// enable/delete UI (R-NOTIFY-001, R-GEN-005).
  final ReminderCommandService reminderCommands;

  /// The reminder read projection backing the per-owner reminder lists and the
  /// notification-settings surface (R-NOTIFY-003, R-NOTIFY-006).
  final ReminderReadService reminderReadService;

  /// The durable quiet-hours + per-category settings store (R-NOTIFY-006).
  final MutableNotificationSettingsStore notificationSettingsStore;

  // Backup / recovery feature.
  /// The recovery-center port backing the Recovery Center surface (R-BACKUP-003,
  /// R-BACKUP-004). Wired in production over the injected [Fbc1Codec] (pointy-
  /// castle Argon2id + AES-256-GCM) and an encrypted `MigrationConnectionOpener`
  /// over the sqlite3mc generation store. Restore always goes through the
  /// existing non-destructive staged generation replace protocol; the live
  /// generation is never modified until the atomic switch. Null only in builds
  /// with no production backup crypto backend.
  final RecoveryCenter? recoveryCenter;

  /// The point-in-time FBC1 exporter over the live encrypted generation
  /// (`R-BACKUP-001`). Null when no production backup crypto backend is wired.
  /// Present here so a future "create a backup" action can seal a recovery
  /// point that [recoveryCenter] then lists and restores; it never mutates the
  /// live store.
  final PointInTimeExporter? backupExporter;

  /// The user-facing backup export port (`R-BACKUP-001`). Null in a runtime
  /// without an encrypted store open, in which case the surface says export is
  /// unavailable rather than offering a button that cannot work.
  final BackupExportService? backupExport;

  /// Promptless automatic backup: takes archives nobody had to ask for and keeps
  /// each one openable by a fresh install.
  final AutomaticBackupService? automaticBackup;

  /// The policy deciding when [automaticBackup] runs.
  final AutomaticBackupScheduler? automaticBackupScheduler;

  /// Managed attachments: import, preview, external open, delete. Null in a build
  /// with no encrypted runtime, which is what kept the attachment UI hidden.
  final AttachmentStore? attachmentStore;

  /// Published-attachment reads for the note editor's list and the quota readout.
  final AttachmentReadRepository? attachmentReads;

  /// Moves attachment bytes after a sync pass. Null when sync is not configured:
  /// with no server there is nothing to transfer to.
  final AttachmentTransferDriver? attachmentTransfers;

  /// Records a reset to be carried out on the next launch.
  final PendingResetStore? pendingResets;

  /// The persisted backup-folder grant. Reports unsupported off Android, where the
  /// app writes to a real path and needs no grant.
  final BackupFolderGrant? backupFolder;

  /// What a reset requested on a previous run actually did, so the app can
  /// confirm it to the user instead of silently starting empty.
  final ResetOutcome? resetOutcome;

  // Optional cloud sync.
  /// The optional Supabase sync service, or null when sync is disabled in this
  /// build (no `FORGE_SUPABASE_URL`/`FORGE_SUPABASE_ANON_KEY`). When present the
  /// "Account & sync" surface can sign in and run a manual sync; the local-first
  /// store is unaffected either way (R-SYNC-007).
  final SupabaseSyncService? syncService;

  /// Manages the content key's lifecycle: enable sealing, unlock with a
  /// passphrase or recovery code, rotate, reissue, disable (R-SYNC-007).
  ///
  /// Present regardless of whether sync is configured in this build, because the
  /// key can be provisioned before a backend is ever linked.
  final SyncContentKeyService contentKeyService;

  /// The live sealing state shared by the push and pull paths.
  ///
  /// The UI unlocks through it so a single unlock makes both directions agree; it
  /// also distinguishes "sealing off" from "sealed but locked", which is what stops
  /// a locked session uploading cleartext.
  final ContentSealingGate sealingGate;
}

/// A Recovery-Mode entry. Existing ciphertext/key material is preserved; the UI
/// offers restore/retry rather than any reset.
///
/// When [info.isLikelyStaleInstall] is true, `main.dart` surfaces an explicit
/// "Start fresh" action. If the user confirms, it calls [clearStaleDataAndRetry]
/// which deletes all database files under [baseDirectory] (including the pointer,
/// the lock, and every generation directory) and then re-runs `bootstrapForge`.
/// Deleting the files is the **only** correct action here: the Keystore key is
/// gone, the ciphertext is unreadable, and the encrypted store cannot be opened
/// or recovered. This is a user-confirmed, data-loss-disclosed erasure, not a
/// silent reset.
final class BootstrapRecovery extends BootstrapResult {
  const BootstrapRecovery({
    required this.info,
    required this.runtimeFactory,
    this.baseDirectory,
  });

  final RecoveryModeInfo info;
  final DatabaseRuntimeFactory runtimeFactory;

  /// The base directory that holds all database files. Present when stale-data
  /// clearing is a meaningful option (i.e. when [info.isLikelyStaleInstall] is
  /// true). Null in tests and legacy callers that do not supply it.
  final String? baseDirectory;

  /// Deletes all database files under [baseDirectory] and their containing
  /// directory, leaving the app-support tree clean for a fresh install on the
  /// next `bootstrapForge` call.
  ///
  /// Safe to call only after the user has explicitly confirmed data deletion.
  /// The recovery-mode runtime has already been disposed before [baseDirectory]
  /// is ever read.
  Future<void> clearStaleData() async {
    final String? dir = baseDirectory;
    if (dir == null) {
      return;
    }
    final io.Directory directory = io.Directory(dir);
    if (directory.existsSync()) {
      await directory.delete(recursive: true);
    }
  }
}

/// Async production entry point that opens the encrypted database and wires the
/// feature services (design.md §4, §16).
///
/// Sequence:
/// 1. Initialize redacting structured logging and the pinned timezone database.
/// 2. Resolve the per-OS app-support base directory.
/// 3. Build production clocks, the UUIDv7 id generator, the sqlite3mc opener,
///    and the local device KeyVault, provisioning a key only on a provably
///    fresh install (R-SEC-001).
/// 4. Open the runtime. On Recovery Mode, return early with the reason.
/// 5. On a ready store, build the command bus + feature command/query services,
///    resolve or seed the active profile and default Life Areas, and return the
///    wired services.
Future<BootstrapResult> bootstrapForge({
  required AppConfig config,
  StructuredLogger? logger,
  String? baseDirectoryOverride,
}) async {
  final Clock clock = const SystemClock.utc();
  final StructuredLogger structuredLogger =
      logger ??
      StructuredLogger(
        utcNow: clock.utcNow,
        sinks: <LocalLogSink>[LocalLogBuffer()],
        minimumLevel: config.environment == ForgeEnvironment.production
            ? LogLevel.info
            : LogLevel.debug,
      );

  // The pinned IANA timezone database makes local-time intent deterministic
  // across runs and devices (R-GEN-004). Initializing it here loads it once.
  final TimeZoneResolver timeZoneResolver =
      TimezonePackageResolver.initialized();
  // Touch the resolver so tree-shaking keeps the initialization side effect and
  // a bad database surfaces at bootstrap rather than first use.
  timeZoneResolver.supportsZone('Etc/UTC');

  final String baseDirectory =
      baseDirectoryOverride ?? await _resolveBaseDirectory();

  // A reset the user confirmed on a previous run (R-BACKUP-004).
  //
  // Carried out HERE, before the database is opened, because this is the only
  // moment when deleting it is safe: no connection exists and no handle is held.
  // Erasing an open database can leave the app serving data it just deleted and
  // recreating parts of it on shutdown.
  //
  // Never throws. A reset that cannot finish leaves the marker in place and
  // retries on the next launch rather than blocking startup.
  final String resetBackupDirectory = await _resolveBackupDirectory(
    baseDirectory,
  );
  final PendingResetStore pendingResets = FilePendingResetStore(
    markerPath: '$baseDirectory${io.Platform.pathSeparator}pending-reset.json',
  );
  final ResetOutcome resetOutcome = await applyPendingReset(
    store: pendingResets,
    baseDirectory: baseDirectory,
    shredBackups: () async {
      // Constructed just for the shred: the live backup service does not exist
      // yet, and building one here avoids ordering this after the database.
      final FileBackupKeyEscrowStore escrows = FileBackupKeyEscrowStore(
        directory: io.Directory(resetBackupDirectory),
        logger: structuredLogger,
      );
      final FileBackupArchiveStore archives = FileBackupArchiveStore(
        directory: io.Directory(resetBackupDirectory),
      );
      final List<BackupKeyEscrow> held = await escrows.listAll();
      for (final BackupKeyEscrow escrow in held) {
        // Escrow first: without the 32-byte secret the archive cannot be opened
        // even if its bytes survive, so an interruption never leaves a readable
        // archive the user asked to destroy.
        await escrows.delete(escrow.archiveFileName);
        await archives.delete(escrow.archiveFileName);
      }
      return held.length;
    },
  );
  if (resetOutcome.localDataErased) {
    // The tree was just removed. Recreated so the opener below sees a clean,
    // present directory rather than a missing one, which some platforms report as
    // a permission error instead of "fresh install".
    await io.Directory(baseDirectory).create(recursive: true);
  }

  final IdGenerator idGenerator = UuidV7Generator(clock: clock);
  final MonotonicClock monotonicClock = SystemMonotonicClock(
    idGenerator: idGenerator,
  );

  final DatabaseRuntimePaths paths = DatabaseRuntimePaths(
    baseDirectory: baseDirectory,
  );

  // The full merged repository factory set: every feature owns its DAO, and the
  // composition root is the one place allowed to assemble them into the single
  // shared unit of work (design.md §16).
  final Map<Type, RepositoryFactory> repositoryFactories =
      <Type, RepositoryFactory>{
        ...taskRepositoryFactories,
        ...areaRepositoryFactories,
        ...noteRepositoryFactories,
        ...habitRepositoryFactories,
        ...focusRepositoryFactories,
        ...learningRepositoryFactories,
        ...goalRepositoryFactories,
        ...roadmapRepositoryFactories,
        ...plannerRepositoryFactories,
        ...fitnessRepositoryFactories,
        ...reminderRepositoryFactories,
        ...searchRepositoryFactories,
      };

  final Sqlite3mcEncryptedStoreOpener opener = Sqlite3mcEncryptedStoreOpener(
    repositoryFactories: repositoryFactories,
  );

  // The device KeyVault custodies the 32-byte database key. The ciphertext
  // probe reports whether any store already depends on the key, so a missing
  // key over existing ciphertext fails closed to Recovery Mode (R-SEC-001).
  final io.File keyFile = io.File(
    '$baseDirectory${io.Platform.pathSeparator}device.key',
  );
  final ActiveGenerationPointer pointer = ActiveGenerationPointer(
    pointerFile: paths.pointerFile,
  );
  bool ciphertextExists() =>
      paths.pointerFile.existsSync() ||
      _generationDatabaseExists(paths, opener.databaseFileName);

  // On Android, the OS Keystore entry for the device key is cleared on
  // uninstall, but the database files under getApplicationSupportDirectory()
  // can survive if the uninstall was done via developer tools (adb) or certain
  // OEM flows. This produces a `keyUnavailable` recovery entry on every
  // subsequent reinstall — the user sees "Forge needs to recover" with no data
  // loss but also no easy way forward, since there is no backup to restore from
  // and no key to rotate.
  //
  // The heuristic below detects this condition: if (a) ciphertext exists, (b)
  // the OS secret service has no key AND returned cleanly (i.e. it is not an
  // outage), and (c) we are on Android where this OS behavior is expected, then
  // the recovery info is annotated as `isLikelyStaleInstall`. The Recovery
  // screen uses this flag to surface an explicit "Start fresh" action with a
  // clear data-loss disclosure. Nothing is automatic — the user must confirm.
  Future<bool> isStaleAndroidInstall() async {
    if (!io.Platform.isAndroid) {
      return false;
    }
    if (!ciphertextExists()) {
      return false;
    }
    // Only probe if no legacy key file either — if the legacy file is present
    // we are on an established install and should not offer to wipe.
    if (keyFile.existsSync()) {
      return false;
    }
    // The key selection function already ran, but we need the raw probe result.
    // Re-check the secure store directly: if it returns null cleanly (no
    // exception) then the store is reachable but has no key — the exact
    // Android-uninstall signature.
    try {
      final String? probed = await FlutterSecureKeyStore().read(
        SecureStorageKeyVault.defaultKeyName,
      );
      // Reachable store, no key, ciphertext exists → stale install.
      return probed == null;
    } on SecureKeyStoreUnavailable {
      // The keyring itself is down; this is an outage, not a stale install.
      return false;
    }
  }

  // Select and provision the device-key custodian. The composed decision
  // prefers the OS secret service (libsecret/Keychain/DPAPI/Keystore) when it
  // is reachable and consistent with the current ciphertext, and falls back to
  // the local file vault otherwise. Provisioning happens on the chosen vault
  // and mints a key ONLY when the install is provably fresh.
  final KeyVault keyVault = await _selectAndProvisionKeyVault(
    keyFile: keyFile,
    ciphertextExists: ciphertextExists,
    logger: structuredLogger,
  );
  // Ensure the base directory exists for the pointer/lock files.
  await pointer.pointerFile.parent.create(recursive: true);

  final ForgeDatabaseRuntimeFactory runtimeFactory =
      ForgeDatabaseRuntimeFactory(
        paths: paths,
        keyVault: keyVault,
        opener: opener,
        clock: clock,
        monotonicClock: monotonicClock,
        idGenerator: idGenerator,
        initialGeneration: DatabaseGeneration(
          id: GenerationId(idGenerator.uuidV7()),
          schemaVersion: kForgeSchemaVersion,
        ),
        logger: structuredLogger,
      );

  final DatabaseRuntime runtime = await runtimeFactory.open();
  if (runtime.state != DatabaseRuntimeState.ready) {
    final RecoveryModeInfo baseInfo =
        (runtime is ForgeDatabaseRuntime ? runtime.recovery : null) ??
        const RecoveryModeInfo(reason: RecoveryReason.openFailed);
    // Annotate with the stale-install flag on Android so the Recovery screen
    // can surface an explicit "Start fresh" option. This is a best-effort probe
    // and never blocks; if it throws for any reason, the base info is used.
    RecoveryModeInfo info = baseInfo;
    if (baseInfo.reason == RecoveryReason.keyUnavailable) {
      try {
        final bool stale = await isStaleAndroidInstall();
        if (stale) {
          info = RecoveryModeInfo(
            reason: baseInfo.reason,
            detail: baseInfo.detail,
            isLikelyStaleInstall: true,
          );
        }
      } on Object {
        // Probe failed — leave info unchanged.
      }
    }
    await runtime.dispose();
    return BootstrapRecovery(
      info: info,
      runtimeFactory: runtimeFactory,
      baseDirectory: info.isLikelyStaleInstall ? baseDirectory : null,
    );
  }

  final Sqlite3mcEncryptedStore store = opener.lastOpened!;
  final ForgeSchemaDatabase db = store.database;

  // One command bus over the ready store's unit of work, with the canonical
  // in-transaction search projection registry (R-SEARCH-001). Sync registers
  // its IDs-only acceleration callback later, after its linked runtime exists.
  final AfterCommitDispatcher afterCommit = AfterCommitDispatcher();
  final ForgeCommandBus bus = ForgeCommandBus(
    unitOfWork: store.unitOfWork,
    clock: clock,
    afterCommit: afterCommit,
    searchCoordinator: buildForgeSearchRegistry(),
  );

  // Portable settings replication (R-SYNC-002). The five stores that keep a user
  // preference take this writer, so the settings row and the outbox row that says
  // "upload this" commit in ONE transaction. Written separately, a crash between
  // them would leave either a preference that never uploads or an upload request
  // for a change that was rolled back.
  //
  // A key that is not classified portable degrades to the plain device-local
  // write, so a store saving a private preference is unaffected.
  final PortableSettingsWriter portableSettingsWriter =
      ReplicatingPortableSettingsWriter(
        commandBus: bus,
        idGenerator: idGenerator,
        clock: clock,
      );

  final DriftTaskCommandService taskCommands = DriftTaskCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
  );
  final DriftHabitCommandService habitCommands = DriftHabitCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
  );
  final DriftFocusCommandService focusCommands = DriftFocusCommandService(
    bus: bus,
    clock: clock,
    monotonic: monotonicClock,
    idGenerator: idGenerator,
  );
  final DriftLifeAreaCommandService areaCommands = DriftLifeAreaCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
  );

  // ---- Tasks feature ------------------------------------------------------
  // Recurrence reuses the shared bus and the pinned timezone resolver; the
  // deletion kernel + purge preview share one TrashRegistry covering every
  // soft-deletable aggregate wired below (task, note).
  final DriftRecurrenceCommandService taskRecurrence =
      DriftRecurrenceCommandService(
        bus: bus,
        clock: clock,
        idGenerator: idGenerator,
        timeZoneResolver: timeZoneResolver,
      );
  final TrashRegistry trashRegistry = TrashRegistry(<TrashableEntity>[
    TrashableEntity(entityType: 'task', tableName: 'tasks'),
    TrashableEntity(entityType: noteTrashableEntityType, tableName: 'notes'),
  ]);
  final DeletionService taskDeletion = DeletionService(
    bus: bus,
    registry: trashRegistry,
    clock: clock,
    idGenerator: idGenerator,
  );
  final PurgePreviewService taskPurgePreview = PurgePreviewService(
    unitOfWork: store.unitOfWork,
    clock: clock,
    registry: trashRegistry,
  );

  // ---- Learning feature ---------------------------------------------------
  // One read repository instance serves both the Home resume contract and the
  // Learn tab's domain read contract (it implements both); the durable command
  // service backs create/complete/study-session flows (R-LEARN-001..004).
  final LearningReadRepository learningReads = LearningReadRepository(db);
  // One search read repository serves both the plain search service and the
  // R-SEARCH-006 filter engine (it implements both interfaces).
  final SearchReadRepository searchReads = SearchReadRepository(db);
  final DriftLearningCommandService learningCommands =
      DriftLearningCommandService(
        bus: bus,
        clock: clock,
        idGenerator: idGenerator,
      );

  // ---- Goals + roadmap feature -------------------------------------------
  final DriftGoalCommandService goalCommands = DriftGoalCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
  );
  final DriftRoadmapCommandService roadmapCommands = DriftRoadmapCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
  );

  // ---- Planner feature ----------------------------------------------------
  // The read repository loads the single area-scoped daily record for display;
  // the durable command service creates-or-updates its named sections through
  // the shared bus (R-PLAN-001, R-PLAN-004).
  final DriftPlannerCommandService plannerCommands = DriftPlannerCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
  );

  // ---- Notes feature ------------------------------------------------------
  // The deletion kernel repairs inbound wiki-link resolution in the same commit
  // as note trash/restore/purge (R-NOTE-003).
  final DriftNoteCommandService noteCommands = DriftNoteCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
  );

  // Encrypted draft journal (R-NOTE-005). Release a KeyVault lease, derive a
  // domain-separated 256-bit draft sub-key via HKDF-SHA256 (fixed info label
  // "forge-note-draft-v1") so the draft cipher key is independent of the DB
  // key, construct the synchronous AES-256-GCM cipher, then zero the copied
  // bytes and dispose the lease. The sub-key never leaves the cipher instance
  // in memory and is never persisted.
  final KeyLease draftKeyLease = await keyVault.release();
  final Uint8List profileKeyBytes = draftKeyLease.copyBytes();
  final Uint8List draftKeyBytes = _deriveNoteDraftKey(profileKeyBytes);
  // The cipher retains its own defensive copy, so the working buffers can be
  // zeroed immediately.
  final AeadNoteDraftCipher noteDraftCipher = AeadNoteDraftCipher(
    draftKeyBytes,
  );
  profileKeyBytes.fillRange(0, profileKeyBytes.length, 0);
  draftKeyBytes.fillRange(0, draftKeyBytes.length, 0);
  await draftKeyLease.dispose();
  final DriftNoteDraftJournal noteDraftJournal = DriftNoteDraftJournal(
    unitOfWork: store.unitOfWork,
    cipher: noteDraftCipher,
    clock: clock,
  );
  final DeletionService noteDeletion = DeletionService(
    bus: bus,
    registry: trashRegistry,
    clock: clock,
    idGenerator: idGenerator,
    maintenanceHooks: const <String, DeletionMaintenanceHook>{
      noteTrashableEntityType: NoteLinkDeletionMaintenance(),
    },
  );

  // ---- Fitness feature ----------------------------------------------------
  // The read repository loads templates/sessions/measurements from the active
  // generation; the command service writes through the shared bus. Water
  // tracking is optional and disabled by default (R-FIT-003): the store gates
  // water logging but is not surfaced by the V1 Fitness screen.
  final SettingsWaterTrackingStore waterTracking = SettingsWaterTrackingStore(
    db,
    clock,
    writer: portableSettingsWriter,
  );
  // One read repository instance serves both the Fitness screen's query
  // service and Home's per-day workout-activity contract (it implements the
  // latter directly) (R-FIT-001, R-HOME-001).
  final FitnessReadRepository fitnessReads = FitnessReadRepository(db);
  final DriftFitnessQueryService fitnessQuery = DriftFitnessQueryService(
    fitnessReads,
    waterTracking,
  );
  final DriftFitnessCommandService fitnessCommands = DriftFitnessCommandService(
    bus: bus,
    clock: clock,
    idGenerator: idGenerator,
    waterTracking: waterTracking,
  );

  // ---- Focus feature ------------------------------------------------------
  // One read repository instance serves the Today active-session contract, the
  // per-session detail contract, and the insights combined-time duration
  // contract (it implements all three) (R-FOCUS-003, R-FOCUS-005).
  final FocusReadRepository focusReads = FocusReadRepository(db);

  // ---- Insights feature ---------------------------------------------------
  // Weekly/monthly Insights compose only exported application contracts: the
  // planner's factual-close snapshot and the combined focus/study time union
  // over the already-built focus/learning read repositories (which implement
  // the exported duration contracts). The reproducible close-derived portion is
  // cached in `aggregate_cache`; the interval-unioned time is recomputed live
  // (R-INSIGHT-001, R-INSIGHT-004; design.md §4).
  final PeriodInsightsService insightsService = PeriodInsightsService(
    plannerSummary: PlannerSummaryRepository(PlannerReadRepository(db)),
    combinedTime: CombinedTimeMetricsService(
      focusDuration: focusReads,
      studyDuration: learningReads,
    ),
    cache: DriftAggregateCacheStore(db),
    clock: clock,
  );

  // ---- Notifications feature ---------------------------------------------
  // Bind the notification transport behind the NotificationTransport port,
  // wrap it in the rolling-horizon reconciler, and build the plugin-free
  // ReminderService. The read repository also implements the local-only
  // reconciliation projection writer, so it doubles as `projection` to persist
  // next-fire/delivery/last-diagnostic back onto reminder rows (R-NOTIFY-003).
  //
  // Windows and Linux cannot place a reminder with the OS, so both use the
  // in-app-only transport: reconciliation still records reminder state in the
  // encrypted store and the honest `osNotificationsUnavailable` diagnostic is
  // surfaced, with due reminders shown in Forge's in-app list (design §17,
  // R-NOTIFY-003). The two reasons differ and are kept apart by evidence id —
  // Windows is a deliberate scope decision (task 14.14), while Linux has no
  // `zonedSchedule` in `flutter_local_notifications_linux` at all, so every
  // placement threw `UnimplementedError` on a real desktop (ADR 0004).
  //
  // Android, iOS and macOS keep the real plugin-backed transport unchanged; its
  // construction never touches the plugin, initializing lazily and defensively
  // on the first reconcile so a missing daemon or denied permission degrades to
  // diagnostics rather than blocking bootstrap.
  //
  // Linux gets a REAL desktop notification. The platform package implements
  // `show()` but no `zonedSchedule()`, so Forge previously routed Linux to the
  // in-app-only transport, which posted nothing at all — a reminder appeared in a
  // list and the desktop never made a sound, which is indistinguishable from
  // broken. The holding is now done in Dart and the firing goes through the real
  // plugin, so the notification is genuine and audible.
  //
  // The trade is stated rather than hidden: a Dart timer only exists while the
  // process does, so `capability().requiresAppRunning` is true on Linux and the
  // reminder surface says so. Windows stays on the honest in-app path — its
  // plugin does implement `zonedSchedule`, but toast registration needs an app
  // identity this build has not configured and no Windows host was available to
  // verify it, and shipping unverified platform code is how a working fallback
  // becomes a silent failure.
  final NotificationTransport notificationTransport = io.Platform.isWindows
      ? InAppReminderTransport(
          evidenceId: InAppReminderTransport.windowsEvidence,
        )
      : io.Platform.isLinux
      ? DesktopTimerNotificationTransport(
          present: LinuxNotificationPresenter().present,
          now: () => clock.utcNow(),
          evidenceId: DesktopTimerNotificationTransport.linuxEvidence,
        )
      : LocalNotificationsTransport();
  final ReminderReadRepositoryDrift reminderReads = ReminderReadRepositoryDrift(
    db,
  );
  // Durable, device-local quiet-hours + per-category settings (R-NOTIFY-006,
  // R-SYNC-002 local-only class). Wired into the scheduling service so
  // reconciliation honors the user's saved settings, and surfaced to the
  // settings UI through the read service.
  final SettingsNotificationSettingsStore notificationSettingsStore =
      SettingsNotificationSettingsStore(
        db,
        clock,
        writer: portableSettingsWriter,
      );
  final DriftReminderReadService reminderReadService = DriftReminderReadService(
    reads: reminderReads,
    settingsStore: notificationSettingsStore,
  );
  // The durable reminder command surface backing the reminder UI. Every
  // mutation commits one atomic transaction and returns the stable committed
  // result (R-NOTIFY-001, R-GEN-005).
  final DriftReminderCommandService reminderCommands =
      DriftReminderCommandService(
        bus: bus,
        clock: clock,
        idGenerator: idGenerator,
      );
  final ReminderService reminderService = ReminderService(
    reads: reminderReads,
    scheduler: HorizonReminderScheduler(notificationTransport),
    transport: notificationTransport,
    resolver: timeZoneResolver,
    clock: clock,
    settingsStore: notificationSettingsStore,
    projection: reminderReads,
  );

  // ---- Backup / recovery feature -----------------------------------------
  // Wire the production FBC1 backup crypto (pointycastle Argon2id + AES-256-GCM)
  // behind the codec, an encrypted MigrationConnectionOpener over the same
  // sqlite3mc store the runtime uses, the point-in-time exporter, and the
  // recovery center over the existing non-destructive staged generation
  // restore (R-BACKUP-001/003/004, design.md §12). The exporter and restore
  // both need the profile cipher key to open the encrypted generation store, so
  // we release ONE KeyVault lease, hand the bytes to the opener (which keeps
  // its own hex-encoded copy), zero the working buffer, and dispose the lease.
  final KeyLease backupKeyLease = await keyVault.release();
  final Uint8List backupKeyBytes = backupKeyLease.copyBytes();
  final EncryptedMigrationConnectionOpener backupOpener =
      EncryptedMigrationConnectionOpener(
        keyBytes: backupKeyBytes,
        storeFileName: opener.databaseFileName,
      );
  backupKeyBytes.fillRange(0, backupKeyBytes.length, 0);
  await backupKeyLease.dispose();

  final Fbc1Codec backupCodec = Fbc1Codec(crypto: PointyCastleBackupCrypto());
  final MigrationLayout backupLayout = MigrationLayout(
    baseDirectory: baseDirectory,
  );
  final PointInTimeExporter backupExporter = PointInTimeExporter(
    opener: backupOpener,
    codec: backupCodec,
    now: clock.utcNow,
    storeFileName: opener.databaseFileName,
    logger: structuredLogger,
  );
  final StagedRestoreService stagedRestore = StagedRestoreService(
    layout: backupLayout,
    opener: backupOpener,
    codec: backupCodec,
    idGenerator: idGenerator,
    storeFileName: opener.databaseFileName,
    logger: structuredLogger,
  );
  // User-initiated backup export (R-BACKUP-001). Writes into a directory the
  // recovery center also scans, which is what makes an exported archive
  // restorable through the already-tested staged restore rather than through a
  // parallel path.
  //
  // On Android this is deliberately NOT the app-support directory that holds the
  // database. That directory is invisible to the user and to every file manager,
  // so an archive written there could never be copied off the device — a backup
  // the user cannot reach is not a backup. See [_resolveBackupDirectory].
  final String backupDirectory = await _resolveBackupDirectory(baseDirectory);
  final FileSystemBackupExportService backupExportService =
      FileSystemBackupExportService(
        exporter: backupExporter,
        paths: paths,
        pointer: pointer,
        destinationDirectory: io.Directory(backupDirectory),
        logger: structuredLogger,
      );

  // Automatic, promptless backup (R-BACKUP-001, R-BACKUP-003). The archive is
  // sealed under a random secret escrowed beside it, so a fresh install after a
  // reinstall can open it with nothing to type — the device key that protects the
  // live database is destroyed by uninstall and can never be restored, and a
  // person who has just reinstalled is the least likely to remember a passphrase
  // they never chose.
  //
  // The trade is explicit and user-accepted: an archive is only as private as the
  // folder holding both files. See `BackupKeyEscrow` for why the secret lives in
  // its own file rather than inside the archive — deleting it is a permanent
  // delete, and the storage can later move into an OS keystore without
  // invalidating a single existing archive.
  //
  // Android addresses this storage differently. Everything under the app's own
  // directories — including the app-specific EXTERNAL files dir — is deleted on
  // uninstall, which is precisely when a backup is needed. So on Android both
  // files live inside a folder the user granted once, addressed by document name
  // instead of by path, and they outlive the package.
  //
  // The grant is durable but revocable, so the stores treat a lost folder as
  // "no backups" rather than "damaged backups": the archives are intact and merely
  // unreachable until the folder is granted again.
  final BackupFolderGrant backupFolder = PlatformBackupFolderGrant(
    isSupported: io.Platform.isAndroid,
  );
  final bool useGrantedFolder =
      backupFolder.isSupported && await backupFolder.isGranted();
  final AutomaticBackupService automaticBackup = AutomaticBackupService(
    exportService: backupExportService,
    escrowStore: useGrantedFolder
        ? FolderBackupKeyEscrowStore(folder: backupFolder)
        : FileBackupKeyEscrowStore(
            directory: io.Directory(backupDirectory),
            logger: structuredLogger,
          ),
    archiveStore: useGrantedFolder
        ? FolderBackupArchiveStore(folder: backupFolder)
        : FileBackupArchiveStore(directory: io.Directory(backupDirectory)),
    clock: clock.utcNow,
  );
  final AutomaticBackupScheduler automaticBackupScheduler =
      AutomaticBackupScheduler(service: automaticBackup, clock: clock.utcNow);

  // What makes the schedule honest. Without a change signal the scheduler would
  // have to either back up on a fixed clock — producing archives identical to the
  // last one, which spends the rotation budget and evicts a genuinely different
  // older restore point — or compare stores, which costs an export to discover
  // there was no need for one.
  //
  // `projection` covers any content write (search projections are rebuilt in the
  // same transaction as the change that caused them) and the outbox hint covers a
  // sync-eligible edit. Marking dirty is a single field write, which is why it is
  // safe on a path that runs after every commit.
  afterCommit.register(
    CallbackAfterCommitHandler(
      kinds: const <String>{'projection', kSyncOutboxCommittedHintKind},
      callback: (AfterCommitHint _) {
        automaticBackupScheduler.noteStoreChanged();
        return Future<void>.value();
      },
    ),
  );

  // ---------------------------------------------------------------------------
  // Managed attachments (R-NOTE-006, R-SEC-002).
  //
  // Composed here for the first time: the feature has existed behind
  // `AttachmentStore` since schema v11, but nothing ever constructed it, so
  // `noteAttachmentStoreProvider` stayed null and the attachment UI hid itself.
  // Every piece it needs already existed except the cipher.
  //
  // The managed root sits under the app's own data directory, NOT the backup
  // directory: these are encrypted blobs the app owns and publishes atomically,
  // whereas a backup archive is a file the user is meant to be able to copy.
  final AttachmentCrypto attachmentCrypto = PointyCastleAttachmentCrypto();
  final ManagedFileSystem attachmentFiles = IoManagedFileSystem(
    managedRoot: io.Directory(
      '\$baseDirectory\${io.Platform.pathSeparator}attachments',
    ),
  );

  // Replication for attachment metadata. The unwrap runs inside the write
  // transaction, so the device key is released ONCE here and closed over rather
  // than leased per operation — a keystore round trip while holding a write lock
  // is how a transaction turns into a deadlock.
  final KeyLease attachmentKeyLease = await keyVault.release();
  final Uint8List attachmentKek = Uint8List.fromList(
    attachmentKeyLease.copyBytes(),
  );
  await attachmentKeyLease.dispose();
  final AttachmentOutboxEnqueuer
  attachmentReplication = AttachmentOutboxEnqueuer(
    idGenerator: idGenerator,
    unwrapDataKey: (String wrappedDek) {
      try {
        return attachmentCrypto.unwrapDek(
          wrappedDek: wrappedDek,
          kek: attachmentKek,
        );
      } on Object {
        // A locked or rotated key means "do not enqueue": a metadata row the
        // other device cannot open is worse than one that arrives later.
        return null;
      }
    },
  );

  final AttachmentReadRepository attachmentReads = AttachmentReadRepository(db);

  // Re-wraps an incoming attachment's data key under THIS device's key. The
  // synced metadata carries the key wrapped for the sending device, so without
  // this a downloaded file could never be opened here.
  final KeyVaultAttachmentKeyRewrapper attachmentRewrapper =
      KeyVaultAttachmentKeyRewrapper(
        keyVault: keyVault,
        crypto: attachmentCrypto,
      );
  final AttachmentStore attachmentStore = StagedAttachmentStore(
    unitOfWork: store.unitOfWork,
    reads: attachmentReads,
    fileSystem: attachmentFiles,
    crypto: attachmentCrypto,
    keyVault: keyVault,
    now: clock.utcNow,
    replication: attachmentReplication,
  );

  final backup_infra.RecoveryCenterService recoveryCenter =
      backup_infra.RecoveryCenterService(
        stagedRestore: stagedRestore,
        recoveryDirectories: <backup_infra.RecoveryDirectory>[
          backup_infra.RecoveryDirectory(
            path: backupDirectory,
            source: RecoverySource.userBackup,
          ),
          // Kept for platforms where the export directory differs from the
          // in-support one, so archives written by an older build stay
          // restorable rather than silently disappearing from the list.
          if (backupDirectory != '$baseDirectory/backups')
            backup_infra.RecoveryDirectory(
              path: '$baseDirectory/backups',
              source: RecoverySource.userBackup,
            ),
        ],
        logger: structuredLogger,
      );

  // Resolve or seed the active profile + default Life Areas, binding the active
  // profile onto the store BEFORE any command peeks the commit sequence.
  final FirstRunProvisioning provisioning = FirstRunProvisioning(
    clock: clock,
    idGenerator: idGenerator,
    areaCommands: areaCommands,
  );
  final ProvisionedProfile provisioned = await provisioning.ensure(
    db: db,
    bindActiveProfile: store.bindActiveProfile,
  );

  // Optional cloud sync (R-SYNC-001/005/007). Constructed ONLY when a backend
  // is configured via dart-define; otherwise sync stays entirely inert and the
  // local-first store is unchanged. The service can then sign in with
  // email/password, provision the account's remote profile, and run a manual
  // push/pull through the replaceable transport + typed remote appliers.
  final SupabaseSyncEnvironment syncEnvironment =
      SupabaseSyncEnvironment.fromEnvironment();

  // One authenticated Supabase session shared by the sync transport and the
  // content-key RPCs.
  final MutableSupabaseSyncSession supabaseSession =
      MutableSupabaseSyncSession();

  // Content sealing (R-SYNC-007). The key store is consulted here so the gate
  // knows whether the account is *sealed* before any push can happen; the key
  // itself is only unlocked later, by the user, with a passphrase or recovery
  // code. Until then the gate blocks pushing rather than letting a sealed account
  // silently upload cleartext.
  final SyncContentKeyService contentKeyService = SyncContentKeyService(
    wrapper: PointyCastleContentKeyWrapper(),
    cipher: PointyCastleSyncContentCipher(),
    store: SettingsSyncContentKeyStore(
      store.database,
      clock,
      provisioned.profileId,
    ),
    // The OS secret store keeps the unwrapped key between launches, so a
    // background sync can run without prompting. It is the same custodian that
    // already holds the local database key, so the content key gains no weaker a
    // resting place than the data it protects.
    keyCache: SecureStorageContentKeyCache(),
    // Publishing the wrapped set is what makes a SECOND device possible; without
    // it the recovery code has nothing to unwrap anywhere else. Null when no
    // backend is configured in this build.
    gateway: syncEnvironment.isEnabled
        ? SupabaseContentKeyGateway(
            baseUrl: syncEnvironment.config!.url,
            anonKey: syncEnvironment.config!.anonKey,
            session: supabaseSession,
          )
        : null,
  );
  final ContentSealingGate sealingGate = ContentSealingGate();
  if (await contentKeyService.isEnabled) {
    sealingGate.markEnabledForAccount();
  }

  final SupabaseSyncService? syncService = syncEnvironment.isEnabled
      ? _buildSupabaseSyncService(
          config: syncEnvironment.config!,
          database: db,
          unitOfWork: store.unitOfWork,
          afterCommit: afterCommit,
          clock: clock,
          monotonicClock: monotonicClock,
          idGenerator: idGenerator,
          profileId: provisioned.profileId,
          sealingGate: sealingGate,
          baseDirectory: baseDirectory,
          session: supabaseSession,
          // Feeds the pre-merge link preview (UXR-SCR-008): without a local
          // count the surface cannot state what a merge would mix, so the
          // choice would not be informed.
          localRecords: DriftLocalRecordCounter(db),
          // Feeds the per-category "what is synced" breakdown on the status
          // surface (R-SYNC-005). A single pending number cannot answer "did my
          // tasks make it", which is the question people actually ask.
          inventoryReader: DriftSyncInventoryReader(db),
          // Records the provider avatar URL at sign-in and clears it at
          // sign-out. Device-local; every device gets the same URL from the
          // provider on its own sign-in, so it is not replicated.
          avatarStore: DriftAccountAvatarStore(db, clock),
          // Without this an incoming attachment row keeps the SENDING device's
          // wrapped key, which this device cannot unwrap — the file would arrive
          // and never open.
          attachmentRewrapper: attachmentRewrapper,
        )
      : null;

  // Attachment BYTES (R-NOTE-006). Metadata replicates with everything else, but
  // a file needs its own path: it can be tens of megabytes, it must be resumable,
  // and a transfer failure must not fail the sync that carried the row.
  //
  // Without this the second device shows an attachment row with NO FILE behind
  // it — visibly broken rather than merely unavailable.
  final AttachmentTransferDriver? attachmentTransfers =
      syncEnvironment.isEnabled
      ? AttachmentTransferDriver(
          runner: AttachmentTransferRunner(
            profileId: provisioned.profileId.value,
            // Includes deleted rows so their remote objects are collected;
            // otherwise a deleted attachment's bytes stay in cloud storage after
            // every device has forgotten the row.
            candidates: attachmentReads.transferCandidatesForProfile,
            queue: AttachmentTransferQueue(
              transport: SupabaseAttachmentBlobTransport(
                baseUrl: syncEnvironment.config!.url,
                anonKey: syncEnvironment.config!.anonKey,
                session: _SyncSessionAttachmentCredentials(supabaseSession),
              ),
              blobs: ManagedFileAttachmentBlobStore(attachmentFiles),
              // Verifies the decrypted bytes against the row's hash BEFORE
              // publishing. A blob that cannot be verified is not published, and
              // "no key yet" counts as unverifiable rather than as success.
              verifier: CryptoAttachmentIntegrityVerifier(
                keyVault: keyVault,
                crypto: attachmentCrypto,
                wrappedDekFor: (String attachmentId) async {
                  final Attachment? row = await attachmentReads.find(
                    profileId: provisioned.profileId.value,
                    attachmentId: attachmentId,
                  );
                  final String? wrapped = row?.wrappedDek;
                  return (wrapped == null || wrapped.isEmpty) ? null : wrapped;
                },
              ),
            ),
          ),
        )
      : null;
  if (syncService != null) {
    // Restore any persisted session so a signed-in device resumes linked.
    //
    // Failure here must never block startup. Forge is local-first: sync is an
    // optional addition, so "the session could not be restored" has to degrade to
    // signed-out, not to an app that will not open.
    //
    // This is not defensive padding — it was measured. On a GNOME/Wayland desktop
    // with libsecret present, the keyring daemon running and the login collection
    // unlocked, `flutter_secure_storage` still returns `KeyringLocked` to the app
    // while `secret-tool` succeeds from a shell. `restore()` reads the token store,
    // so before this a Supabase-configured build did not start at all on such a
    // desktop (`integration_test/capability_probe_test.dart` records the
    // observation).
    try {
      await syncService.restore();
    } on Object {
      // Deliberately broad: every failure mode here has the same correct outcome,
      // which is to carry on unlinked. The sync surface reports its own state.
    }
  }

  // Shared by the cached Insights aggregate and the Roadmap Progress widget, so
  // both report the same derived numbers from the same policy.
  final GoalProgressReadContract goalProgressRead = GoalProgressReadService(
    goals: GoalReadRepository(db),
    roadmaps: RoadmapReadRepository(db),
  );

  return BootstrapReady(
    runtime: runtime,
    runtimeFactory: runtimeFactory,
    clock: clock,
    afterCommit: afterCommit,
    profileId: provisioned.profileId,
    profileIdentity: DriftProfileIdentityReader(db),
    // Cached under the app's own base directory, not a system image cache, so it
    // is removed with the app's data and never outlives an uninstall.
    avatarImageCache: HttpAvatarImageCache(
      cacheDirectory: io.Directory('$baseDirectory/cache/avatars'),
    ),
    quickCaptureAreaId: provisioned.defaultAreaId,
    wasSeeded: provisioned.wasSeeded,
    layoutStore: SettingsHomeLayoutStore(
      db,
      clock,
      writer: portableSettingsWriter,
    ),
    // Per-surface home-screen widget row limits. Portable like the Today layout:
    // how much a widget shows is the user's choice, not a property of one screen.
    widgetPreferencesStore: SettingsWidgetPreferencesStore(
      db,
      clock,
      writer: portableSettingsWriter,
    ),
    // Device-local appearance preferences (`G1`, `G2`) over the same atomic
    // whole-row settings upsert the other presentation preferences use.
    appearanceStore: SettingsAppearancePreferencesStore(
      db,
      clock,
      writer: portableSettingsWriter,
    ),
    // Developer options: one device-local boolean deciding whether surfaces
    // may show stable diagnostics codes and technical detail. Off by default.
    developerOptionsStore: SettingsDeveloperOptionsStore(db, clock),
    taskQuery: DriftTaskQueryService(TaskReadRepository(db)),
    taskCommands: taskCommands,
    learningResume: learningReads,
    learningActivity: learningReads,
    learningRepository: learningReads,
    learningCommands: learningCommands,
    habitQuery: DriftHabitQueryService(db),
    habitCommands: habitCommands,
    focusContract: focusReads,
    focusResumeReconciler: FocusResumeReconciler(
      repository: focusReads,
      clock: clock,
      monotonicClock: monotonicClock,
    ),
    focusActivity: focusReads,
    focusSessionRead: focusReads,
    focusCommands: focusCommands,
    // Tasks feature.
    taskRecurrence: taskRecurrence,
    taskDeletion: taskDeletion,
    taskPurgePreview: taskPurgePreview,
    // Goals + roadmap feature.
    goalRepository: GoalReadRepository(db),
    roadmapRepository: RoadmapReadRepository(db),
    goalCommands: goalCommands,
    roadmapCommands: roadmapCommands,
    // Planner feature.
    plannerRepository: PlannerReadRepository(db),
    plannerCommands: plannerCommands,
    // Notes feature (encrypted draft journal wired via the production AEAD
    // draft cipher over an HKDF-derived, domain-separated sub-key).
    noteRepository: NoteReadRepository(db),
    noteCommands: noteCommands,
    noteDeletion: noteDeletion,
    noteLinkReads: NoteLinkReadRepository(db),
    noteDraftJournal: noteDraftJournal,
    // Search feature. One SearchReadRepository implements both the plain search
    // service and the R-SEARCH-006 filter engine over the same query builder.
    searchService: searchReads,
    searchFilterEngine: searchReads,
    searchFilterOptions: SearchFilterOptionsRepository(db),
    savedFilters: SettingsSavedFiltersStore(
      db,
      clock,
      writer: portableSettingsWriter,
    ),
    // Life Areas feature.
    areaQuery: LifeAreaReadRepository(db),
    areaCommands: areaCommands,
    // Fitness feature.
    fitnessQuery: fitnessQuery,
    fitnessCommands: fitnessCommands,
    fitnessActivity: fitnessReads,
    // Insights feature.
    insightsService: insightsService,
    // Dashboard goal progress (R-INSIGHT-006): derived reproducibly from the
    // user's own goal/roadmap records via the pure derived-progress policy,
    // cached in `aggregate_cache` exactly like the period metrics.
    goalProgressMetricsService: GoalProgressMetricsService(
      progress: goalProgressRead,
      cache: DriftAggregateCacheStore(db),
      clock: clock,
    ),
    goalProgressRead: goalProgressRead,
    // Notifications feature.
    reminderService: reminderService,
    reminderCommands: reminderCommands,
    reminderReadService: reminderReadService,
    notificationSettingsStore: notificationSettingsStore,
    // Backup / recovery feature: the recovery center is now wired over the
    // production FBC1 codec + encrypted staged restore, and the point-in-time
    // exporter is available for creating recovery points. Restore always goes
    // through the existing non-destructive staged generation replace protocol.
    recoveryCenter: recoveryCenter,
    backupExporter: backupExporter,
    backupExport: backupExportService,
    automaticBackup: automaticBackup,
    automaticBackupScheduler: automaticBackupScheduler,
    attachmentStore: attachmentStore,
    attachmentReads: attachmentReads,
    attachmentTransfers: attachmentTransfers,
    pendingResets: pendingResets,
    backupFolder: backupFolder,
    resetOutcome: resetOutcome,
    // Optional cloud sync.
    syncService: syncService,
    contentKeyService: contentKeyService,
    sealingGate: sealingGate,
  );
}

/// Builds the optional Supabase sync service over the ready store's unit of
/// work (R-SYNC-001/003/005/007). The device links its own local profile id as
/// the remote profile id (first-device adoption); the account still owns it
/// server-side via auth.uid(). Only the manifest-allowlisted entities that have
/// a registered typed applier converge on pull; pushing serializes ready outbox
/// groups through the manifest/identity wire boundary.
SupabaseSyncService _buildSupabaseSyncService({
  required SyncBackendConfig config,
  required ForgeSchemaDatabase database,
  required UnitOfWork unitOfWork,
  required AfterCommitDispatcher afterCommit,
  required Clock clock,
  required MonotonicClock monotonicClock,
  required IdGenerator idGenerator,
  required ProfileId profileId,
  required ContentSealingGate sealingGate,
  required String baseDirectory,
  // Shared with the content-key gateway: one authenticated session backs both the
  // sync transport and the wrapped-key RPCs, so they cannot disagree about who is
  // signed in.
  required MutableSupabaseSyncSession session,
  required LocalRecordCounter localRecords,
  SyncInventoryReader? inventoryReader,
  AccountAvatarStore? avatarStore,
  // Null in a build with no encrypted runtime: metadata still applies, the key
  // simply cannot be re-wrapped, and the file stays unopenable until it can.
  AttachmentKeyRewrapper? attachmentRewrapper,
}) {
  final Uri baseUrl = config.url;
  final String anonKey = config.anonKey;
  final http.Client client = http.Client();

  final GoTrueAuthClient auth = GoTrueAuthClient(
    baseUrl: baseUrl,
    anonKey: anonKey,
    client: client,
  );

  // On Linux the keyring may be locked even when the daemon is present (measured
  // on GNOME/Wayland; see bootstrap comment above restore()). FlutterSecureTokenStore
  // now degrades writes to a no-op when the keyring throws, which prevents the crash,
  // but the session would not survive a restart. Fall back to FileBackedSecureTokenStore
  // on Linux so the auth session is durable via a chmod-600 file instead.
  final SecureTokenStore tokenStore = io.Platform.isLinux
      ? FileBackedSecureTokenStore(
          io.File(
            '$baseDirectory${io.Platform.pathSeparator}sync_auth_tokens.json',
          ),
        )
      : FlutterSecureTokenStore();
  final PlatformSecureRandomSource secureRandom = PlatformSecureRandomSource();
  final DeviceId authDeviceId = DeviceId(idGenerator.uuidV7());
  final SupabaseAuthStateMachine authStateMachine = SupabaseAuthStateMachine(
    clock: clock,
    ids: idGenerator,
    pkce: PkceFactory(
      random: secureRandom,
      hasher: const PointyCastleSha256Hasher(),
    ),
    antiForgery: AntiForgeryFactory(secureRandom),
    gateway: auth,
    store: tokenStore,
    deviceId: authDeviceId,
    config: AuthFlowConfig(
      // The configured default stays the custom scheme, which is what mobile
      // uses and what a cold-start deep link arrives on. Desktop overrides it
      // per request with the loopback port it actually bound; every candidate is
      // in the allowlist below, so the override can only ever select a
      // pre-registered redirect.
      redirectUri: forgeOAuthRedirectUri,
      allowlist: RedirectUriAllowlist(<String>[
        forgeOAuthRedirectUri,
        ...forgeLoopbackRedirectUris,
      ]),
      scopes: const <String>[],
      callbackProof: OAuthCallbackProof.supabaseHostedPkce,
    ),
  );
  final SupabaseGoogleAuthorizationLauncher authorizationLauncher =
      SupabaseGoogleAuthorizationLauncher(baseUrl: baseUrl);

  // Desktop receives the redirect on a loopback listener so the browser lands on
  // a real page and the tab finishes loading (RFC 8252 §7.3). Mobile keeps the
  // custom scheme: the OS switches back to the app, so there is no orphaned tab
  // to fix, and a listening socket on a phone is surface with no benefit.
  final LoopbackOAuthCallbackServer? loopbackCallbacks =
      forgeUsesLoopbackRedirect ? LoopbackOAuthCallbackServer() : null;
  final OAuthCallbackSource callbackSource =
      loopbackCallbacks ?? AppLinksOAuthCallbackSource();
  final SupabaseSyncTransport transport = SupabaseSyncTransport(
    baseUrl: baseUrl,
    anonKey: anonKey,
    session: session,
    client: client,
  );

  // The INBOUND half of live sync. The outbound half already existed (a
  // committed outbox group triggers an immediate exchange), but nothing supplied
  // `realtimeHints`, so a second device only learned of a change on its next
  // foreground or periodic sync — the delay a user reads as broken sync.
  //
  // It carries no data: a frame becomes a bare "pull in order" tick and the
  // payload is discarded, because a realtime frame arrives outside the cursor
  // and is best-effort. Convergence therefore never depends on the socket; a
  // dead socket costs latency only.
  final SupabaseRealtimeHintSource realtimeHints = SupabaseRealtimeHintSource(
    baseUrl: baseUrl,
    anonKey: anonKey,
    session: session,
  );
  final SupabaseRemoteProfileGateway gateway = SupabaseRemoteProfileGateway(
    baseUrl: baseUrl,
    anonKey: anonKey,
    session: session,
    client: client,
  );

  // The id this device would PREFER to adopt (R-SYNC-001 first-device adoption).
  // It is only a request: `ensure_remote_profile` allocates a different id when
  // this one already belongs to another account, which is exactly what happens
  // when a second account signs in on this installation.
  final RemoteProfileId remoteProfileId = RemoteProfileId(profileId.value);

  // The link is resolved by the SERVER at sign-in, not invented here. It starts
  // empty and the sync service binds it once `ensure_remote_profile` has returned
  // the authoritative remote profile id and account subject.
  //
  // Previously this was a static link built from the local profile id plus a
  // fabricated `ownerUserId`, marked `linked` before any sign-in. Push serialized
  // against that guess, so a second account pushed at the first account's remote
  // profile and was refused by RLS.
  final SyncProfileLinkHolder linkHolder = SyncProfileLinkHolder();
  final SyncIdentityTranslator identity = SyncIdentityTranslator.resolving(
    () => linkHolder.link,
  );

  // Registration order is apply order for a page's changes, so taxonomy comes
  // before dependents (design.md §8/§9, R-SYNC-004). The same registry is used
  // by ordinary pull and staged activation; there is no second merge engine.
  final RemoteApplierRegistry appliers = RemoteApplierRegistry(<RemoteApplier>[
    ...areaRemoteAppliers(profileId),
    EntityLinkApplier(profileId),
    // Portable settings: the type the server has allowlisted since 0001 and
    // nothing ever produced a row for.
    SettingsPortableApplier(profileId),
    ...taskRemoteAppliers(profileId),
    ...reminderRemoteAppliers(profileId),
    ...noteRemoteAppliers(profileId),
    // Attachment METADATA. The bytes follow over a separate resumable transfer,
    // so a row lands before its file exists locally.
    AttachmentApplier(profileId, rewrapper: attachmentRewrapper),
    ...goalRemoteAppliers(profileId),
    ...habitRemoteAppliers(profileId),
    ...learningRemoteAppliers(profileId),
    ...plannerRemoteAppliers(profileId),
    ...focusRemoteAppliers(profileId),
    ...fitnessRemoteAppliers(profileId),
  ]);
  final PullApplyCoordinator pullApply = PullApplyCoordinator(
    unitOfWork: unitOfWork,
    appliers: appliers,
    clock: clock,
  );
  final SyncAcknowledgementService acknowledgements =
      SyncAcknowledgementService(unitOfWork: unitOfWork, clock: clock);

  // Created before the engine so the engine can report into it, and attached by
  // the service below once the observable status exists.
  final SyncProgressRelay progressRelay = SyncProgressRelay();
  final PullTranslator pullTranslator = PullTranslator(
    identity,
    sealing: sealingGate,
  );
  final SupabaseSyncEngine engine = SupabaseSyncEngine(
    onProgress: progressRelay.report,
    unitOfWork: unitOfWork,
    transport: transport,
    pullApply: pullApply,
    acknowledgements: acknowledgements,
    // The same gate instance on both directions, so unlocking once makes push and
    // pull agree. A locked-but-sealed account blocks rather than downgrading
    // (R-SYNC-007).
    envelopeBuilder: PushEnvelopeBuilder(
      translator: identity,
      manifest: buildForgeReplicationManifestV1(),
      sealing: sealingGate,
    ),
    pullTranslator: pullTranslator,
    clock: clock,
    profileId: profileId,
    deviceId: DeviceId(idGenerator.uuidV7()),
    // Task 3.6 production work caps. Tests inject lower limits; pull still has
    // an absolute 64-page ceiling inside the engine.
    workBudget: SyncEngineWorkBudget(
      maxPullPages: 64,
      maxPushGroups: 100,
      maxSerializedPushBytes: 1 << 20,
    ),
  );

  // One production owner connects the pure scheduler to generation-scoped
  // engine calls. It starts paused and cannot arm a timer until account identity
  // plus staged adoption have settled. The host alone owns cadence; this adapter
  // only takes dependency-free snapshots when the host asks.
  final NetworkInterfaceSyncConnectivitySource connectivity =
      NetworkInterfaceSyncConnectivitySource.production();
  SyncRunReport? runtimeReport;
  Object? runtimeFailure;
  StackTrace? runtimeFailureStack;
  late final SupabaseSyncService syncService;
  final SyncRuntimeHost runtimeHost = SyncRuntimeHost(
    clock: monotonicClock,
    initiallyPaused: true,
    // One attempt plus one retained in-flight follow-up; zero-delay retries
    // cannot self-reschedule beyond one immediate wake.
    limits: SyncRuntimeLimits(
      maxAttemptsPerWakeCycle: 2,
      maxImmediateWakeupsPerCycle: 1,
    ),
    binding: SyncRuntimeBinding(
      scheduler: SyncScheduler(
        clock: monotonicClock,
        backoff: FullJitterBackoff(
          base: const Duration(seconds: 1),
          cap: const Duration(seconds: 30),
        ),
        entropy: RandomJitterEntropy(),
      ),
      environmentReader: connectivity.read,
      signals: SyncRuntimeSignalSources(
        realtimeHints: realtimeHints.hints,
        realtimeAvailability: realtimeHints.availability,
      ),
      engine: SyncRuntimeEngineCalls(
        push: () async {
          await engine.pushPending();
        },
        pull: () async {
          await engine.pullToHead();
        },
        pushAndPull: () async {
          runtimeReport = null;
          runtimeFailure = null;
          runtimeFailureStack = null;
          try {
            runtimeReport = await engine.syncNow();
          } on Object catch (error, stackTrace) {
            runtimeFailure = error;
            runtimeFailureStack = stackTrace;
            rethrow;
          }
        },
      ),
    ),
    onFailure: (Object error, StackTrace _) {
      syncService.reportBackgroundFailure(error);
    },
  );

  // Only a committed, non-empty outbox group emits this hint. Hints are
  // volatile acceleration; durable outbox state remains source of truth.
  afterCommit.register(
    CallbackAfterCommitHandler(
      kinds: const <String>{kSyncOutboxCommittedHintKind},
      callback: (AfterCommitHint _) {
        runtimeHost.trigger(SyncTriggerSource.localEdit);
        return Future<void>.value();
      },
    ),
  );

  Future<SyncRunReport> scheduledManualSync() async {
    runtimeReport = null;
    runtimeFailure = null;
    runtimeFailureStack = null;
    final bool started = await runtimeHost.requestManualSync();
    final Object? failure = runtimeFailure;
    if (failure != null) {
      Error.throwWithStackTrace(
        failure,
        runtimeFailureStack ?? StackTrace.current,
      );
    }
    final SyncRunReport? report = runtimeReport;
    if (!started || report == null) {
      throw const SupabaseSyncTransportException(
        SyncTransportErrorKind.network,
        hint: 'manual sync could not start in the current runtime state',
      );
    }
    return report;
  }

  final TransactionalSyncProfileLinkStore transactionalLinkStore =
      TransactionalSyncProfileLinkStore(
        database: database,
        unitOfWork: unitOfWork,
        clock: clock,
        backend: config.backendId,
      );
  final ProvisionedSupabaseBootstrapGateway bootstrapGateway =
      ProvisionedSupabaseBootstrapGateway(
        profileGateway: gateway,
        transport: transport,
        translator: pullTranslator,
      );
  final TransactionalStagedGenerationBuilder stagedBuilder =
      TransactionalStagedGenerationBuilder(
        database: database,
        unitOfWork: unitOfWork,
        appliers: appliers,
        clock: clock,
        backend: config.backendId,
        seedSource: () => TransactionalBootstrapSeed(
          changes: bootstrapGateway.stagedBaseChanges,
          cursor: bootstrapGateway.stagedCursor,
        ),
      );
  final SyncBootstrapCoordinator bootstrapCoordinator =
      SyncBootstrapCoordinator(
        gate: CommandQuiescenceGate(),
        inventory: TransactionalLocalGenerationInventory(
          database: database,
          unitOfWork: unitOfWork,
        ),
        stagedBuilder: stagedBuilder,
        rebaser: const JournalReplayRebaser(),
        gateway: bootstrapGateway,
        verifier: const TransactionalBootstrapManifestVerifier(),
      );
  final LinkAdoptionService linkAdoption = LinkAdoptionService(
    coordinator: bootstrapCoordinator,
    gateway: bootstrapGateway,
    linkStore: transactionalLinkStore,
    localDigest: TransactionalLocalManifestDigestSource(localRecords),
    auth: SupabaseAuthSessionController(authStateMachine),
  );

  syncService = SupabaseSyncService(
    localProfileId: profileId,
    localRecords: localRecords,
    inventoryReader: inventoryReader,
    progressRelay: progressRelay,
    avatarStore: avatarStore,
    // Null on mobile: the custom-scheme redirect is registered with the OS and
    // needs nothing started before the browser opens.
    prepareRedirect: loopbackCallbacks?.start,
    auth: auth,
    authStateMachine: authStateMachine,
    authorizationLauncher: authorizationLauncher,
    callbackSource: callbackSource,
    tokenStore: tokenStore,
    session: session,
    profileGateway: gateway,
    engine: engine,
    clock: clock,
    backendId: config.backendId,
    remoteProfileId: remoteProfileId,
    linkHolder: linkHolder,
    linkStore: transactionalLinkStore,
    linkAdoption: linkAdoption,
    bootstrapGateway: bootstrapGateway,
    runtimeHost: runtimeHost,
    liveHints: realtimeHints,
    // Mirrored onto SyncStatus so the Account & sync screen can say whether
    // live updates are actually running. Without this the only two states a
    // user could distinguish were "sync works" and "sync is broken" — a
    // channel that never connected looked exactly like one that did.
    liveChannelAvailability: realtimeHints.availability,
    scheduledManualSync: scheduledManualSync,
  );
  return syncService;
}

/// Fixed HKDF `info` label that domain-separates the note-draft sub-key from
/// the database key (and any future derived keys). Bump the version suffix if
/// the draft cipher's key derivation ever changes.
const String _kNoteDraftKeyInfo = 'forge-note-draft-v1';

/// Derives a dedicated 256-bit note-draft sub-key from the released profile key
/// using HKDF-SHA256 with a fixed `info` label (no salt). This keeps the draft
/// cipher key cryptographically independent of the DB key (R-NOTE-005).
Uint8List _deriveNoteDraftKey(Uint8List profileKey) {
  final pc.HKDFKeyDerivator hkdf = pc.HKDFKeyDerivator(pc.SHA256Digest())
    ..init(
      pc.HkdfParameters(
        profileKey,
        32,
        null,
        Uint8List.fromList(utf8.encode(_kNoteDraftKeyInfo)),
      ),
    );
  final Uint8List out = Uint8List(32);
  hkdf.deriveKey(null, 0, out, 0);
  return out;
}

/// Selects and provisions the device-key custodian using the composed,
/// fail-safe decision rule (R-SEC-001). The overriding invariant is: NEVER mint
/// a fresh key while ciphertext exists — when in doubt, fail closed to Recovery
/// Mode rather than reset an existing encrypted store.
///
/// Decision rule (documented and implemented below):
///   a. A legacy `device.key` file already exists → use [LocalFileKeyVault]. It
///      is authoritative for already-provisioned installs; we do NOT migrate or
///      re-key an existing install into secure storage.
///   b. Otherwise probe the OS secret service by attempting to READ the key:
///      - The store is UNAVAILABLE ([SecureKeyStoreUnavailable]) → fall back to
///        [LocalFileKeyVault] so a headless box with no keyring still opens. A
///        downgrade is safe because the file vault ALSO refuses to mint over
///        existing ciphertext: if ciphertext exists it enters Recovery Mode,
///        and it only mints when the install is provably fresh (no ciphertext).
///      - The store is reachable and HAS the key → use [SecureStorageKeyVault].
///      - The store is reachable, has NO key, but ciphertext EXISTS (a pointer
///        or generation database is present) → Recovery Mode territory. Use
///        [SecureStorageKeyVault]; its [SecureStorageKeyVault.ensureProvisioned]
///        will NOT mint, and a later `release()` fails closed to
///        [KeyVaultState.recoveryRequired].
///      - The store is reachable, has NO key, and NO ciphertext (provably
///        fresh) → use [SecureStorageKeyVault] and provision the key in secure
///        storage.
///
/// The probe itself can only ever DOWNGRADE to the file vault on a genuine
/// [SecureKeyStoreUnavailable]; the "reachable, no key, ciphertext exists" case
/// does not throw from `ensureProvisioned`, so it never downgrades — it stays
/// on the secure vault and fails closed. Combined with the file vault's own
/// no-mint-over-ciphertext guard, a fresh key can never be minted over existing
/// ciphertext by any path.
Future<KeyVault> _selectAndProvisionKeyVault({
  required io.File keyFile,
  required bool Function() ciphertextExists,
  required StructuredLogger logger,
}) async {
  void note(String eventCode) => logger.log(
    level: LogLevel.info,
    component: 'bootstrap.keyvault',
    eventCode: eventCode,
  );

  LocalFileKeyVault buildFileVault() =>
      LocalFileKeyVault(keyFile: keyFile, ciphertextExists: ciphertextExists);

  // (a) An existing legacy key file is authoritative. Never migrate/re-key.
  if (keyFile.existsSync()) {
    note('selected.file.legacy');
    final LocalFileKeyVault vault = buildFileVault();
    await vault.ensureProvisioned();
    return vault;
  }

  // (b) No legacy file: probe the OS secret service and prefer it when usable.
  final FlutterSecureKeyStore store = FlutterSecureKeyStore();
  try {
    // Probe by reading the key. A reachable store returns a value or null; an
    // outage throws SecureKeyStoreUnavailable (caught below to fall back).
    final String? probed = await store.read(
      SecureStorageKeyVault.defaultKeyName,
    );
    note(probed != null ? 'probe.secure.has_key' : 'probe.secure.no_key');

    final SecureStorageKeyVault vault = SecureStorageKeyVault(
      store: store,
      ciphertextExists: ciphertextExists,
    );
    // ensureProvisioned handles every reachable sub-case:
    //  * HAS key                       → available, no write.
    //  * NO key + ciphertext exists    → recoveryRequired, no mint.
    //  * NO key + no ciphertext (fresh)→ mint + write to secure storage.
    // Any mid-flight outage during this step throws SecureKeyStoreUnavailable
    // and is handled by the catch below (fail-safe downgrade).
    await vault.ensureProvisioned();
    note('selected.secure');
    return vault;
  } on SecureKeyStoreUnavailable catch (error) {
    // The secret service is unreachable. Fall back to the local file vault so
    // the app still opens. This downgrade cannot mint over ciphertext: the file
    // vault only mints when provably fresh; with existing ciphertext it enters
    // Recovery Mode instead (R-SEC-001).
    note('selected.file.secure_unavailable');
    logger.log(
      level: LogLevel.warning,
      component: 'bootstrap.keyvault',
      eventCode: 'secure_unavailable',
      attributes: <String, LogAttribute>{
        'detail': LogAttribute.operational(error.message),
      },
    );
    final LocalFileKeyVault vault = buildFileVault();
    await vault.ensureProvisioned();
    return vault;
  }
}

bool _generationDatabaseExists(
  DatabaseRuntimePaths paths,
  String databaseFileName,
) {
  final io.Directory generation = io.Directory(
    paths.generationDirectory(paths.initialGenerationDirectoryName),
  );
  if (!generation.existsSync()) {
    return false;
  }
  return io.File(
    '${generation.path}${io.Platform.pathSeparator}$databaseFileName',
  ).existsSync();
}

/// Resolves the base directory for Forge's local data, choosing a per-platform
/// strategy.
///
/// On mobile (Android/iOS) the process has no meaningful HOME/XDG environment,
/// so the OS-sandboxed application-support directory is resolved via
/// path_provider (`getApplicationSupportDirectory`) — a private, persistent,
/// backup-excluded location the app can always write. On desktop the existing
/// dependency-free environment lookup is kept unchanged, so desktop/Linux
/// behavior and tests are entirely unaffected.
Future<String> _resolveBaseDirectory() async {
  if (io.Platform.isAndroid || io.Platform.isIOS) {
    final io.Directory supportDir = await getApplicationSupportDirectory();
    return '${supportDir.path}${io.Platform.pathSeparator}forge';
  }
  return _resolveAppSupportDirectory();
}

/// Resolves where exported backup archives are written (R-BACKUP-001).
///
/// Everywhere except Android this is `<base>/backups`, alongside the rest of the
/// app's data — on Linux that is `~/.local/share/forge/backups`, which the user
/// can already open, copy, and sync.
///
/// On Android `<base>` is the application-support sandbox. It is not browsable by
/// any file manager and is not reachable over USB/MTP, so an archive written
/// there cannot be copied off the device: the only "backup" a user could make was
/// one they could never retrieve. This returns the app-specific *external* files
/// directory instead, which is visible to file managers and to a connected
/// computer, so an archive can actually be moved somewhere durable before a
/// reinstall.
///
/// This is an improvement, not a cure: app-specific external storage is still
/// removed when the package is uninstalled. Surviving uninstall requires writing
/// to shared media storage, which needs a platform channel this build does not
/// have — so the export surface states plainly that the file must be copied
/// elsewhere rather than implying it is safe where it lands.
///
/// Falls back to `<base>/backups` whenever external storage is unavailable (no
/// SD/emulated volume mounted), so export never becomes impossible.
Future<String> _resolveBackupDirectory(String baseDirectory) async {
  const String fallbackSuffix = 'backups';
  if (!io.Platform.isAndroid) {
    return '$baseDirectory/$fallbackSuffix';
  }
  try {
    final io.Directory? external = await getExternalStorageDirectory();
    if (external != null) {
      final String sep = io.Platform.pathSeparator;
      return '${external.path}${sep}forge$sep$fallbackSuffix';
    }
  } on Object {
    // Fall through to the private location rather than failing bootstrap.
  }
  return '$baseDirectory/$fallbackSuffix';
}

/// Resolves the per-OS application-support directory for Forge's local data on
/// desktop platforms.
///
/// path_provider is intentionally avoided on desktop to keep the dependency
/// surface small;
/// the standard per-OS locations are derived from the environment:
/// * Linux: `$XDG_DATA_HOME` or `~/.local/share`
/// * macOS: `~/Library/Application Support`
/// * Windows: `%APPDATA%`
/// A `forge` subdirectory isolates the app's files.
String _resolveAppSupportDirectory() {
  final Map<String, String> env = io.Platform.environment;
  final String sep = io.Platform.pathSeparator;
  String base;
  if (io.Platform.isWindows) {
    base = env['APPDATA'] ?? env['LOCALAPPDATA'] ?? io.Directory.current.path;
  } else if (io.Platform.isMacOS) {
    final String home = env['HOME'] ?? io.Directory.current.path;
    base = '$home${sep}Library${sep}Application Support';
  } else {
    // Linux and other POSIX desktops.
    final String? xdg = env['XDG_DATA_HOME'];
    if (xdg != null && xdg.isNotEmpty) {
      base = xdg;
    } else {
      final String home = env['HOME'] ?? io.Directory.current.path;
      base = '$home$sep.local${sep}share';
    }
  }
  return '$base${sep}forge';
}

/// Adapts the shared Supabase sync session to the narrow credential view an
/// attachment transfer needs (R-NOTE-006).
///
/// Reads through to the live session on every access rather than copying, so a
/// sign-out or token refresh takes effect on the next transfer instead of leaving
/// the queue holding a stale token.
final class _SyncSessionAttachmentCredentials
    implements AttachmentTransportSession {
  _SyncSessionAttachmentCredentials(this._session);

  final MutableSupabaseSyncSession _session;

  @override
  String? get accessToken => _session.accessToken;

  @override
  String? get ownerPathSegment => _session.remoteProfileId?.value;
}
