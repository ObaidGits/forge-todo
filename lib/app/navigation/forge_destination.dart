import 'package:forge/app/navigation/forge_primary_destination.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

enum ForgeDestination {
  today('/today', ForgeIconToken.today),
  tasks('/tasks', ForgeIconToken.tasks),
  goals('/goals', ForgeIconToken.goals),
  learn('/learn', ForgeIconToken.learn),
  habits('/habits', ForgeIconToken.habits),
  notes('/notes', ForgeIconToken.notes),
  planner('/planner', ForgeIconToken.planner),
  focus('/focus', ForgeIconToken.focus),
  settings('/settings', ForgeIconToken.more);

  const ForgeDestination(this.location, this.iconToken);

  final String location;

  /// The semantic icon meaning for this destination (`UXR-TKN-010`). Feature
  /// code renders it via `ForgeIcon`, which resolves the distinct
  /// outlined-unselected / filled-selected pair through the icon-delivery
  /// layer. Every destination — including More — exposes a distinct pair.
  final ForgeIconToken iconToken;

  String label(AppLocalizations strings) => switch (this) {
    ForgeDestination.today => strings.navToday,
    ForgeDestination.tasks => strings.navTasks,
    ForgeDestination.goals => strings.navGoals,
    ForgeDestination.learn => strings.navLearn,
    ForgeDestination.habits => strings.navHabits,
    ForgeDestination.notes => strings.navNotes,
    ForgeDestination.planner => strings.navPlanner,
    ForgeDestination.focus => strings.navFocus,
    ForgeDestination.settings => strings.navMore,
  };

  /// The compact/medium primary destination that *owns* this large-nav
  /// destination (`UXR-IA-001`, design.md IA table). This is the authoritative
  /// grouping used to pick the selected primary tab on compact/medium: Progress
  /// owns Goals/Learn/Habits and More owns Planner/Focus/Fitness/Insights/
  /// Dashboard/Recovery/Account&Sync/Settings. It replaces the previously
  /// hardcoded selection indices in the shell so the mapping lives in one place
  /// as routes grow.
  ForgePrimaryDestination get primary => switch (this) {
    ForgeDestination.today => ForgePrimaryDestination.today,
    ForgeDestination.tasks => ForgePrimaryDestination.tasks,
    ForgeDestination.goals ||
    ForgeDestination.learn ||
    ForgeDestination.habits => ForgePrimaryDestination.progress,
    ForgeDestination.notes => ForgePrimaryDestination.notes,
    ForgeDestination.planner ||
    ForgeDestination.focus ||
    ForgeDestination.settings => ForgePrimaryDestination.more,
  };

  /// Resolves a route location to its owning destination using the single
  /// authoritative [forgeRouteDestinations] map (design.md "Single
  /// authoritative route→destination map").
  ///
  /// This resolver is the single source of truth the selected tab, restoration
  /// id, and app-bar title all agree on: every More-owned route (Dashboard,
  /// Recovery, Account & Sync, Fitness, Insights, Settings) resolves to
  /// [ForgeDestination.settings], and `/search` resolves to
  /// [ForgeDestination.today] because Search is a global utility routed under
  /// Today rather than a destination (`UXR-IA-001`, `UXR-IA-003`). Unknown
  /// routes fall back to [ForgeDestination.today].
  ///
  /// It replaced the legacy per-caller `fromLocation` switch that carried the
  /// BASE-004 defect (defaulting `/dashboard`, `/recovery`, `/account-sync` to
  /// Today while the router tagged them Settings for restoration). Both the
  /// shell and the router now derive selection from this one map, so the dual
  /// mechanism can no longer drift (`UXR-IA-003`).
  static ForgeDestination forLocation(String location) {
    final List<String> segments = location.split('/');
    final String firstSegment = segments.length > 1 ? segments[1] : '';
    return forgeRouteDestinations[firstSegment] ?? ForgeDestination.today;
  }
}

/// Resolves the app-bar / route title label for [location] (`UXR-IA-003`).
///
/// The title generally matches the owning destination's label so it agrees
/// with the selected primary tab and the restoration id. Search is the one
/// route whose visible title deliberately diverges from its owning
/// destination: Search routes *under* Today (so it selects the Today tab per
/// `UXR-IA-001`), but its app-bar title must read "Search", not "Today", so the
/// visible location label matches the active screen (`UXR-IA-003`,
/// `[preserves: R-SEARCH-004]`). Because Search is the only route whose visible
/// title is not its owning destination's label, it is the sole special case;
/// every other route reads its destination label.
String forgeRouteTitle(String location, AppLocalizations strings) {
  final List<String> segments = location.split('/');
  final String firstSegment = segments.length > 1 ? segments[1] : '';
  if (firstSegment == 'search') {
    return strings.searchTitle;
  }
  return ForgeDestination.forLocation(location).label(strings);
}

/// The single authoritative route→destination map (design.md "Single
/// authoritative route→destination map", `UXR-IA-003`).
///
/// Destination selection SHALL derive from one declarative association keyed by
/// the leading route segment, rather than from two divergent mechanisms (the
/// former per-caller resolver switch plus the router's per-route restoration
/// tags). Every top-level route segment Forge can navigate to is declared here
/// exactly once; sub-routes inherit their parent segment's destination via
/// [ForgeDestination.forLocation]. This map is the scalable extension point as
/// routes grow: new routes are added here instead of in a hardcoded switch and
/// hardcoded selection indices.
///
/// Both the shell (compact/medium tab selection and app-bar title) and the
/// router (per-route restoration id) now resolve from this single map through
/// [ForgeDestination.forLocation], so the selected tab, restoration id, and
/// title always agree. `dashboard`, `recovery`, and `account-sync` all belong
/// to [ForgeDestination.settings] (More), and `search` belongs to
/// [ForgeDestination.today].
const Map<String, ForgeDestination> forgeRouteDestinations =
    <String, ForgeDestination>{
      'today': ForgeDestination.today,
      'search': ForgeDestination.today,
      'tasks': ForgeDestination.tasks,
      'goals': ForgeDestination.goals,
      'learn': ForgeDestination.learn,
      'habits': ForgeDestination.habits,
      'notes': ForgeDestination.notes,
      'planner': ForgeDestination.planner,
      'focus': ForgeDestination.focus,
      'fitness': ForgeDestination.settings,
      'insights': ForgeDestination.settings,
      'dashboard': ForgeDestination.settings,
      'recovery': ForgeDestination.settings,
      'account-sync': ForgeDestination.settings,
      'settings': ForgeDestination.settings,
    };
