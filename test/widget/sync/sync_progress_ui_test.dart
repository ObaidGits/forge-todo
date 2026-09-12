/// The sync surface must show what is happening, not merely that something is
/// (R-SYNC-005, `UXR-FBK-001`, `UXR-CMP-004`).
///
/// The old surface offered one number — changes waiting — and a detached spinner.
/// Neither says which direction a slow sync is going, nor whether the user's tasks
/// actually reached the server. These tests pin the replacement: a progress row
/// that names the stage, and a per-category breakdown whose counts are legible
/// without colour.
///
/// **Validates: Requirement R-SYNC-005**
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/sync/presentation/sync_inventory_section.dart';
import 'package:forge/features/sync/presentation/sync_status_panel.dart';

final class _RecordingIntents implements SyncStatusPanelIntents {
  int retries = 0;

  @override
  void retryRequested() => retries += 1;
}

Widget _host(Widget child, {bool disableAnimations = false}) => MaterialApp(
  theme: ForgeTheme.light(),
  home: Scaffold(
    // The override has to sit INSIDE MaterialApp: MaterialApp inserts its own
    // MediaQuery from the view, which shadows an outer one — so wrapping the whole
    // app made the reduced-motion test silently assert nothing.
    body: Builder(
      builder: (BuildContext context) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(disableAnimations: disableAnimations),
        child: SingleChildScrollView(child: child),
      ),
    ),
  ),
);

SyncStatusPanelViewState _panel({
  bool isSyncing = false,
  String? progressLabel,
  double? progressFraction,
  int pendingCount = 0,
}) => SyncStatusPanelViewState(
  phase: SyncPanelPhase.linked,
  statusLabel: 'Linked',
  trustSummary: 'This device is the source of truth.',
  pendingCount: pendingCount,
  isSyncing: isSyncing,
  progressLabel: progressLabel,
  progressFraction: progressFraction,
);

void main() {
  group('the status panel while a sync runs', () {
    testWidgets('no progress row is shown when idle', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(SyncStatusPanel(state: _panel(), intents: _RecordingIntents())),
      );
      expect(find.byKey(const Key('account-sync-progress')), findsNothing);
    });

    testWidgets('a running sync shows a bar and names the stage', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SyncStatusPanel(
            state: _panel(
              isSyncing: true,
              progressLabel: 'Uploading 3 of 7 changes…',
              progressFraction: 3 / 7,
            ),
            intents: _RecordingIntents(),
          ),
        ),
      );
      expect(find.byKey(const Key('account-sync-progress')), findsOneWidget);
      // The text is the part that survives reduced motion and screen readers, so
      // it carries the meaning rather than the bar alone.
      expect(find.text('Uploading 3 of 7 changes…'), findsOneWidget);
      final LinearProgressIndicator bar = tester.widget(
        find.byKey(const Key('account-sync-progress')),
      );
      expect(bar.value, closeTo(3 / 7, 1e-9));
    });

    testWidgets('an unknown-length stage renders an indeterminate bar', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SyncStatusPanel(
            state: _panel(
              isSyncing: true,
              progressLabel: 'Checking for changes…',
            ),
            intents: _RecordingIntents(),
          ),
        ),
      );
      final LinearProgressIndicator bar = tester.widget(
        find.byKey(const Key('account-sync-progress')),
      );
      // Null, not 0.0: a bar pinned at zero reads as stalled, which is the wrong
      // thing to say while a pull is actively fetching pages.
      expect(bar.value, isNull);
    });

    testWidgets('a running sync spins the header glyph', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SyncStatusPanel(
            state: _panel(isSyncing: true, progressLabel: 'Uploading…'),
            intents: _RecordingIntents(),
          ),
        ),
      );
      expect(find.byKey(const Key('account-sync-spinner')), findsOneWidget);
    });

    testWidgets('reduced motion drops the spin but keeps the state legible', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          SyncStatusPanel(
            state: _panel(isSyncing: true, progressLabel: 'Uploading…'),
            intents: _RecordingIntents(),
          ),
          disableAnimations: true,
        ),
      );
      // A persistent rotation is exactly the motion reduced-motion users opt out
      // of; the label and bar still report the state.
      expect(find.byKey(const Key('account-sync-spinner')), findsNothing);
      expect(find.text('Uploading…'), findsOneWidget);
    });
  });

  group('the synced breakdown', () {
    testWidgets('loading shows an indicator, not an empty box', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const SyncInventorySection(state: SyncInventoryViewState.loading()),
        ),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byKey(const Key('sync-inventory-empty')), findsNothing);
    });

    testWidgets('an empty device says so explicitly', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const SyncInventorySection(
            state: SyncInventoryViewState(
              rows: <SyncInventoryRowViewState>[],
              syncedCount: 0,
              totalCount: 0,
            ),
          ),
        ),
      );
      // "Nothing yet" and "the count failed to load" must not look identical.
      expect(find.byKey(const Key('sync-inventory-empty')), findsOneWidget);
    });

    testWidgets('each category reports its own synced-of-total count', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const SyncInventorySection(
            state: SyncInventoryViewState(
              rows: <SyncInventoryRowViewState>[
                SyncInventoryRowViewState(
                  id: 'tasks',
                  label: 'Tasks',
                  syncedCount: 8,
                  totalCount: 10,
                  pendingCount: 2,
                ),
                SyncInventoryRowViewState(
                  id: 'notes',
                  label: 'Notes',
                  syncedCount: 5,
                  totalCount: 5,
                  pendingCount: 0,
                ),
              ],
              syncedCount: 13,
              totalCount: 15,
            ),
          ),
        ),
      );

      expect(find.text('Tasks'), findsOneWidget);
      expect(find.text('Notes'), findsOneWidget);
      // A partially synced category shows the fraction; a complete one shows just
      // the total, because "5/5" invites a second look for no reason.
      expect(
        tester
            .widget<Text>(find.byKey(const Key('sync-inventory-count-tasks')))
            .data,
        '8/10',
      );
      expect(
        tester
            .widget<Text>(find.byKey(const Key('sync-inventory-count-notes')))
            .data,
        '5',
      );
      expect(find.text('13 of 15'), findsOneWidget);
      expect(find.text('2 waiting to upload'), findsOneWidget);
    });

    testWidgets('a row states its counts to assistive technology', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const SyncInventorySection(
            state: SyncInventoryViewState(
              rows: <SyncInventoryRowViewState>[
                SyncInventoryRowViewState(
                  id: 'tasks',
                  label: 'Tasks',
                  syncedCount: 8,
                  totalCount: 10,
                  pendingCount: 2,
                ),
              ],
              syncedCount: 8,
              totalCount: 10,
            ),
          ),
        ),
      );
      // Progress bars convey nothing to a screen reader, so the row states the
      // numbers in one sentence rather than leaving them to be inferred.
      expect(
        find.bySemanticsLabel('Tasks: 8 of 10 synced, 2 waiting'),
        findsOneWidget,
      );
    });

    testWidgets('a fully synced row announces completion', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const SyncInventorySection(
            state: SyncInventoryViewState(
              rows: <SyncInventoryRowViewState>[
                SyncInventoryRowViewState(
                  id: 'notes',
                  label: 'Notes',
                  syncedCount: 4,
                  totalCount: 4,
                  pendingCount: 0,
                ),
              ],
              syncedCount: 4,
              totalCount: 4,
            ),
          ),
        ),
      );
      expect(find.bySemanticsLabel('Notes: all 4 synced'), findsOneWidget);
      // Done is marked with a distinct glyph, not only a colour (`UXR-CMP-004`).
      expect(find.byIcon(Icons.cloud_done_outlined), findsOneWidget);
    });

    testWidgets('unknown inbound completeness keeps local and waiting counts', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        _host(
          const SyncInventorySection(
            state: SyncInventoryViewState(
              rows: <SyncInventoryRowViewState>[
                SyncInventoryRowViewState(
                  id: 'tasks',
                  label: 'Tasks',
                  syncedCount: null,
                  totalCount: 28,
                  pendingCount: 0,
                ),
              ],
              syncedCount: null,
              totalCount: 28,
            ),
          ),
        ),
      );

      expect(find.text('28 local'), findsNWidgets(2));
      expect(
        find.byKey(const Key('sync-inventory-incomplete')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('sync-inventory-overall')), findsNothing);
      expect(find.byKey(const Key('sync-inventory-bar-tasks')), findsNothing);
      expect(
        find.bySemanticsLabel(
          'Tasks: 28 local, inbound sync check incomplete, '
          '0 waiting to upload',
        ),
        findsOneWidget,
      );
      expect(find.text('28 of 28'), findsNothing);
    });
  });
}
