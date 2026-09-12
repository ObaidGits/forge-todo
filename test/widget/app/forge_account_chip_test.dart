import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/composition/account_identity_seams.dart';
import 'package:forge/app/navigation/forge_account_chip.dart';
import 'package:forge/core/application/profile_identity.dart';
import 'package:forge/core/ui/components/forge_initials_avatar.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// A facade whose only live surface is [status]; every action records that it was
/// invoked so "the chip never signs in" is asserted against a real observation
/// rather than the mere absence of navigation.
final class _FakeFacade implements AccountSyncFacade {
  _FakeFacade(SyncLinkState state)
    : status = ValueNotifier<SyncStatus>(
        SyncStatus.signedOut().copyWith(linkState: state),
      );

  @override
  final ValueNotifier<SyncStatus> status;

  bool actionInvoked = false;

  @override
  Future<Result<void>> signInWithGoogle() async {
    actionInvoked = true;
    return const Success<void>(null);
  }

  @override
  Future<Result<void>> signInWithPassword({
    required String email,
    required String password,
  }) async {
    actionInvoked = true;
    return const Success<void>(null);
  }

  @override
  Future<Result<void>> signUpWithPassword({
    required String email,
    required String password,
  }) async {
    actionInvoked = true;
    return const Success<void>(null);
  }

  @override
  Future<SyncInventory> readInventory() async => const SyncInventory.empty();

  @override
  Future<Result<void>> syncNow() async {
    actionInvoked = true;
    return const Success<void>(null);
  }

  @override
  Future<void> signOut() async {
    actionInvoked = true;
  }

  /// The chip never reads or changes the durable link; it only renders status.
  @override
  Future<LinkedAccount?> linkedAccount() async => null;

  @override
  Future<Result<void>> unlinkAccount() async {
    actionInvoked = true;
    return const Success<void>(null);
  }
}

final class _StaticIdentityReader implements ProfileIdentityReader {
  const _StaticIdentityReader(this.displayName);

  final String? displayName;

  @override
  Stream<ProfileIdentity?> watchActive() {
    final String? name = displayName;
    return Stream<ProfileIdentity?>.value(
      name == null ? null : ProfileIdentity(displayName: name),
    );
  }
}

/// Widget coverage for the app-bar account control.
///
/// The behaviours under test are the ones that carry a product decision rather
/// than a layout detail:
///
///  * the chip is **absent** in a build with no sync configured, so a local-only
///    build's app bar is untouched and holds no empty gap;
///  * it renders the display name's initials, never a network image;
///  * tapping it opens `/account-sync` and does **not** start sign-in, so the
///    trust disclosure is read before any data leaves the device;
///  * every account state is named in text, so the attention dot is never the
///    only signal.
void main() {
  /// Pumps the chip inside a router so `/account-sync` navigation is observable.
  ///
  /// [withScope] false mounts it with **no** `ProviderScope`, reproducing the way
  /// bare shell tests and other embedders mount `ForgeScaffold`.
  Future<List<String>> pumpChip(
    WidgetTester tester, {
    _FakeFacade? facade,
    String? displayName,
    bool withScope = true,
    bool settle = true,
  }) async {
    final List<String> visited = <String>[];
    final GoRouter router = GoRouter(
      initialLocation: '/today',
      routes: <RouteBase>[
        for (final String path in <String>['/today', '/account-sync'])
          GoRoute(
            path: path,
            builder: (BuildContext context, GoRouterState state) {
              visited.add(path);
              return const Scaffold(body: ForgeAccountChip());
            },
          ),
      ],
    );
    addTearDown(router.dispose);
    final Widget app = MaterialApp.router(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ForgeTheme.light(),
      routerConfig: router,
    );
    await tester.pumpWidget(
      withScope
          ? ProviderScope(
              overrides: <Override>[
                supabaseSyncServiceProvider.overrideWithValue(facade),
                profileIdentityReaderProvider.overrideWithValue(
                  _StaticIdentityReader(displayName),
                ),
              ],
              child: app,
            )
          : app,
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      // The signing-in form holds an indefinite progress animation, so the tree
      // never reaches a settled frame. Pumping a fixed number of frames lets the
      // identity stream deliver without waiting for quiescence that never comes.
      await tester.pump();
      await tester.pump();
    }
    return visited;
  }

  AppLocalizations l10nOf(WidgetTester tester) =>
      AppLocalizations.of(tester.element(find.byType(ForgeAccountChip)));

  group('hidden where there is no account concept', () {
    testWidgets('renders nothing when sync is not configured', (
      WidgetTester tester,
    ) async {
      await pumpChip(tester, displayName: 'Obaid Khan');
      // A null facade is the default local-first build. The chip must collapse
      // to zero rather than hold a 48 dp gap in the app bar.
      expect(find.byType(IconButton), findsNothing);
      expect(tester.getSize(find.byType(ForgeAccountChip)), Size.zero);
    });

    testWidgets('renders nothing when mounted without a ProviderScope', (
      WidgetTester tester,
    ) async {
      // ForgeScaffold is deliberately mountable without Riverpod; the chip must
      // not be what breaks that.
      await pumpChip(tester, withScope: false);
      expect(find.byType(ForgeAccountChip), findsOneWidget);
      expect(find.byType(IconButton), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('account states are each named in text', () {
    testWidgets('signed out, with no profile name', (
      WidgetTester tester,
    ) async {
      await pumpChip(tester, facade: _FakeFacade(SyncLinkState.signedOut));
      expect(
        find.byTooltip(l10nOf(tester).accountChipSignedOutLabel),
        findsOneWidget,
      );
    });

    testWidgets('signed out, with a profile name, says this device only', (
      WidgetTester tester,
    ) async {
      await pumpChip(
        tester,
        facade: _FakeFacade(SyncLinkState.signedOut),
        displayName: 'Obaid Khan',
      );
      // A name on screen must not imply syncing. The label says so in words.
      expect(
        find.byTooltip(l10nOf(tester).accountChipLocalOnlyLabel('Obaid Khan')),
        findsOneWidget,
      );
    });

    testWidgets('authenticating shows a spinner, not an avatar', (
      WidgetTester tester,
    ) async {
      await pumpChip(
        tester,
        facade: _FakeFacade(SyncLinkState.authenticating),
        displayName: 'Obaid Khan',
        settle: false,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.byType(ForgeInitialsAvatar), findsNothing);
      expect(
        find.byTooltip(l10nOf(tester).accountChipSigningInLabel),
        findsOneWidget,
      );
    });

    testWidgets('same-account setup names automatic progress', (
      WidgetTester tester,
    ) async {
      await pumpChip(
        tester,
        facade: _FakeFacade(SyncLinkState.linkPreview),
        displayName: 'Obaid Khan',
      );
      final String label = l10nOf(tester).accountChipSettingUpLabel;
      expect(find.byTooltip(label), findsOneWidget);
      expect(label.toLowerCase(), isNot(contains('remote profile')));
      expect(label.toLowerCase(), isNot(contains('create profile')));
      expect(label.toLowerCase(), isNot(contains('merge')));
      expect(label.toLowerCase(), isNot(contains('review')));
    });

    testWidgets('linked shows the initials avatar and names the account', (
      WidgetTester tester,
    ) async {
      await pumpChip(
        tester,
        facade: _FakeFacade(SyncLinkState.linked),
        displayName: 'Obaid Khan',
      );
      expect(find.byType(ForgeInitialsAvatar), findsOneWidget);
      expect(
        find.byTooltip(l10nOf(tester).accountChipLinkedLabel('Obaid Khan')),
        findsOneWidget,
      );
      // The identity is rendered from the name, never fetched.
      expect(find.byType(Image), findsNothing);
    });

    for (final SyncLinkState state in <SyncLinkState>[
      SyncLinkState.expired,
      SyncLinkState.revoked,
      SyncLinkState.accountChanged,
      SyncLinkState.remoteDeleteReauth,
    ]) {
      testWidgets('${state.name} says "needs attention" in the label', (
        WidgetTester tester,
      ) async {
        await pumpChip(
          tester,
          facade: _FakeFacade(state),
          displayName: 'Obaid Khan',
        );
        expect(
          find.byTooltip(
            l10nOf(tester).accountChipAttentionLabel('Obaid Khan'),
          ),
          findsOneWidget,
        );
      });
    }
  });

  group('the chip routes, it never signs in', () {
    testWidgets('tapping opens /account-sync and invokes no sync action', (
      WidgetTester tester,
    ) async {
      final _FakeFacade facade = _FakeFacade(SyncLinkState.signedOut);
      final List<String> visited = await pumpChip(tester, facade: facade);
      expect(visited, <String>['/today']);

      await tester.tap(find.byType(IconButton));
      await tester.pumpAndSettle();

      expect(visited.last, '/account-sync');
      // The decisive assertion: the chrome does not hand data to a backend. Any
      // sign-in has to happen on the screen that states what the backend sees.
      expect(facade.actionInvoked, isFalse);
    });
  });

  group('link state to visual form mapping', () {
    test('is exhaustive over every link state', () {
      // Guards against a new SyncLinkState quietly rendering as a healthy,
      // linked account.
      for (final SyncLinkState state in SyncLinkState.values) {
        expect(
          () => ForgeAccountChipForm.fromLinkState(state),
          returnsNormally,
          reason: 'no chip form mapped for $state',
        );
      }
    });

    test('only auth-level states raise attention', () {
      expect(
        SyncLinkState.values
            .where(
              (SyncLinkState s) =>
                  ForgeAccountChipForm.fromLinkState(s) ==
                  ForgeAccountChipForm.needsAttention,
            )
            .toSet(),
        <SyncLinkState>{
          SyncLinkState.expired,
          SyncLinkState.revoked,
          SyncLinkState.accountChanged,
          SyncLinkState.remoteDeleteReauth,
        },
      );
    });
  });
}
