/// Sync inventory classification and truthful ratio behavior.
///
/// **Validates: Requirements 1.7, 2.7, 3.1, 3.7**
/// **Validates: Requirements R-GEN-001, R-HOME-005, R-SYNC-005,
/// R-SEC-004, NFR-UX-001**
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/forge_replication_manifest.dart';
import 'package:forge/features/sync/application/local_record_counter.dart';
import 'package:forge/features/sync/application/sync_inventory.dart';
import 'package:forge/features/sync/domain/sync_state.dart';

void main() {
  final List<String> allTables = <String>[
    for (final SyncCategory category in kSyncCategories) ...category.tables,
  ];
  final List<String> allEntityTypes = <String>[
    for (final SyncCategory category in kSyncCategories)
      ...category.entityTypes,
  ];

  group('the category map covers the manifest', () {
    test('every replicated local table belongs to exactly one category', () {
      expect(
        allTables.toSet().difference(kReplicatedLocalTables.toSet()),
        isEmpty,
      );
      expect(
        kReplicatedLocalTables.toSet().difference(allTables.toSet()),
        isEmpty,
      );
    });

    test('no table is claimed by two categories', () {
      expect(allTables.length, allTables.toSet().length);
    });

    test('every replicated entity type belongs to exactly one category', () {
      final Set<String> replicated = kReplicatedV1Entities.toSet();
      expect(allEntityTypes.toSet().difference(replicated), isEmpty);
      expect(
        replicated
            .difference(allEntityTypes.toSet())
            .difference(kUncategorisedEntityTypes),
        isEmpty,
      );
    });

    test('no entity type is claimed by two categories', () {
      expect(allEntityTypes.length, allEntityTypes.toSet().length);
    });

    test('the uncategorised set names only real manifest entities', () {
      expect(
        kUncategorisedEntityTypes.difference(kReplicatedV1Entities.toSet()),
        isEmpty,
      );
    });

    test('category ids and labels are unique and non-empty', () {
      final List<String> ids = <String>[
        for (final SyncCategory category in kSyncCategories) category.id,
      ];
      expect(ids.length, ids.toSet().length);
      for (final SyncCategory category in kSyncCategories) {
        expect(category.id, isNotEmpty);
        expect(category.label, isNotEmpty);
      }
    });
  });

  group('inventory facts', () {
    test('outbound acknowledgement arithmetic is not a synced claim', () {
      const SyncInventoryEntry entry = SyncInventoryEntry(
        categoryId: 'tasks',
        label: 'Tasks',
        totalCount: 10,
        pendingCount: 3,
      );
      expect(entry.acknowledgedLocalCount, 7);
      expect(entry.hasNoWaitingUploads, isFalse);
    });

    test(
      'a queued delete cannot drive acknowledged local count below zero',
      () {
        const SyncInventoryEntry entry = SyncInventoryEntry(
          categoryId: 'tasks',
          label: 'Tasks',
          totalCount: 1,
          pendingCount: 3,
        );
        expect(entry.acknowledgedLocalCount, 0);
      },
    );

    test('populated drops empty categories but keeps queued-only ones', () {
      const SyncInventory inventory = SyncInventory(
        entries: <SyncInventoryEntry>[
          SyncInventoryEntry(
            categoryId: 'tasks',
            label: 'Tasks',
            totalCount: 4,
            pendingCount: 1,
          ),
          SyncInventoryEntry(
            categoryId: 'focus',
            label: 'Focus',
            totalCount: 0,
            pendingCount: 0,
          ),
          SyncInventoryEntry(
            categoryId: 'notes',
            label: 'Notes',
            totalCount: 0,
            pendingCount: 2,
          ),
        ],
      );
      expect(
        inventory.populated.map((SyncInventoryEntry entry) => entry.categoryId),
        <String>['tasks', 'notes'],
      );
      expect(inventory.totalCount, 4);
      expect(inventory.pendingCount, 3);
      expect(inventory.acknowledgedLocalCount, 3);
      expect(inventory.isFullySynced, isFalse);
    });

    test('unknown inbound completeness suppresses every synced ratio', () {
      const SyncInventory inventory = SyncInventory(
        entries: <SyncInventoryEntry>[
          SyncInventoryEntry(
            categoryId: 'tasks',
            label: 'Tasks',
            totalCount: 5,
            pendingCount: 0,
          ),
        ],
      );
      expect(inventory.acknowledgedLocalCount, 5);
      expect(inventory.syncedCount, isNull);
      expect(inventory.syncedFraction, isNull);
      expect(inventory.isFullySynced, isFalse);
    });

    test('proved inbound completeness permits a valid full ratio', () {
      const SyncInventory inventory = SyncInventory(
        inboundCompleteness: SyncInboundCompleteness.complete,
        entries: <SyncInventoryEntry>[
          SyncInventoryEntry(
            categoryId: 'tasks',
            label: 'Tasks',
            totalCount: 5,
            pendingCount: 0,
          ),
        ],
      );
      expect(inventory.syncedCount, 5);
      expect(inventory.syncedFraction, 1.0);
      expect(inventory.isFullySynced, isTrue);
    });

    test('empty inventory needs the same inbound proof to be converged', () {
      const SyncInventory unknown = SyncInventory.empty();
      expect(unknown.isEmpty, isTrue);
      expect(unknown.isFullySynced, isFalse);
      expect(unknown.syncedFraction, isNull);

      final SyncInventory complete = unknown.withInboundCompleteness(
        SyncInboundCompleteness.complete,
      );
      expect(complete.isFullySynced, isTrue);
      expect(complete.syncedFraction, isNull);
    });
  });
}
