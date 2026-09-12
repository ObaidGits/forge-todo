import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/transaction/drift_unit_of_work.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/notes/application/attachments/attachment_store.dart';
import 'package:forge/features/notes/domain/attachments/attachment.dart';
import 'package:forge/features/notes/domain/attachments/attachment_quota.dart';
import 'package:forge/features/notes/infrastructure/note_repository_factories.dart';
import 'package:forge/features/notes/infrastructure/staged_attachment_store.dart';
import 'package:forge/features/notes/presentation/attachment_providers.dart';
import 'package:forge/features/notes/presentation/attachment_section.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

import '../../database/notes/attachments/attachment_test_support.dart';

/// Widget tests for the note-editor attachment section (task 14.4).
///
/// They drive the real security-first `StagedAttachmentStore` (over the
/// in-memory managed filesystem harness) through the presentation surface to
/// assert: image thumbnails render, PDFs show a file-type indicator, imports
/// enforce the allowlist/quota with localized messages that leave the note
/// unchanged, the confirm- and `UriPolicy`-gated external open only opens after
/// confirmation, a declined confirmation opens nothing, and delete removes the
/// attachment.
///
/// **Validates: Requirements R-NOTE-006, R-SEC-005**
void main() {
  late AttachmentHarness h;

  setUp(() async {
    h = await AttachmentHarness.open();
  });

  tearDown(() async {
    await h.close();
  });

  final List<String> openedPaths = <String>[];
  AttachmentPick? nextPick;

  Future<void> pump(
    WidgetTester tester, {
    AttachmentStore? store,
    AttachmentQuota quota = AttachmentQuota.defaults,
    bool openerSucceeds = true,
    UriPolicy? uriPolicy,
  }) async {
    openedPaths.clear();
    int idCounter = 0;
    tester.view.physicalSize = const Size(1200, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesProfileProvider.overrideWithValue(ProfileId(h.profileId)),
          noteAttachmentStoreProvider.overrideWithValue(store ?? h.store),
          noteAttachmentQuotaProvider.overrideWithValue(quota),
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
            return AttachmentUsage(bytes: totals.bytes, count: totals.count);
          }),
          noteAttachmentPickerProvider.overrideWithValue(() async => nextPick),
          noteAttachmentOpenerProvider.overrideWithValue((String path) async {
            openedPaths.add(path);
            return openerSucceeds;
          }),
          noteAttachmentIdFactoryProvider.overrideWithValue(
            () => 'att-w-${idCounter++}',
          ),
          if (uriPolicy != null)
            notesUriPolicyProvider.overrideWithValue(uriPolicy),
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
  }

  Future<Attachment> importDirect(
    String id, {
    required String source,
    required List<int> bytes,
    String name = 'file',
    String declaredMime = '',
  }) async {
    h.fileSystem.registerRegularSource(source, bytes);
    return h.store.importAttachment(
      AttachmentImportRequest(
        attachmentId: id,
        profileId: h.profileId,
        noteId: h.noteId,
        sourcePath: source,
        displayName: name,
        declaredMime: declaredMime,
      ),
    );
  }

  testWidgets('renders an inline thumbnail for an image attachment', (
    WidgetTester tester,
  ) async {
    await importDirect(
      'att-img',
      source: '/ext/a.png',
      bytes: validPngBytes,
      name: 'photo.png',
    );
    await pump(tester);

    expect(find.text('photo.png'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.byIcon(Icons.picture_as_pdf_outlined), findsNothing);
  });

  testWidgets('renders a file-type indicator and name for a PDF attachment', (
    WidgetTester tester,
  ) async {
    await importDirect(
      'att-pdf',
      source: '/ext/a.pdf',
      bytes: validPdfBytes,
      name: 'report.pdf',
    );
    await pump(tester);

    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.byIcon(Icons.picture_as_pdf_outlined), findsOneWidget);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('imports a picked file through the staged-write flow', (
    WidgetTester tester,
  ) async {
    h.fileSystem.registerRegularSource('/ext/pick.png', validPngBytes);
    nextPick = const AttachmentPick(
      sourcePath: '/ext/pick.png',
      displayName: 'picked.png',
    );
    await pump(tester);
    expect(
      find.text('No attachments yet. Add a file to keep it with this note.'),
      findsOneWidget,
    );

    await tester.tap(find.text('Add attachment'));
    await tester.pumpAndSettle();

    expect(find.text('picked.png'), findsOneWidget);
    expect(await h.attachmentRow('att-w-0'), isNotNull);
  });

  testWidgets('an unrecognised file type is attached, not refused', (
    WidgetTester tester,
  ) async {
    // Attachments used to be refused unless they were PNG/JPEG/GIF/WEBP/PDF, so a
    // text file, spreadsheet, video or zip could not be attached at all — the user
    // saw only "Forge couldn't import that attachment". Any file is accepted now;
    // only inline preview stays restricted.
    h.fileSystem.registerRegularSource('/ext/blob.bin', unknownBytes);
    nextPick = const AttachmentPick(
      sourcePath: '/ext/blob.bin',
      displayName: 'blob.bin',
    );
    await pump(tester);

    await tester.tap(find.text('Add attachment'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Permitted types'), findsNothing);
    expect(find.text('blob.bin'), findsOneWidget);
    expect(await h.attachmentRow('att-w-0'), isNotNull);
  });

  testWidgets('reports the exceeded ceiling when a file is too large', (
    WidgetTester tester,
  ) async {
    const AttachmentQuota tiny = AttachmentQuota(
      maxFileBytes: 8,
      maxProfileBytes: 5000,
      maxFileCount: 100,
    );
    final DriftUnitOfWork uow = DriftUnitOfWork(
      h.db,
      activeProfileResolver: () => h.profileId,
      repositoryFactories: noteRepositoryFactories,
    );
    final StagedAttachmentStore tinyStore = StagedAttachmentStore(
      unitOfWork: uow,
      reads: h.reads,
      fileSystem: h.fileSystem,
      crypto: h.crypto,
      keyVault: h.keyVault,
      now: () => DateTime.utc(2024, 6, 1),
      quota: tiny,
    );
    h.fileSystem.registerRegularSource('/ext/big.png', validPngBytes);
    nextPick = const AttachmentPick(
      sourcePath: '/ext/big.png',
      displayName: 'big.png',
    );
    await pump(tester, store: tinyStore, quota: tiny);

    await tester.tap(find.text('Add attachment'));
    await tester.pumpAndSettle();

    expect(find.textContaining('too large'), findsOneWidget);
    expect(find.text('big.png'), findsNothing);
  });

  testWidgets('opens externally only after a confirmed, policy-gated action', (
    WidgetTester tester,
  ) async {
    await importDirect(
      'att-open',
      source: '/ext/o.pdf',
      bytes: validPdfBytes,
      name: 'open-me.pdf',
    );
    await pump(tester);

    await tester.tap(find.byTooltip('Open externally'));
    await tester.pumpAndSettle();

    // Confirm dialog gates the open.
    expect(find.text('Open attachment externally?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Open externally'));
    await tester.pumpAndSettle();

    expect(openedPaths, hasLength(1));
    // The least-lived temp grant was released after the open.
    expect(h.fileSystem.externalTemps, isEmpty);
  });

  testWidgets('a declined confirmation opens nothing', (
    WidgetTester tester,
  ) async {
    await importDirect(
      'att-decline',
      source: '/ext/d.pdf',
      bytes: validPdfBytes,
      name: 'keep.pdf',
    );
    await pump(tester);

    await tester.tap(find.byTooltip('Open externally'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();

    expect(openedPaths, isEmpty);
    expect(find.text('keep.pdf'), findsOneWidget);
  });

  testWidgets('deletes an attachment after confirmation', (
    WidgetTester tester,
  ) async {
    await importDirect(
      'att-del',
      source: '/ext/x.png',
      bytes: validPngBytes,
      name: 'remove.png',
    );
    await pump(tester);
    expect(find.text('remove.png'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete attachment?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(find.text('remove.png'), findsNothing);
    final Map<String, Object?>? row = await h.attachmentRow('att-del');
    expect(row?['state'], 'deleted');
  });
}
