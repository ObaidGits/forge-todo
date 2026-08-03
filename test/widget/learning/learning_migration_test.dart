import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/components/progress_view.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/components/state_view.dart';
import 'package:forge/features/learning/presentation/learning_providers.dart';

import 'learning_migration_harness.dart';

/// Widget tests for the Forge Foundry composed-anatomy migration of the
/// Learning routes (`UXR-SCR-006`, `UXR-SCR-001`, `UXR-SCR-009`).
///
/// These cover the list → resource → item flow, resume/record without
/// auto-completion, and the explicit source-open action, using a minimal
/// learning-only router so the migration is verified in isolation.
void main() {
  late LearningMigrationHarness harness;

  setUp(() async {
    harness = await LearningMigrationHarness.open();
  });

  tearDown(() async {
    await harness.close();
  });

  group('list', () {
    testWidgets('given_no_resources_when_opened_then_shows_state_view_empty', (
      WidgetTester tester,
    ) async {
      await harness.pump(tester);

      expect(find.byType(StateView), findsOneWidget);
      expect(find.text('Nothing on the bench yet'), findsOneWidget);
      expect(
        find.text(
          'Track a course, book, or paper here and log what you work through. '
          'Add the first resource.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('given_resources_when_opened_then_heading_shows_count', (
      WidgetTester tester,
    ) async {
      final String id = await harness.createResource(title: 'Rust Book');
      await harness.addItem(id, title: 'Ownership');
      await harness.pump(tester);

      // Public "Learning Resources" terminology with a count (never the
      // internal `course` name) (`UXR-FND-005`, `UXR-SCR-001`).
      expect(find.text('Learning Resources (1)'), findsOneWidget);
      expect(find.text('Rust Book'), findsOneWidget);
      expect(find.textContaining('Course'), findsWidgets);
      expect(find.textContaining('0% complete'), findsWidgets);
    });

    testWidgets('given_resource_tile_when_tapped_then_opens_resource', (
      WidgetTester tester,
    ) async {
      final String id = await harness.createResource(title: 'Algorithms');
      await harness.addItem(id, title: 'Sorting');
      await harness.pump(tester);

      await tester.tap(find.text('Algorithms'));
      await tester.pumpAndSettle();

      // Landed on the resource screen: shared Section + progress + study.
      expect(find.byType(Section), findsWidgets);
      expect(find.byType(ProgressView), findsOneWidget);
      expect(find.text('Start studying'), findsOneWidget);
    });
  });

  group('resource', () {
    testWidgets('given_started_resource_when_opened_then_progress_view_shown', (
      WidgetTester tester,
    ) async {
      final String id = await harness.createResource(title: 'Networking');
      await harness.addItem(id, title: 'TCP');
      await harness.pump(tester, initialLocation: '/learn/$id');

      expect(find.byType(ProgressView), findsOneWidget);
      expect(find.textContaining('0% complete'), findsWidgets);
      expect(find.text('Not started'), findsNothing);
    });

    testWidgets(
      'given_item_when_completed_then_progress_updates_no_autocomplete',
      (WidgetTester tester) async {
        final String id = await harness.createResource(title: 'Databases');
        await harness.addItem(id, title: 'Indexes');
        await harness.pump(tester, initialLocation: '/learn/$id');

        // The item is a shared ActionRow with a separate completion control.
        expect(find.byType(ActionRow), findsOneWidget);
        await tester.tap(find.byType(Checkbox));
        await tester.pumpAndSettle();

        // Recording completion updates the transparent progress; nothing else is
        // auto-completed (R-LEARN-004).
        expect(find.textContaining('100% complete'), findsWidgets);
      },
    );

    testWidgets(
      'given_incomplete_resume_point_when_opened_then_resume_action',
      (WidgetTester tester) async {
        final String id = await harness.createResource(title: 'Compilers');
        await harness.addItem(id, title: 'Lexing');
        await harness.pump(tester, initialLocation: '/learn/$id');

        final Finder resume = find.byKey(
          const ValueKey<String>('learn-resume'),
        );
        expect(resume, findsOneWidget);

        await tester.tap(resume);
        await tester.pumpAndSettle();

        // Resume opens the item detail without changing it (R-LEARN-003).
        expect(find.text('Mark complete'), findsOneWidget);
      },
    );

    testWidgets('given_no_source_when_opened_then_no_open_source_action', (
      WidgetTester tester,
    ) async {
      final String id = await harness.createResource(title: 'No Source');
      await harness.pump(tester, initialLocation: '/learn/$id');

      expect(
        find.byKey(const ValueKey<String>('learn-open-source')),
        findsNothing,
      );
    });

    testWidgets('given_source_when_open_confirmed_then_launcher_invoked', (
      WidgetTester tester,
    ) async {
      final String id = await harness.createResource(
        title: 'With Source',
        sourceUri: 'https://example.com',
      );
      Uri? launched;
      await harness.pump(
        tester,
        initialLocation: '/learn/$id',
        overrides: <Override>[
          learningUriPolicyProvider.overrideWithValue(
            UriPolicy(externalHosts: const <String>{'example.com'}),
          ),
          learningLinkLauncherProvider.overrideWithValue((Uri uri) async {
            launched = uri;
            return true;
          }),
        ],
      );

      await tester.tap(find.byKey(const ValueKey<String>('learn-open-source')));
      await tester.pumpAndSettle();

      // The explicit, user-initiated open is confirmed before any OS handoff.
      await tester.tap(find.widgetWithText(FilledButton, 'Open'));
      await tester.pumpAndSettle();

      expect(launched, Uri.parse('https://example.com'));
    });
  });

  group('item', () {
    testWidgets('given_item_when_opened_then_shows_type_status_and_action', (
      WidgetTester tester,
    ) async {
      final String resourceId = await harness.createResource(
        title: 'Rust Book',
      );
      final String itemId = await harness.addItem(
        resourceId,
        title: 'Ownership',
      );
      await harness.pump(
        tester,
        initialLocation: '/learn/$resourceId/item/$itemId',
      );

      expect(find.text('Ownership'), findsOneWidget);
      expect(find.textContaining('Lesson'), findsOneWidget);
      expect(find.textContaining('Not completed'), findsOneWidget);
      expect(find.text('Mark complete'), findsOneWidget);
      // Study sessions are grouped under a shared Section.
      expect(find.byType(Section), findsOneWidget);
    });

    testWidgets('given_item_when_marked_complete_then_status_flips', (
      WidgetTester tester,
    ) async {
      final String resourceId = await harness.createResource(
        title: 'Algorithms',
      );
      final String itemId = await harness.addItem(resourceId, title: 'Sorting');
      await harness.pump(
        tester,
        initialLocation: '/learn/$resourceId/item/$itemId',
      );

      await tester.tap(find.text('Mark complete'));
      await tester.pumpAndSettle();

      expect(find.textContaining('Completed'), findsOneWidget);
      expect(find.text('Reopen'), findsOneWidget);
    });

    testWidgets('given_unknown_item_when_opened_then_state_view_not_found', (
      WidgetTester tester,
    ) async {
      final String resourceId = await harness.createResource(
        title: 'Networking',
      );
      const String missingItemId = '0190aaaa-0000-7000-8000-000000000000';
      await harness.pump(
        tester,
        initialLocation: '/learn/$resourceId/item/$missingItemId',
      );

      expect(find.byType(StateView), findsOneWidget);
      expect(find.text('This item could not be found.'), findsOneWidget);
    });
  });
}
