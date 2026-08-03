import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/capture/quick_capture_share_prefill.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/redesign/presentation/quick_capture_bottom_sheet.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Coverage for the supported mobile share-intent prefill path (`UXR-CAP-001`;
/// design.md "supported mobile share intent: prefilled preview through the same
/// surface"): the platform guard, and that a shared string opens the unified
/// surface with the title prefilled.
///
/// **Validates: Requirements UXR-CAP-001**
void main() {
  group('platform guard (UXR-CAP-001)', () {
    test('supports Android and iOS only', () {
      expect(
        forgeSupportsSharePrefill(platformOverride: TargetPlatform.android),
        isTrue,
      );
      expect(
        forgeSupportsSharePrefill(platformOverride: TargetPlatform.iOS),
        isTrue,
      );
      expect(
        forgeSupportsSharePrefill(platformOverride: TargetPlatform.linux),
        isFalse,
      );
      expect(
        forgeSupportsSharePrefill(platformOverride: TargetPlatform.macOS),
        isFalse,
      );
      expect(
        forgeSupportsSharePrefill(platformOverride: TargetPlatform.windows),
        isFalse,
      );
    });
  });

  Future<void> pumpHost(
    WidgetTester tester, {
    required Future<void> Function(BuildContext context) onTap,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          home: Scaffold(
            body: Builder(
              builder: (BuildContext context) => Center(
                child: ElevatedButton(
                  onPressed: () => onTap(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('the bottom sheet opens with the shared title prefilled', (
    WidgetTester tester,
  ) async {
    await pumpHost(
      tester,
      onTap: (BuildContext context) =>
          showQuickCaptureBottomSheet(context, initialTitle: 'Buy milk'),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final TextField field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, 'Buy milk');
  });

  testWidgets(
    'openSharePrefilledCapture prefills through the surface on a supported '
    'platform',
    (WidgetTester tester) async {
      await pumpHost(
        tester,
        onTap: (BuildContext context) => openSharePrefilledCapture(
          context,
          sharedText: 'Follow up with Dana',
          shellClass: ForgeShellClass.compact,
          platformOverride: TargetPlatform.android,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      final TextField field = tester.widget<TextField>(find.byType(TextField));
      expect(field.controller?.text, 'Follow up with Dana');
    },
  );

  testWidgets(
    'openSharePrefilledCapture is a no-op on an unsupported platform',
    (WidgetTester tester) async {
      bool? opened;
      await pumpHost(
        tester,
        onTap: (BuildContext context) async {
          opened = await openSharePrefilledCapture(
            context,
            sharedText: 'Ignored on desktop',
            shellClass: ForgeShellClass.compact,
            platformOverride: TargetPlatform.linux,
          );
        },
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(opened, isFalse);
      expect(find.byType(TextField), findsNothing);
    },
  );
}
