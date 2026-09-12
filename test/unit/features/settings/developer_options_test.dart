/// Developer options: a device-local switch deciding whether surfaces may show
/// stable diagnostics codes and technical detail.
///
/// ## Why this exists
///
/// The Account & Sync screen published `sync.conflict.open` to everybody. That
/// string is the single most useful line in a bug report and the least useful
/// line on screen for someone who has never read the code — it reads as "broken"
/// and offers no action. The switch resolves it instead of compromising: off by
/// default and plain language everywhere, on and the codes come back.
///
/// ## What is asserted
///
///  * decoding is total, and every corrupt shape falls back to OFF (never ON —
///    failing open would show technical detail to someone who never asked);
///  * the preference survives a round trip through the durable settings row and
///    a fresh store instance;
///  * writing it enqueues NO outbox work, so it is never replicated
///    (R-SYNC-002 local-only class);
///  * the sync diagnostics region is hidden when off and present when on.
///
/// **Validates: Requirements R-GEN-001, R-SYNC-002, R-SYNC-005**
library;

import 'package:drift/drift.dart' show QueryRow, Variable;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/developer/developer_options_providers.dart';
import 'package:forge/app/infrastructure/database/schema/forge_schema.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/features/settings/application/developer_options_store.dart';
import 'package:forge/features/settings/domain/developer_options.dart';
import 'package:forge/features/settings/infrastructure/settings_developer_options_store.dart';
import 'package:forge/features/settings/presentation/developer_options_section.dart';

import '../../../database/schema/schema_test_database.dart';
import '../../../helpers/fake_clock.dart';

const String _profileId = 'profile-1';

void main() {
  group('DeveloperOptionsCodec', () {
    test('a round trip preserves both values', () {
      for (final bool enabled in <bool>[true, false]) {
        final DeveloperOptions original = DeveloperOptions(enabled: enabled);
        expect(
          DeveloperOptionsCodec.decode(DeveloperOptionsCodec.encode(original)),
          original,
        );
      }
    });

    test('every corrupt shape decodes to OFF, never ON', () {
      const List<String?> corrupt = <String?>[
        null,
        '',
        'enabled',
        'enabled=',
        'enabled=yes',
        'enabled=1',
        'nonsense',
        'other=true',
        '=true',
        ';;;',
      ];
      for (final String? raw in corrupt) {
        final DeveloperOptions decoded = DeveloperOptionsCodec.decode(raw);
        expect(
          decoded.enabled,
          isFalse,
          reason:
              'decoding ${raw ?? 'null'} produced ON — a corrupt row must never '
              'reveal technical detail to a user who did not enable it',
        );
      }
    });

    test('a recognised true value with surrounding case/space is honoured', () {
      expect(DeveloperOptionsCodec.decode('enabled= True ').enabled, isTrue);
    });
  });

  group('SettingsDeveloperOptionsStore', () {
    late ForgeSchemaDatabase db;

    setUp(() async {
      db = openSchemaDatabase();
      await insertProfile(db, id: _profileId);
    });

    tearDown(() => db.close());

    test('an unset preference resolves to OFF', () async {
      final SettingsDeveloperOptionsStore store = SettingsDeveloperOptionsStore(
        db,
        FakeClock(initialUtc: DateTime.utc(2026, 8, 10)),
      );

      expect((await store.load(ProfileId(_profileId))).enabled, isFalse);
    });

    test('the choice survives a fresh store instance', () async {
      final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 10));
      await SettingsDeveloperOptionsStore(
        db,
        clock,
      ).save(ProfileId(_profileId), const DeveloperOptions(enabled: true));

      // A different instance, as after a restart.
      final DeveloperOptions reloaded = await SettingsDeveloperOptionsStore(
        db,
        clock,
      ).load(ProfileId(_profileId));

      expect(reloaded.enabled, isTrue);
    });

    test('saving twice is an idempotent single row', () async {
      final FakeClock clock = FakeClock(initialUtc: DateTime.utc(2026, 8, 10));
      final SettingsDeveloperOptionsStore store = SettingsDeveloperOptionsStore(
        db,
        clock,
      );
      await store.save(
        ProfileId(_profileId),
        const DeveloperOptions(enabled: true),
      );
      await store.save(
        ProfileId(_profileId),
        const DeveloperOptions(enabled: false),
      );

      final List<QueryRow> rows = await db
          .customSelect(
            'SELECT value FROM settings WHERE profile_id = ? '
            "AND setting_key = 'settings.developer_options.v1'",
            variables: <Variable<Object>>[const Variable<String>(_profileId)],
          )
          .get();
      expect(rows, hasLength(1));
      expect(rows.single.data['value'], 'enabled=false');
    });

    test('the preference is never replicated', () async {
      await SettingsDeveloperOptionsStore(
        db,
        FakeClock(initialUtc: DateTime.utc(2026, 8, 10)),
      ).save(ProfileId(_profileId), const DeveloperOptions(enabled: true));

      final QueryRow outbox = await db
          .customSelect('SELECT COUNT(*) AS n FROM outbox_mutations')
          .getSingle();
      expect(
        outbox.read<int>('n'),
        0,
        reason: 'a device-local UI preference must enqueue no sync work',
      );
    });
  });

  group('the sync diagnostics region', () {
    /// Pumps the developer-options section plus a stand-in for the gated region,
    /// both reading the same provider the real screen reads.
    Future<void> pump(WidgetTester tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: <Override>[
            developerOptionsStoreProvider.overrideWithValue(
              InMemoryDeveloperOptionsStore(),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (BuildContext context, WidgetRef ref, Widget? _) {
                  return Column(
                    children: <Widget>[
                      const DeveloperOptionsSection(),
                      if (ref.watch(developerOptionsEnabledProvider))
                        const Text(
                          'sync.conflict.open',
                          key: Key('gated-diagnostic-code'),
                        ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('is hidden by default', (WidgetTester tester) async {
      await pump(tester);

      expect(find.byKey(const Key('gated-diagnostic-code')), findsNothing);
      expect(find.text(kDeveloperOptionsToggleTitle), findsOneWidget);
    });

    testWidgets('appears once the switch is turned on', (
      WidgetTester tester,
    ) async {
      await pump(tester);
      expect(find.byKey(const Key('gated-diagnostic-code')), findsNothing);

      await tester.tap(
        find.byKey(const Key('settings-developer-options-toggle')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('gated-diagnostic-code')), findsOneWidget);
    });
  });
}
