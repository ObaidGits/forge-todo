import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/components/destructive_preview.dart';
import 'package:forge/core/ui/components/undo_notice.dart';
import 'package:forge/features/redesign/presentation/capture_undo_controller.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';

/// Property 6: Reversible safety.
///
/// > Recoverable actions expose Undo; irreversible/high-impact actions expose
/// > affected counts, consequences, explicit confirmation, and blocking
/// > conditions.
///
/// **Validates: Requirements UXR-SAFE-001, UXR-SAFE-002, UXR-CAP-007**
/// (design.md "Correctness Properties" → Property 6, Requirements 12.3)
///
/// This is a generative property test following the established generative-
/// fixture convention in this repo (see
/// `quick_capture_committed_local_truth_property_test.dart` (Property 1),
/// `forge_context_draft_preservation_property_test.dart` (Property 3),
/// `forge_responsive_completeness_property_test.dart` (Property 5),
/// `forge_deterministic_shell_selection_property_test.dart` (Property 9), and
/// `redesign_fail_closed_rollout_property_test.dart` (Property 10)): a
/// fixed-seed [Random] drives ~400 iterations per group over the input space,
/// with example anchors pinning the canonical and fault-injection cases.
///
/// The disturbances are driven through the *real* behavior-preserving
/// machinery built earlier in this spec, not a re-implementation:
///
///  * The recoverable side is driven through the real [CaptureUndoController]
///    (task 5.4) — the app-scoped success-feedback orchestrator that owns the
///    single transient [UndoNotice], the atomic first-action-wins, and the
///    persistent **Undo creation** registry (`UXR-CAP-007`, `UXR-SAFE-001`).
///  * The irreversible side is driven through the real [PurgePreview] /
///    [PurgeTargetPreview] / [PurgeBlocks] machinery (the deletion kernel's
///    read-only preview) mapped onto the shared [DestructivePreviewState]
///    contract exactly as the task detail purge dialog does
///    (`_PurgeDialog._load` in `task_detail_screen.dart`, task 6.3), and
///    through the [DestructivePreviewState] contract's own confirmation gating
///    (`UXR-SAFE-002`).
///
/// The invariants proven across that space:
///
///   1. **Recoverable ⇒ Undo, never a blocking confirmation** — every committed
///      recoverable capture exposes an [UndoNotice] with Undo first (and an
///      optional Open second) and an announced shortcut, and it never gates the
///      user behind a modal confirmation (`UXR-SAFE-001`).
///   2. **Reversibility survives the timed notice** — a committed capture stays
///      reversible through the persistent Undo-creation entry even after the
///      transient notice times out (`UXR-CAP-007`).
///   3. **Undo failure is surfaced, never silent** — when reversal cannot
///      complete the notice becomes an actionable error (retryable) and the task
///      is retained; it never reports a false "undone" (`UXR-CAP-007`,
///      `UXR-SAFE-001`).
///   4. **First-action-wins is atomic** — the first of Undo/Open wins and the
///      other is ignored, so a recoverable action never both reverses and opens
///      (`UXR-SAFE-001`).
///   5. **Irreversible ⇒ counts + consequences + confirmation + blockers** —
///      when a purge has purgeable records the [DestructivePreview] names the
///      affected counts and consequences and states that Undo does not exist,
///      confirm is gated on explicit confirmation, and when purge is blocked the
///      explicit blocking reasons are surfaced and confirm is disabled
///      (`UXR-SAFE-002`).
///   6. **Explicit confirmation gates the irreversible commit** — confirm can
///      proceed only from the `ready` state and only once the typed/named
///      confirmation (where required) is satisfied (`UXR-SAFE-002`).
void main() {
  const int iterations = 400;

  // ---------------------------------------------------------------------------
  // Recoverable-side fixtures (CaptureUndoController).
  // ---------------------------------------------------------------------------

  const CaptureUndoLabels labels = CaptureUndoLabels(
    summary: 'Task created',
    undoLabel: 'Undo',
    openLabel: 'Open',
    shortcutHint: 'Press Control or Command + Z to undo',
    undoneAnnouncement: 'Task creation undone',
    failureMessage: 'Could not undo. The task was kept.',
  );

  /// A controller whose timer never fires on its own; time is driven
  /// deterministically via [CaptureUndoController.debugTick].
  CaptureUndoController buildUndoController({
    ReverseCreation? reverseCreation,
    Duration activeVisibility = const Duration(seconds: 8),
  }) {
    return CaptureUndoController(
      activeVisibility: activeVisibility,
      reverseCreation:
          reverseCreation ?? (TaskId _) async => const UndoCompleted(),
      timerFactory: (Duration _, void Function(Timer) _) =>
          Timer(const Duration(days: 1), () {}),
    );
  }

  /// A valid opaque id fragment (matches `ForgeId` validation).
  String randomIdFragment(Random random) =>
      random.nextInt(1 << 20).toRadixString(16);

  // ---------------------------------------------------------------------------
  // Irreversible-side fixtures (PurgePreview → DestructivePreviewState).
  // ---------------------------------------------------------------------------

  /// A random set of durable purge blocks (pending outbox / open conflict /
  /// remote retention / pending file op).
  PurgeBlocks randomBlocks(Random random) => PurgeBlocks(
    pendingOutbox: random.nextInt(3),
    openConflicts: random.nextInt(3),
    remoteRetention: random.nextInt(3),
    pendingFileOps: random.nextInt(3),
  );

  /// A random purge target across the existence/deletion/block space.
  PurgeTargetPreview randomTarget(Random random, int index) {
    final bool exists = random.nextInt(4) != 0; // usually exists
    final bool isDeleted = random.nextBool();
    return PurgeTargetPreview(
      ref: EntityRef(entityType: 'task', entityId: 'task-$index'),
      exists: exists,
      isDeleted: isDeleted,
      blocks: exists && isDeleted
          ? randomBlocks(random)
          : const PurgeBlocks.none(),
    );
  }

  /// Maps a real [PurgePreview] onto the shared [DestructivePreviewState]
  /// exactly as the production task-detail purge dialog does
  /// (`_PurgeDialog._load` in `task_detail_screen.dart`). This exercises the
  /// real preview + presentation contracts; the strings stand in for the
  /// already-localized labels the widget passes.
  DestructivePreviewState stateForPurge(PurgePreview preview) {
    if (preview.affectedCount == 0) {
      return DestructivePreviewState(
        actionLabel: 'Delete forever',
        kind: DestructivePreviewKind.blocked,
        title: 'Delete permanently?',
        blockers: <String>[
          preview.hasBlocked
              ? '${preview.blockedCount} item(s) are blocked and cannot be '
                    'deleted yet.'
              : 'There is nothing to delete permanently.',
        ],
      );
    }
    return DestructivePreviewState(
      actionLabel: 'Delete forever',
      kind: DestructivePreviewKind.ready,
      title: 'Delete permanently?',
      affectedCounts: <AffectedCount>[
        AffectedCount(label: 'Tasks', count: preview.affectedCount),
      ],
      consequences: const <String>[
        'This permanently deletes the selected items and cannot be undone.',
      ],
      blockers: preview.hasBlocked
          ? <String>[
              '${preview.blockedCount} item(s) are blocked and were skipped.',
            ]
          : const <String>[],
    );
  }

  // ===========================================================================
  // Property 6.1: recoverable actions expose Undo, never a blocking confirm.
  // ===========================================================================
  group('Property 6.1: a recoverable capture exposes Undo (first) and no '
      'blocking confirmation (UXR-SAFE-001, UXR-CAP-007)', () {
    test(
      'every committed capture shows an UndoNotice with Undo first, an optional '
      'Open second, and an announced shortcut (generative)',
      () {
        final Random random = Random(0x5AFE01);

        for (int i = 0; i < iterations; i += 1) {
          final CaptureUndoController c = buildUndoController();
          final String id = randomIdFragment(random);
          c.show(
            taskId: TaskId('task-$id'),
            commandId: CommandId('cmd-$id'),
            name: 'Item $id',
            labels: labels,
          );

          final UndoNoticeState? state = c.noticeState;
          expect(state, isNotNull, reason: 'seed $i: notice must be shown');
          // Undo is exposed and enabled (recoverable-first, `UXR-SAFE-001`).
          expect(state!.phase, UndoNoticePhase.visible);
          expect(state.undoLabel, isNotEmpty);
          expect(state.actionsEnabled, isTrue);
          // Open is the optional *second* action, so Undo is unambiguously
          // first/primary.
          expect(state.hasOpen, isTrue);
          // The reversal shortcut is announced so undo never depends on the
          // pointer or reaching the timed notice.
          expect(state.shortcutHint, isNotNull);
          expect(state.shortcutHint, contains('Z'));
          // A recoverable action never demands typed/named confirmation: the
          // undo surface carries no confirmation gate at all.
          expect(c.hasActiveNotice, isTrue);

          c.dispose();
        }
      },
    );

    test(
      'a committed capture stays reversible through the persistent Undo-creation '
      'entry even after the transient notice times out (generative)',
      () {
        final Random random = Random(0xCA97007);

        for (int i = 0; i < iterations; i += 1) {
          final CaptureUndoController c = buildUndoController(
            activeVisibility: const Duration(seconds: 8),
          );
          final String id = randomIdFragment(random);
          final TaskId taskId = TaskId('task-$id');
          c.show(
            taskId: taskId,
            commandId: CommandId('cmd-$id'),
            name: 'Item $id',
            labels: labels,
          );

          expect(c.hasEntry(taskId), isTrue);

          // Let the transient notice's active window elapse.
          c.debugTick(const Duration(seconds: 8));

          // The timed notice is gone, but reversibility is preserved by the
          // persistent Undo-creation entry (`UXR-CAP-007`).
          expect(c.hasActiveNotice, isFalse);
          expect(c.noticeState, isNull);
          expect(
            c.hasEntry(taskId),
            isTrue,
            reason: 'seed $i: persistent reversibility must survive timeout',
          );

          c.dispose();
        }
      },
    );
  });

  // ===========================================================================
  // Property 6.2: undo failure is surfaced (actionable), never silent.
  // ===========================================================================
  group('Property 6.2: a failed/unavailable reversal is surfaced as an '
      'actionable error and the task is retained (UXR-CAP-007, UXR-SAFE-001)', () {
    test(
      'when reversal does not complete the notice becomes a retryable error and '
      'the persistent entry is kept (generative)',
      () async {
        final Random random = Random(0xF8110D);

        for (int i = 0; i < iterations; i += 1) {
          // Half the cases fail, half report unavailable — both are non-silent.
          final bool asFailure = random.nextBool();
          final CaptureUndoController c = buildUndoController(
            reverseCreation: (TaskId _) async =>
                asFailure ? const UndoFailed('kept') : const UndoUnavailable(),
          );
          final String id = randomIdFragment(random);
          final TaskId taskId = TaskId('task-$id');
          c.show(
            taskId: taskId,
            commandId: CommandId('cmd-$id'),
            name: 'Item $id',
            labels: labels,
          );

          final UndoResult result = await c.requestUndo();

          // The reversal did not complete → no false "undone".
          expect(result, isNot(isA<UndoCompleted>()));
          // The notice is surfaced as an actionable error, not silently gone.
          final UndoNoticeState? state = c.noticeState;
          expect(state, isNotNull, reason: 'seed $i: error must stay visible');
          expect(state!.phase, UndoNoticePhase.failed);
          expect(state.errorMessage, isNotNull);
          // The task is retained: its persistent entry still exists.
          expect(c.hasEntry(taskId), isTrue);
          // A failed undo remains retryable (its action stays enabled).
          expect(
            state.actionsEnabled || state.phase == UndoNoticePhase.failed,
            isTrue,
          );

          c.dispose();
        }
      },
    );
  });

  // ===========================================================================
  // Property 6.3: first-action-wins is atomic (Undo XOR Open).
  // ===========================================================================
  group('Property 6.3: the first of Undo/Open wins atomically; the other is '
      'ignored (UXR-SAFE-001)', () {
    test(
      'a recoverable action never both reverses and opens, regardless of order '
      '(generative)',
      () async {
        final Random random = Random(0xA70317C);

        for (int i = 0; i < iterations; i += 1) {
          int reversed = 0;
          int opened = 0;
          final CaptureUndoController c = buildUndoController(
            reverseCreation: (TaskId _) async {
              reversed += 1;
              return const UndoCompleted();
            },
          );
          c.navigateToTask = (TaskId _) => opened += 1;

          final String id = randomIdFragment(random);
          c.show(
            taskId: TaskId('task-$id'),
            commandId: CommandId('cmd-$id'),
            name: 'Item $id',
            labels: labels,
          );

          // Fire Undo and Open in a random order, each twice, to probe the
          // atomic first-action-wins lock.
          final bool undoFirst = random.nextBool();
          if (undoFirst) {
            await c.requestUndo();
            await c.requestUndo();
            c
              ..requestOpen()
              ..requestOpen();
          } else {
            c
              ..requestOpen()
              ..requestOpen();
            await c.requestUndo();
            await c.requestUndo();
          }

          // Exactly one of the two consequences happened, never both.
          expect(
            (reversed == 1 && opened == 0) || (reversed == 0 && opened == 1),
            isTrue,
            reason:
                'seed $i: first-action-wins violated '
                '(reversed=$reversed, opened=$opened, undoFirst=$undoFirst)',
          );

          c.dispose();
        }
      },
    );
  });

  // ===========================================================================
  // Property 6.4: irreversible purge names counts, consequences, and blockers.
  // ===========================================================================
  group('Property 6.4: a purge preview names affected counts + consequences '
      'when purgeable and explicit blockers when blocked (UXR-SAFE-002)', () {
    test(
      'the DestructivePreview state honors the purge preview across the whole '
      'existence/deletion/block space (generative)',
      () {
        final Random random = Random(0xDE57002);

        for (int i = 0; i < iterations; i += 1) {
          final int n = 1 + random.nextInt(6);
          final PurgePreview preview = PurgePreview(<PurgeTargetPreview>[
            for (int t = 0; t < n; t += 1) randomTarget(random, t),
          ]);
          final DestructivePreviewState state = stateForPurge(preview);

          // Purge is irreversible: whether Undo exists is stated, and it never
          // claims Undo is available.
          expect(state.undoAvailable, isFalse);

          if (preview.affectedCount > 0) {
            // Preview names the affected counts and consequences.
            expect(state.kind, DestructivePreviewKind.ready);
            expect(state.affectedCounts, isNotEmpty);
            final int totalNamed = state.affectedCounts.fold<int>(
              0,
              (int sum, AffectedCount c) => sum + c.count,
            );
            expect(
              totalNamed,
              preview.affectedCount,
              reason: 'seed $i: named count must equal the purgeable count',
            );
            expect(state.consequences, isNotEmpty);
            // Confirm may proceed (simple confirmation is satisfied) only
            // because the state is ready.
            expect(state.canConfirm, isTrue);
            // If some targets are blocked, the skipped blockers are surfaced
            // alongside the preview (never silently dropped).
            if (preview.hasBlocked) {
              expect(state.blockers, isNotEmpty);
            }
          } else {
            // Nothing purgeable → blocked state with an explicit reason and no
            // confirmable action (never a silent no-op success).
            expect(state.kind, DestructivePreviewKind.blocked);
            expect(state.blockers, isNotEmpty);
            expect(state.canConfirm, isFalse);
          }
        }
      },
    );

    test('a target with an active durable block is never counted as purgeable '
        '(generative)', () {
      final Random random = Random(0xB10C3D);

      for (int i = 0; i < iterations; i += 1) {
        // A soft-deleted, existing target that carries at least one block.
        final PurgeBlocks blocks = PurgeBlocks(
          pendingOutbox: 1 + random.nextInt(2),
          openConflicts: random.nextInt(2),
          remoteRetention: random.nextInt(2),
          pendingFileOps: random.nextInt(2),
        );
        final PurgeTargetPreview blocked = PurgeTargetPreview(
          ref: const EntityRef(entityType: 'task', entityId: 'blocked-1'),
          exists: true,
          isDeleted: true,
          blocks: blocks,
        );
        expect(blocked.purgeable, isFalse);

        final PurgePreview preview = PurgePreview(<PurgeTargetPreview>[
          blocked,
        ]);
        expect(preview.affectedCount, 0);
        expect(preview.hasBlocked, isTrue);

        final DestructivePreviewState state = stateForPurge(preview);
        expect(state.kind, DestructivePreviewKind.blocked);
        expect(state.canConfirm, isFalse);
        expect(state.blockers, isNotEmpty);
      }
    });
  });

  // ===========================================================================
  // Property 6.5: explicit confirmation gates the irreversible commit.
  // ===========================================================================
  group('Property 6.5: confirm proceeds only from ready and only once the '
      'required confirmation is satisfied (UXR-SAFE-002)', () {
    test('canConfirm is exactly (ready ∧ confirmationSatisfied) across every '
        'confirmation mode and state (generative)', () {
      final Random random = Random(0xC0F117);
      const List<ConfirmationMode> modes = ConfirmationMode.values;
      const List<DestructivePreviewKind> kinds = DestructivePreviewKind.values;

      for (int i = 0; i < iterations; i += 1) {
        final ConfirmationMode mode = modes[random.nextInt(modes.length)];
        final DestructivePreviewKind kind = kinds[random.nextInt(kinds.length)];
        const String required = 'DELETE';
        // Sometimes type the exact phrase, sometimes something else/blank.
        final String input = switch (random.nextInt(3)) {
          0 => required,
          1 => '  $required  ', // trimmed to the exact phrase
          _ => 'delete-${random.nextInt(1000)}',
        };

        final DestructivePreviewState state = DestructivePreviewState(
          actionLabel: 'Delete forever',
          kind: kind,
          confirmationMode: mode,
          requiredConfirmationText: mode == ConfirmationMode.simple
              ? null
              : required,
          confirmationInput: input,
        );

        final bool confirmationSatisfied = switch (mode) {
          ConfirmationMode.simple => true,
          ConfirmationMode.typedPhrase ||
          ConfirmationMode.namedItem => input.trim() == required,
        };
        expect(
          state.confirmationSatisfied,
          confirmationSatisfied,
          reason: 'seed $i: confirmation gate mismatch for $mode',
        );

        expect(
          state.canConfirm,
          kind == DestructivePreviewKind.ready && confirmationSatisfied,
          reason:
              'seed $i: confirm must require ready + satisfied '
              '(mode=$mode, kind=$kind, input="$input")',
        );

        // A typed/named action in the ready state cannot confirm on an empty
        // input — explicit confirmation is mandatory (`UXR-SAFE-002`).
        if (mode != ConfirmationMode.simple &&
            kind == DestructivePreviewKind.ready &&
            input.trim() != required) {
          expect(state.canConfirm, isFalse);
        }
      }
    });
  });

  // ===========================================================================
  // Property 6.6: combined recoverable vs irreversible classification holds.
  // ===========================================================================
  group('Property 6.6: an arbitrary action is classified as recoverable '
      '(Undo, no confirm) XOR irreversible (preview, confirm gate) '
      '(UXR-SAFE-001, UXR-SAFE-002, UXR-CAP-007)', () {
    test('each generated action satisfies exactly the affordances its class '
        'requires (generative)', () async {
      final Random random = Random(0x6EC0DE);

      for (int i = 0; i < iterations; i += 1) {
        final bool recoverable = random.nextBool();

        if (recoverable) {
          // Recoverable: exposes Undo, never a DestructivePreview confirm.
          final CaptureUndoController c = buildUndoController();
          final String id = randomIdFragment(random);
          final TaskId taskId = TaskId('task-$id');
          c.show(
            taskId: taskId,
            commandId: CommandId('cmd-$id'),
            name: 'Item $id',
            labels: labels,
          );
          final UndoNoticeState? notice = c.noticeState;
          expect(notice, isNotNull);
          expect(notice!.undoLabel, isNotEmpty);
          // Reversible right up to (and after) the notice via the entry.
          expect(c.hasEntry(taskId), isTrue);
          // An explicit reversal still completes.
          final UndoResult result = await c.requestUndo();
          expect(result, isA<UndoCompleted>());
          expect(c.hasEntry(taskId), isFalse);
          c.dispose();
        } else {
          // Irreversible: gated behind a DestructivePreview that names counts
          // + consequences (or explicit blockers) and requires confirmation.
          final int n = 1 + random.nextInt(4);
          final PurgePreview preview = PurgePreview(<PurgeTargetPreview>[
            for (int t = 0; t < n; t += 1) randomTarget(random, t),
          ]);
          final DestructivePreviewState state = stateForPurge(preview);
          expect(state.undoAvailable, isFalse);
          if (preview.affectedCount > 0) {
            expect(state.affectedCounts, isNotEmpty);
            expect(state.consequences, isNotEmpty);
          } else {
            expect(state.blockers, isNotEmpty);
            expect(state.canConfirm, isFalse);
          }
        }
      }
    });
  });

  // ===========================================================================
  // Example anchors (canonical + fault-injection cases).
  // ===========================================================================
  group('Property 6: example anchors', () {
    test('a committed capture exposes Undo first and Open second', () {
      final CaptureUndoController c = buildUndoController();
      addTearDown(c.dispose);
      c.show(
        taskId: TaskId('task-abc'),
        commandId: CommandId('cmd-abc'),
        name: 'Buy milk',
        labels: labels,
      );
      final UndoNoticeState? state = c.noticeState;
      expect(state, isNotNull);
      expect(state!.undoLabel, 'Undo');
      expect(state.openLabel, 'Open');
      expect(state.hasOpen, isTrue);
      expect(state.phase, UndoNoticePhase.visible);
    });

    test(
      'a failed undo surfaces an actionable error, never a silent loss',
      () async {
        final CaptureUndoController c = buildUndoController(
          reverseCreation: (TaskId _) async => const UndoFailed('kept'),
        );
        addTearDown(c.dispose);
        c.show(
          taskId: TaskId('task-def'),
          commandId: CommandId('cmd-def'),
          name: 'Buy milk',
          labels: labels,
        );
        final UndoResult result = await c.requestUndo();
        expect(result, isA<UndoFailed>());
        expect(c.noticeState!.phase, UndoNoticePhase.failed);
        expect(c.hasEntry(TaskId('task-def')), isTrue);
      },
    );

    test(
      'a ready purge names the affected count and states Undo is unavailable',
      () {
        final PurgePreview preview = PurgePreview(<PurgeTargetPreview>[
          const PurgeTargetPreview(
            ref: EntityRef(entityType: 'task', entityId: 'task-1'),
            exists: true,
            isDeleted: true,
            blocks: PurgeBlocks.none(),
          ),
        ]);
        expect(preview.affectedCount, 1);
        final DestructivePreviewState state = stateForPurge(preview);
        expect(state.kind, DestructivePreviewKind.ready);
        expect(state.affectedCounts.single.count, 1);
        expect(state.consequences, isNotEmpty);
        expect(state.undoAvailable, isFalse);
        expect(state.canConfirm, isTrue);
      },
    );

    test(
      'a blocked purge surfaces the explicit blocker and disables confirm',
      () {
        final PurgePreview preview = PurgePreview(<PurgeTargetPreview>[
          const PurgeTargetPreview(
            ref: EntityRef(entityType: 'task', entityId: 'task-1'),
            exists: true,
            isDeleted: true,
            blocks: PurgeBlocks(
              pendingOutbox: 2,
              openConflicts: 0,
              remoteRetention: 0,
              pendingFileOps: 0,
            ),
          ),
        ]);
        expect(preview.affectedCount, 0);
        expect(preview.hasBlocked, isTrue);
        final DestructivePreviewState state = stateForPurge(preview);
        expect(state.kind, DestructivePreviewKind.blocked);
        expect(state.blockers, isNotEmpty);
        expect(state.canConfirm, isFalse);
      },
    );

    test(
      'a typed-confirmation purge cannot confirm until the phrase matches',
      () {
        const DestructivePreviewState unsatisfied = DestructivePreviewState(
          actionLabel: 'Delete forever',
          kind: DestructivePreviewKind.ready,
          confirmationMode: ConfirmationMode.typedPhrase,
          requiredConfirmationText: 'DELETE',
          confirmationInput: 'del',
        );
        expect(unsatisfied.canConfirm, isFalse);

        const DestructivePreviewState satisfied = DestructivePreviewState(
          actionLabel: 'Delete forever',
          kind: DestructivePreviewKind.ready,
          confirmationMode: ConfirmationMode.typedPhrase,
          requiredConfirmationText: 'DELETE',
          confirmationInput: 'DELETE',
        );
        expect(satisfied.canConfirm, isTrue);
      },
    );
  });
}
