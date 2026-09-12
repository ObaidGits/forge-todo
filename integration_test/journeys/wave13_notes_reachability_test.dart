// Wave 13 reachability journeys — notes cluster (tasks 14.4, 14.5, 14.6).
//
// Drives the note attachment UI, the note→entity linking + backlinks surface,
// and the wiki-link disambiguation picker through their production presentation
// over real service stacks, asserting observable UI state and persisted data.
//
// Requirements: NFR-REL-004, NFR-A11Y-001.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/canonical_route.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/notes/application/note_link_read_service.dart';
import 'package:forge/features/notes/domain/note_entity_link.dart';
import 'package:forge/features/notes/presentation/attachment_providers.dart';
import 'package:forge/features/notes/presentation/attachment_section.dart';
import 'package:forge/features/notes/presentation/backlinks_panel.dart';
import 'package:forge/features/notes/presentation/note_link_providers.dart';
import 'package:forge/features/notes/presentation/note_link_section.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:integration_test/integration_test.dart';

import '../../test/database/notes/attachments/attachment_test_support.dart';
import '../../test/widget/notes/notes_widget_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  group('14.4 note attachment UI', () {
    late AttachmentHarness h;

    setUp(() async {
      h = await AttachmentHarness.open();
    });
    tearDown(() async {
      await h.close();
    });

    testWidgets(
      'reachable: a picked file imports through the staged encrypted store and '
      'renders',
      (WidgetTester tester) async {
        tester.view.physicalSize = const Size(1200, 2000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        int idCounter = 0;
        h.fileSystem.registerRegularSource('/ext/pick.png', validPngBytes);

        await tester.pumpWidget(
          ProviderScope(
            overrides: <Override>[
              notesProfileProvider.overrideWithValue(ProfileId(h.profileId)),
              noteAttachmentStoreProvider.overrideWithValue(h.store),
              noteAttachmentReaderProvider.overrideWithValue(
                (ProfileId profile, NoteId noteId) => h.reads.publishedForNote(
                  profileId: profile.value,
                  noteId: noteId.value,
                ),
              ),
              noteAttachmentUsageProvider.overrideWithValue((
                ProfileId profile,
              ) async {
                final totals = await h.reads.publishedTotals(profile.value);
                return AttachmentUsage(
                  bytes: totals.bytes,
                  count: totals.count,
                );
              }),
              noteAttachmentPickerProvider.overrideWithValue(
                () async => const AttachmentPick(
                  sourcePath: '/ext/pick.png',
                  displayName: 'picked.png',
                ),
              ),
              noteAttachmentOpenerProvider.overrideWithValue(
                (String path) async => true,
              ),
              noteAttachmentIdFactoryProvider.overrideWithValue(
                () => 'att-e2e-${idCounter++}',
              ),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: ForgeTheme.light(),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: AttachmentSection(noteId: h.noteId),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // The section is reachable with a calm empty state.
        //
        // Matched by substring, not exact text. This assertion is about
        // *reachability* — did the empty state render — and an exact match makes
        // it a copy test as well, which is what broke it: the empty-state pass
        // extended this to "No attachments yet. Add a file to keep it with this
        // note." and `find.text` silently found nothing. A substring survives copy
        // polish while still failing if the empty state does not appear.
        expect(find.textContaining('No attachments yet'), findsOneWidget);

        // Importing a picked file persists it and shows it.
        await tester.tap(find.text('Add attachment'));
        await tester.pumpAndSettle();

        expect(find.text('picked.png'), findsOneWidget);
        expect(await h.attachmentRow('att-e2e-0'), isNotNull);
      },
    );
  });

  group('14.5 note→entity linking + backlinks', () {
    Widget host(Widget child, List<Override> overrides) {
      return ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          home: Scaffold(body: SingleChildScrollView(child: child)),
        ),
      );
    }

    testWidgets('reachable: the backlinks panel lists notes that link here', (
      WidgetTester tester,
    ) async {
      await tester.pumpWidget(
        host(
          const BacklinksPanel(
            targetType: CanonicalEntityType.task,
            targetId: 't1',
          ),
          <Override>[
            notesProfileProvider.overrideWithValue(ProfileId('p1')),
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

      expect(find.byType(BacklinksPanel), findsOneWidget);
      expect(find.text('Alpha'), findsOneWidget);
    });

    testWidgets('reachable: the note link section shows its empty state', (
      WidgetTester tester,
    ) async {
      final AppLocalizations l10n = await AppLocalizations.delegate.load(
        const Locale('en'),
      );
      await tester.pumpWidget(
        host(const NoteLinkSection(noteId: 'note-1'), <Override>[
          notesProfileProvider.overrideWithValue(ProfileId('p1')),
          noteLinkReadServiceProvider.overrideWithValue(
            _FakeLinkReads(links: const <NoteEntityLink>[]),
          ),
        ]),
      );
      await tester.pumpAndSettle();

      expect(find.byType(NoteLinkSection), findsOneWidget);
      expect(find.text(l10n.noteLinksEmpty), findsOneWidget);
    });
  });

  group('14.6 wiki-link disambiguation picker', () {
    late NotesWidgetHarness h;

    setUp(() async {
      h = await NotesWidgetHarness.open();
    });
    tearDown(() async {
      await h.close();
    });

    testWidgets(
      'reachable via the router: an ambiguous [[wiki]] link opens the picker; '
      'a single match navigates',
      (WidgetTester tester) async {
        // Ambiguous target: two notes share the title.
        await h.createNote(title: 'Ledger', body: 'grocery budget');
        await h.createNote(title: 'Ledger', body: 'travel notes');
        final String source = await h.createNote(
          title: 'Source',
          body: 'see [[Ledger]] and [[Target Note]]',
        );
        await h.createNote(title: 'Target Note', body: 'destination body');

        await h.pumpApp(tester, initialLocation: '/notes/$source');
        // Edit/Preview is a single icon toggle now: the labelled segmented button
        // cost a full row of height on every note.
        await tester.tap(find.byKey(const Key('note-mode-toggle')));
        await tester.pumpAndSettle();

        // Multi-match prompts the deterministic disambiguation picker.
        await tester.tap(find.widgetWithText(InkWell, 'Ledger'));
        await tester.pumpAndSettle();
        expect(find.text('Which "Ledger"?'), findsOneWidget);
        expect(find.text('grocery budget'), findsOneWidget);
        expect(find.text('travel notes'), findsOneWidget);

        // Selecting a candidate navigates to it.
        await tester.tap(find.text('travel notes'));
        await tester.pumpAndSettle();
        expect(find.text('Which "Ledger"?'), findsNothing);
        expect(find.text('travel notes'), findsOneWidget);
      },
    );
  });
}

/// A canned note-link read service (mirrors the notes widget suite) so the
/// linking/backlinks surfaces can be reached without a cross-feature graph.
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
