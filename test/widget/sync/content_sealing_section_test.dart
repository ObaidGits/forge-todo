/// Content sealing surface tests (R-SYNC-007).
///
/// The surface's job is to be honest at each stage, and three of its states are
/// easy to get subtly wrong:
///
///  * **locked** must read as *blocked*, not idle. Sync genuinely will not run, and
///    a surface that looks merely inactive invites the user to assume their data is
///    syncing while encrypted.
///  * **just enabled** must NOT claim the content is protected, because enabling
///    does not reach backwards — history on the backend is still cleartext.
///  * **the recovery code** must appear exactly once and be gone after
///    acknowledgement, since a code that lingers on screen or in state is a code
///    that ends up somewhere it should not.
///
/// These use the real service, wrapper and cipher over an in-memory key store, with
/// cheap Argon2id parameters so the suite stays fast without bypassing any code
/// path under test.
///
/// **Validates: Requirement R-SYNC-007**
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/sync/application/content_sealing_gate.dart';
import 'package:forge/features/sync/application/sync_content_key_service.dart';
import 'package:forge/features/sync/domain/crypto/content_key_wrap.dart';
import 'package:forge/features/sync/domain/crypto/sync_content_cipher.dart';
import 'package:forge/features/sync/domain/crypto/sync_key_recovery.dart';
import 'package:forge/features/sync/domain/sync_trust_disclosure.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_content_key_wrapper.dart';
import 'package:forge/features/sync/infrastructure/pointycastle_sync_content_cipher.dart';
import 'package:forge/features/sync/presentation/content_sealing_providers.dart';
import 'package:forge/features/sync/presentation/content_sealing_section.dart';

import '../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix, List<String> requirements) =>
    EvidenceMetadata(
      evidenceId: EvidenceId('TEST-SYNC-SEALUI-$suffix'),
      releaseTag: ReleaseTag.v1,
      taskId: SpecTaskId('9.10'),
      requirements: <RequirementId>[
        for (final String requirement in requirements)
          RequirementId(requirement),
      ],
    );

const String _passphrase = 'a-sufficiently-long-passphrase';

/// Cheap Argon2id cost. Only the work factor differs from production.
final class _FastWrapper implements ContentKeyWrapper {
  _FastWrapper()
    : _inner = PointyCastleContentKeyWrapper(random: Random(7)),
      _random = Random(8);

  final PointyCastleContentKeyWrapper _inner;
  final Random _random;

  @override
  WrappedContentKey wrap({
    required SyncContentKey key,
    required List<int> secret,
    required ContentKeyUnwrapPath path,
    ContentKeyKdfParameters? kdf,
  }) => _inner.wrap(
    key: key,
    secret: secret,
    path: path,
    kdf:
        kdf ??
        ContentKeyKdfParameters(
          salt: randomBytes(16),
          memoryKiB: 64,
          iterations: 1,
        ),
  );

  @override
  SyncContentKey unwrap({
    required WrappedContentKey wrapped,
    required List<int> secret,
    required String keyId,
  }) => _inner.unwrap(wrapped: wrapped, secret: secret, keyId: keyId);

  @override
  List<int> randomBytes(int length) =>
      List<int>.generate(length, (_) => _random.nextInt(256));
}

final class _MemoryStore implements SyncContentKeyStore {
  String? _raw;

  @override
  Future<ContentKeyEnvelopeSet?> load() async =>
      _raw == null ? null : ContentKeyEnvelopeSet.decode(_raw!);

  @override
  Future<void> save(ContentKeyEnvelopeSet envelopes) async {
    _raw = envelopes.encode();
  }

  @override
  Future<void> clear() async {
    _raw = null;
  }
}

final class _Harness {
  _Harness({this.hasSyncedBefore = false})
    : store = _MemoryStore(),
      gate = ContentSealingGate() {
    service = SyncContentKeyService(
      wrapper: _FastWrapper(),
      store: store,
      cipher: PointyCastleSyncContentCipher(),
    );
  }

  final _MemoryStore store;
  final ContentSealingGate gate;

  /// Stands in for the measured "this account has synced before" fact.
  final bool hasSyncedBefore;

  late final SyncContentKeyService service;

  Widget app() => ProviderScope(
    overrides: <Override>[
      contentKeyServiceProvider.overrideWithValue(service),
      contentSealingGateProvider.overrideWithValue(gate),
      accountHasSyncedBeforeProvider.overrideWithValue(hasSyncedBefore),
    ],
    child: const MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(child: ContentSealingSection()),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
}

void main() {
  testWidgetsWithEvidence(
    _evidence('OFF-OFFERS-ENABLE', <String>['R-SYNC-007']),
    'the off state offers to enable and states the recovery obligation up front',
    (WidgetTester tester) async {
      await tester.pumpWidget(_Harness().app());
      await _settle(tester);

      expect(
        find.byKey(const ValueKey<String>('content-sealing-enable')),
        findsOneWidget,
      );
      expect(
        find.textContaining('recovery code once'),
        findsOneWidget,
        reason:
            'The obligation is the real cost of this feature; burying it until '
            'after the user commits would be the dishonest ordering.',
      );
      expect(find.textContaining('stays fine'), findsOneWidget);
    },
  );

  testWidgetsWithEvidence(
    _evidence('UNAVAILABLE-COLLAPSES', <String>['R-SYNC-007']),
    'the section collapses when sealing is not wired, rather than offering a '
    'control that cannot work',
    (WidgetTester tester) async {
      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: Scaffold(body: ContentSealingSection())),
        ),
      );
      await _settle(tester);

      expect(find.byKey(contentSealingSectionKey), findsNothing);
    },
  );

  testWidgetsWithEvidence(
    _evidence('ENABLE-SHOWS-CODE-ONCE', <String>['R-SYNC-007']),
    'enabling shows the recovery code, and acknowledging removes it from the '
    'surface',
    (WidgetTester tester) async {
      final _Harness harness = _Harness();
      await tester.pumpWidget(harness.app());
      await _settle(tester);

      await tester.enterText(find.byType(TextField), _passphrase);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-enable')),
      );
      await _settle(tester);

      final Finder code = find.byKey(
        const ValueKey<String>('content-sealing-recovery-code'),
      );
      expect(code, findsOneWidget);
      final String shown = tester
          .widget<SelectableText>(
            find.descendant(of: code, matching: find.byType(SelectableText)),
          )
          .data!;
      expect(shown, isNotEmpty);
      expect(SyncRecoveryCode.isValid(shown), isTrue);

      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-ack-code')),
      );
      await _settle(tester);

      expect(
        code,
        findsNothing,
        reason:
            'A code that lingers is a code that ends up somewhere it '
            'should not.',
      );
      expect(find.textContaining(shown), findsNothing);
    },
  );

  testWidgetsWithEvidence(
    _evidence('JUST-ENABLED-NO-PROTECTION-CLAIM', <String>['R-SYNC-007']),
    'enabling over an account that has already synced warns that history is '
    'still readable instead of claiming protection',
    (WidgetTester tester) async {
      final _Harness harness = _Harness(hasSyncedBefore: true);
      await tester.pumpWidget(harness.app());
      await _settle(tester);

      await tester.enterText(find.byType(TextField), _passphrase);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-enable')),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-ack-code')),
      );
      await _settle(tester);

      expect(
        find.textContaining('still readable on the backend'),
        findsOneWidget,
        reason:
            'Enabling does not reach backwards, so claiming the content is '
            'protected would be wrong about the data the user cares most about.',
      );
    },
  );

  testWidgetsWithEvidence(
    _evidence('FRESH-ACCOUNT-NOT-WARNED', <String>['R-SYNC-007']),
    'an account sealed from its first push is NOT warned about cleartext history '
    'it does not have',
    (WidgetTester tester) async {
      // The counterpart to the test above, and the reason the fact is measured
      // rather than assumed: warning an account with nothing to warn about trains
      // the user to ignore the warning, which costs the warning its value in the
      // case that matters.
      final _Harness harness = _Harness();
      await tester.pumpWidget(harness.app());
      await _settle(tester);

      await tester.enterText(find.byType(TextField), _passphrase);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-enable')),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-ack-code')),
      );
      await _settle(tester);

      expect(
        find.textContaining('still readable on the backend'),
        findsNothing,
      );
      expect(find.textContaining('encryption is on'), findsOneWidget);
    },
  );

  testWidgetsWithEvidence(
    _evidence('LOCKED-READS-AS-BLOCKED', <String>['R-SYNC-007']),
    'a sealed account with a locked key says syncing is paused, not idle',
    (WidgetTester tester) async {
      final _Harness harness = _Harness();
      // The account is sealed from a previous session; the key is not in memory.
      await harness.service.enable(
        passphrase: _passphrase,
        accountHasSyncedBefore: false,
      );
      harness.gate.markEnabledForAccount();

      await tester.pumpWidget(harness.app());
      await _settle(tester);

      expect(
        find.textContaining('Syncing is paused'),
        findsOneWidget,
        reason:
            'A surface that merely looks inactive invites the user to assume '
            'their data is syncing encrypted when nothing is syncing at all.',
      );
      expect(
        find.byKey(const ValueKey<String>('content-sealing-unlock')),
        findsOneWidget,
      );
    },
  );

  testWidgetsWithEvidence(
    _evidence('UNLOCK-WITH-PASSPHRASE', <String>['R-SYNC-007']),
    'unlocking with the passphrase makes sealing live on the shared gate',
    (WidgetTester tester) async {
      final _Harness harness = _Harness();
      await harness.service.enable(
        passphrase: _passphrase,
        accountHasSyncedBefore: false,
      );
      harness.gate.markEnabledForAccount();

      await tester.pumpWidget(harness.app());
      await _settle(tester);
      await tester.enterText(find.byType(TextField), _passphrase);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-unlock')),
      );
      await _settle(tester);

      expect(
        harness.gate.isSealing,
        isTrue,
        reason:
            'The gate is shared with the sync engine, so one unlock must make '
            'push and pull agree.',
      );
      expect(harness.gate.blocksPush, isFalse);
    },
  );

  testWidgetsWithEvidence(
    _evidence('UNLOCK-WITH-RECOVERY-CODE', <String>['R-SYNC-007']),
    'the recovery code path unlocks the same key',
    (WidgetTester tester) async {
      final _Harness harness = _Harness();
      final Result<ContentSealingEnabled> result = await harness.service.enable(
        passphrase: _passphrase,
        accountHasSyncedBefore: false,
      );
      final ContentSealingEnabled enabled = switch (result) {
        Success<ContentSealingEnabled>(value: final ContentSealingEnabled ok) =>
          ok,
        Failed<ContentSealingEnabled>(:final Failure failure) =>
          throw StateError('enable failed: ${failure.code}'),
      };
      harness.gate.markEnabledForAccount();

      await tester.pumpWidget(harness.app());
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-toggle-method')),
      );
      await _settle(tester);
      await tester.enterText(
        find.byType(TextField),
        enabled.recoveryCode.formatted,
      );
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-unlock')),
      );
      await _settle(tester);

      expect(harness.gate.isSealing, isTrue);
    },
  );

  testWidgetsWithEvidence(
    _evidence('WRONG-PASSPHRASE-SHOWS-ERROR', <String>['R-SYNC-007']),
    'a wrong passphrase reports an error and leaves the key locked',
    (WidgetTester tester) async {
      final _Harness harness = _Harness();
      await harness.service.enable(
        passphrase: _passphrase,
        accountHasSyncedBefore: false,
      );
      harness.gate.markEnabledForAccount();

      await tester.pumpWidget(harness.app());
      await _settle(tester);
      await tester.enterText(find.byType(TextField), 'not-the-passphrase');
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-unlock')),
      );
      await _settle(tester);

      expect(find.textContaining('did not unlock'), findsOneWidget);
      expect(harness.gate.isSealing, isFalse);
      expect(
        harness.gate.blocksPush,
        isTrue,
        reason: 'A failed unlock must keep blocking, never fall through.',
      );
    },
  );

  testWidgetsWithEvidence(
    _evidence('SHORT-PASSPHRASE-REJECTED', <String>['R-SYNC-007']),
    'a passphrase below the floor is rejected with a readable reason',
    (WidgetTester tester) async {
      await tester.pumpWidget(_Harness().app());
      await _settle(tester);

      await tester.enterText(find.byType(TextField), 'short');
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-enable')),
      );
      await _settle(tester);

      expect(find.textContaining('at least'), findsWidgets);
    },
  );

  testWidgetsWithEvidence(
    _evidence('LOCK-BUTTON-BLOCKS-AGAIN', <String>['R-SYNC-007']),
    'locking the key from the surface makes the next push block',
    (WidgetTester tester) async {
      final _Harness harness = _Harness();
      await tester.pumpWidget(harness.app());
      await _settle(tester);
      await tester.enterText(find.byType(TextField), _passphrase);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-enable')),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-ack-code')),
      );
      await _settle(tester);
      expect(harness.gate.isSealing, isTrue);

      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-lock')),
      );
      await _settle(tester);

      expect(harness.gate.isSealing, isFalse);
      expect(harness.gate.blocksPush, isTrue);
    },
  );

  testWidgetsWithEvidence(
    _evidence('METADATA-CAVEAT-PRESENT', <String>['R-SYNC-007']),
    'the active state always states that the operator still sees metadata',
    (WidgetTester tester) async {
      final _Harness harness = _Harness();
      await tester.pumpWidget(harness.app());
      await _settle(tester);
      await tester.enterText(find.byType(TextField), _passphrase);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-enable')),
      );
      await _settle(tester);
      await tester.tap(
        find.byKey(const ValueKey<String>('content-sealing-ack-code')),
      );
      await _settle(tester);

      expect(
        find.textContaining('still see'),
        findsWidgets,
        reason:
            'The metadata caveat is mandatory in the sealed trust model and must '
            'not be reachable only by scrolling somewhere else.',
      );
    },
  );

  testWidgetsWithEvidence(
    _evidence('DISCLOSURE-MODEL-SELECTION', <String>['R-SYNC-007']),
    'the view state picks the transport-only disclosure until protection can '
    'honestly be claimed',
    (WidgetTester tester) async {
      // Mixed state: sealing on, history unsealed.
      const ContentSealingViewState mixed = ContentSealingViewState(
        stage: ContentSealingStage.active,
      );
      expect(mixed.disclosure.version, SyncTrustDisclosure.current.version);
      expect(
        mixed.disclosure.discloses(SyncTrustFact.operatorCanReadContent),
        isTrue,
      );
    },
  );
}
