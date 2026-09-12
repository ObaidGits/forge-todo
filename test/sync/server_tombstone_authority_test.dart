/// Only an explicit valid restore may revive an accepted tombstone, and the
/// change feed reports the resulting state (task 3.15; bugfix clauses 1.9, 2.9,
/// 2.12; R-SYNC-003, R-SYNC-004, R-SYNC-008, NFR-REL-002, NFR-REL-003).
///
/// ## The generated counterexample
///
/// `forge._apply_operation` as defined in `0002_forge_sync_rpc.sql` ended its
/// patch/upsert branch with an unconditional `tombstone = false` and appended a
/// feed row with `tombstone = false` for every patch. An ordinary field patch
/// arriving after an accepted delete therefore revived the row on the server and
/// on every pulling device — an implicit resurrection, which clause 2.12 forbids.
/// The replication matrix reported it for all 38 ordinary replicated entities.
///
/// ## What is asserted
///
/// The *effective* definition (the last one across the ordered migrations, which
/// is what a project with every migration applied runs):
///
///  * never assigns `tombstone = false` outside the explicit restore;
///  * knows the explicit `restore` operation kind and clears the tombstone only
///    for it;
///  * reports the entity's post-operation tombstone state on the feed row rather
///    than a hardcoded `false`;
///  * ships the entity's full server payload on a restore feed row, so a device
///    that only ever saw the tombstone can rebuild the row instead of upserting a
///    one-field patch over its own columns; and
///  * still rejects a `patch`/`restore` naming an entity it does not have.
///
/// This is **database-free** evidence, like `tool/sync_server_lint.py`: it reads
/// the reviewed SQL, which is the same source the client-side matrix derives its
/// server facts from. Live hosted execution of the RPC is **Blocked** on this
/// host — no isolated backend or credentials exist (tasks 3.17/3.18) — and no
/// hosted result is inferred from these assertions.
///
/// **Validates: Requirements 1.9, 2.9, 2.12**
/// **Validates: Requirements R-SYNC-003, R-SYNC-004, R-SYNC-008, NFR-REL-002**
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/application/sync_server_contract.dart';

import '../helpers/evidence.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SYNC-TOMBSTONEAUTHORITY-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('3.15'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-003'),
    RequirementId('R-SYNC-004'),
    RequirementId('R-SYNC-008'),
    RequirementId('NFR-REL-002'),
  ],
);

/// The concatenated migrations in applied order.
String _allMigrations() {
  final List<File> files =
      Directory('supabase/migrations')
          .listSync()
          .whereType<File>()
          .where((File file) => file.path.endsWith('.sql'))
          .toList(growable: false)
        ..sort((File a, File b) => a.path.compareTo(b.path));
  return files.map((File file) => file.readAsStringSync()).join('\n');
}

/// The body of the LAST definition of [name]: what an up-to-date project runs.
String _effectiveFunction(String sql, String name) {
  final List<RegExpMatch> definitions = RegExp(
    'create or replace function ${RegExp.escape(name)}',
  ).allMatches(sql).toList(growable: false);
  expect(definitions, isNotEmpty, reason: '$name is never defined');
  final int start = definitions.last.start;
  final int end = sql.indexOf('\n\$\$;', start);
  return end < 0 ? sql.substring(start) : sql.substring(start, end);
}

void main() {
  late String migrations;
  late String applyOperation;

  setUpAll(() {
    migrations = _allMigrations();
    applyOperation = _effectiveFunction(migrations, 'forge._apply_operation');
  });

  group(
    'the counterexample is real and is fixed in the effective definition',
    () {
      testWithEvidence(
        _evidence('DEFECT-WAS-PRESENT'),
        'the original 0002 definition cleared the tombstone on any patch',
        () {
          final String original = File(
            'supabase/migrations/0002_forge_sync_rpc.sql',
          ).readAsStringSync();
          expect(
            _effectiveFunction(original, 'forge._apply_operation'),
            contains('tombstone = false'),
            reason:
                'this is the reported defect; if it is gone from 0002 the '
                'counterexample below no longer describes reality',
          );
        },
      );

      testWithEvidence(
        _evidence('ORDINARY-PATCH-PRESERVES-TOMBSTONE'),
        'while the effective definition never clears it outside a restore',
        () {
          expect(applyOperation, isNot(contains('tombstone = false')));
          expect(
            applyOperation,
            contains(
              'tombstone = case when v_restore then false else tombstone end',
            ),
          );
        },
      );
    },
  );

  group('the explicit restore is the only revival', () {
    testWithEvidence(
      _evidence('RESTORE-KIND-RECOGNIZED'),
      'the server knows the explicit restore kind and reconciles no field for it',
      () {
        expect(applyOperation, contains("'restore'"));
        expect(
          applyOperation,
          contains("v_restore boolean := (p_op->>'kind')"),
        );
        // A restore reconciles nothing: the field loop is skipped entirely, so it
        // cannot smuggle an ordinary edit past the tombstone rule.
        expect(
          applyOperation,
          contains("case when v_restore then '[]'::jsonb"),
        );
      },
    );

    testWithEvidence(
      _evidence('MISSING-ENTITY-REJECTED'),
      'and a patch or restore naming an unknown entity is still rejected',
      () {
        expect(
          applyOperation,
          contains("if v_kind in ('patch', 'restore') and not v_exists then"),
        );
        expect(applyOperation, contains("errcode = '23503'"));
      },
    );
  });

  group('the change feed reports the truth', () {
    testWithEvidence(
      _evidence('FEED-REFLECTS-TOMBSTONE'),
      'the appended row carries the entity state after the operation',
      () {
        expect(
          applyOperation,
          contains('returning server_version, tombstone, payload'),
        );
        expect(applyOperation, contains('v_feed_tombstone := v_tombstone'));
      },
    );

    testWithEvidence(
      _evidence('RESTORE-FEED-CARRIES-PAYLOAD'),
      'and a restore replays the full payload while a patch replays its own',
      () {
        expect(applyOperation, contains('if not v_restore then'));
        expect(applyOperation, contains('v_feed_payload := v_payload;'));
      },
    );

    testWithEvidence(
      _evidence('FEED-VOCABULARY-UNCHANGED'),
      'and the feed keeps the three kinds an older client can read',
      () {
        // Wire compatibility: `restore` is a client->server kind only, so the
        // change_feed constraint from 0001 still describes every feed row.
        expect(
          migrations,
          contains(
            "kind text not null check (kind in ('insert', 'patch', "
            "'delete'))",
          ),
        );
        expect(SyncOperationKindWire.feedKinds, <String>[
          'insert',
          'patch',
          'delete',
        ]);
        expect(SyncOperationKindWire.all, contains('restore'));
        expect(
          applyOperation,
          contains(
            "v_feed_kind := case when v_kind = 'insert' then 'insert' else "
            "'patch' end;",
          ),
        );
      },
    );
  });

  group('the migration stays applicable and reversible', () {
    testWithEvidence(
      _evidence('SIGNATURE-AND-GRANTS'),
      'it replaces the same function signature and keeps it RPC-internal',
      () {
        final String migration = File(
          'supabase/migrations/0010_forge_explicit_restore.sql',
        ).readAsStringSync();
        // A differing signature would create an overload instead of replacing
        // the function, leaving the defective body reachable.
        expect(
          migration,
          contains(
            'create or replace function forge._apply_operation(\n'
            '  p_remote_profile_id uuid,\n'
            '  p_epoch bigint,\n'
            '  p_group_id uuid,\n'
            '  p_op jsonb\n'
            ')',
          ),
        );
        expect(
          migration,
          contains(
            'revoke all on function forge._apply_operation(uuid, bigint, '
            'uuid, jsonb)',
          ),
        );
        // Compatibility and rollback are documented in the migration itself.
        expect(migration, contains('## Compatibility and recovery'));
        expect(migration, contains('Rollback:'));
        // Nothing destructive and no schema change: applying it to a project
        // already running 0002-0009 needs no data migration.
        expect(migration, isNot(contains('create table')));
        expect(migration, isNot(contains('alter table')));
        expect(migration, isNot(contains('drop function')));
        expect(migration, isNot(contains('delete from')));
      },
    );
  });
}
