/// The Widgets screen (R-WIDGET-001).
///
/// The screen exists because Settings could describe the widgets but never show
/// whether they were working — and three of the five were not. So the property
/// worth pinning is that a preview tells the truth: "not published yet" (the
/// state that produces the launcher's "open Forge" card) must be distinguishable
/// from "published but empty", because on the home screen they look identical and
/// mean completely different things.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/widgets/widget_preferences_providers.dart';
import 'package:forge/app/widgets/widgets_screen.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/widgets/application/widget_preferences_store.dart';
import 'package:forge/features/widgets/domain/widget_preferences.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';
import 'package:forge/features/widgets/domain/widget_snapshot_repository.dart';
import 'package:forge/features/widgets/domain/widget_surface.dart';
import 'package:forge/features/widgets/infrastructure/in_memory_widget_snapshot_store.dart';
import 'package:forge/features/widgets/presentation/widget_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

void main() {
  final ProfileId profile = ProfileId('profile-1');

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  WidgetSnapshot snapshotFor(
    WidgetSurface surface, {
    List<WidgetSnapshotItem> items = const <WidgetSnapshotItem>[],
    bool redacted = false,
  }) => WidgetSnapshot(
    version: WidgetSnapshot.currentVersion,
    surfaceWire: surface.wireName,
    profileId: profile.value,
    generatedAtUtcMicros: 1700000000000000,
    stalenessThresholdSeconds: 1800,
    redacted: redacted,
    items: items,
  );

  Future<void> pump(
    WidgetTester tester, {
    WidgetSnapshotRepository? snapshots,
    WidgetPreferencesStore? preferences,
    bool hostAvailable = true,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          widgetProfileProvider.overrideWithValue(profile),
          widgetHostAvailableProvider.overrideWithValue(hostAvailable),
          if (snapshots != null)
            widgetSnapshotStoreProvider.overrideWithValue(snapshots),
          if (preferences != null)
            widgetPreferencesStoreProvider.overrideWithValue(preferences),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          home: const Scaffold(body: WidgetsScreen()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists every surface by name', (WidgetTester tester) async {
    // All five, so a surface cannot ship invisible the way three effectively did.
    await pump(tester);

    expect(find.text("Today's tasks"), findsOneWidget);
    expect(find.text('Habit checklist'), findsOneWidget);
    expect(find.text('Quick note'), findsOneWidget);
    expect(find.text('Focus countdown'), findsOneWidget);
    expect(find.text('Roadmap progress'), findsOneWidget);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('explains the real gesture for adding one', (
    WidgetTester tester,
  ) async {
    // Forge cannot place a widget itself on any platform, so the screen names the
    // OS action instead of implying a button would do it.
    await pump(tester);

    expect(find.textContaining('touch and hold'), findsOneWidget);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('an unpublished surface says so, not "empty"', (
    WidgetTester tester,
  ) async {
    // This is the state behind the launcher's "open Forge" card.
    await pump(tester, snapshots: InMemoryWidgetSnapshotStore());

    expect(find.textContaining('Nothing published yet'), findsWidgets);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a published-but-empty surface names its own reason', (
    WidgetTester tester,
  ) async {
    final InMemoryWidgetSnapshotStore store = InMemoryWidgetSnapshotStore();
    for (final WidgetSurface surface in WidgetSurface.values) {
      await store.save(snapshotFor(surface));
    }

    await pump(tester, snapshots: store);

    // Every surface explains ITSELF. One shared "Nothing to show right now" told
    // a user with no goals exactly as much as it told a user whose read had
    // failed, which is why the Roadmap widget read as broken (R-WIDGET-003).
    expect(find.textContaining('Nothing overdue or due today'), findsOne);
    expect(find.textContaining('No habits are scheduled'), findsOne);
    expect(find.textContaining('No notes yet'), findsOne);
    expect(find.textContaining('No focus session is running'), findsOne);
    expect(find.textContaining('has a roadmap yet'), findsOne);
    expect(find.textContaining('Nothing published yet'), findsNothing);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a published surface previews its real rows', (
    WidgetTester tester,
  ) async {
    final InMemoryWidgetSnapshotStore store = InMemoryWidgetSnapshotStore();
    await store.save(
      snapshotFor(
        WidgetSurface.todayTasks,
        items: <WidgetSnapshotItem>[
          WidgetSnapshotItem(id: 't-1', title: 'Pay rent', subtitle: 'Overdue'),
        ],
      ),
    );

    await pump(tester, snapshots: store);

    // What the screen shows is what the widget shows: the same snapshot.
    expect(find.text('Pay rent'), findsOneWidget);
    expect(find.text('Overdue'), findsOneWidget);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a redacted surface withholds content rather than showing it', (
    WidgetTester tester,
  ) async {
    final InMemoryWidgetSnapshotStore store = InMemoryWidgetSnapshotStore();
    await store.save(snapshotFor(WidgetSurface.quickNote, redacted: true));

    await pump(tester, snapshots: store);

    expect(
      find.textContaining('Hidden while previews are turned off'),
      findsOneWidget,
    );

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the row count can be changed and persists', (
    WidgetTester tester,
  ) async {
    final InMemoryWidgetPreferencesStore store =
        InMemoryWidgetPreferencesStore();
    await pump(
      tester,
      snapshots: InMemoryWidgetSnapshotStore(),
      preferences: store,
    );

    expect(find.text('Showing 3 rows'), findsWidgets);

    await tester.tap(
      find.byKey(Key('widgets-rows-up-${WidgetSurface.todayTasks.wireName}')),
    );
    await tester.pumpAndSettle();

    expect(
      (await store.load(profile)).rowLimitFor(WidgetSurface.todayTasks),
      4,
      reason: 'the change must reach the durable store, not just the screen',
    );

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the row count cannot go below one', (WidgetTester tester) async {
    // Zero rows would render an empty widget that looks broken.
    final InMemoryWidgetPreferencesStore store = InMemoryWidgetPreferencesStore(
      WidgetPreferences.defaults.withRowLimit(WidgetSurface.quickNote, 1),
    );
    await pump(
      tester,
      snapshots: InMemoryWidgetSnapshotStore(),
      preferences: store,
    );

    final Finder down = find.byKey(
      Key('widgets-rows-down-${WidgetSurface.quickNote.wireName}'),
    );
    expect(tester.widget<IconButton>(down).onPressed, isNull);

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('an unavailable host says so instead of offering a refresh', (
    WidgetTester tester,
  ) async {
    // Never show a control that cannot work: the previous section offered a
    // refresh button regardless, so a build with no bridge looked functional.
    await pump(tester, hostAvailable: false);

    expect(find.byKey(const Key('widgets-refresh')), findsNothing);
    expect(
      find.textContaining("aren't available in this build"),
      findsOneWidget,
    );

    debugDefaultTargetPlatformOverride = null;
  });
}
