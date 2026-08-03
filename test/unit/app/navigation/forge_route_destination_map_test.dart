import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_destination.dart';
import 'package:forge/app/navigation/forge_primary_destination.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Unit coverage for the single authoritative route→destination map
/// (design.md "Single authoritative route→destination map").
///
/// **Validates: Requirements UXR-IA-001, UXR-IA-003, UXR-FND-006**
void main() {
  group('authoritative route→destination map (UXR-IA-003)', () {
    test(
      'More owns Dashboard, Recovery, Account & Sync, Fitness, Insights',
      () {
        expect(forgeRouteDestinations['dashboard'], ForgeDestination.settings);
        expect(forgeRouteDestinations['recovery'], ForgeDestination.settings);
        expect(
          forgeRouteDestinations['account-sync'],
          ForgeDestination.settings,
        );
        expect(forgeRouteDestinations['fitness'], ForgeDestination.settings);
        expect(forgeRouteDestinations['insights'], ForgeDestination.settings);
        expect(forgeRouteDestinations['settings'], ForgeDestination.settings);
      },
    );

    test('Search routes under Today as a global utility', () {
      // UXR-IA-001: Search is a global utility routing under Today, not a
      // destination.
      expect(forgeRouteDestinations['search'], ForgeDestination.today);
    });

    test('each Progress-owned segment resolves to Progress', () {
      for (final String segment in <String>['goals', 'learn', 'habits']) {
        expect(
          forgeRouteDestinations[segment]?.primary,
          ForgePrimaryDestination.progress,
          reason: '/$segment must select Progress',
        );
      }
    });

    test('each More-owned segment resolves to More', () {
      const List<String> moreSegments = <String>[
        'planner',
        'focus',
        'fitness',
        'insights',
        'dashboard',
        'recovery',
        'account-sync',
        'settings',
      ];
      for (final String segment in moreSegments) {
        expect(
          forgeRouteDestinations[segment]?.primary,
          ForgePrimaryDestination.more,
          reason: '/$segment must select More',
        );
      }
    });

    test('every mapped destination belongs to one of the five primaries', () {
      // UXR-FND-006: no route introduces a sixth primary destination.
      for (final ForgeDestination destination
          in forgeRouteDestinations.values) {
        expect(ForgePrimaryDestination.values, contains(destination.primary));
      }
    });
  });

  group('ForgeDestination.forLocation resolver (UXR-IA-003)', () {
    test('resolves More-owned routes and their subroutes to Settings', () {
      expect(
        ForgeDestination.forLocation('/dashboard'),
        ForgeDestination.settings,
      );
      expect(
        ForgeDestination.forLocation('/recovery'),
        ForgeDestination.settings,
      );
      expect(
        ForgeDestination.forLocation('/account-sync'),
        ForgeDestination.settings,
      );
      expect(
        ForgeDestination.forLocation('/fitness/abc123'),
        ForgeDestination.settings,
      );
      expect(
        ForgeDestination.forLocation('/settings/areas'),
        ForgeDestination.settings,
      );
    });

    test('resolves /search to Today', () {
      expect(ForgeDestination.forLocation('/search'), ForgeDestination.today);
    });

    test('resolves owning destinations for the remaining primaries', () {
      expect(ForgeDestination.forLocation('/today'), ForgeDestination.today);
      expect(
        ForgeDestination.forLocation('/tasks/today'),
        ForgeDestination.tasks,
      );
      expect(ForgeDestination.forLocation('/goals/g1'), ForgeDestination.goals);
      expect(ForgeDestination.forLocation('/learn'), ForgeDestination.learn);
      expect(ForgeDestination.forLocation('/habits'), ForgeDestination.habits);
      expect(ForgeDestination.forLocation('/notes/n1'), ForgeDestination.notes);
      expect(
        ForgeDestination.forLocation('/planner'),
        ForgeDestination.planner,
      );
      expect(ForgeDestination.forLocation('/focus'), ForgeDestination.focus);
    });

    test('falls back to Today for unknown routes', () {
      expect(ForgeDestination.forLocation('/'), ForgeDestination.today);
      expect(
        ForgeDestination.forLocation('/nonexistent'),
        ForgeDestination.today,
      );
    });
  });

  group('dual mechanism retired (task 2.2, UXR-IA-003)', () {
    test('the previously-defective routes now resolve through one map', () {
      // The legacy `fromLocation` switch that defaulted these More-owned routes
      // to Today has been removed; every caller now resolves from the single
      // authoritative map via `forLocation`, so the BASE-004 mismatch is gone.
      expect(
        ForgeDestination.forLocation('/dashboard').primary,
        ForgePrimaryDestination.more,
      );
      expect(
        ForgeDestination.forLocation('/recovery').primary,
        ForgePrimaryDestination.more,
      );
      expect(
        ForgeDestination.forLocation('/account-sync').primary,
        ForgePrimaryDestination.more,
      );
    });
  });

  group('forgeRouteTitle resolver (UXR-IA-003)', () {
    late AppLocalizations strings;

    setUp(() async {
      strings = await AppLocalizations.delegate.load(const Locale('en'));
    });

    test('Search reads "Search" even though it selects the Today tab', () {
      // Search routes under Today (selects Today), but its visible title must
      // match the active screen and read "Search", not "Today".
      expect(ForgeDestination.forLocation('/search'), ForgeDestination.today);
      expect(forgeRouteTitle('/search', strings), strings.searchTitle);
      expect(forgeRouteTitle('/search', strings), isNot(strings.navToday));
    });

    test('every other route reads its owning destination label', () {
      expect(forgeRouteTitle('/today', strings), strings.navToday);
      expect(forgeRouteTitle('/tasks/today', strings), strings.navTasks);
      expect(forgeRouteTitle('/goals/g1', strings), strings.navGoals);
      expect(forgeRouteTitle('/notes', strings), strings.navNotes);
      // More-owned routes read the More label, matching the selected tab.
      expect(forgeRouteTitle('/dashboard', strings), strings.navMore);
      expect(forgeRouteTitle('/recovery', strings), strings.navMore);
      expect(forgeRouteTitle('/account-sync', strings), strings.navMore);
      expect(forgeRouteTitle('/settings', strings), strings.navMore);
    });

    test('unknown routes fall back to the Today title', () {
      expect(forgeRouteTitle('/nonexistent', strings), strings.navToday);
    });
  });
}
