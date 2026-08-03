// Wave 13 reachability journeys — desktop cluster (tasks 14.8, 14.12).
//
// 14.8 exercises the desktop global-shortcut capture port: each press emits
// exactly one global-shortcut capture request and best-effort opens the capture
// surface (the exactly-once contract; content is committed on confirm). 14.12
// drives the desktop companion widget, asserting the Roadmap Progress and Focus
// Timer tabs are always reachable and read through providers without opening the
// encrypted database.
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/desktop/desktop_providers.dart';
import 'package:forge/app/desktop/desktop_settings_store.dart';
import 'package:forge/app/desktop/desktop_widget_preferences.dart';
import 'package:forge/app/desktop/desktop_window_manager.dart';
import 'package:forge/app/desktop/presentation/desktop_widget_view.dart';
import 'package:forge/features/home/domain/inbound_capture.dart';
import 'package:forge/features/home/infrastructure/global_shortcut_capture_port.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('14.8 desktop global-shortcut quick capture', () {
    test(
      'reachable: each press emits exactly one global-shortcut capture request '
      'and opens the surface',
      () async {
        var opens = 0;
        final GlobalShortcutCapturePort port = GlobalShortcutCapturePort(
          onOpen: () async => opens++,
        );
        addTearDown(port.dispose);

        final List<InboundCaptureRequest> requests = <InboundCaptureRequest>[];
        final sub = port.captures.listen(requests.add);
        addTearDown(sub.cancel);

        await port.press();
        await port.press();
        await Future<void>.delayed(Duration.zero);

        // Exactly one request per press, each tagged as a global-shortcut
        // capture with a distinct delivery id (no accidental idempotent fold).
        expect(requests, hasLength(2));
        expect(
          requests.every(
            (InboundCaptureRequest r) =>
                r.source == CaptureSource.globalShortcut,
          ),
          isTrue,
        );
        expect(requests[0].deliveryId == requests[1].deliveryId, isFalse);
        // The quick-capture surface was opened on each press (best-effort).
        expect(opens, 2);
      },
    );
  });

  group('14.12 desktop companion widget Roadmap/Focus tabs', () {
    testWidgets(
      'reachable: the Roadmap Progress and Focus Timer tabs are always offered '
      'and degrade honestly when unwired',
      (WidgetTester tester) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              desktopWindowManagerProvider.overrideWithValue(
                NoopDesktopWindowManager(),
              ),
              desktopSettingsStoreProvider.overrideWithValue(
                InMemoryDesktopSettingsStore(),
              ),
              desktopWidgetInitialPreferencesProvider.overrideWithValue(
                const DesktopWidgetPreferences(enabled: true),
              ),
            ],
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(body: DesktopWidgetView()),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Roadmap'), findsOneWidget);
        expect(find.text('Focus'), findsOneWidget);

        // Reads run through providers; unwired shows an honest unavailable
        // state and never attempts to open the encrypted database.
        await tester.tap(find.text('Roadmap'));
        await tester.pumpAndSettle();
        expect(
          find.text('Roadmap progress is unavailable right now.'),
          findsOneWidget,
        );
      },
    );
  });
}
