import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/components/capability_banner.dart';
import 'package:forge/core/ui/forge_theme.dart';

class _RecordingCapabilityIntents implements CapabilityBannerIntents {
  int settings = 0;

  @override
  void settingsRequested() => settings++;
}

Future<void> _pump(
  WidgetTester tester,
  CapabilityBannerState state,
  CapabilityBannerIntents intents, {
  bool highContrast = false,
}) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ForgeTheme.light(highContrast: highContrast),
      home: Scaffold(
        body: MediaQuery(
          data: MediaQueryData(highContrast: highContrast),
          child: Align(
            child: CapabilityBanner(state: state, intents: intents),
          ),
        ),
      ),
    ),
  );
}

int _liveRegionCount(WidgetTester tester) {
  return tester
      .widgetList<Semantics>(find.byType(Semantics))
      .where((Semantics s) => s.properties.liveRegion ?? false)
      .length;
}

bool _hasBorder(WidgetTester tester) {
  return tester.widgetList<DecoratedBox>(find.byType(DecoratedBox)).any((
    DecoratedBox box,
  ) {
    final Decoration decoration = box.decoration;
    return decoration is BoxDecoration && decoration.border != null;
  });
}

void main() {
  group('CapabilityBanner rendering (UXR-STA-004, UXR-CMP-004)', () {
    for (final CapabilityBannerKind kind in CapabilityBannerKind.values) {
      testWidgets('$kind names capability + reason with a semantic icon', (
        WidgetTester tester,
      ) async {
        await _pump(
          tester,
          CapabilityBannerState(
            kind: kind,
            capability: 'Notifications',
            reason: 'Reason for $kind',
          ),
          _RecordingCapabilityIntents(),
        );

        expect(find.text('Notifications'), findsOneWidget);
        expect(find.text('Reason for $kind'), findsOneWidget);
        expect(find.byType(Icon), findsOneWidget);
      });
    }

    testWidgets('renders alternative and settings action', (
      WidgetTester tester,
    ) async {
      final _RecordingCapabilityIntents intents = _RecordingCapabilityIntents();
      await _pump(
        tester,
        const CapabilityBannerState(
          kind: CapabilityBannerKind.denied,
          capability: 'Notifications',
          reason: 'Permission was denied.',
          alternative: 'You can still see reminders in the app.',
          settingsActionLabel: 'Open settings',
        ),
        intents,
      );

      expect(
        find.text('You can still see reminders in the app.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Open settings'));
      expect(intents.settings, 1);
    });
  });

  group('CapabilityBanner announce-on-change (UXR-STA-004, UXR-A11Y-005)', () {
    testWidgets('announces on first appearance', (WidgetTester tester) async {
      await _pump(
        tester,
        const CapabilityBannerState(
          kind: CapabilityBannerKind.degraded,
          capability: 'Sync',
          reason: 'Running in a reduced mode.',
        ),
        _RecordingCapabilityIntents(),
      );

      expect(_liveRegionCount(tester), 1);
    });

    testWidgets('does not re-announce when rebuilt with the same meaning', (
      WidgetTester tester,
    ) async {
      final _RecordingCapabilityIntents intents = _RecordingCapabilityIntents();
      const CapabilityBannerState same = CapabilityBannerState(
        kind: CapabilityBannerKind.denied,
        capability: 'Camera',
        reason: 'Permission was denied.',
      );

      await _pump(tester, same, intents);
      expect(_liveRegionCount(tester), 1);

      // Rebuild with an equal-meaning state: no fresh announcement.
      await _pump(tester, same, intents);
      expect(_liveRegionCount(tester), 0);
    });

    testWidgets('re-announces when the meaning changes', (
      WidgetTester tester,
    ) async {
      final _RecordingCapabilityIntents intents = _RecordingCapabilityIntents();

      await _pump(
        tester,
        const CapabilityBannerState(
          kind: CapabilityBannerKind.denied,
          capability: 'Camera',
          reason: 'Permission was denied.',
        ),
        intents,
      );
      // Rebuild with the same meaning: silent.
      await _pump(
        tester,
        const CapabilityBannerState(
          kind: CapabilityBannerKind.denied,
          capability: 'Camera',
          reason: 'Permission was denied.',
        ),
        intents,
      );
      expect(_liveRegionCount(tester), 0);

      // Now recovery: a real change re-announces.
      await _pump(
        tester,
        const CapabilityBannerState(
          kind: CapabilityBannerKind.recovered,
          capability: 'Camera',
          reason: 'Access restored.',
        ),
        intents,
      );
      expect(_liveRegionCount(tester), 1);
    });
  });

  group('CapabilityBanner high contrast (UXR-TKN-009)', () {
    testWidgets('adds a 2 dp outline border', (WidgetTester tester) async {
      await _pump(
        tester,
        const CapabilityBannerState(
          kind: CapabilityBannerKind.unsupported,
          capability: 'Widgets',
          reason: 'Not supported on this platform.',
        ),
        _RecordingCapabilityIntents(),
        highContrast: true,
      );

      expect(_hasBorder(tester), isTrue);
    });
  });
}
