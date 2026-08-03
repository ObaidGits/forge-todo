/// Riverpod seams for Quick Capture success feedback (`UXR-CAP-007`,
/// `UXR-CAP-008`, `UXR-CAP-009`).
///
/// These wire the presentation-only [CaptureUndoController] to the durable
/// world: the canonical superseding command that reverses a just-created task
/// (a soft-delete through the shared [DeletionService]) and a Today refresh.
/// The deletion kernel is exposed behind a feature-local seam so the redesign
/// capture layer never imports another feature's presentation; the composition
/// root binds it to the same kernel the tasks feature uses.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/infrastructure/database/deletion/deletion_service.dart';
import 'package:forge/app/infrastructure/database/deletion/purge_preview.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/redesign/presentation/capture_undo_controller.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';

/// The soft-delete / restore kernel used to reverse a just-created task. Null
/// until wired by the composition root (bound to the same [DeletionService]
/// the tasks feature uses).
final Provider<DeletionService?> captureDeletionServiceProvider =
    Provider<DeletionService?>((Ref ref) => null);

/// The canonical superseding command that reverses a creation: it soft-deletes
/// the just-created task (idempotent for an already-deleted row) and refreshes
/// Today. Returns [UndoUnavailable] when the capture path is not wired
/// (`UXR-CAP-007`, `UXR-CAP-009`).
final Provider<ReverseCreation> captureReverseCreationProvider =
    Provider<ReverseCreation>((Ref ref) {
      return (TaskId taskId) async {
        final DeletionService? deletion = ref.read(
          captureDeletionServiceProvider,
        );
        final ProfileId? profile = ref.read(activeProfileProvider);
        if (deletion == null || profile == null) {
          return const UndoUnavailable();
        }
        final CommandId commandId = ref.read(commandIdFactoryProvider)();
        final String payload = jsonEncode(<String, Object?>{
          'op': 'task.soft_delete',
          'ids': <String>[taskId.value],
        });
        final Result<CommittedCommandResult> result = await deletion.softDelete(
          command: DurableCommand(
            profileId: profile,
            commandId: commandId,
            commandType: 'task.soft_delete',
            schemaVersion: 1,
            requestHash: _stableHash(payload),
            canonicalPayload: payload,
          ),
          ref: EntityRef(entityType: 'task', entityId: taskId.value),
        );
        return result.fold(
          success: (CommittedCommandResult _) {
            ref.read(homeControllerProvider.notifier).reload();
            return const UndoCompleted();
          },
          failure: (Failure _) => const UndoFailed(''),
        );
      };
    });

/// The app-scoped capture success-feedback orchestrator (`UXR-CAP-007`). One
/// instance owns the single transient notice, its 8 s countdown, first-action
/// atomicity, and the persistent Undo-creation registry.
final Provider<CaptureUndoController> captureUndoControllerProvider =
    Provider<CaptureUndoController>((Ref ref) {
      final CaptureUndoController controller = CaptureUndoController(
        reverseCreation: ref.read(captureReverseCreationProvider),
      );
      ref.onDispose(controller.dispose);
      return controller;
    });

/// A compact, deterministic FNV-1a fingerprint binding a command's receipt to
/// its request (R-GEN-005). Not a security primitive; each command already
/// carries a fresh id, so this only guards an accidental same-id replay with a
/// different payload.
String _stableHash(String input) {
  const int prime = 0x100000001b3;
  int hash = 0xcbf29ce484222325;
  for (final int unit in utf8.encode(input)) {
    hash = (hash ^ unit) * prime;
    hash &= 0xffffffffffffffff;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}
