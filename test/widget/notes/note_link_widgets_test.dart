import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/routing/canonical_route.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/notes/application/note_command_service.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/presentation/backlinks_panel.dart';
import 'package:forge/features/notes/presentation/note_link_providers.dart';
import 'package:forge/features/notes/presentation/note_link_section.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Widget tests for the note→entity linking surface (R-NOTE-002, R-GEN-002):
/// the [NoteLinkSection] add/remove flow with committed-result discipline and
/// cross-profile rejection mapping, and the [BacklinksPanel] list/empty-state.
///
/// **Validates: Requirements R-NOTE-002, R-GEN-002**
void main() {
  final ProfileId profile = ProfileId('p1');
  const String noteId = 'note-1';

  Widget host(Widget child, List<Override> overrides) {
    return ProviderScope(
      overrides: <Override>[
        notesProfileProvider.overrideWithValue(profile),
        notesCommandIdFactoryProvider.overrideWithValue(
          () => CommandId('cmd-test'),
        ),
        ...overrides,
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    );
  }

  group('BacklinksPanel', () {
    testWidgets('renders nothing when the read service is not wired', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          const BacklinksPanel(
            targetType: CanonicalEntityType.task,
            targetId: 't1',
          ),
          <Override>[],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BacklinksPanel), findsOneWidget);
      // Honest gating: no heading rendered without a wired service.
      final AppLocalizations l10n = await AppLocalizations.delegate.load(
        const Locale('en'),
      );
      expect(find.text(l10n.backlinksHeading), findsNothing);
    });

    testWidgets('shows an empty-state when nothing links here', (
      WidgetTester tester,
    ) async {
      final AppLocalizations l10n = await AppLocalizations.delegate.load(
        const Locale('en'),
      );
      await tester.pumpWidget(
        host(
          const BacklinksPanel(
            targetType: CanonicalEntityType.task,
            targetId: 't1',
          ),
          <Override>[
            noteLinkReadServiceProvider.overrideWithValue(
              _FakeLinkReads(backlinksResult: const <NoteBacklink>[]),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.backlinksEmpty), findsOneWidget);
    });

    testWidgets('lists the notes that link here', (WidgetTester tester) async {
      await tester.pumpWidget(
        host(
          const BacklinksPanel(
            targetType: CanonicalEntityType.task,
            targetId: 't1',
          ),
          <Override>[
            noteLinkReadServiceProvider.overrideWithValue(
              _FakeLinkReads(
                backlinksResult: <NoteBacklink>[
                  NoteBacklink(
                    noteId: NoteId('n1'),
                    title: 'Alpha',
                    linkedAtUtc: 0,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Alpha'), findsOneWidget);
    });
  });

  group('NoteLinkSection', () {
    testWidgets('shows the empty-state with no links', (
      WidgetTester tester,
    ) async {
      final AppLocalizations l10n = await AppLocalizations.delegate.load(
        const Locale('en'),
      );
      await tester.pumpWidget(
        host(const NoteLinkSection(noteId: noteId), <Override>[
          noteLinkReadServiceProvider.overrideWithValue(
            _FakeLinkReads(links: const <NoteEntityLink>[]),
          ),
        ]),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.noteLinksEmpty), findsOneWidget);
    });

    testWidgets('cross-profile rejection leaves the list unchanged and warns', (
      WidgetTester tester,
    ) async {
      final AppLocalizations l10n = await AppLocalizations.delegate.load(
        const Locale('en'),
      );
      final _FakeCommands commands = _FakeCommands(
        linkResult: const Failed<CommittedCommandResult>(
          Failure(
            kind: FailureKind.validation,
            code: 'note.entity_target_not_found',
            safeMessageKey: 'error.note.invalid',
            retryable: false,
          ),
        ),
      );
      await tester.pumpWidget(
        host(const NoteLinkSection(noteId: noteId), <Override>[
          notesCommandServiceProvider.overrideWithValue(commands),
          noteLinkReadServiceProvider.overrideWithValue(
            _FakeLinkReads(links: const <NoteEntityLink>[]),
          ),
        ]),
      );
      await tester.pumpAndSettle();

      // Drive a link directly through the controller (the picker UI is covered
      // separately); the failure must surface the localized "not available in
      // this profile" message and leave the empty list unchanged.
      final ProviderContainer container = ProviderScope.containerOf(
        tester.element(find.byType(NoteLinkSection)),
      );
      await container
          .read(noteLinkActionsProvider.notifier)
          .link(
            noteId: noteId,
            targetType: NoteEntityTargetType.task,
            targetId: 'foreign-task',
          );
      await tester.pumpAndSettle();

      expect(find.text(l10n.noteLinkTargetUnavailable), findsOneWidget);
      expect(find.text(l10n.noteLinksEmpty), findsOneWidget);
      expect(commands.linkCalls, 1);
    });
  });
}

final class _FakeLinkReads implements NoteLinkReadService {
  _FakeLinkReads({
    this.links = const <NoteEntityLink>[],
    this.backlinksResult = const <NoteBacklink>[],
  });

  final List<NoteEntityLink> links;
  final List<NoteBacklink> backlinksResult;

  @override
  Future<List<NoteEntityLink>> linksOf(
    ProfileId profileId,
    NoteId noteId,
  ) async => links;

  @override
  Future<List<NoteBacklink>> backlinks(
    ProfileId profileId,
    String targetType,
    String targetId,
  ) async => backlinksResult;
}

final class _FakeCommands implements NoteCommandService {
  _FakeCommands({required this.linkResult});

  final Result<CommittedCommandResult> linkResult;
  int linkCalls = 0;

  @override
  Future<Result<CommittedCommandResult>> linkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) async {
    linkCalls++;
    return linkResult;
  }

  @override
  Future<Result<CommittedCommandResult>> unlinkEntity({
    required CommandId commandId,
    required ProfileId profileId,
    required NoteId noteId,
    required String targetType,
    required String targetId,
  }) async => linkResult;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not used in test');
}
