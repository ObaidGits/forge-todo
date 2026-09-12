import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/global_capture_shortcut_providers.dart';
import 'package:forge/app/navigation/forge_destination.dart';
import 'package:forge/app/navigation/forge_scaffold.dart';
import 'package:forge/app/routing/canonical_route.dart';
import 'package:forge/app/routing/saved_filter_task_list_screen.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/app/widgets/widgets_screen.dart';
import 'package:forge/core/ui/forge_error.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/core/ui/reachability_slots.dart';
import 'package:forge/features/areas/presentation/life_area_management_screen.dart';
import 'package:forge/features/backup/presentation/backup_export_page.dart';
import 'package:forge/features/backup/presentation/recovery_center_page.dart';
import 'package:forge/features/backup/presentation/reset_page.dart';
import 'package:forge/features/fitness/presentation/fitness_screen.dart';
import 'package:forge/features/fitness/presentation/fitness_template_screen.dart';
import 'package:forge/features/fitness/presentation/fitness_workout_screen.dart';
import 'package:forge/features/focus/presentation/focus_screen.dart';
import 'package:forge/features/focus/presentation/focus_session_screen.dart';
import 'package:forge/features/goals/presentation/goal_detail_screen.dart';
import 'package:forge/features/goals/presentation/goal_list_screen.dart';
import 'package:forge/features/goals/presentation/roadmap_outline_screen.dart';
import 'package:forge/features/habits/presentation/habit_detail_screen.dart';
import 'package:forge/features/habits/presentation/habit_list_screen.dart';
import 'package:forge/features/home/presentation/today_screen.dart';
import 'package:forge/features/insights/presentation/dashboard_screen.dart';
import 'package:forge/features/insights/presentation/insights_recap_screen.dart';
import 'package:forge/features/learning/presentation/learning_item_screen.dart';
import 'package:forge/features/learning/presentation/learning_list_screen.dart';
import 'package:forge/features/learning/presentation/learning_resource_screen.dart';
import 'package:forge/features/notes/presentation/backlinks_panel.dart';
import 'package:forge/features/notes/presentation/note_editor_screen.dart';
import 'package:forge/features/notes/presentation/note_list_screen.dart';
import 'package:forge/features/notifications/domain/reminder.dart';
import 'package:forge/features/notifications/presentation/notification_settings_screen.dart';
import 'package:forge/features/notifications/presentation/reminder_list_section.dart';
import 'package:forge/features/notifications/presentation/reminder_providers.dart';
import 'package:forge/features/onboarding/presentation/onboarding_screen.dart';
import 'package:forge/features/planner/presentation/planner_screen.dart';
import 'package:forge/features/planner/presentation/planning_period_screen.dart';
import 'package:forge/features/search/presentation/search_screen.dart';
import 'package:forge/features/security/presentation/app_lock_settings_tile.dart';
import 'package:forge/features/security/presentation/pin_change_screen.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/features/security/presentation/pin_set_screen.dart';
import 'package:forge/features/settings/presentation/settings_screen.dart';
import 'package:forge/features/sync/presentation/account_sync_screen.dart';
import 'package:forge/features/sync/presentation/account_sync_settings_tile.dart';
import 'package:forge/features/tasks/application/task_views.dart';
import 'package:forge/features/tasks/presentation/task_detail_screen.dart';
import 'package:forge/features/tasks/presentation/task_list_screen.dart';
import 'package:forge/features/widgets/application/widget_link_dispatcher.dart';
import 'package:go_router/go_router.dart';

/// Resolves an inbound widget deep link to an in-app route, or null when the
/// link cannot be used. Implementations may also start the link's command.
typedef WidgetLinkRoute = String? Function(Uri uri);

GoRouter createForgeRouter({
  String initialLocation = '/today',
  UriPolicy? uriPolicy,

  /// Resolves an inbound widget deep link to the route it should open, and
  /// starts any command it carries. Returns null when the link is unusable.
  ///
  /// Injected rather than read from a provider so the router stays constructible
  /// in tests without a widget host.
  WidgetLinkRoute? onWidgetLink,
  VoidCallback? onQuickCapture,
  VoidCallback? onRequestQuit,
  bool? showMenuBar,
}) {
  final UriPolicy policy = uriPolicy ?? UriPolicy();
  return GoRouter(
    initialLocation: initialLocation,
    // OAuth callbacks arrive as `forge://auth/callback?code=…`. go_router
    // interprets the platform's initial deep-link URI as the starting route,
    // which causes it to try navigating to that URI and hit the error builder
    // with "This link cannot be opened". The callback is handled entirely by
    // AppLinksOAuthCallbackSource (supabase_oauth.dart) — it never belongs in
    // the router. Setting overridePlatformDefaultLocation ensures the router
    // always starts at [initialLocation] regardless of how the OS launched the
    // app, while the app_links stream delivers the callback to the auth layer.
    //
    // This flag covers the **cold** start only. When the app is already running —
    // which is the normal Google sign-in case, because Forge itself launched the
    // browser — Android redelivers the callback as a new intent and Flutter pushes
    // it through `didPushRouteInformation`. go_router then tries to match
    // `forge://auth/callback` as a route, fails, and shows the invalid-link page
    // over a sign-in that was actually succeeding. [onException] below is what
    // closes that warm-start path.
    overridePlatformDefaultLocation: true,
    // An unmatched location is either an OAuth callback that must return to the
    // account surface, or a genuinely bad link that must be reported.
    onException: (BuildContext context, GoRouterState state, GoRouter router) {
      if (isForgeAuthCallbackLocation(state.uri)) {
        // Returning without resolving the exception leaves go_router on its
        // generated error page. Navigate explicitly while app_links completes
        // the PKCE exchange independently (R-SYNC-001, R-SEC-005; tasks 2.3,
        // 9.4). This URI is transport, never navigation.
        router.go('/account-sync');
        return;
      }
      // A widget tap arrives as `forge://widget/open?surface=…` (or the signed
      // `/intent` form). go_router cannot match either as a route, so before
      // this existed EVERY widget tap fell through to the invalid-link page.
      // A widget-shaped link now always opens the app: a good one lands on its
      // surface, an unusable one lands on Today rather than on an error the
      // user cannot act on.
      if (WidgetLinkDispatcher.isWidgetLink(state.uri)) {
        router.go(onWidgetLink?.call(state.uri) ?? '/today');
        return;
      }
      router.go(forgeInvalidLinkRoute);
    },
    restorationScopeId: 'forgeRouter',
    routes: <RouteBase>[
      // The retained first-run/onboarding flow is a global, single focused step
      // flow — never multi-pane (design feature-composition matrix) — so it sits
      // outside the navigation ShellRoute rather than inside a shell tab
      // (`UXR-SCR-010`).
      // The rejected-inbound-link surface. A real route rather than only the
      // error builder, so [onException] can send a bad link here while ignoring
      // an OAuth callback.
      GoRoute(
        path: forgeInvalidLinkRoute,
        name: 'invalid-link',
        pageBuilder: (BuildContext context, GoRouterState state) =>
            MaterialPage<void>(
              key: state.pageKey,
              restorationId: 'route-invalid-link',
              child: Scaffold(
                body: ForgeErrorView(
                  title: context.l10n.invalidLinkTitle,
                  message: context.l10n.invalidLinkMessage,
                  onReturnToday: () => context.go('/today'),
                ),
              ),
            ),
      ),
      GoRoute(
        path: '/onboarding',
        name: 'onboarding',
        pageBuilder: (BuildContext context, GoRouterState state) =>
            MaterialPage<void>(
              key: state.pageKey,
              restorationId: 'route-onboarding',
              child: const OnboardingScreen(),
            ),
      ),
      ShellRoute(
        restorationScopeId: 'forgeShell',
        builder: (BuildContext context, GoRouterState state, Widget child) =>
            Consumer(
              builder: (BuildContext context, WidgetRef ref, Widget? _) =>
                  ForgeScaffold(
                    onQuickCapture: onQuickCapture,
                    onRequestQuit: onRequestQuit,
                    showMenuBar: showMenuBar,
                    // The resolved capture shortcut drives the shell key
                    // binding and the help dialog (`UXR-CAP-011`); when
                    // "Not assigned" no capture chord is bound but the app-bar,
                    // menu, palette, and FAB paths remain.
                    captureShortcut: ref.watch(globalCaptureShortcutProvider),
                    child: child,
                  ),
            ),
        routes: <RouteBase>[
          _route(
            '/today',
            'today',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const TodayScreen(),
          ),
          _route(
            '/tasks',
            'tasks',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const TaskListScreen(initialView: TaskListView.today),
          ),
          _route(
            '/tasks/today',
            'tasksToday',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const TaskListScreen(initialView: TaskListView.today),
          ),
          _route(
            '/tasks/upcoming',
            'tasksUpcoming',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const TaskListScreen(initialView: TaskListView.upcoming),
          ),
          _route(
            '/tasks/completed',
            'tasksCompleted',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const TaskListScreen(initialView: TaskListView.completed),
          ),
          _route(
            '/tasks/filter/:filterId',
            'taskFilter',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                SavedFilterTaskListScreen(
                  filterId: state.pathParameters['filterId'] ?? '',
                ),
          ),
          _route(
            '/tasks/:taskId',
            'taskDetail',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                TaskDetailScreen(
                  taskId: state.pathParameters['taskId'] ?? '',
                  remindersSlot: _remindersSlot(
                    ReminderOwnerType.task,
                    const <ReminderCategory>[
                      ReminderCategory.task,
                      ReminderCategory.deadline,
                    ],
                  ),
                  backlinksSlot: _backlinksSlot(CanonicalEntityType.task),
                ),
          ),
          _route(
            '/goals',
            'goals',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const GoalListScreen(),
          ),
          _route(
            '/goals/:goalId',
            'goalDetail',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                GoalDetailScreen(
                  goalId: state.pathParameters['goalId'] ?? '',
                  backlinksSlot: _backlinksSlot(CanonicalEntityType.goal),
                ),
          ),
          _route(
            '/goals/:goalId/roadmap',
            'roadmap',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                RoadmapOutlineScreen(
                  goalId: state.pathParameters['goalId'] ?? '',
                ),
          ),
          _route(
            '/learn',
            'learn',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const LearningListScreen(),
          ),
          _route(
            '/learn/:resourceId',
            'learningResource',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                LearningResourceScreen(
                  resourceId: state.pathParameters['resourceId'] ?? '',
                  remindersSlot: _remindersSlot(
                    ReminderOwnerType.study,
                    const <ReminderCategory>[ReminderCategory.study],
                  ),
                  backlinksSlot: _backlinksSlot(
                    CanonicalEntityType.learningResource,
                  ),
                ),
          ),
          _route(
            '/learn/:resourceId/item/:itemId',
            'learningItem',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                LearningItemScreen(
                  resourceId: state.pathParameters['resourceId'] ?? '',
                  itemId: state.pathParameters['itemId'] ?? '',
                ),
          ),
          _route(
            '/habits',
            'habits',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const HabitListScreen(),
          ),
          _route(
            '/habits/:habitId',
            'habitDetail',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                HabitDetailScreen(
                  habitId: state.pathParameters['habitId'] ?? '',
                  remindersSlot: _remindersSlot(
                    ReminderOwnerType.habit,
                    const <ReminderCategory>[ReminderCategory.habit],
                  ),
                  backlinksSlot: _backlinksSlot(CanonicalEntityType.habit),
                ),
          ),
          _route(
            '/notes',
            'notes',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const NoteListScreen(),
          ),
          _route(
            '/notes/:noteId',
            'noteDetail',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                NoteEditorScreen(noteId: state.pathParameters['noteId'] ?? ''),
          ),
          _route(
            '/planner',
            'planner',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const PlannerScreen(),
          ),
          // A planningPeriodId is the opaque record id (a UUID), so this route
          // loads that exact area-scoped record via PlannerRepository.findById
          // and renders an editor bound to it, showing only the named sections
          // applicable to its kind (day vs week/month) (R-PLAN-001, R-PLAN-004).
          _route(
            '/planner/:planningPeriodId',
            'planningPeriod',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                PlanningPeriodScreen(
                  periodId: state.pathParameters['planningPeriodId'] ?? '',
                ),
          ),
          _route(
            '/focus',
            'focus',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const FocusScreen(),
          ),
          _route(
            '/focus/:sessionId',
            'focusSession',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                FocusSessionScreen(
                  sessionId: state.pathParameters['sessionId'] ?? '',
                ),
          ),
          _route(
            '/fitness',
            'fitness',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const FitnessScreen(),
          ),
          // A workout id is the canonical logged-session id (see
          // WorkoutSearchProjector / CanonicalEntityType.workout), so this
          // route renders that session's read-only detail: its exercises and
          // sets shown exactly as recorded, non-medical (R-FIT-004, R-FIT-005).
          // A workout PLAN (template). Declared before the workout route so
          // `/fitness/template/<id>` is not swallowed by `:workoutId`.
          _route(
            '/fitness/template/:templateId',
            'fitnessTemplate',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                FitnessTemplateScreen(
                  templateId: state.pathParameters['templateId'] ?? '',
                ),
          ),
          _route(
            '/fitness/:workoutId',
            'workout',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                FitnessWorkoutScreen(
                  workoutId: state.pathParameters['workoutId'] ?? '',
                  remindersSlot: _remindersSlot(
                    ReminderOwnerType.workout,
                    const <ReminderCategory>[ReminderCategory.workout],
                  ),
                  backlinksSlot: _backlinksSlot(CanonicalEntityType.workout),
                ),
          ),
          // Insights has no navigation-rail tab; it is reached from the
          // Settings hub like Fitness, so it highlights the Settings
          // destination (R-INSIGHT-001; ux-design nav map).
          _route(
            '/insights',
            'insights',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const InsightsRecapScreen(),
          ),
          // The Dashboard has no navigation-rail tab; it is reached from the
          // Settings hub and Today like Insights, so it highlights the Settings
          // destination (R-INSIGHT-006; ux-design nav map). It aggregates
          // derived goal progress with the period metrics; no composite score.
          _route(
            '/dashboard',
            'dashboard',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const DashboardScreen(),
          ),
          // The Recovery Center has no navigation-rail tab; it is reached from
          // the Settings hub like Fitness/Insights, so it highlights the
          // Settings destination (R-BACKUP-003, R-BACKUP-004; ux-design nav
          // map). Restore is always the existing non-destructive staged
          // generation restore.
          _route(
            '/recovery',
            'recovery',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const RecoveryCenterPage(),
          ),
          // Backup export (R-BACKUP-001), the other half of the Recovery
          // Center: it creates the archives that surface restores. Reached from
          // the Settings hub, so it highlights the Settings destination. Export
          // only reads the live store, so this route is non-destructive.
          _route(
            '/backup-export',
            'backupExport',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const BackupExportPage(),
          ),
          // Widgets (R-WIDGET-001..005). Its own destination rather than a
          // paragraph inside Settings: widgets are the only surface a user reads
          // without opening the app, and the previews here are the only way to
          // tell a working widget from a broken one.
          _route(
            '/widgets',
            'widgets',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const WidgetsScreen(),
          ),
          // Delete data & reset (R-BACKUP-004). Deliberately a separate surface
          // from backup export: every action here is irreversible, and mixing
          // them with the create/restore flow invites a mis-tap on the one
          // control that cannot be undone.
          _route(
            '/reset',
            'reset',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const ResetPage(),
          ),
          // Optional cloud sync (R-SYNC-001/005/007). Reached from the Settings
          // hub only when a backend is configured; otherwise the screen shows
          // an honest "not configured" state. Highlights the Settings dest.
          _route(
            '/account-sync',
            'accountSync',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const AccountSyncScreen(),
          ),
          _route(
            '/search',
            'search',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const SearchScreen(),
          ),
          _route(
            '/settings',
            'settings',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                const SettingsScreen(
                  appLockTile: AppLockSettingsTile(),
                  accountSyncTile: AccountSyncSettingsTile(),
                ),
          ),
          _route(
            '/settings/:section',
            'settingsSection',
            policy,
            content: (BuildContext context, GoRouterState state) =>
                switch (state.pathParameters['section']) {
                  'areas' => const LifeAreaManagementScreen(),
                  'notifications' => const NotificationSettingsScreen(),
                  'app-lock' => const _AppLockRoute(),
                  _ => const SettingsScreen(
                    appLockTile: AppLockSettingsTile(),
                    accountSyncTile: AccountSyncSettingsTile(),
                  ),
                },
          ),
        ],
      ),
    ],
    // No `errorBuilder`: go_router permits exactly one of `onException`,
    // `errorBuilder`, or `errorPageBuilder`. `onException` is the one that can
    // tell an OAuth callback apart from a bad link, and it renders the same
    // invalid-link surface by navigating to [forgeInvalidLinkRoute].
  );
}

/// The route that reports a rejected inbound link.
///
/// [onException] navigates here instead of letting go_router fall through to
/// [errorBuilder], so an OAuth callback and a genuinely bad link can be told
/// apart — the callback must be ignored, this must be shown.
const String forgeInvalidLinkRoute = '/invalid-link';

/// Whether [uri] is Forge's OAuth callback rather than a navigable route.
///
/// Matched on scheme + host only, deliberately: the router's job here is to
/// recognise "this is the auth transport, not navigation" and step aside. The
/// strict checks that decide whether the callback is *acceptable* — exact path,
/// no port, no fragment, a `code` or `error` parameter — belong to
/// `AppLinksOAuthCallbackSource.accepts`, which is the security boundary. A
/// malformed callback is dropped there rather than being routed here as a link.
bool isForgeAuthCallbackLocation(Uri uri) {
  if (uri.scheme == 'forge' && uri.host == 'auth') {
    return true;
  }
  // A warm-start intent can arrive with the scheme and host already consumed,
  // leaving only the path (`/callback`) as the pushed location.
  return uri.scheme.isEmpty && uri.host.isEmpty && uri.path == '/callback';
}

/// Builds the reminders reachability slot a detail screen renders with its
/// resolved owner id (R-NOTIFY-001). The router is the single composition seam
/// that binds a feature screen to the notifications feature's UI, so screens
/// never import another feature's presentation (design.md §4/§17).
ReminderEntrySlotBuilder _remindersSlot(
  ReminderOwnerType ownerType,
  List<ReminderCategory> allowedCategories,
) {
  return (String ownerId) => RemindersEntryButton(
    owner: ReminderOwnerRef(ownerType: ownerType, ownerId: ownerId),
    allowedCategories: allowedCategories,
  );
}

/// Builds the note-backlinks slot a detail screen renders with its resolved
/// entity id (R-NOTE-002), bound here to the notes feature's panel.
BacklinksSlotBuilder _backlinksSlot(String targetType) {
  return (String targetId) =>
      BacklinksPanel(targetType: targetType, targetId: targetId);
}

GoRoute _route(
  String path,
  String name,
  UriPolicy policy, {
  Widget Function(BuildContext context, GoRouterState state)? content,
}) {
  // The restoration id and placeholder destination derive from the single
  // authoritative route→destination map (`UXR-IA-003`), so the router no longer
  // carries its own per-route destination tag that could drift from the shell.
  final ForgeDestination destination = ForgeDestination.forLocation(path);
  return GoRoute(
    path: path,
    name: name,
    pageBuilder: (BuildContext context, GoRouterState state) {
      final UriRejection? rejection = policy.validateRouteLocation(
        state.uri.path,
      );
      final Widget child = rejection == null
          ? (content?.call(context, state) ??
                _RoutePlaceholder(destination: destination))
          : ForgeErrorView(
              title: context.l10n.invalidLinkTitle,
              message: context.l10n.invalidLinkMessage,
              onReturnToday: () => context.go('/today'),
            );
      return MaterialPage<void>(
        key: state.pageKey,
        restorationId: rejection == null
            ? 'route-${destination.name}'
            : 'invalidLink',
        child: child,
      );
    },
  );
}

/// The app-lock (PIN) management route (R-SEC-006). Chooses the set or change
/// surface based on whether a PIN is already configured on the vault.
final class _AppLockRoute extends ConsumerWidget {
  const _AppLockRoute();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PinLockState lock = ref.watch(pinLockControllerProvider);
    return lock.isConfigured ? const PinChangeScreen() : const PinSetScreen();
  }
}

final class _RoutePlaceholder extends StatelessWidget {
  const _RoutePlaceholder({required this.destination});

  final ForgeDestination destination;

  @override
  Widget build(BuildContext context) {
    final String section = destination.label(context.l10n);
    return ListView(
      restorationId: 'content-${destination.name}',
      padding: const EdgeInsets.all(ForgeSpacing.lg),
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: ForgeSizes.readableContentMaxWidth,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Semantics(
                header: true,
                child: Text(
                  section,
                  style: Theme.of(context).textTheme.headlineMedium,
                ),
              ),
              const SizedBox(height: ForgeSpacing.md),
              Text(context.l10n.tagline),
              const SizedBox(height: ForgeSpacing.sm),
              Text(context.l10n.routePlaceholder),
              ExcludeSemantics(
                child: Text(context.l10n.currentRouteLabel(section)),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
