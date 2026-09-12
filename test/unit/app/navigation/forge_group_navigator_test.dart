import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_group_navigator.dart';
import 'package:forge/app/navigation/forge_primary_destination.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Unit coverage for the grouped-navigation switcher model and the pure
/// per-shell-class presentation selection (`UXR-IA-004`, design.md
/// "Information architecture").
///
/// **Validates: Requirements UXR-IA-004**
void main() {
  late AppLocalizations strings;

  setUpAll(() async {
    strings = await AppLocalizations.delegate.load(const Locale('en'));
  });

  group('group membership (UXR-IA-004)', () {
    test('Progress lists Goals, Learning Resources, and Habits', () {
      for (final bool isLarge in <bool>[false, true]) {
        final List<ForgeGroupItem> items = ForgeNavGroup.progress.items(
          isLarge: isLarge,
        );
        expect(items, <ForgeGroupItem>[
          ForgeGroupItem.goals,
          ForgeGroupItem.learningResources,
          ForgeGroupItem.habits,
        ], reason: 'Progress membership is identical across shell classes');
      }
    });

    test('More on compact/medium lists all nine members in order', () {
      final List<ForgeGroupItem> items = ForgeNavGroup.more.items(
        isLarge: false,
      );
      expect(items, <ForgeGroupItem>[
        ForgeGroupItem.planner,
        ForgeGroupItem.focus,
        ForgeGroupItem.dashboard,
        ForgeGroupItem.insights,
        // Widgets sits beside Insights, not inside Settings: it is a surface a
        // user visits to read and arrange their home screen, not a preference
        // they set once (R-WIDGET-001).
        ForgeGroupItem.widgets,
        ForgeGroupItem.fitness,
        ForgeGroupItem.settings,
        ForgeGroupItem.accountSync,
        ForgeGroupItem.recovery,
      ]);
    });

    test('More on large omits Planner and Focus (they are direct)', () {
      final List<ForgeGroupItem> items = ForgeNavGroup.more.items(
        isLarge: true,
      );
      expect(items, isNot(contains(ForgeGroupItem.planner)));
      expect(items, isNot(contains(ForgeGroupItem.focus)));
      expect(items, <ForgeGroupItem>[
        ForgeGroupItem.dashboard,
        ForgeGroupItem.insights,
        ForgeGroupItem.widgets,
        ForgeGroupItem.fitness,
        ForgeGroupItem.settings,
        ForgeGroupItem.accountSync,
        ForgeGroupItem.recovery,
      ]);
    });

    test('each group is selected for its owning primary destination', () {
      expect(ForgeNavGroup.progress.primary, ForgePrimaryDestination.progress);
      expect(ForgeNavGroup.more.primary, ForgePrimaryDestination.more);
    });
  });

  group('group items bind labels, routes, and icons', () {
    test('labels are the localized navigation labels', () {
      expect(ForgeGroupItem.goals.label(strings), 'Goals');
      expect(
        ForgeGroupItem.learningResources.label(strings),
        'Learning Resources',
      );
      expect(ForgeGroupItem.habits.label(strings), 'Habits');
      expect(ForgeGroupItem.planner.label(strings), 'Planner');
      expect(ForgeGroupItem.focus.label(strings), 'Focus');
      expect(ForgeGroupItem.dashboard.label(strings), 'Dashboard');
      expect(ForgeGroupItem.insights.label(strings), 'Insights');
      expect(ForgeGroupItem.fitness.label(strings), 'Fitness');
      expect(ForgeGroupItem.settings.label(strings), 'Settings');
      expect(ForgeGroupItem.accountSync.label(strings), 'Account & Sync');
      expect(ForgeGroupItem.recovery.label(strings), 'Recovery');
    });

    test('every item binds a distinct route location', () {
      final Set<String> locations = ForgeGroupItem.values
          .map((ForgeGroupItem item) => item.location)
          .toSet();
      expect(locations, hasLength(ForgeGroupItem.values.length));
    });

    test('isCurrent matches the exact route and its sub-routes', () {
      expect(ForgeGroupItem.goals.isCurrent('/goals'), isTrue);
      expect(ForgeGroupItem.goals.isCurrent('/goals/123'), isTrue);
      expect(ForgeGroupItem.goals.isCurrent('/goals/123/roadmap'), isTrue);
      expect(ForgeGroupItem.goals.isCurrent('/today'), isFalse);
      // A prefix that is not a path segment boundary is not current.
      expect(ForgeGroupItem.goals.isCurrent('/goalsomething'), isFalse);
    });
  });

  group('per-shell-class presentation selection (UXR-IA-004)', () {
    test('compact resolves to a modal bottom sheet', () {
      expect(
        forgeGroupPresentationFor(
          ForgeShellClass.compact,
          paneMinimaHold: true,
        ),
        ForgeGroupPresentation.modalSheet,
      );
      expect(
        forgeGroupPresentationFor(
          ForgeShellClass.compact,
          paneMinimaHold: false,
        ),
        ForgeGroupPresentation.modalSheet,
      );
    });

    test('medium resolves to a side sheet regardless of pane minima', () {
      expect(
        forgeGroupPresentationFor(ForgeShellClass.medium, paneMinimaHold: true),
        ForgeGroupPresentation.sideSheet,
      );
      expect(
        forgeGroupPresentationFor(
          ForgeShellClass.medium,
          paneMinimaHold: false,
        ),
        ForgeGroupPresentation.sideSheet,
      );
    });

    test('expanded/large use the context navigator when pane minima hold', () {
      for (final ForgeShellClass shellClass in <ForgeShellClass>[
        ForgeShellClass.expanded,
        ForgeShellClass.large,
      ]) {
        expect(
          forgeGroupPresentationFor(shellClass, paneMinimaHold: true),
          ForgeGroupPresentation.contextNavigator,
          reason: '$shellClass with minima uses the persistent navigator',
        );
      }
    });

    test('expanded/large fall back to the side sheet when minima fail', () {
      for (final ForgeShellClass shellClass in <ForgeShellClass>[
        ForgeShellClass.expanded,
        ForgeShellClass.large,
      ]) {
        expect(
          forgeGroupPresentationFor(shellClass, paneMinimaHold: false),
          ForgeGroupPresentation.sideSheet,
          reason: '$shellClass without minima falls back to the side sheet',
        );
      }
    });

    test('the pane-minima width is the context sidebar + main minimum', () {
      // 216 dp context sidebar min + 480 dp main content min (design.md).
      expect(forgeContextNavigatorMinWidth, 216 + 480);
    });
  });
}
