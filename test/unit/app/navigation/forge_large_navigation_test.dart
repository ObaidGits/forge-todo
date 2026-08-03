import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_destination.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Unit coverage for the large-navigation direct-destination model
/// (design.md "Large navigation").
///
/// At `large`, the shell exposes the nine [ForgeDestination] values directly in
/// declaration order and the More entry (backed by
/// [ForgeDestination.settings]) owns Dashboard, Fitness, Insights, Recovery,
/// Account & Sync, and Settings. Selection derives from the single
/// authoritative [forgeRouteDestinations] map via
/// [ForgeDestination.forLocation], so the selected large destination is the
/// destination itself when it is one of the nine and its owning More entry for
/// the More-grouped routes.
///
/// **Validates: Requirements UXR-IA-002**
void main() {
  late AppLocalizations strings;

  setUpAll(() async {
    strings = await AppLocalizations.delegate.load(const Locale('en'));
  });

  group('large direct destinations (UXR-IA-002)', () {
    test('appear in exactly the canonical order', () {
      // The large rail renders `ForgeDestination.values` directly; the enum
      // declaration order is the authoritative source, and the settings entry
      // is labeled "More".
      final List<String> labels = ForgeDestination.values
          .map((ForgeDestination destination) => destination.label(strings))
          .toList(growable: false);
      expect(labels, <String>[
        'The Forge',
        'Tasks',
        'Goals',
        'Learn',
        'Habits',
        'Notes',
        'Planner',
        'Focus',
        'More',
      ]);
    });

    test('expose exactly nine destinations with More last', () {
      expect(ForgeDestination.values, hasLength(9));
      expect(ForgeDestination.values.last, ForgeDestination.settings);
      expect(ForgeDestination.values.last.label(strings), 'More');
    });

    test('every direct destination binds a distinct route location', () {
      final Set<String> locations = ForgeDestination.values
          .map((ForgeDestination destination) => destination.location)
          .toSet();
      expect(locations, hasLength(ForgeDestination.values.length));
    });
  });

  group('More-grouped routes select the More destination (UXR-IA-002)', () {
    test('Dashboard/Fitness/Insights/Recovery/Account&Sync/Settings resolve to '
        'More', () {
      // The selected large destination for each More-grouped route is the More
      // (settings) entry, derived from the single authoritative map.
      const List<String> moreRoutes = <String>[
        '/dashboard',
        '/fitness',
        '/insights',
        '/recovery',
        '/account-sync',
        '/settings',
      ];
      for (final String route in moreRoutes) {
        expect(
          ForgeDestination.forLocation(route),
          ForgeDestination.settings,
          reason: '$route must select the More (settings) large destination',
        );
      }
    });

    test('the resolved More destination is the last rail index (8)', () {
      // For large nav the selected index is the resolved destination's position
      // in `ForgeDestination.values`; More-grouped routes land on the final
      // More entry.
      final int moreIndex = ForgeDestination.values.indexOf(
        ForgeDestination.settings,
      );
      expect(moreIndex, 8);
      expect(
        ForgeDestination.values.indexOf(
          ForgeDestination.forLocation('/dashboard'),
        ),
        moreIndex,
      );
    });

    test('the nine direct routes select themselves', () {
      // A route that is itself one of the nine selects its own destination
      // (index equals its position in the values list).
      for (final ForgeDestination destination in ForgeDestination.values) {
        expect(
          ForgeDestination.forLocation(destination.location),
          destination,
          reason: '${destination.location} must select itself at large width',
        );
      }
    });
  });

  group('global actions are not destinations (UXR-IA-002)', () {
    test(
      'Search routes under Today rather than being a direct destination',
      () {
        // Search, Quick Capture, command palette, and shortcut help are global
        // actions; only Search maps into the route table, and it resolves to
        // Today rather than adding a tenth destination.
        expect(ForgeDestination.forLocation('/search'), ForgeDestination.today);
        final Iterable<String> locations = ForgeDestination.values.map(
          (ForgeDestination destination) => destination.location,
        );
        expect(locations, isNot(contains('/search')));
      },
    );
  });
}
