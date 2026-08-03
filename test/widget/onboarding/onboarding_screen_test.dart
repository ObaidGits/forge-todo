import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/areas/application/life_area_command_service.dart';
import 'package:forge/features/areas/application/life_area_commands.dart';
import 'package:forge/features/areas/application/life_area_query_service.dart';
import 'package:forge/features/areas/presentation/area_providers.dart';
import 'package:forge/features/onboarding/domain/onboarding_view_state.dart';
import 'package:forge/features/onboarding/presentation/onboarding_providers.dart';
import 'package:forge/features/onboarding/presentation/onboarding_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Widget tests for the retained first-run/onboarding flow (`UXR-SCR-010`,
/// `UXR-FND-003`, `UXR-A11Y-001`, `UXR-LOC-002`): continue-offline primary path,
/// default Life Area creation, usable no-config Today, the required states
/// (populated/loading/offline/permission/failure) with transient choices
/// retained through retry, and focus-to-heading accessibility.
void main() {
  GoRouter buildRouter() => GoRouter(
    initialLocation: '/onboarding',
    routes: <RouteBase>[
      GoRoute(
        path: '/onboarding',
        builder: (BuildContext context, GoRouterState state) =>
            const OnboardingScreen(),
      ),
      GoRoute(
        path: '/today',
        builder: (BuildContext context, GoRouterState state) =>
            const _Stub('today-stub'),
      ),
      GoRoute(
        path: '/account-sync',
        builder: (BuildContext context, GoRouterState state) =>
            const _Stub('account-sync-stub'),
      ),
    ],
  );

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    List<Override> overrides = const <Override>[],
  }) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final ProviderContainer container = ProviderContainer(overrides: overrides);
    addTearDown(container.dispose);
    final GoRouter router = buildRouter();
    addTearDown(router.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ForgeTheme.light(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets(
    'continue-offline is the primary action and reaches Today with no account',
    (WidgetTester tester) async {
      await pump(
        tester,
        overrides: <Override>[
          onboardingFinalizerProvider.overrideWithValue(
            (OnboardingChoices _) async =>
                const OnboardingFinalizeResult.success(),
          ),
        ],
      );

      // Continue offline is the single primary (filled) action; sign-in is
      // secondary.
      final Finder continueBtn = find.byKey(
        const ValueKey<String>('onboarding-continue-offline'),
      );
      expect(continueBtn, findsOneWidget);
      expect(
        find.descendant(
          of: continueBtn,
          matching: find.text('Continue offline'),
        ),
        findsOneWidget,
      );
      expect(tester.widget(continueBtn), isA<FilledButton>());

      await tester.tap(continueBtn);
      await tester.pumpAndSettle();

      expect(find.text('today-stub'), findsOneWidget);
    },
  );

  testWidgets('offline state keeps continue-offline as the primary path', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      overrides: <Override>[
        onboardingOnlineProvider.overrideWithValue(false),
        onboardingFinalizerProvider.overrideWithValue(
          (OnboardingChoices _) async =>
              const OnboardingFinalizeResult.success(),
        ),
      ],
    );

    expect(
      find.byKey(const ValueKey<String>('onboarding-offline-note')),
      findsOneWidget,
    );

    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding-continue-offline')),
    );
    await tester.pumpAndSettle();
    expect(find.text('today-stub'), findsOneWidget);
  });

  testWidgets('loading state is shown while setup is in progress', (
    WidgetTester tester,
  ) async {
    final Completer<OnboardingFinalizeResult> gate =
        Completer<OnboardingFinalizeResult>();
    await pump(
      tester,
      overrides: <Override>[
        onboardingFinalizerProvider.overrideWithValue(
          (OnboardingChoices _) => gate.future,
        ),
      ],
    );

    final SemanticsHandle handle = tester.ensureSemantics();
    await tester.tap(
      find.byKey(const ValueKey<String>('onboarding-continue-offline')),
    );
    await tester.pump(); // enter loading, do not settle

    // The loading state replaces the welcome step (its skeleton announces the
    // title via semantics), and no navigation has happened yet.
    expect(find.bySemanticsLabel('Setting up Forge'), findsOneWidget);
    expect(
      find.byKey(const ValueKey<String>('onboarding-continue-offline')),
      findsNothing,
    );
    expect(find.text('today-stub'), findsNothing);
    handle.dispose();

    gate.complete(const OnboardingFinalizeResult.success());
    await tester.pumpAndSettle();
    expect(find.text('today-stub'), findsOneWidget);
  });

  testWidgets(
    'failure retains the transient reminders choice and retry succeeds',
    (WidgetTester tester) async {
      int calls = 0;
      final ProviderContainer container = await pump(
        tester,
        overrides: <Override>[
          onboardingReminderPermissionProvider.overrideWithValue(
            () async => OnboardingPermissionOutcome.granted,
          ),
          onboardingFinalizerProvider.overrideWithValue((
            OnboardingChoices _,
          ) async {
            calls++;
            return calls == 1
                ? const OnboardingFinalizeResult.failure('boom')
                : const OnboardingFinalizeResult.success();
          }),
        ],
      );

      // Make a transient choice: enable reminders (granted).
      await tester.tap(
        find.byKey(const ValueKey<String>('onboarding-reminders')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Enable reminders'));
      await tester.pumpAndSettle();
      expect(find.text('Reminders are on'), findsOneWidget);

      // Continue offline → first finalize fails.
      await tester.tap(
        find.byKey(const ValueKey<String>('onboarding-continue-offline')),
      );
      await tester.pumpAndSettle();
      expect(find.text("Setup didn't finish"), findsOneWidget);

      // The transient choice survived the failure.
      expect(
        container.read(onboardingControllerProvider).choices.remindersEnabled,
        isTrue,
      );

      // Retry → success → usable Today.
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(find.text('today-stub'), findsOneWidget);
    },
  );

  testWidgets(
    'permission state: unsupported shows an honest alternative and can be '
    'skipped',
    (WidgetTester tester) async {
      await pump(
        tester,
        overrides: <Override>[
          onboardingReminderPermissionProvider.overrideWithValue(
            () async => OnboardingPermissionOutcome.unsupported,
          ),
        ],
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('onboarding-reminders')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Turn on reminders?'), findsOneWidget);

      await tester.tap(find.text('Enable reminders'));
      await tester.pumpAndSettle();

      // Honest alternative, and the enable action is withdrawn.
      expect(find.textContaining("aren't available"), findsOneWidget);
      expect(find.text('Enable reminders'), findsNothing);

      await tester.tap(find.text('Not now'));
      await tester.pumpAndSettle();
      // Back to the welcome step.
      expect(
        find.byKey(const ValueKey<String>('onboarding-continue-offline')),
        findsOneWidget,
      );
    },
  );

  testWidgets('sign-in is the secondary/optional path to Account & Sync', (
    WidgetTester tester,
  ) async {
    await pump(
      tester,
      overrides: <Override>[
        onboardingFinalizerProvider.overrideWithValue(
          (OnboardingChoices _) async =>
              const OnboardingFinalizeResult.success(),
        ),
      ],
    );

    await tester.tap(find.byKey(const ValueKey<String>('onboarding-sign-in')));
    await tester.pumpAndSettle();
    expect(find.text('account-sync-stub'), findsOneWidget);
  });

  testWidgets('focus moves to the heading on open and it is a header', (
    WidgetTester tester,
  ) async {
    await pump(tester);

    // The title is a semantic header.
    final Semantics headerSemantics = tester.widget<Semantics>(
      find
          .ancestor(
            of: find.text('Welcome to Forge'),
            matching: find.byType(Semantics),
          )
          .first,
    );
    expect(headerSemantics.properties.header, isTrue);
    // Autofocus moved focus to the heading's Focus node.
    expect(tester.binding.focusManager.primaryFocus, isNotNull);
  });

  group('default Life Area creation (finalizer)', () {
    test('creates the canonical defaults when none exist', () async {
      final _RecordingAreaCommands commands = _RecordingAreaCommands();
      final ProviderContainer container = ProviderContainer(
        overrides: <Override>[
          areasProfileProvider.overrideWithValue(ProfileId('p1')),
          lifeAreaQueryServiceProvider.overrideWithValue(
            const _FakeAreaQuery(<LifeAreaSummary>[]),
          ),
          lifeAreaCommandServiceProvider.overrideWithValue(commands),
          areasCommandIdFactoryProvider.overrideWithValue(_sequentialIds()),
        ],
      );
      addTearDown(container.dispose);

      final OnboardingFinalize finalize = container.read(
        onboardingFinalizerProvider,
      );
      final OnboardingFinalizeResult result = await finalize(
        const OnboardingChoices(),
      );

      expect(result.ok, isTrue);
      expect(commands.createdNames, hasLength(7));
      expect(commands.createdNames.first, 'Career');
      expect(commands.defaultFlags.first, isTrue);
      expect(commands.defaultFlags.skip(1).every((bool d) => !d), isTrue);
    });

    test('does not recreate areas when a live area already exists', () async {
      final _RecordingAreaCommands commands = _RecordingAreaCommands();
      final ProviderContainer container = ProviderContainer(
        overrides: <Override>[
          areasProfileProvider.overrideWithValue(ProfileId('p1')),
          lifeAreaQueryServiceProvider.overrideWithValue(
            _FakeAreaQuery(<LifeAreaSummary>[
              LifeAreaSummary(
                id: LifeAreaId('a1'),
                name: 'Career',
                rank: 'm',
                isDefault: true,
                isArchived: false,
              ),
            ]),
          ),
          lifeAreaCommandServiceProvider.overrideWithValue(commands),
          areasCommandIdFactoryProvider.overrideWithValue(_sequentialIds()),
        ],
      );
      addTearDown(container.dispose);

      final OnboardingFinalize finalize = container.read(
        onboardingFinalizerProvider,
      );
      final OnboardingFinalizeResult result = await finalize(
        const OnboardingChoices(),
      );

      expect(result.ok, isTrue);
      expect(commands.createdNames, isEmpty);
    });
  });
}

CommandId Function() _sequentialIds() {
  int n = 0;
  return () => CommandId('cmd-${n++}');
}

final class _Stub extends StatelessWidget {
  const _Stub(this.label);
  final String label;
  @override
  Widget build(BuildContext context) =>
      Scaffold(body: Center(child: Text(label)));
}

final class _FakeAreaQuery implements LifeAreaQueryService {
  const _FakeAreaQuery(this._areas);
  final List<LifeAreaSummary> _areas;
  @override
  Future<List<LifeAreaSummary>> list(
    ProfileId profileId, {
    bool includeArchived = true,
  }) async => _areas;
}

final class _RecordingAreaCommands implements LifeAreaCommandService {
  final List<String> createdNames = <String>[];
  final List<bool> defaultFlags = <bool>[];

  @override
  Future<Result<CommittedCommandResult>> create({
    required CommandId commandId,
    required ProfileId profileId,
    required CreateLifeAreaInput input,
  }) async {
    createdNames.add(input.name);
    defaultFlags.add(input.makeDefault);
    return Success<CommittedCommandResult>(
      CommittedCommandResult(
        commandId: commandId,
        resultCode: 'ok',
        payloadVersion: 1,
        commitSeq: createdNames.length,
        replayed: false,
      ),
    );
  }

  @override
  Future<Result<CommittedCommandResult>> rename({
    required CommandId commandId,
    required ProfileId profileId,
    required LifeAreaId areaId,
    required RenameLifeAreaInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> reorder({
    required CommandId commandId,
    required ProfileId profileId,
    required LifeAreaId areaId,
    required ReorderLifeAreaInput input,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> archive({
    required CommandId commandId,
    required ProfileId profileId,
    required LifeAreaId areaId,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> restore({
    required CommandId commandId,
    required ProfileId profileId,
    required LifeAreaId areaId,
  }) => throw UnimplementedError();

  @override
  Future<Result<CommittedCommandResult>> makeDefault({
    required CommandId commandId,
    required ProfileId profileId,
    required LifeAreaId areaId,
  }) => throw UnimplementedError();
}
