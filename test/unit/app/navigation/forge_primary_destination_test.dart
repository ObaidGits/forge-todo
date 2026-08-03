import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_destination.dart';
import 'package:forge/app/navigation/forge_primary_destination.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Unit coverage for the compact/medium primary-navigation model
/// (design.md "Compact and medium primary navigation").
///
/// **Validates: Requirements UXR-IA-001, UXR-FND-006, UXR-IA-008**
void main() {
  late AppLocalizations strings;

  setUpAll(() async {
    strings = await AppLocalizations.delegate.load(const Locale('en'));
  });

  group('compact/medium primary destinations (UXR-IA-001, UXR-FND-006)', () {
    test('exposes exactly five primary destinations in canonical order', () {
      // UXR-FND-006: no primary destination beyond the approved five.
      expect(ForgePrimaryDestination.values, <ForgePrimaryDestination>[
        ForgePrimaryDestination.today,
        ForgePrimaryDestination.tasks,
        ForgePrimaryDestination.progress,
        ForgePrimaryDestination.notes,
        ForgePrimaryDestination.more,
      ]);
      expect(ForgePrimaryDestination.values, hasLength(5));
    });

    test('preserves the canonical labels Today/Tasks/Progress/Notes/More', () {
      // UXR-IA-001: labels and selection semantics are preserved; UXR-IA-008:
      // the rejected Plan/Grow/Review IA must never surface. Asserting the
      // exact ordered label set guards against a divergent IA being shipped.
      final List<String> labels = ForgePrimaryDestination.values
          .map(
            (ForgePrimaryDestination destination) => destination.label(strings),
          )
          .toList(growable: false);
      expect(labels, <String>[
        'The Forge',
        'Tasks',
        'Progress',
        'Notes',
        'More',
      ]);
      expect(labels, isNot(contains('Plan')));
      expect(labels, isNot(contains('Grow')));
      expect(labels, isNot(contains('Review')));
    });

    test('maps each primary destination to its default-on-activation route', () {
      // design.md "Default on activation". Progress default is the static
      // `/goals`; the last-safe-subdestination refinement (task 2.5) layers on
      // top and resolves to this value when nothing safe is remembered.
      expect(ForgePrimaryDestination.today.defaultLocation, '/today');
      expect(ForgePrimaryDestination.tasks.defaultLocation, '/tasks/today');
      expect(ForgePrimaryDestination.progress.defaultLocation, '/goals');
      expect(ForgePrimaryDestination.notes.defaultLocation, '/notes');
      expect(ForgePrimaryDestination.more.defaultLocation, '/settings');
    });

    test('every primary destination carries a distinct state-pair icon', () {
      // UXR-TKN-010: navigation destinations expose distinct outlined/filled
      // pairs. Each primary destination binds a semantic state-pair token.
      final Set<ForgeIconToken> tokens = ForgePrimaryDestination.values
          .map((ForgePrimaryDestination destination) => destination.iconToken)
          .toSet();
      expect(tokens, hasLength(ForgePrimaryDestination.values.length));
      for (final ForgePrimaryDestination destination
          in ForgePrimaryDestination.values) {
        expect(destination.iconToken.isStatePair, isTrue);
      }
    });
  });

  group('large destination → primary grouping (UXR-IA-001)', () {
    test('Progress owns Goals, Learn, and Habits', () {
      expect(ForgeDestination.goals.primary, ForgePrimaryDestination.progress);
      expect(ForgeDestination.learn.primary, ForgePrimaryDestination.progress);
      expect(ForgeDestination.habits.primary, ForgePrimaryDestination.progress);
    });

    test('More owns Planner, Focus, and Settings', () {
      expect(ForgeDestination.planner.primary, ForgePrimaryDestination.more);
      expect(ForgeDestination.focus.primary, ForgePrimaryDestination.more);
      expect(ForgeDestination.settings.primary, ForgePrimaryDestination.more);
    });

    test('Today, Tasks, and Notes map to their own primary destination', () {
      expect(ForgeDestination.today.primary, ForgePrimaryDestination.today);
      expect(ForgeDestination.tasks.primary, ForgePrimaryDestination.tasks);
      expect(ForgeDestination.notes.primary, ForgePrimaryDestination.notes);
    });

    test('every large destination resolves to exactly one primary bucket', () {
      for (final ForgeDestination destination in ForgeDestination.values) {
        expect(
          ForgePrimaryDestination.values,
          contains(destination.primary),
          reason: '${destination.name} must map to a primary destination',
        );
      }
    });
  });
}
