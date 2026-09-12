/// The delete-and-reset surface (R-BACKUP-004).
///
/// Every test here is about a refusal. The screen's job is to make an irreversible
/// action require deliberate intent, so what matters is that a tap alone never
/// deletes anything, a dismissed dialog is a refusal, and the copy tells the truth
/// about recoverability.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/backup/domain/pending_reset.dart';
import 'package:forge/features/backup/presentation/reset_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-BACKUP-RESETUI-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.2'),
  requirements: <RequirementId>[RequirementId('R-BACKUP-004')],
);

final class _RecordingIntents implements ResetScreenIntents {
  int deleteCalls = 0;
  final List<ResetScopes> requested = <ResetScopes>[];

  @override
  Future<void> deleteBackups() async {
    deleteCalls += 1;
  }

  @override
  Future<void> requestReset(ResetScopes scopes) async {
    requested.add(scopes);
  }
}

Widget _host({
  required ResetScreenState state,
  required ResetScreenIntents i,
}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: ResetScreen(state: state, intents: i),
);

/// Scrolls [key] into view, then taps it.
///
/// The surface is taller than the default 800x600 test viewport, and a tap on an
/// off-screen widget fails the hit test rather than scrolling to it.
Future<void> _tap(WidgetTester tester, String key) async {
  final Finder finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgetsWithEvidence(
    _evidence('DELETE-NEEDS-CONFIRMATION'),
    'tapping delete backups does nothing until confirmed',
    (WidgetTester tester) async {
      final _RecordingIntents intents = _RecordingIntents();
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 2, cloudAvailable: false),
          i: intents,
        ),
      );

      await _tap(tester, 'reset-delete-backups');
      expect(intents.deleteCalls, 0, reason: 'the dialog is open, not applied');

      await tester.tap(find.byKey(const Key('reset-confirm')));
      await tester.pumpAndSettle();
      expect(intents.deleteCalls, 1);
    },
  );

  testWidgetsWithEvidence(
    _evidence('CANCEL-DELETES-NOTHING'),
    'choosing keep-my-data leaves the backups alone',
    (WidgetTester tester) async {
      final _RecordingIntents intents = _RecordingIntents();
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 2, cloudAvailable: false),
          i: intents,
        ),
      );

      await _tap(tester, 'reset-delete-backups');
      await tester.tap(find.byKey(const Key('reset-cancel')));
      await tester.pumpAndSettle();

      expect(intents.deleteCalls, 0);
    },
  );

  testWidgetsWithEvidence(
    _evidence('RESET-REQUIRES-THE-TYPED-WORD'),
    'the reset confirmation stays disabled until DELETE is typed',
    (WidgetTester tester) async {
      // A destructive action reachable by one stray tap is a bug that gets reported
      // as data loss, so the irreversible one is gated behind a typed word.
      final _RecordingIntents intents = _RecordingIntents();
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 1, cloudAvailable: false),
          i: intents,
        ),
      );

      await _tap(tester, 'reset-app-data');

      await tester.tap(find.byKey(const Key('reset-confirm')));
      await tester.pumpAndSettle();
      expect(intents.requested, isEmpty, reason: 'nothing typed yet');

      await tester.enterText(
        find.byKey(const Key('reset-typed-confirmation')),
        'delete',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reset-confirm')));
      await tester.pumpAndSettle();
      expect(
        intents.requested,
        isEmpty,
        reason: 'the word is case sensitive on purpose',
      );

      await tester.enterText(
        find.byKey(const Key('reset-typed-confirmation')),
        'DELETE',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reset-confirm')));
      await tester.pumpAndSettle();

      expect(intents.requested, hasLength(1));
    },
  );

  testWidgetsWithEvidence(
    _evidence('SCOPES-ARE-CARRIED-EXACTLY'),
    'only the ticked scopes reach the request',
    (WidgetTester tester) async {
      // The whole point of the screen: erasing data must not silently destroy the
      // backups that could undo it.
      final _RecordingIntents intents = _RecordingIntents();
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 3, cloudAvailable: true),
          i: intents,
        ),
      );

      // localData defaults on; leave backups off and turn the cloud scope on.
      await _tap(tester, 'reset-scope-cloud');

      await _tap(tester, 'reset-app-data');
      await tester.enterText(
        find.byKey(const Key('reset-typed-confirmation')),
        'DELETE',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('reset-confirm')));
      await tester.pumpAndSettle();

      final ResetScopes scopes = intents.requested.single;
      expect(scopes.localData, isTrue);
      expect(scopes.cloudCopy, isTrue);
      expect(scopes.localBackups, isFalse, reason: 'never implicit');
    },
  );

  testWidgetsWithEvidence(
    _evidence('NO-SCOPE-DISABLES-THE-ACTION'),
    'unticking every scope disables the reset button',
    (WidgetTester tester) async {
      final _RecordingIntents intents = _RecordingIntents();
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 0, cloudAvailable: false),
          i: intents,
        ),
      );

      await _tap(tester, 'reset-scope-local-data');

      final Finder button = find.byKey(const Key('reset-app-data'));
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
    },
  );

  testWidgetsWithEvidence(
    _evidence('NO-BACKUPS-IS-STATED-HONESTLY'),
    'with no backups the screen says the reset cannot be undone',
    (WidgetTester tester) async {
      // Leaving the user believing a safety net exists is the failure mode here.
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 0, cloudAvailable: false),
          i: _RecordingIntents(),
        ),
      );

      expect(find.byKey(const Key('reset-no-backups')), findsOneWidget);
      expect(find.byKey(const Key('reset-delete-backups')), findsNothing);
      final Text note = tester.widget<Text>(
        find.byKey(const Key('reset-recoverability-note')),
      );
      expect(note.data, contains('cannot be undone'));
    },
  );

  testWidgetsWithEvidence(
    _evidence('BACKUPS-KEPT-IS-STATED'),
    'keeping the backups is reported as still undoable',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 2, cloudAvailable: false),
          i: _RecordingIntents(),
        ),
      );

      final Text note = tester.widget<Text>(
        find.byKey(const Key('reset-recoverability-note')),
      );
      expect(note.data, contains('kept'));
    },
  );

  testWidgetsWithEvidence(
    _evidence('TICKING-BACKUPS-FLIPS-THE-WARNING'),
    'including the backups changes the note to cannot-be-undone',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 2, cloudAvailable: false),
          i: _RecordingIntents(),
        ),
      );

      await _tap(tester, 'reset-scope-backups');

      final Text note = tester.widget<Text>(
        find.byKey(const Key('reset-recoverability-note')),
      );
      expect(note.data, contains('cannot be undone'));
    },
  );

  testWidgetsWithEvidence(
    _evidence('NO-ACCOUNT-HIDES-THE-CLOUD-SCOPE'),
    'signed out, the cloud option is explained rather than offered',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(backupCount: 1, cloudAvailable: false),
          i: _RecordingIntents(),
        ),
      );

      expect(find.byKey(const Key('reset-scope-cloud')), findsNothing);
      expect(find.byKey(const Key('reset-cloud-unavailable')), findsOneWidget);
    },
  );

  testWidgetsWithEvidence(
    _evidence('BUSY-DISABLES-EVERYTHING'),
    'while a deletion is running no further action can be started',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        _host(
          state: const ResetScreenState(
            backupCount: 2,
            cloudAvailable: true,
            busy: true,
          ),
          i: _RecordingIntents(),
        ),
      );

      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const Key('reset-delete-backups')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('reset-app-data')))
            .onPressed,
        isNull,
      );
    },
  );
}
