import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/presentation/account_sync_screen.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A controllable fake facade so the widget tests can drive every canonical
/// auth/link/sync state deterministically without any backend.
final class _FakeAccountSyncFacade implements AccountSyncFacade {
  _FakeAccountSyncFacade({SyncStatus? initial})
    : notifier = ValueNotifier<SyncStatus>(initial ?? SyncStatus.signedOut());

  final ValueNotifier<SyncStatus> notifier;

  int googleCalls = 0;
  int syncNowCalls = 0;
  int signOutCalls = 0;

  @override
  ValueListenable<SyncStatus> get status => notifier;

  @override
  Future<Result<void>> signInWithGoogle() async {
    googleCalls += 1;
    return const Success<void>(null);
  }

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

  /// The inventory the fake reports. Defaults to empty; a test that cares about
  /// the breakdown sets it explicitly.
  SyncInventory inventory = const SyncInventory.empty();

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

  /// Set to describe a device already bound to an account.
  LinkedAccount? boundAccount;
  int unlinkCalls = 0;

  @override
  Future<LinkedAccount?> linkedAccount() async => boundAccount;

  @override
  Future<Result<void>> unlinkAccount() async {
    unlinkCalls += 1;
    boundAccount = null;
    return const Success<void>(null);
  }
}

Future<void> _pump(WidgetTester tester, _FakeAccountSyncFacade facade) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: [supabaseSyncServiceProvider.overrideWithValue(facade)],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ForgeTheme.light(),
        home: const AccountSyncScreen(),
      ),
    ),
  );
}

void main() {
  testWidgets('signed out: single Continue with Google starts the flow once', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade();
    await _pump(tester, facade);
    await tester.pumpAndSettle();

    // The single provider action is present; no email/password fields exist.
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.byKey(const Key('account-sync-email')), findsNothing);
    expect(find.byKey(const Key('account-sync-password')), findsNothing);

    await tester.tap(find.byKey(const Key('account-sync-google')));
    await tester.pumpAndSettle();

    expect(facade.googleCalls, 1);
    facade.notifier.dispose();
  });

  testWidgets('trust panel states the non-E2EE disclosure verbatim', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade();
    await _pump(tester, facade);
    await tester.pumpAndSettle();

    final Finder trust = find.byKey(const Key('account-sync-trust'));
    expect(trust, findsOneWidget);
    final String copy = tester.widget<Text>(trust).data!;
    expect(copy, contains('stored on this device first'));
    expect(
      copy,
      contains(
        'Sync uses encrypted transport, but it is not end-to-end encrypted. '
        'The server operator can read synced content.',
      ),
    );
    facade.notifier.dispose();
  });

  testWidgets('linked: Sync now and Sign out drive the facade', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: SyncStatus.signedOut().copyWith(
        linkState: SyncLinkState.linked,
        lastSuccessAtUtcMicros: 0,
      ),
    );
    await _pump(tester, facade);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('account-sync-google')), findsNothing);
    expect(find.textContaining('If updates seem delayed'), findsOneWidget);
    expect(
      tester.widget(find.byKey(const Key('account-sync-now'))),
      isA<TextButton>(),
    );
    await tester.tap(find.byKey(const Key('account-sync-now')));
    await tester.pumpAndSettle();
    expect(facade.syncNowCalls, 1);

    await tester.tap(find.byKey(const Key('account-sync-signout')));
    await tester.pumpAndSettle();
    expect(facade.signOutCalls, 1);
    facade.notifier.dispose();
  });

  testWidgets(
    'same-account setup shows automatic progress and sign-out escape',
    (WidgetTester tester) async {
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: SyncStatus.signedOut().copyWith(
          linkState: SyncLinkState.linkPreview,
        ),
      );
      await _pump(tester, facade);
      await tester.pumpAndSettle();

      expect(find.text('Setting up sync'), findsOneWidget);
      expect(find.text('Bringing this device up to date'), findsOneWidget);
      expect(find.textContaining('This happens automatically'), findsOneWidget);
      expect(find.byKey(const Key('account-sync-link-create')), findsNothing);
      expect(find.byKey(const Key('account-sync-link-merge')), findsNothing);
      expect(find.byKey(const Key('account-sync-link-cancel')), findsNothing);

      final String visibleCopy = tester
          .widgetList<Text>(find.byType(Text))
          .map((Text text) => text.data ?? '')
          .join(' ')
          .toLowerCase();
      expect(visibleCopy, isNot(contains('remote profile')));
      expect(visibleCopy, isNot(contains('create profile')));
      expect(visibleCopy, isNot(contains('merge')));

      final Finder signOut = find.byKey(const Key('account-sync-signout'));
      await tester.ensureVisible(signOut);
      await tester.pumpAndSettle();
      await tester.tap(signOut);
      await tester.pumpAndSettle();
      expect(facade.signOutCalls, 1);
      facade.notifier.dispose();
    },
  );

  testWidgets(
    'same-account setup semantics contain no profile or generic merge choice',
    (WidgetTester tester) async {
      final SemanticsHandle semantics = tester.ensureSemantics();
      final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
        initial: SyncStatus.signedOut().copyWith(
          linkState: SyncLinkState.linkPreview,
        ),
      );
      await _pump(tester, facade);
      await tester.pumpAndSettle();

      final String progressLabel = tester
          .getSemantics(
            find.byKey(const Key('account-sync-setting-up-progress')),
          )
          .label;
      expect(progressLabel, contains('Setting up sync'));
      expect(progressLabel, contains('Bringing this device up to date'));
      expect(progressLabel.toLowerCase(), isNot(contains('remote profile')));
      expect(progressLabel.toLowerCase(), isNot(contains('create profile')));
      expect(progressLabel.toLowerCase(), isNot(contains('merge')));
      expect(
        find.bySemanticsLabel(
          RegExp(r'remote profile|create profile|merge', caseSensitive: false),
        ),
        findsNothing,
      );
      expect(find.bySemanticsLabel('Sign out'), findsOneWidget);

      facade.notifier.dispose();
      semantics.dispose();
    },
  );

  testWidgets('expired session offers reconnect and sign out', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: SyncStatus.signedOut().copyWith(
        linkState: SyncLinkState.expired,
        error: SyncErrorKind.authentication,
        currentErrorCode: 'sync.auth.refresh_required',
      ),
    );
    await _pump(tester, facade);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('account-sync-reauth')), findsOneWidget);
    await tester.tap(find.byKey(const Key('account-sync-reauth')));
    await tester.pumpAndSettle();
    expect(facade.googleCalls, 1);
    // An expired session is resolved by reconnecting as the SAME account, so the
    // destructive unlink must not be offered here.
    expect(find.byKey(const Key('account-sync-unlink')), findsNothing);
    facade.notifier.dispose();
  });

  testWidgets('a refused account switch explains itself and offers unlink', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: SyncStatus.signedOut().copyWith(
        linkState: SyncLinkState.accountChanged,
        error: SyncErrorKind.authentication,
        currentErrorCode: 'sync.auth.account_changed',
      ),
    );
    await _pump(tester, facade);
    await tester.pumpAndSettle();

    // Without the explanation the state reads as an unexplained failure; the user
    // has no way to know the device is bound to another account.
    expect(
      find.textContaining('linked to a different account'),
      findsOneWidget,
    );
    // And it must say what unlinking does NOT do, because that is the surprising
    // part: existing local data is not copied into the other account.
    expect(find.textContaining('does not copy'), findsOneWidget);

    // The explanation pushes the action past the default 600 px test viewport, so
    // it has to be scrolled to before it can be tapped.
    final Finder unlink = find.byKey(const Key('account-sync-unlink'));
    await tester.ensureVisible(unlink);
    await tester.pumpAndSettle();
    await tester.tap(unlink);
    await tester.pumpAndSettle();

    expect(facade.unlinkCalls, 1);
    facade.notifier.dispose();
  });

  testWidgets('sync-not-configured build renders the honest state view', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: ForgeTheme.light(),
          home: const AccountSyncScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Sync is not configured'), findsOneWidget);
    expect(find.byKey(const Key('account-sync-google')), findsNothing);
  });
}
