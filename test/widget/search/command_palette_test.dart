import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/app_router.dart';
import 'package:forge/core/ui/components/forge_components.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/search/presentation/command_palette.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget tests for the migrated command palette (`UXR-SCR-011`, `UXR-FND-001`,
/// `UXR-A11Y-002`, `R-SEARCH-004`).
void main() {
  // ---- Full-shell tests (open via the shell, exercise real wiring) ----
  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final GoRouter router = createForgeRouter(initialLocation: '/today');
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Opens the palette by its binding rather than its app-bar button.
  ///
  /// The bolt button is now desktop-only — it is meaningless on touch, where its
  /// tooltip never appears — while the shortcut stays bound on every platform.
  /// These tests are about the palette's content, so they use the path that does
  /// not depend on which shell is hosting it. The button's own
  /// desktop-visible/mobile-hidden behaviour is covered by the scaffold suite.
  Future<void> openPalette(WidgetTester tester) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }

  // The palette's query field, scoped to the dialog so the Today inline capture
  // field is never matched.
  Finder paletteField() => find.descendant(
    of: find.byType(Dialog),
    matching: find.byType(TextField),
  );

  testWidgets('given_shell_when_palette_opened_then_autofocuses_query', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await openPalette(tester);
    // The query field is present and holds focus on open (`UXR-SCR-011`).
    final Finder field = paletteField();
    expect(field, findsOneWidget);
    final EditableText editable = tester.widget<EditableText>(
      find.descendant(of: field, matching: find.byType(EditableText)),
    );
    expect(editable.focusNode.hasFocus, isTrue);
  });

  testWidgets('given_palette_when_opened_then_shows_grouped_labeled_results', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await openPalette(tester);
    // Both group headings are visible with their counts, and each group's
    // commands render as rows (`UXR-SCR-011`).
    expect(find.text('Actions (3)'), findsOneWidget);
    expect(find.text('Go to (10)'), findsOneWidget);
    expect(find.text('Search everything'), findsOneWidget);
    expect(find.text('Go to Tasks'), findsOneWidget);
    // Results render through the shared ActionRow contract.
    expect(find.byType(ActionRow), findsWidgets);
    // The resolved open shortcut is composed into the palette.
    expect(find.textContaining('Ctrl+Shift+P'), findsOneWidget);
  });

  testWidgets('given_palette_when_filtered_then_narrows_list', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await openPalette(tester);
    await tester.enterText(paletteField(), 'habit');
    await tester.pumpAndSettle();
    expect(find.text('Go to Habits'), findsOneWidget);
    expect(find.text('Go to Tasks'), findsNothing);
    // The Actions group has no match for "habit", so its heading is dropped.
    expect(find.text('Actions (3)'), findsNothing);
  });

  testWidgets('given_palette_when_no_match_then_shows_no_match_state', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await openPalette(tester);
    await tester.enterText(paletteField(), 'zzzzz');
    await tester.pumpAndSettle();
    expect(find.text('No matching commands'), findsOneWidget);
    expect(find.byType(ActionRow), findsNothing);
  });

  testWidgets('given_palette_when_command_selected_then_navigates', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await openPalette(tester);
    await tester.enterText(paletteField(), 'notes');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Go to Notes'));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('given_shell_when_ctrl_shift_p_pressed_then_opens_palette', (
    WidgetTester tester,
  ) async {
    await pump(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyP);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Search everything'), findsOneWidget);
  });

  // ---- Presentation-only view-state tests (each StateView state) ----
  Future<void> pumpView(
    WidgetTester tester, {
    required CommandPaletteStatus status,
    String query = '',
    List<CommandPaletteResultGroup> groups =
        const <CommandPaletteResultGroup>[],
    GlobalCaptureShortcut? openShortcut,
    CommandPaletteIntents? intents,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        home: CommandPaletteView(
          status: status,
          query: query,
          groups: groups,
          openShortcut: openShortcut ?? _assignedCtrlShiftP(),
          intents: intents ?? _RecordingIntents(),
        ),
      ),
    );
    // Not pumpAndSettle: the loading state shows an indefinite progress
    // indicator that never settles.
    await tester.pump();
  }

  testWidgets('given_view_when_loading_then_shows_loading_state', (
    WidgetTester tester,
  ) async {
    await pumpView(tester, status: CommandPaletteStatus.loading);
    expect(find.text('Loading commands'), findsOneWidget);
    expect(find.byType(StateView), findsOneWidget);
  });

  testWidgets('given_view_when_error_then_shows_error_state_with_retry', (
    WidgetTester tester,
  ) async {
    final _RecordingIntents intents = _RecordingIntents();
    await pumpView(
      tester,
      status: CommandPaletteStatus.error,
      intents: intents,
    );
    expect(find.text('Couldn’t load commands'), findsOneWidget);
    final Finder retry = find.text('Try again');
    expect(retry, findsOneWidget);
    await tester.tap(retry);
    await tester.pump();
    expect(intents.retries, 1);
  });

  testWidgets('given_view_when_no_commands_and_no_query_then_empty_state', (
    WidgetTester tester,
  ) async {
    await pumpView(tester, status: CommandPaletteStatus.loaded);
    expect(find.text('No commands available'), findsOneWidget);
    expect(find.byType(StateView), findsOneWidget);
  });

  testWidgets('given_view_when_query_no_results_then_no_match_state', (
    WidgetTester tester,
  ) async {
    await pumpView(tester, status: CommandPaletteStatus.loaded, query: 'zzzzz');
    expect(find.text('No matching commands'), findsOneWidget);
  });

  testWidgets('given_view_when_shortcut_unassigned_then_shows_unassigned', (
    WidgetTester tester,
  ) async {
    await pumpView(
      tester,
      status: CommandPaletteStatus.loading,
      openShortcut: const CaptureShortcutNotAssigned(),
    );
    expect(find.text('Shortcut not assigned'), findsOneWidget);
  });

  // ---- UXR-A11Y-002: every palette command has a visible non-palette path ----
  testWidgets('given_every_command_then_has_visible_non_palette_path', (
    WidgetTester tester,
  ) async {
    late AppLocalizations l10n;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (BuildContext context) {
            l10n = context.l10n;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final List<CommandPaletteEntry> commands = buildDefaultCommands(
      l10n,
      onQuickCapture: () {},
      onRecentActivity: () {},
    );
    final Map<String, CommandVisiblePath> paths = commandPaletteVisiblePaths(
      l10n,
    );

    // No command is palette-only: every exposed command maps to a declared
    // visible path (`UXR-A11Y-002`, `UXR-SCR-011`).
    expect(commands, isNotEmpty);
    for (final CommandPaletteEntry entry in commands) {
      expect(
        paths[entry.id],
        isNotNull,
        reason: 'Command "${entry.id}" must have a visible non-palette path.',
      );
    }
    // The formerly palette-only Recent activity command now resolves to the
    // desktop View menu path.
    expect(paths['recent-activity'], CommandVisiblePath.desktopMenu);
  });
}

GlobalCaptureShortcut _assignedCtrlShiftP() => CaptureShortcutAssigned(
  CaptureChord(
    keyId: LogicalKeyboardKey.keyP.keyId,
    keyLabel: 'P',
    modifiers: const <CaptureModifier>{
      CaptureModifier.control,
      CaptureModifier.shift,
    },
  ),
);

class _RecordingIntents implements CommandPaletteIntents {
  int retries = 0;
  final List<CommandPaletteEntry> activatedEntries = <CommandPaletteEntry>[];
  final List<String> queries = <String>[];
  int submits = 0;

  @override
  void queryChanged(String value) => queries.add(value);

  @override
  void submitted() => submits++;

  @override
  void activated(CommandPaletteEntry entry) => activatedEntries.add(entry);

  @override
  void retryRequested() => retries++;
}
