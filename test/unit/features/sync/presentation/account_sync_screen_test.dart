import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/presentation/account_sync_screen.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';

/// A controllable fake facade so the widget tests can drive every canonical
/// auth/link/sync state deterministically without any backend.
final class _FakeAccountSyncFacade implements AccountSyncFacade {
  _FakeAccountSyncFacade({SyncStatus? initial, this.previewSnapshot})
    : notifier = ValueNotifier<SyncStatus>(initial ?? SyncStatus.signedOut());

  final ValueNotifier<SyncStatus> notifier;
  final SyncLinkPreview? previewSnapshot;

  int googleCalls = 0;
  int syncNowCalls = 0;
  int signOutCalls = 0;
  final List<SyncLinkChoice> resolvedChoices = <SyncLinkChoice>[];

  @override
  String get backendId => 'test-backend';

  @override
  ValueListenable<SyncStatus> get status => notifier;

  @override
  SyncLinkPreview? get linkPreview => previewSnapshot;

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

  @override
  Future<Result<void>> syncNow() async {
    syncNowCalls += 1;
    return const Success<void>(null);
  }

  @override
  Future<Result<void>> resolveLinkPreview(SyncLinkChoice choice) async {
    resolvedChoices.add(choice);
    return const Success<void>(null);
  }

  @override
  Future<void> signOut() async {
    signOutCalls += 1;
  }
}

Future<void> _pump(WidgetTester tester, _FakeAccountSyncFacade facade) {
  return tester.pumpWidget(
    ProviderScope(
      overrides: [supabaseSyncServiceProvider.overrideWithValue(facade)],
      child: MaterialApp(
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
    await tester.tap(find.byKey(const Key('account-sync-now')));
    await tester.pumpAndSettle();
    expect(facade.syncNowCalls, 1);

    await tester.tap(find.byKey(const Key('account-sync-signout')));
    await tester.pumpAndSettle();
    expect(facade.signOutCalls, 1);
    facade.notifier.dispose();
  });

  testWidgets('link preview shows counts and Create/Merge/Cancel choices', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: SyncStatus.signedOut().copyWith(
        linkState: SyncLinkState.linkPreview,
      ),
      previewSnapshot: const SyncLinkPreview(
        localRecordCount: 12,
        remoteRecordCount: 7,
        remoteProfileExists: true,
      ),
    );
    await _pump(tester, facade);
    await tester.pumpAndSettle();

    // Counts are shown to the user without exposing opaque IDs.
    expect(find.textContaining('12 records'), findsOneWidget);
    expect(find.textContaining('7 records'), findsOneWidget);

    await tester.tap(find.byKey(const Key('account-sync-link-merge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account-sync-link-create')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account-sync-link-cancel')));
    await tester.pumpAndSettle();

    expect(facade.resolvedChoices, <SyncLinkChoice>[
      SyncLinkChoice.merge,
      SyncLinkChoice.createRemote,
      SyncLinkChoice.cancel,
    ]);
    facade.notifier.dispose();
  });

  testWidgets('link preview without an existing remote disables merge', (
    WidgetTester tester,
  ) async {
    final _FakeAccountSyncFacade facade = _FakeAccountSyncFacade(
      initial: SyncStatus.signedOut().copyWith(
        linkState: SyncLinkState.linkPreview,
      ),
      previewSnapshot: const SyncLinkPreview(
        localRecordCount: 3,
        remoteRecordCount: 0,
        remoteProfileExists: false,
      ),
    );
    await _pump(tester, facade);
    await tester.pumpAndSettle();

    final Finder merge = find.byKey(const Key('account-sync-link-merge'));
    expect(tester.widget<OutlinedButton>(merge).onPressed, isNull);
    facade.notifier.dispose();
  });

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
