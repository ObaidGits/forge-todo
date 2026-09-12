import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/backup/application/backup_export.dart';
import 'package:forge/features/backup/presentation/backup_export_page.dart';
import 'package:forge/features/backup/presentation/backup_export_screen.dart';
import 'package:forge/features/backup/presentation/backup_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// A recording export port. Either completes with [summary] or throws
/// [failure]; [received] captures the passphrase bytes exactly as handed over.
final class _FakeExportService implements BackupExportService {
  _FakeExportService({this.summary, this.failure, this.gate});

  final BackupExportSummary? summary;
  final BackupExportFailure? failure;

  /// When supplied, the export waits on this before resolving, so the running
  /// state can be observed.
  final Completer<void>? gate;

  int calls = 0;
  List<int>? received;

  @override
  Future<BackupExportSummary> exportNow({required List<int> passphrase}) async {
    calls++;
    // Copied because the caller zeroes its buffer in a finally block; keeping the
    // reference would let the assertion read zeroes instead of what was sent.
    received = List<int>.of(passphrase);
    if (gate != null) {
      await gate!.future;
    }
    final BackupExportFailure? thrown = failure;
    if (thrown != null) {
      throw thrown;
    }
    return summary!;
  }

  @override
  Future<List<int>?> archiveBytes(String fileName) async => null;
}

const BackupExportSummary _summary = BackupExportSummary(
  fileName: 'forge-backup-20260803-193045.fbc1',
  sizeBytes: 4096,
  commitSeq: 42,
  createdAtUtcMicros: 0,
);

/// Widget coverage for the routed backup export page (`R-BACKUP-001`).
///
/// The page owns no backup logic; what is worth testing is the wiring:
///
///  * a valid passphrase is handed to the port as the exact bytes typed;
///  * the port's typed failures map onto the right on-screen explanation;
///  * the page zeroes its own copy of the passphrase bytes;
///  * an unwired port yields the honest "unavailable" surface rather than a
///    button that silently does nothing.
void main() {
  Future<GoRouter> pumpPage(
    WidgetTester tester, {
    BackupExportService? service,
  }) async {
    tester.view.physicalSize = const Size(600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = GoRouter(
      initialLocation: '/backup-export',
      routes: <RouteBase>[
        GoRoute(
          path: '/backup-export',
          builder: (BuildContext context, GoRouterState state) =>
              const BackupExportPage(),
        ),
        GoRoute(
          path: '/recovery',
          builder: (BuildContext context, GoRouterState state) =>
              const Scaffold(body: Text('recovery-center')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          backupExportServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pump();
    return router;
  }

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(BackupExportScreen)));

  Future<void> submit(
    WidgetTester tester, {
    String passphrase = 'correct horse battery staple',
  }) async {
    final Finder fields = find.byType(TextField);
    await tester.enterText(fields.at(0), passphrase);
    await tester.enterText(fields.at(1), passphrase);
    await tester.pump();
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
  }

  group('a valid export reaches the port', () {
    testWidgets('the exact typed passphrase is sent as UTF-8 bytes', (
      WidgetTester tester,
    ) async {
      final _FakeExportService service = _FakeExportService(summary: _summary);
      await pumpPage(tester, service: service);
      await submit(tester, passphrase: 'मेरा बैकअप पासफ्रेज़');
      await tester.pumpAndSettle();

      expect(service.calls, 1);
      // UTF-8, not code units: a non-Latin passphrase must derive the same key
      // on every platform, and the container's KDF consumes bytes.
      expect(service.received, utf8.encode('मेरा बैकअप पासफ्रेज़'));
    });

    testWidgets('success names the archive the port reported', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester, service: _FakeExportService(summary: _summary));
      await submit(tester);
      await tester.pumpAndSettle();

      expect(
        find.text(
          '${l10nOf(tester).backupExportDone(_summary.fileName)} '
          '${l10nOf(tester).backupExportCopyOffDevice}',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the Recovery Center action navigates there', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester, service: _FakeExportService(summary: _summary));
      await submit(tester);
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10nOf(tester).backupExportOpenRecovery));
      await tester.pumpAndSettle();
      // Completes the loop: the user is shown the archive listed alongside any
      // other recovery point.
      expect(find.text('recovery-center'), findsOneWidget);
    });
  });

  group('in-flight export', () {
    testWidgets('shows the running state and refuses a second submit', (
      WidgetTester tester,
    ) async {
      final Completer<void> gate = Completer<void>();
      final _FakeExportService service = _FakeExportService(
        summary: _summary,
        gate: gate,
      );
      await pumpPage(tester, service: service);
      await submit(tester);

      expect(find.text(l10nOf(tester).backupExportRunning), findsOneWidget);
      expect(service.calls, 1);

      // The action is disabled while running, so a double-tap cannot start a
      // second snapshot over the first.
      final FilledButton button = tester.widget<FilledButton>(
        find.byType(FilledButton),
      );
      expect(button.onPressed, isNull);

      gate.complete();
      await tester.pumpAndSettle();
      expect(service.calls, 1);
    });
  });

  group('typed failures map to their own explanation', () {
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
      testWidgets('${reason.name} is explained', (WidgetTester tester) async {
        await pumpPage(
          tester,
          service: _FakeExportService(failure: BackupExportFailure(reason)),
        );
        await submit(tester);
        await tester.pumpAndSettle();

        expect(find.text(message(l10nOf(tester))), findsOneWidget);
      });
    }

    testWidgets('an unexpected error is reported, not thrown at the user', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester, service: _ThrowingExportService());
      await submit(tester);
      await tester.pumpAndSettle();

      // Export only reads the live store, so an unexpected error is still a safe
      // outcome for the user's data and must surface as a calm failure.
      expect(
        find.text(l10nOf(tester).backupExportFailedSnapshot),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('the page does not retain the passphrase bytes', () {
    testWidgets('its buffer is zeroed after the export returns', (
      WidgetTester tester,
    ) async {
      final _RetainingExportService service = _RetainingExportService();
      await pumpPage(tester, service: service);
      await submit(tester);
      await tester.pumpAndSettle();

      // The port held onto the live list, so this observes the page's own
      // buffer after the finally block ran.
      expect(
        service.live,
        everyElement(0),
        reason: 'the page must zero its passphrase copy',
      );
    });
  });

  group('unwired port', () {
    testWidgets('shows the unavailable surface instead of a dead button', (
      WidgetTester tester,
    ) async {
      await pumpPage(tester);
      expect(find.text(l10nOf(tester).backupExportUnavailable), findsOneWidget);
      final FilledButton button = tester.widget<FilledButton>(
        find.byType(FilledButton),
      );
      expect(button.onPressed, isNull);
    });
  });
}

/// Throws something that is not a [BackupExportFailure].
final class _ThrowingExportService implements BackupExportService {
  @override
  Future<BackupExportSummary> exportNow({required List<int> passphrase}) async {
    throw StateError('unexpected');
  }

  @override
  Future<List<int>?> archiveBytes(String fileName) async => null;
}

/// Keeps the caller's list by reference so the test can inspect it after the
/// page's `finally` block has zeroed it.
final class _RetainingExportService implements BackupExportService {
  List<int> live = const <int>[];

  @override
  Future<BackupExportSummary> exportNow({required List<int> passphrase}) async {
    live = passphrase;
    return _summary;
  }

  @override
  Future<List<int>?> archiveBytes(String fileName) async => null;
}
