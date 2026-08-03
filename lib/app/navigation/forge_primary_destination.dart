import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The compact/medium primary-navigation model (`UXR-IA-001`, design.md
/// "Compact and medium primary navigation").
///
/// Compact and medium shells expose *exactly* five primary destinations, in
/// this order: **Today, Tasks, Progress, Notes, More**. This enum is the
/// single, authoritative declaration of that model. It records, per
/// destination:
///
///  * the set of routes the destination is *selected* for (via
///    [ForgeDestination.primary], which buckets every large-nav destination
///    into its owning primary destination), and
///  * the [defaultLocation] the destination activates to when the user taps it
///    from the primary navigation.
///
/// The five values are fixed. Adding a sixth primary destination is prohibited
/// without a recorded IA decision (`UXR-FND-006`), and the redesign SHALL NOT
/// ship a Plan/Grow/Review IA (`UXR-IA-008`); the enum's identity and labels
/// encode both guards so a divergent IA cannot be introduced silently.
///
/// Progress groups Goals, Learning Resources, and Habits; More groups Planner,
/// Focus, Fitness, Insights, Dashboard, Recovery, Account & Sync, and Settings.
/// Search is a global utility that routes under Today, never a destination
/// (`UXR-IA-001`).
enum ForgePrimaryDestination {
  today(defaultLocation: '/today', iconToken: ForgeIconToken.today),
  tasks(defaultLocation: '/tasks/today', iconToken: ForgeIconToken.tasks),
  progress(defaultLocation: '/goals', iconToken: ForgeIconToken.goals),
  notes(defaultLocation: '/notes', iconToken: ForgeIconToken.notes),
  more(defaultLocation: '/settings', iconToken: ForgeIconToken.more);

  const ForgePrimaryDestination({
    required this.defaultLocation,
    required this.iconToken,
  });

  /// The route a primary destination activates to when selected from the
  /// primary navigation (design.md "Default on activation").
  ///
  /// For [ForgePrimaryDestination.progress] this is the *static* default;
  /// the session-local "last safe subdestination, else `/goals`" refinement is
  /// layered on later (task 2.5 / `UXR-IA-005`) and resolves to this value when
  /// no safe subdestination is remembered.
  final String defaultLocation;

  /// The semantic icon meaning rendered for this destination (`UXR-TKN-010`).
  /// Feature code renders it through `ForgeIcon`, which resolves the distinct
  /// outlined-unselected / filled-selected pair.
  final ForgeIconToken iconToken;

  /// The localized navigation label. Labels are preserved exactly from the
  /// canonical model (`UXR-IA-001`); Progress and More are first-class primary
  /// labels, not relabeled feature names.
  String label(AppLocalizations strings) => switch (this) {
    ForgePrimaryDestination.today => strings.navToday,
    ForgePrimaryDestination.tasks => strings.navTasks,
    ForgePrimaryDestination.progress => strings.navProgress,
    ForgePrimaryDestination.notes => strings.navNotes,
    ForgePrimaryDestination.more => strings.navMore,
  };
}
