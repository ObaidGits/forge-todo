/// The account surface must render only the five truthful plain-language
/// linked convergence states, and must keep raw diagnostics out of the normal
/// surface (bugfix clauses 1.14, 2.7, 2.14, 3.7, 3.8; task 3.11).
///
/// The domain half of this shipped first: `SyncStatus.convergenceState` names
/// the five states and is covered by a property test. Nothing rendered it — the
/// headline was derived from `SyncLinkState` and said "Linked" or "Linked ·
/// needs attention", which is exactly the state clause 1.14 confirms as a
/// defect. These tests pin the presentation seam instead of the domain one.
///
/// **Validates: Requirements 1.14, 2.7, 2.14, 3.7, 3.8**
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/developer/developer_options_providers.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/settings/application/developer_options_store.dart';
import 'package:forge/features/settings/domain/developer_options.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/local_store_error_code.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/presentation/account_sync_screen.dart';
import 'package:forge/features/sync/presentation/sync_convergence_labels.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A controllable facade so every convergence state can be driven directly.
final class _FakeAccountSyncFacade implements AccountSyncFacade {
  _FakeAccountSyncFacade({required SyncStatus initial})
    : notifier = ValueNotifier<SyncStatus>(initial);

  final ValueNotifier<SyncStatus> notifier;
  SyncInventory inventory = const SyncInventory.empty();
  int syncNowCalls = 0;
  int signOutCalls = 0;

  @override
  ValueListenable<SyncStatus> get status => notifier;

  @override
  Future<Result<void>> signInWithGoogle() async => const Success<void>(null);

  @override
  Future<Result<void>> signInWithPassword({
    required String email,
    required String password,
  }) async => const Success<void>(null);

  @override
  Future<Result<void>> signUpWithPassword({
    required String email,
    required String password,
  }) async => const Success<void>(null);

  @override
  Future<SyncInventory> readInventory() async => inventory;

  @override
  Future<Result<void>> syncNow() async {
    syncNowCalls += 1;
    return const Success<void>(null);
  }

  @override
  Future<void> signOut() async {
    signOutCalls += 1;
  }

  @override
  Future<LinkedAccount?> linkedAccount() async => null;

  @override
  Future<Result<void>> unlinkAccount() async => const Success<void>(null);
}

SyncStatus _linked({
  SyncConnectivity connectivity = SyncConnectivity.online,
  SyncInboundCompleteness inboundCompleteness =
      SyncInboundCompleteness.complete,
  SyncActivity activity = const SyncActivity.idle(),
  SyncDurableConvergenceFacts facts = const SyncDurableConvergenceFacts(
    isFresh: true,
  ),
  SyncErrorKind error = SyncErrorKind.none,
  String? currentErrorCode,
  int openConflictCount = 0,
  int pendingOperationCount = 0,
  SyncLiveChannel liveChannel = SyncLiveChannel.unknown,
}) => SyncStatus(
  linkState: SyncLinkState.linked,
  pendingOperationCount: pendingOperationCount,
  openConflictCount: openConflictCount,
  error: error,
  currentErrorCode: currentErrorCode,
  activity: activity,
  durableFacts: facts,
  inboundCompleteness: inboundCompleteness,
  connectivity: connectivity,
  liveChannel: liveChannel,
);

/// The linked status for each of the five plain-language states.
final Map<SyncConvergenceState, SyncStatus> _statusByState =
    <SyncConvergenceState, SyncStatus>{
      // A local commit is settling: durable pending work, nothing in flight.
      SyncConvergenceState.savingLocally: _linked(
        inboundCompleteness: SyncInboundCompleteness.unknown,
        facts: const SyncDurableConvergenceFacts(
          isFresh: true,
          pendingGroupCount: 2,
        ),
        pendingOperationCount: 2,
      ),
      SyncConvergenceState.syncing: _linked(
        inboundCompleteness: SyncInboundCompleteness.unknown,
        activity: const SyncActivity(
          phase: SyncPhase.pushing,
          pushedGroups: 1,
          totalGroups: 4,
        ),
        facts: const SyncDurableConvergenceFacts(
          isFresh: true,
          inFlightGroupCount: 1,
        ),
      ),
      SyncConvergenceState.upToDate: _linked(),
      SyncConvergenceState.offlineWillRetry: _linked(
        connectivity: SyncConnectivity.offline,
        inboundCompleteness: SyncInboundCompleteness.unknown,
        facts: const SyncDurableConvergenceFacts(
          isFresh: true,
          pendingGroupCount: 3,
        ),
        pendingOperationCount: 3,
      ),
      // A genuine user-resolvable semantic conflict — the only convergence
      // reason "Needs action" is allowed (clause 2.7).
      SyncConvergenceState.needsAction: _linked(
        inboundCompleteness: SyncInboundCompleteness.unknown,
        error: SyncErrorKind.conflict,
        currentErrorCode: 'sync.conflict.semantic',
        openConflictCount: 1,
        facts: const SyncDurableConvergenceFacts(
          isFresh: true,
          openUserResolvableConflictCount: 1,
        ),
      ),
    };

/// A repairable internal failure: local storage rejected a queued change. Sync
/// repairs and retries this itself, so it must never read as "Needs action"
/// (clause 2.7, design "Truthful Status and Plain-Language UI").
SyncStatus _repairableInternalFailure() => _linked(
  inboundCompleteness: SyncInboundCompleteness.unknown,
  error: SyncErrorKind.unexpected,
  currentErrorCode: LocalStoreErrorCode.constraintViolation,
  facts: const SyncDurableConvergenceFacts(
    isFresh: true,
    failedAcknowledgementCount: 1,
  ),
);

final ProfileId _developerProfile = ProfileId('developer-options-profile');

Future<void> _pump(
  WidgetTester tester,
  _FakeAccountSyncFacade facade, {
  double textScale = 1,
  bool highContrast = false,
  bool disableAnimations = false,
  bool developerOptions = false,
}) async {
  final DeveloperOptionsStore developerStore = InMemoryDeveloperOptionsStore();
  if (developerOptions) {
    await developerStore.save(
      _developerProfile,
      const DeveloperOptions(enabled: true),
    );
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        supabaseSyncServiceProvider.overrideWithValue(facade),
        developerOptionsStoreProvider.overrideWithValue(developerStore),
        developerOptionsProfileProvider.overrideWithValue(_developerProfile),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        // The override has to sit inside MaterialApp, which inserts its own
        // MediaQuery from the view and would shadow an outer one.
        builder: (BuildContext context, Widget? child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(textScale),
            highContrast: highContrast,
            disableAnimations: disableAnimations,
          ),
          child: child ?? const SizedBox.shrink(),
        ),
        home: const AccountSyncScreen(),
      ),
    ),
  );
  // `pumpAndSettle` cannot be used here: the syncing state runs a repeating
  // spinner animation, so the tree never settles. Bounded pumps are enough to
  // resolve the inventory read and lay the surface out.
  await _pumpBounded(tester);
}

/// Pumps a fixed number of frames instead of settling.
Future<void> _pumpBounded(WidgetTester tester) async {
  for (int frame = 0; frame < 4; frame += 1) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

String _headline(WidgetTester tester) {
  final Finder headline = find.byKey(const Key('account-sync-status'));
  expect(headline, findsOneWidget);
  return tester.widget<Text>(headline).data ?? '';
}

/// Every string the normal surface currently renders, lowercased.
String _visibleCopy(WidgetTester tester) => tester
    .widgetList<Text>(find.byType(Text))
    .map((Text text) => text.data ?? '')
    .join(' ')
    .toLowerCase();

void main() {
  for (final MapEntry<SyncConvergenceState, SyncStatus> entry
      in _statusByState.entries) {
    testWidgets('${entry.key.name} renders its plain-language headline', (
      WidgetTester tester,
    ) async {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: entry.value,
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade);

      expect(
        entry.value.convergenceState,
        entry.key,
        reason: 'the fixture no longer produces ${entry.key.name}',
      );
      expect(_headline(tester), SyncConvergenceLabels.of(entry.key));
      // The link-state vocabulary must be gone from the headline entirely.
      expect(_headline(tester), isNot(contains('Linked')));
      expect(_headline(tester), isNot(contains('needs attention')));
    });
  }

  testWidgets('the five labels are exactly the design vocabulary', (
    WidgetTester tester,
  ) async {
    expect(
      SyncConvergenceState.values.map(SyncConvergenceLabels.of).toList(),
      <String>[
        'Saving locally',
        'Syncing',
        'Up to date',
        'Offline—will retry',
        'Needs action',
      ],
    );
  });

  testWidgets('a repairable internal failure never reads as Needs action', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _repairableInternalFailure(),
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade);

    expect(_headline(tester), isNot(contains('Needs action')));
    expect(_headline(tester), SyncConvergenceLabels.savingLocally);
  });

  testWidgets('the normal surface carries no raw diagnostic code', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _repairableInternalFailure(),
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade);

    final String copy = _visibleCopy(tester);
    expect(copy, isNot(contains('sync.local_store')));
    // Nothing code-shaped (`sync.<area>.<cause>`) may reach the normal surface.
    expect(copy, isNot(matches(RegExp(r'[a-z_]+\.[a-z_]+\.[a-z_]+'))));
    // The user still gets a next step, in plain language.
    expect(find.textContaining('Restart Forge'), findsOneWidget);
  });

  // Developer options OFF is the default, and the stable code is a developer
  // affordance: `sync.local_store.constraint_violation` tells somebody who has
  // read the code exactly where to look, and tells everybody else only that
  // something is broken. So the whole diagnostics region is absent by default,
  // and returns intact when the switch is on.
  testWidgets('the stable redacted code is hidden without developer options', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _repairableInternalFailure(),
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade);

    expect(
      find.byKey(const Key('account-sync-diagnostics')),
      findsNothing,
      reason:
          'a layman was shown a raw sync.<area>.<cause> code with no action; '
          'the region belongs behind the developer-options switch',
    );
    expect(find.byKey(const Key('account-sync-diagnostic-code')), findsNothing);
  });

  testWidgets('with developer options on, the code lives in diagnostics', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _repairableInternalFailure(),
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade, developerOptions: true);

    final Finder diagnostics = find.byKey(
      const Key('account-sync-diagnostics'),
    );
    expect(diagnostics, findsOneWidget);
    expect(
      find.byKey(const Key('account-sync-diagnostic-code')),
      findsNothing,
      reason: 'the code was visible before the region was expanded',
    );
    await tester.ensureVisible(diagnostics);
    await tester.pumpAndSettle();
    await tester.tap(diagnostics);
    await tester.pumpAndSettle();
    final Finder code = find.byKey(const Key('account-sync-diagnostic-code'));
    expect(code, findsOneWidget);
    expect(
      tester.widget<Text>(code).data,
      contains(LocalStoreErrorCode.constraintViolation),
    );
  });

  testWidgets('no linked state exposes profile, merge, or backend jargon', (
    WidgetTester tester,
  ) async {
    for (final SyncStatus status in _statusByState.values) {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: status,
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade);
      final String copy = _visibleCopy(tester);
      for (final String forbidden in const <String>[
        'remote profile',
        'create profile',
        'merge',
        'supabase',
        'profile_id',
        'rls',
      ]) {
        expect(
          copy,
          isNot(contains(forbidden)),
          reason:
              'the ${status.convergenceState!.name} surface exposed '
              '"$forbidden"',
        );
      }
    }
  });

  testWidgets('a state with deferred work shows no full synced ratio', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _statusByState[SyncConvergenceState.savingLocally]!,
    );
    addTearDown(facade.notifier.dispose);
    facade.inventory = const SyncInventory(
      entries: <SyncInventoryEntry>[
        SyncInventoryEntry(
          categoryId: 'tasks',
          label: 'Tasks',
          totalCount: 28,
          pendingCount: 2,
        ),
      ],
      inboundCompleteness: SyncInboundCompleteness.incomplete,
    );
    await _pump(tester, facade);

    final String copy = _visibleCopy(tester);
    expect(copy, isNot(contains('28 of 28')));
    expect(copy, isNot(contains('28/28')));
    expect(copy, contains('28 local'));
    expect(find.byKey(const Key('sync-inventory-incomplete')), findsOneWidget);
  });

  testWidgets('manual retry stays reachable but secondary', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _statusByState[SyncConvergenceState.upToDate]!,
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade);

    // A converged account needs no retry, so the panel's recovery action is
    // absent while the diagnostic "Sync now" remains discoverable.
    expect(find.byKey(const Key('account-sync-retry')), findsNothing);
    final Finder syncNow = find.byKey(const Key('account-sync-now'));
    expect(syncNow, findsOneWidget);
    expect(tester.widget(syncNow), isA<TextButton>());
    await tester.ensureVisible(syncNow);
    await tester.pumpAndSettle();
    await tester.tap(syncNow);
    await tester.pumpAndSettle();
    expect(facade.syncNowCalls, 1);
  });

  testWidgets('account recovery copy states local data is safe', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _statusByState[SyncConvergenceState.needsAction]!,
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade);

    final Finder signOut = find.byKey(const Key('account-sync-signout'));
    await tester.ensureVisible(signOut);
    await tester.pumpAndSettle();
    await tester.tap(signOut);
    await tester.pumpAndSettle();
    expect(facade.signOutCalls, 1);
    // The message sits at the bottom of a scrolling surface, so it has to be
    // scrolled into the viewport before it exists in the tree at all.
    final Finder message = find.byKey(const Key('account-sync-message'));
    await tester.scrollUntilVisible(
      message,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(message, findsOneWidget);
    expect(tester.widget<Text>(message).data, contains('Local data is safe'));
  });

  testWidgets('every state keeps the active trust disclosure', (
    WidgetTester tester,
  ) async {
    for (final SyncStatus status in _statusByState.values) {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: status,
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade);
      final Finder trust = find.byKey(const Key('account-sync-trust'));
      expect(trust, findsOneWidget);
      expect(
        tester.widget<Text>(trust).data,
        contains('not end-to-end encrypted'),
      );
    }
  });

  testWidgets('authentication states stay separate from convergence', (
    WidgetTester tester,
  ) async {
    const Map<SyncLinkState, String> expected = <SyncLinkState, String>{
      SyncLinkState.signedOut: 'Signed out',
      SyncLinkState.authenticating: 'Signing in…',
      SyncLinkState.expired: 'Session expired',
      SyncLinkState.revoked: 'Device revoked',
      SyncLinkState.accountChanged: 'Account changed',
      SyncLinkState.remoteDeleteReauth: 'Reauthentication required',
    };
    for (final MapEntry<SyncLinkState, String> entry in expected.entries) {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: SyncStatus.signedOut().copyWith(linkState: entry.key),
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade);
      expect(_headline(tester), entry.value);
      expect(
        facade.notifier.value.convergenceState,
        isNull,
        reason: '${entry.key.name} is an authentication state, not convergence',
      );
    }
  });

  testWidgets('each state carries a semantic label and keyboard reach', (
    WidgetTester tester,
  ) async {
    final SemanticsHandle semantics = tester.ensureSemantics();
    for (final SyncConvergenceState state in SyncConvergenceState.values) {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: _statusByState[state]!,
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade);
      expect(
        tester
            .getSemantics(find.byKey(const Key('account-sync-status')))
            .label
            .split('\n')
            .first,
        SyncConvergenceLabels.of(state),
        reason:
            'the ${state.name} state is not what assistive technology '
            'announces first',
      );
      final FocusNode? before = FocusManager.instance.primaryFocus;
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await _pumpBounded(tester);
      final FocusNode? after = FocusManager.instance.primaryFocus;
      expect(after, isNotNull);
      expect(
        after,
        isNot(same(before)),
        reason: 'keyboard traversal moved no focus in the ${state.name} state',
      );
    }
    semantics.dispose();
  });

  testWidgets('every state survives 200% text and high contrast', (
    WidgetTester tester,
  ) async {
    for (final SyncConvergenceState state in SyncConvergenceState.values) {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: _statusByState[state]!,
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade, textScale: 2, highContrast: true);
      expect(
        tester.takeException(),
        isNull,
        reason: 'the ${state.name} state overflowed at 200% text',
      );
      expect(_headline(tester), SyncConvergenceLabels.of(state));
    }
  });

  testWidgets('reduced motion drops the spinner, not the state', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _statusByState[SyncConvergenceState.syncing]!,
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade, disableAnimations: true);

    expect(find.byKey(const Key('account-sync-spinner')), findsNothing);
    expect(_headline(tester), SyncConvergenceLabels.syncing);
    expect(find.byKey(const Key('account-sync-progress')), findsOneWidget);
  });

  testWidgets(
    'the live-updates readout is hidden unless developer options are on',
    (WidgetTester tester) async {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: _linked(liveChannel: SyncLiveChannel.unavailable),
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade);

      // Degraded-to-periodic is not a fault. Showing it to a layman would report a
      // non-problem and read as data loss.
      expect(find.byKey(const Key('account-sync-live-channel')), findsNothing);
    },
  );

  testWidgets(
    'with developer options on, an unavailable live channel says so',
    (WidgetTester tester) async {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: _linked(liveChannel: SyncLiveChannel.unavailable),
      );
      addTearDown(facade.notifier.dispose);
      await _pump(tester, facade, developerOptions: true);

      final Finder readout = find.byKey(const Key('account-sync-live-channel'));
      expect(readout, findsOneWidget);
      expect(
        tester.widget<Text>(readout).data,
        kLiveChannelUnavailable,
        reason: 'a silently degraded channel must be named, not implied',
      );
    },
  );

  testWidgets('with developer options on, a connected live channel says so', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: _linked(liveChannel: SyncLiveChannel.connected),
    );
    addTearDown(facade.notifier.dispose);
    await _pump(tester, facade, developerOptions: true);

    // The discriminator: if the readout rendered the same string regardless of
    // state, the assertion above would prove nothing.
    expect(
      tester
          .widget<Text>(find.byKey(const Key('account-sync-live-channel')))
          .data,
      kLiveChannelConnected,
    );
  });
}
