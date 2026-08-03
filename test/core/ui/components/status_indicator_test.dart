import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/status_indicator.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingStatusIntents implements StatusIndicatorIntents {
  final List<StatusKind> details = <StatusKind>[];
  final List<StatusKind> retries = <StatusKind>[];

  @override
  void detailsRequested(StatusKind kind) => details.add(kind);

  @override
  void retryRequested(StatusKind kind) => retries.add(kind);
}

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  bool highContrast = false,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(highContrast: highContrast),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(highContrast: highContrast),
          child: Align(child: child),
        ),
      ),
    ),
  );
}

bool _hasLiveRegion(WidgetTester tester) {
  return tester
      .widgetList<Semantics>(find.byType(Semantics))
      .any((Semantics s) => s.properties.liveRegion ?? false);
}

void main() {
  group('StatusIndicator rendering (UXR-CMP-004)', () {
    for (final StatusKind kind in StatusKind.values) {
      testWidgets('$kind renders its label and a semantic icon', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          StatusIndicator(
            state: StatusIndicatorViewState(kind: kind, label: 'State $kind'),
            intents: _RecordingStatusIntents(),
          ),
        );

        expect(find.textContaining('State $kind'), findsOneWidget);
        expect(find.byType(Icon), findsOneWidget);
      });
    }

    testWidgets('renders count and humanized time when present', (
      WidgetTester tester,
    ) async {
      await _pump(
        tester,
        StatusIndicator(
          state: const StatusIndicatorViewState(
            kind: StatusKind.pending,
            label: 'Pending',
            count: 3,
            timeLabel: '2 min ago',
          ),
          intents: _RecordingStatusIntents(),
        ),
      );

      expect(find.textContaining('(3)'), findsOneWidget);
      expect(find.textContaining('2 min ago'), findsOneWidget);
    });
  });

  group('StatusIndicator announcement budget (UXR-FBK-001, UXR-A11Y-005)', () {
    for (final StatusKind routine in <StatusKind>[
      StatusKind.localSaved,
      StatusKind.pending,
      StatusKind.unavailable,
    ]) {
      testWidgets('$routine is routine and never enters a live region', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          StatusIndicator(
            state: StatusIndicatorViewState(kind: routine, label: 'x'),
            intents: _RecordingStatusIntents(),
          ),
        );
        expect(_hasLiveRegion(tester), isFalse);
      });
    }

    for (final StatusKind loud in <StatusKind>[
      StatusKind.syncError,
      StatusKind.conflict,
    ]) {
      testWidgets('$loud announces once via a polite live region', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          StatusIndicator(
            state: StatusIndicatorViewState(kind: loud, label: 'x'),
            intents: _RecordingStatusIntents(),
          ),
        );
        expect(_hasLiveRegion(tester), isTrue);
      });
    }
  });

  group('StatusIndicator intents (UXR-CMP-001)', () {
    testWidgets('conflict detail action requests details', (
      WidgetTester tester,
    ) async {
      final _RecordingStatusIntents intents = _RecordingStatusIntents();
      await _pump(
        tester,
        StatusIndicator(
          state: const StatusIndicatorViewState(
            kind: StatusKind.conflict,
            label: 'Conflict',
            detailActionLabel: 'Resolve',
          ),
          intents: intents,
        ),
      );

      await tester.tap(find.text('Resolve'));
      expect(intents.details, <StatusKind>[StatusKind.conflict]);
      expect(intents.retries, isEmpty);
    });

    testWidgets('sync-error detail action requests retry', (
      WidgetTester tester,
    ) async {
      final _RecordingStatusIntents intents = _RecordingStatusIntents();
      await _pump(
        tester,
        StatusIndicator(
          state: const StatusIndicatorViewState(
            kind: StatusKind.syncError,
            label: 'Sync error',
            detailActionLabel: 'Retry',
          ),
          intents: intents,
        ),
      );

      await tester.tap(find.text('Retry'));
      expect(intents.retries, <StatusKind>[StatusKind.syncError]);
      expect(intents.details, isEmpty);
    });
  });
}
