import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/presentation/backup_export_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget coverage for the backup export surface (`R-BACKUP-001`).
///
/// The behaviours under test are the ones that protect the user from producing a
/// backup they cannot open:
///
///  * a passphrase below the policy floor never reaches the port;
///  * a mistyped confirmation never reaches the port, because the mistake would
///    only be discovered when the backup is needed;
///  * the "nothing else can open it" consequence is on screen before the fields;
///  * every failure states that the user's data is unchanged.
void main() {
  Future<List<String>> pumpScreen(
    WidgetTester tester, {
    BackupExportStatus status = BackupExportStatus.idle,
    bool available = true,
    BackupExportFailureReason? failureReason,
    BackupExportSummary? summary,
    VoidCallback? onOpenRecoveryCenter,
    Size size = const Size(600, 1200),
  }) async {
    // Tall enough that the whole form is laid out. The default 800x600 surface
    // leaves the trailing actions below the fold, and scrolling to them is
    // awkward here because each obscured TextField contributes its own
    // Scrollable.
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final List<String> exported = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        home: BackupExportScreen(
          onExport: exported.add,
          status: status,
          available: available,
          failureReason: failureReason,
          summary: summary,
          onOpenRecoveryCenter: onOpenRecoveryCenter,
        ),
      ),
    );
    // Not pumpAndSettle: the running state holds an indefinite progress
    // animation, so the tree never reaches quiescence in that case.
    await tester.pump();
    return exported;
  }

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(BackupExportScreen)));

  Future<void> enter(
    WidgetTester tester, {
    required String passphrase,
    String? confirmation,
  }) async {
    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), passphrase);
    await tester.enterText(fields.at(1), confirmation ?? passphrase);
    await tester.pump();
  }

  Future<void> tapCreate(WidgetTester tester) async {
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
  }

  group('the irreversible consequence is stated up front', () {
    testWidgets('the lost-passphrase warning is visible before any input', (
      WidgetTester tester,
    ) async {
      await pumpScreen(tester);
      // Present on first frame, above the fields — a user who scrolls straight
      // to the button has still passed it.
      expect(
        find.text(l10nOf(tester).backupExportPassphraseWarning),
        findsOneWidget,
      );
    });

    testWidgets('the length floor is stated as helper text, not as an error', (
      WidgetTester tester,
    ) async {
      await pumpScreen(tester);
      expect(
        find.text(
          l10nOf(
            tester,
          ).backupExportPassphraseHint(BackupPassphrasePolicy.minimumLength),
        ),
        findsOneWidget,
      );
    });
  });

  group(
    'a passphrase that cannot protect the archive never reaches the port',
    () {
      testWidgets('a short passphrase is refused and nothing is exported', (
        WidgetTester tester,
      ) async {
        final List<String> exported = await pumpScreen(tester);
        await enter(tester, passphrase: 'short');
        await tapCreate(tester);

        expect(exported, isEmpty);
        expect(
          find.text(
            l10nOf(
              tester,
            ).backupExportIssueTooShort(BackupPassphrasePolicy.minimumLength),
          ),
          findsOneWidget,
        );
      });

      testWidgets('an empty passphrase is refused', (
        WidgetTester tester,
      ) async {
        final List<String> exported = await pumpScreen(tester);
        await tapCreate(tester);

        expect(exported, isEmpty);
        expect(
          find.text(l10nOf(tester).backupExportIssueEmpty),
          findsOneWidget,
        );
      });

      testWidgets('a mistyped confirmation is refused', (
        WidgetTester tester,
      ) async {
        final List<String> exported = await pumpScreen(tester);
        await enter(
          tester,
          passphrase: 'correct horse battery staple',
          confirmation: 'correct horse battery stapler',
        );
        await tapCreate(tester);

        // The decisive case: a typo here would produce an archive nobody can open,
        // and the mistake would only surface when the backup is needed.
        expect(exported, isEmpty);
        expect(
          find.text(l10nOf(tester).backupExportIssueMismatch),
          findsOneWidget,
        );
      });

      testWidgets('validation is not shown before the first submit', (
        WidgetTester tester,
      ) async {
        await pumpScreen(tester);
        await enter(tester, passphrase: 'ab');
        // Still typing; the user has not asked for anything yet.
        expect(find.text(l10nOf(tester).backupExportIssueEmpty), findsNothing);
        expect(
          find.text(
            l10nOf(
              tester,
            ).backupExportIssueTooShort(BackupPassphrasePolicy.minimumLength),
          ),
          findsNothing,
        );
      });

      testWidgets('the error clears once the input becomes acceptable', (
        WidgetTester tester,
      ) async {
        final List<String> exported = await pumpScreen(tester);
        await enter(tester, passphrase: 'short');
        await tapCreate(tester);
        expect(exported, isEmpty);

        await enter(tester, passphrase: 'correct horse battery staple');
        expect(
          find.text(
            l10nOf(
              tester,
            ).backupExportIssueTooShort(BackupPassphrasePolicy.minimumLength),
          ),
          findsNothing,
        );

        await tapCreate(tester);
        expect(exported, <String>['correct horse battery staple']);
      });
    },
  );

  group('a valid passphrase is handed over verbatim', () {
    testWidgets('the exact typed passphrase reaches the port', (
      WidgetTester tester,
    ) async {
      const String typed = '  my quiet garden gate  ';
      final List<String> exported = await pumpScreen(tester);
      await enter(tester, passphrase: typed);
      await tapCreate(tester);

      // Not trimmed and not normalised: the bytes the user typed derive the key,
      // so silently altering them would make the archive openable by a
      // passphrase the user never chose.
      expect(exported, <String>[typed]);
    });
  });

  group('status is always named in text', () {
    testWidgets('running shows progress and disables the action', (
      WidgetTester tester,
    ) async {
      await pumpScreen(tester, status: BackupExportStatus.running);
      expect(find.text(l10nOf(tester).backupExportRunning), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      final FilledButton button = tester.widget<FilledButton>(
        find.byType(FilledButton),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('success names the created archive', (
      WidgetTester tester,
    ) async {
      const BackupExportSummary summary = BackupExportSummary(
        fileName: 'forge-backup-20260803-193045.fbc1',
        sizeBytes: 4096,
        commitSeq: 42,
        createdAtUtcMicros: 0,
      );
      await pumpScreen(
        tester,
        status: BackupExportStatus.done,
        summary: summary,
      );
      // Naming the file is what lets the user find it in the Recovery Center,
      // and the status also states that the archive still has to be copied off
      // the device, because app storage is removed on uninstall.
      expect(
        find.text(
          '${l10nOf(tester).backupExportDone(summary.fileName)} '
          '${l10nOf(tester).backupExportCopyOffDevice}',
        ),
        findsOneWidget,
      );
    });

    testWidgets('success offers a route to the Recovery Center', (
      WidgetTester tester,
    ) async {
      int opened = 0;
      await pumpScreen(
        tester,
        status: BackupExportStatus.done,
        summary: const BackupExportSummary(
          fileName: 'forge-backup.fbc1',
          sizeBytes: 1,
          commitSeq: 1,
          createdAtUtcMicros: 0,
        ),
        onOpenRecoveryCenter: () => opened++,
      );
      final Finder action = find.text(l10nOf(tester).backupExportOpenRecovery);
      expect(action, findsOneWidget);
      await tester.tap(action);
      await tester.pump();
      expect(opened, 1);
    });

    testWidgets('the Recovery Center action is absent while idle', (
      WidgetTester tester,
    ) async {
      await pumpScreen(tester, onOpenRecoveryCenter: () {});
      expect(find.text(l10nOf(tester).backupExportOpenRecovery), findsNothing);
    });
  });

  group('every failure says the data is unchanged', () {
    for (final (
          BackupExportFailureReason reason,
          String Function(AppLocalizations) message,
        )
        in <(BackupExportFailureReason, String Function(AppLocalizations))>[
          (
            BackupExportFailureReason.snapshotFailed,
            (AppLocalizations l) => l.backupExportFailedSnapshot,
          ),
          (
            BackupExportFailureReason.writeFailed,
            (AppLocalizations l) => l.backupExportFailedWrite,
          ),
          (
            BackupExportFailureReason.noActiveGeneration,
            (AppLocalizations l) => l.backupExportFailedNoStore,
          ),
        ]) {
      testWidgets('${reason.name} has its own explanation', (
        WidgetTester tester,
      ) async {
        await pumpScreen(
          tester,
          status: BackupExportStatus.failed,
          failureReason: reason,
        );
        expect(find.text(message(l10nOf(tester))), findsOneWidget);
      });
    }

    testWidgets('a weak passphrase is reported inline, not as a banner', (
      WidgetTester tester,
    ) async {
      // It is caught on the field before any export runs, so it must never
      // appear as a post-hoc failure — that would imply work was attempted.
      final List<String> exported = await pumpScreen(tester);
      await enter(tester, passphrase: 'short');
      await tapCreate(tester);
      expect(exported, isEmpty);
      expect(
        find.text(l10nOf(tester).backupExportFailedSnapshot),
        findsNothing,
      );
    });
  });

  group('unavailable build', () {
    testWidgets('says so and disables the fields and the action', (
      WidgetTester tester,
    ) async {
      await pumpScreen(tester, available: false);
      expect(find.text(l10nOf(tester).backupExportUnavailable), findsOneWidget);
      final FilledButton button = tester.widget<FilledButton>(
        find.byType(FilledButton),
      );
      expect(button.onPressed, isNull);
      for (final TextField field in tester.widgetList<TextField>(
        find.byType(TextField),
      )) {
        expect(field.enabled, isFalse);
      }
    });
  });
}
