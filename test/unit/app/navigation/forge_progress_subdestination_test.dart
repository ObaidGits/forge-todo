import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/navigation/forge_progress_subdestination.dart';

/// Unit coverage for the session-local last-safe Progress subdestination store
/// (`UXR-IA-005`, design.md "Compact and medium primary navigation").
///
/// **Validates: Requirements UXR-IA-005**
void main() {
  // A canonical opaque UUID-v7 identifier accepted by UriPolicy.
  const String goalId = '018f0000-0000-7000-8000-000000000000';
  const String itemId = '018f0000-0000-7000-8000-000000000001';

  late ForgeProgressSubdestinationStore store;

  setUp(() {
    store = ForgeProgressSubdestinationStore();
  });

  group('default when nothing is remembered', () {
    test('resolves to the table default /goals', () {
      expect(store.lastSafe, isNull);
      expect(store.resolveDefault(), '/goals');
      expect(ForgeProgressSubdestinationStore.tableDefault, '/goals');
    });
  });

  group('recording safe Progress subdestinations (UXR-IA-005)', () {
    test('records each Progress-owned route shape', () {
      final List<String> safeShapes = <String>[
        '/goals',
        '/goals/$goalId',
        '/goals/$goalId/roadmap',
        '/learn',
        '/learn/$goalId',
        '/learn/$goalId/item/$itemId',
        '/habits',
        '/habits/$goalId',
      ];
      for (final String shape in safeShapes) {
        final ForgeProgressSubdestinationStore local =
            ForgeProgressSubdestinationStore();
        local.record(shape);
        expect(
          local.resolveDefault(),
          shape,
          reason: '$shape is a safe Progress subdestination',
        );
        expect(
          ForgeProgressSubdestinationStore.isSafeProgressSubdestination(shape),
          isTrue,
        );
      }
    });

    test('the last recorded safe value wins', () {
      store.record('/goals/$goalId');
      store.record('/habits');
      expect(store.resolveDefault(), '/habits');
    });
  });

  group('never stores non-Progress or unsafe values (UXR-IA-005)', () {
    test('ignores non-Progress route shapes', () {
      for (final String other in <String>[
        '/today',
        '/search',
        '/tasks/today',
        '/notes/$goalId',
        '/settings',
        '/planner',
      ]) {
        store.record(other);
        expect(
          store.lastSafe,
          isNull,
          reason: '$other is not Progress-owned and must not be stored',
        );
        expect(store.resolveDefault(), '/goals');
      }
    });

    test('ignores non-opaque identifiers, query text, and paths', () {
      for (final String unsafe in <String>[
        '/goals/123', // not a UUID -> UriPolicy rejects
        '/goals/not-an-id',
        '/goals?q=secret search text',
        '/learn/../../etc/passwd',
        'goals', // not absolute
        '',
      ]) {
        store.record(unsafe);
        expect(
          store.lastSafe,
          isNull,
          reason: '$unsafe must never be stored (route shape/opaque ID only)',
        );
      }
      expect(store.resolveDefault(), '/goals');
    });
  });

  group('fallback conditions resolve to /goals (UXR-IA-005)', () {
    test(
      'deleted / locked / unavailable value falls back via availability',
      () {
        store.record('/goals/$goalId');
        expect(store.resolveDefault(), '/goals/$goalId');
        // The availability check reports the target gone (deleted/locked/
        // unavailable/release-inapplicable) -> table default.
        expect(
          store.resolveDefault(isAvailable: (String _) => false),
          '/goals',
        );
        // When available, the remembered value is returned.
        expect(
          store.resolveDefault(isAvailable: (String _) => true),
          '/goals/$goalId',
        );
      },
    );

    test('availability check receives the remembered location', () {
      store.record('/learn/$goalId/item/$itemId');
      String? seen;
      final String resolved = store.resolveDefault(
        isAvailable: (String location) {
          seen = location;
          return true;
        },
      );
      expect(seen, '/learn/$goalId/item/$itemId');
      expect(resolved, '/learn/$goalId/item/$itemId');
    });
  });

  group('session end clears the remembered value (UXR-IA-005)', () {
    test('clear() resets to the table default', () {
      store.record('/habits/$goalId');
      expect(store.resolveDefault(), '/habits/$goalId');
      store.clear();
      expect(store.lastSafe, isNull);
      expect(store.resolveDefault(), '/goals');
    });
  });
}
