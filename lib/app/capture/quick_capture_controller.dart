/// The Riverpod-managed controller behind the unified Quick Capture surface
/// (`UXR-CAP-002`, `UXR-CAP-003`, `UXR-CAP-004`, `UXR-CAP-005`, `UXR-CMP-002`;
/// design.md "Typed presentation interface").
///
/// This is the single *type* that owns Quick Capture presentation state,
/// replacing the two ad-hoc per-surface owners (the Today field and the global
/// dialog) that each duplicated a [TextEditingController]/[FocusNode]/failure
/// listener/error map over the legacy command provider (`BASE-005`,
/// `UXR-CAP-002`). One controller instance exists per open surface (keyed by
/// [QuickCaptureScope]); every instance owns and disposes its own title
/// controller/focus node, subscribes to the resolved [CreationAreaContext],
/// maps it to the immutable [QuickCaptureViewState], serializes duplicate
/// submits into a single-flight commit, and implements [QuickCaptureIntents].
/// Distinct instances are required because a dialog can open over the Today
/// inline field (via the command palette), which must not share one focus node.
///
/// The durable task-creation command is dispatched through the same wiring the
/// legacy `quickCaptureControllerProvider` uses ([taskCommandServiceProvider],
/// [activeProfileProvider], [quickCaptureAreaProvider],
/// [commandIdFactoryProvider], and a Today reload). The controller never
/// reports success before the local transaction commits, uses one command id
/// per submit, locks duplicate submits while committing, and ignores completion
/// after disposal except for durable application state (`UXR-CMP-002`).
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/capture_undo_providers.dart';
import 'package:forge/app/capture/creation_area_context_providers.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart'
    as contracts;
import 'package:forge/features/areas/application/life_area_query_service.dart';
import 'package:forge/features/areas/presentation/area_providers.dart';
import 'package:forge/features/home/presentation/home_providers.dart';
import 'package:forge/features/redesign/domain/creation_area_context.dart';
import 'package:forge/features/redesign/presentation/capture_timing.dart';
import 'package:forge/features/redesign/presentation/quick_capture_surface.dart';
import 'package:forge/features/tasks/application/task_command_service.dart';
import 'package:forge/features/tasks/application/task_commands.dart';

/// Which capture surface a controller instance backs (the family key). It also
/// selects batch behavior: the inline Today surface clears and refocuses on
/// commit for rapid batch entry instead of closing (`UXR-CAP-007`).
enum QuickCaptureScope {
  /// The desktop/medium+ modal dialog.
  dialog,

  /// The compact modal bottom sheet.
  bottomSheet,

  /// The inline Today surface (batch entry).
  inlineToday;

  /// Whether a commit clears + refocuses for batch entry instead of closing.
  bool get isBatch => this == QuickCaptureScope.inlineToday;

  /// The matching surface variant.
  QuickCaptureVariant get variant => switch (this) {
    QuickCaptureScope.dialog => QuickCaptureVariant.dialog,
    QuickCaptureScope.bottomSheet => QuickCaptureVariant.bottomSheet,
    QuickCaptureScope.inlineToday => QuickCaptureVariant.inlineToday,
  };
}

/// The already-localized messages the controller records into the shared view
/// state's error map (`UXR-CAP-005`, `UXR-LOC-002`).
///
/// The controller has no [BuildContext]; the host surface passes the localized
/// strings in via [QuickCaptureController.configureMessages] so the reusable
/// surface still receives already-localized error text.
@immutable
final class QuickCaptureMessages {
  const QuickCaptureMessages({
    required this.emptyTitle,
    required this.unavailable,
    required this.storageFailure,
    required this.unexpected,
  });

  /// A safe English fallback used before messages are configured.
  const QuickCaptureMessages.fallback()
    : emptyTitle = 'Enter a title to add a task.',
      unavailable = "Quick capture isn't available yet.",
      storageFailure =
          'Forge could not save locally. Your changes were not discarded.',
      unexpected = 'Forge could not complete that action. Try again.';

  /// Shown when an empty/whitespace title is submitted (`UXR-CAP-005`).
  final String emptyTitle;

  /// Shown when the capture path is not wired (no profile/area/command
  /// service).
  final String unavailable;

  /// Shown on a local storage failure; input is retained (`UXR-CAP-005`).
  final String storageFailure;

  /// Shown for any other unexpected failure.
  final String unexpected;

  /// Maps a stable [Failure] to the matching already-localized message.
  String forFailure(Failure failure) {
    return switch (failure.kind) {
      FailureKind.validation => emptyTitle,
      FailureKind.unavailableCapability => unavailable,
      FailureKind.storage => storageFailure,
      _ => unexpected,
    };
  }
}

/// Reads the application collaborators the controller needs. Extracted behind a
/// tiny seam so the controller can be unit-tested against fakes without a
/// widget tree.
@immutable
final class QuickCaptureDependencies {
  const QuickCaptureDependencies({
    required this.commands,
    required this.profile,
    required this.defaultArea,
    required this.commandId,
    required this.onCommitted,
    required this.reverseCreation,
    required this.openTask,
  });

  /// The durable task command surface, or null when not wired.
  final TaskCommandService? commands;

  /// The active local profile, or null when none is open.
  final ProfileId? profile;

  /// The default capture area used when no creation area resolves.
  final LifeAreaId? defaultArea;

  /// Produces one fresh command id per submit (`UXR-CMP-002`).
  final CommandId Function() commandId;

  /// Called after a durable commit so dependent projections (Today) refresh.
  final VoidCallback onCommitted;

  /// Reverses the creation of a task through the canonical superseding command
  /// (`UXR-CAP-007`, `UXR-CAP-009`).
  final Future<UndoResult> Function(TaskId taskId) reverseCreation;

  /// Opens the committed task's detail route (`UXR-CAP-009`).
  final void Function(TaskId taskId) openTask;
}

/// The per-surface Quick Capture controller. See the library doc comment for
/// the contract. It is a [ChangeNotifier]; hosts rebuild via a
/// [ListenableBuilder] on it and read [state].
final class QuickCaptureController extends ChangeNotifier
    implements QuickCaptureIntents {
  QuickCaptureController({
    required bool batchMode,
    required QuickCaptureDependencies Function() readDependencies,
    QuickCaptureMessages messages = const QuickCaptureMessages.fallback(),
    CreationAreaContext area = CreationAreaContext.personal,
    CaptureTiming? timing,
  }) : _batchMode = batchMode,
       _readDependencies = readDependencies,
       _messages = messages,
       _area = area,
       _timing = timing ?? CaptureTiming() {
    // UXR-CAP-010 / UXR-FND-004: usability timing starts when the surface is
    // visibly ready/focused. The controller owns the title focus node, so the
    // first focus edge for a capture is the "ready/focused" moment; committed
    // success ends the measurement (see `_dispatch`).
    titleFocusNode.addListener(_onTitleFocusChanged);
  }
  // ignore_for_file: prefer_initializing_formals

  final bool _batchMode;
  final QuickCaptureDependencies Function() _readDependencies;
  QuickCaptureMessages _messages;

  /// The capture timing recorder (ready/focused → committed success,
  /// `UXR-CAP-010`, `UXR-FND-004`).
  final CaptureTiming _timing;

  /// The controller-owned title controller. Received by the surface; never
  /// owned there (`UXR-CMP-001`).
  final TextEditingController titleController = TextEditingController();

  /// The controller-owned title focus node.
  final FocusNode titleFocusNode = FocusNode();

  CapturePhase _phase = CapturePhase.idle;
  bool _isImeComposing = false;
  Map<CaptureField, String> _errors = const <CaptureField, String>{};
  TaskId? _committedTaskId;
  CommandId? _committedCommandId;
  String? _committedTitle;
  CreationAreaContext _area;
  bool _disposed = false;

  // The single-flight submit lock (`UXR-CMP-002`).
  Future<contracts.CommitResult<TaskId>>? _inFlight;

  /// The title of the most recent committed capture, used to name success
  /// feedback and the persistent Undo-creation entry (`UXR-CAP-007`).
  String? get committedTitle => _committedTitle;

  /// The current immutable view state.
  QuickCaptureViewState get state => QuickCaptureViewState(
    title: titleController.text,
    isImeComposing: _isImeComposing,
    area: _area,
    due: const contracts.NoDueIntent(),
    phase: _phase,
    errors: _errors,
    // canSubmit gates only the single-flight lock; an empty title is still
    // submittable so it can fail inline (`UXR-CAP-005`).
    canSubmit: _phase != CapturePhase.committing,
    committedTaskId: _committedTaskId,
    committedCommandId: _committedCommandId,
  );

  void _emit() {
    if (_disposed) {
      return;
    }
    notifyListeners();
  }

  /// Updates the localized error messages (called by the host once context is
  /// available). Does not alter phase or input.
  void configureMessages(QuickCaptureMessages messages) {
    _messages = messages;
  }

  /// Seeds the title field from an external entry point (a supported mobile
  /// share intent) so the capture surface opens with the shared text prefilled
  /// (`UXR-CAP-001`; design.md "supported mobile share intent: prefilled
  /// preview through the same surface").
  ///
  /// This is presentation-only plumbing: it merely places the already-obtained
  /// shared text into the shared title field so the user can confirm/edit
  /// before committing. Obtaining the OS payload lives behind the existing
  /// plugin-free [InboundCapturePort] (`ShareIntentCapturePort`) and is guarded
  /// to supported platforms by the caller. It never dispatches a command, never
  /// touches storage/network/plugins, and is a no-op while a submit is in
  /// flight or once a non-empty title has already been typed, so it can never
  /// clobber user input.
  void prefillTitle(String value) {
    final String text = value.trim();
    if (text.isEmpty) {
      return;
    }
    if (_phase == CapturePhase.committing) {
      return;
    }
    // Do not overwrite text the user has already entered.
    if (titleController.text.trim().isNotEmpty) {
      return;
    }
    titleController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _phase = CapturePhase.composing;
    if (_errors.isNotEmpty) {
      _errors = const <CaptureField, String>{};
    }
    _emit();
  }

  /// Updates the resolved creation area (from the watched provider). Refreshes
  /// the chip without touching input or phase (`UXR-CTX-005`).
  void updateArea(CreationAreaContext area) {
    if (_area == area) {
      return;
    }
    _area = area;
    _emit();
  }

  /// The last measured capture duration (ready/focused → committed success), or
  /// null before the first committed capture (`UXR-CAP-010`, `UXR-FND-004`).
  Duration? get lastCaptureDuration => _timing.lastDuration;

  void _onTitleFocusChanged() {
    if (titleFocusNode.hasFocus) {
      // The surface is visibly ready/focused; arm the measurement. This is
      // idempotent within a capture, so refocusing does not restart it.
      _timing.markReady();
    }
  }

  /// Discards the transient capture draft (`UXR-CAP-006`): clears the title,
  /// resets to the calm idle phase, drops any inline errors, and disarms the
  /// timing measurement. Called only after the user explicitly chooses
  /// **Discard draft**; the global task capture draft is transient and is never
  /// placed in restoration.
  void discardDraft() {
    titleController.clear();
    _phase = CapturePhase.idle;
    _errors = const <CaptureField, String>{};
    _committedTaskId = null;
    _committedCommandId = null;
    _committedTitle = null;
    _timing.reset();
    _emit();
  }

  @override
  void dispose() {
    _disposed = true;
    titleFocusNode.removeListener(_onTitleFocusChanged);
    titleController.dispose();
    titleFocusNode.dispose();
    super.dispose();
  }

  // ---- QuickCaptureIntents -------------------------------------------------

  @override
  void titleChanged(String value, {required bool isImeComposing}) {
    if (titleController.text != value) {
      titleController.value = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      );
    }
    _isImeComposing = isImeComposing;
    // Any edit leaves a terminal phase and returns to the editing/composing
    // phase, clearing a stale inline error (`UXR-CAP-003`).
    if (_phase != CapturePhase.committing) {
      _phase = CapturePhase.composing;
      if (_errors.isNotEmpty) {
        _errors = const <CaptureField, String>{};
      }
    }
    _emit();
  }

  @override
  void areaSelected(LifeAreaId areaId) {
    // Selection is recorded by the host/session store; this hook keeps the
    // contract complete. The resolved-area provider re-emits and drives
    // [updateArea].
  }

  @override
  void dueIntentSelected(contracts.DueIntent value) {
    // Date remains unset unless invoked from an explicit date context
    // (`UXR-CAP-005`); the details flow (task 5.x) records the choice.
  }

  @override
  void detailsRequested() {
    // "Add details" expansion is delivered by the details flow (task 5.x); the
    // hook exists so the contract is complete.
  }

  @override
  Future<contracts.CommitResult<TaskId>> submit() {
    // Single-flight: a duplicate submit while committing returns the very same
    // in-flight future and dispatches nothing new (`UXR-CMP-002`,
    // `UXR-CAP-004`).
    final Future<contracts.CommitResult<TaskId>>? inFlight = _inFlight;
    if (inFlight != null) {
      return inFlight;
    }

    final String title = titleController.text.trim();
    // Empty/whitespace title fails inline without dispatching a command and
    // without engaging the lock (`UXR-CAP-004`, `UXR-CAP-005`). Input retained.
    if (title.isEmpty) {
      _phase = CapturePhase.validationFailure;
      _errors = <CaptureField, String>{
        CaptureField.title: _messages.emptyTitle,
      };
      _emit();
      return Future<contracts.CommitResult<TaskId>>.value(
        contracts.CommitValidationFailure<TaskId>(_messages.emptyTitle),
      );
    }

    final Future<contracts.CommitResult<TaskId>> future = _runSubmit(title);
    _inFlight = future;
    unawaited(future.whenComplete(() => _inFlight = null));
    return future;
  }

  @override
  Future<contracts.CommitResult<TaskId>> retry() {
    // A retry after a storage failure is a *new* attempt: the retained input is
    // re-submitted through the same single-flight path, which mints a fresh
    // command id (`UXR-CAP-010`, `UXR-SAFE-003`, `UXR-CMP-002`). Input is never
    // discarded, so `submit` re-runs against the retained title.
    return submit();
  }

  Future<contracts.CommitResult<TaskId>> _runSubmit(String title) async {
    final QuickCaptureDependencies deps = _readDependencies();
    final TaskCommandService? commands = deps.commands;
    final ProfileId? profile = deps.profile;
    // Precedence: the resolved creation area, else the default capture area.
    final LifeAreaId? area = _area.areaId ?? deps.defaultArea;
    if (commands == null || profile == null || area == null) {
      _phase = CapturePhase.storageFailure;
      _errors = <CaptureField, String>{
        CaptureField.general: _messages.unavailable,
      };
      _emit();
      return contracts.CommitFailure<TaskId>(_messages.unavailable);
    }

    // Engage the committing phase (the lock is held by [_inFlight]).
    _phase = CapturePhase.committing;
    _errors = const <CaptureField, String>{};
    _emit();

    return _dispatch(
      commands: commands,
      profile: profile,
      area: area,
      title: title,
      commandId: deps.commandId(),
      onCommitted: deps.onCommitted,
    );
  }

  Future<contracts.CommitResult<TaskId>> _dispatch({
    required TaskCommandService commands,
    required ProfileId profile,
    required LifeAreaId area,
    required String title,
    required CommandId commandId,
    required VoidCallback onCommitted,
  }) async {
    final Result<CommittedCommandResult> result = await commands.create(
      commandId: commandId,
      profileId: profile,
      input: CreateTaskInput(lifeAreaId: area, title: title),
    );

    return result.fold(
      success: (CommittedCommandResult committed) {
        final TaskId taskId = TaskId(
          _taskIdFromPayload(committed.resultPayload),
        );
        // Ignore completion after disposal except for the durable state, which
        // already committed inside `create` before this point (`UXR-CMP-002`).
        // The Today refresh reads through the (now-disposed) ref, so it is
        // skipped once disposed; the local write itself is unaffected.
        if (_disposed) {
          return contracts.CommitCommitted<TaskId>(taskId);
        }
        onCommitted();
        _committedTaskId = taskId;
        _committedCommandId = committed.commandId;
        // Capture the title before batch mode clears the field, so success
        // feedback can name the created task (`UXR-CAP-007`, `UXR-CAP-008`).
        _committedTitle = title;
        _phase = CapturePhase.committed;
        _errors = const <CaptureField, String>{};
        // UXR-CAP-010 / UXR-FND-004: end the usability measurement the instant
        // committed success is presented.
        _timing.markCommitted();
        if (_batchMode) {
          // Inline Today: clear and retain focus for batch entry
          // (`UXR-CAP-007`).
          titleController.clear();
          titleFocusNode.requestFocus();
        }
        _emit();
        return contracts.CommitCommitted<TaskId>(taskId);
      },
      failure: (Failure failure) {
        final String message = _messages.forFailure(failure);
        if (!_disposed) {
          _phase = failure.kind == FailureKind.validation
              ? CapturePhase.validationFailure
              : CapturePhase.storageFailure;
          final CaptureField field = failure.kind == FailureKind.validation
              ? CaptureField.title
              : CaptureField.general;
          _errors = <CaptureField, String>{field: message};
          _emit();
        }
        if (failure.kind == FailureKind.validation) {
          return contracts.CommitValidationFailure<TaskId>(message);
        }
        return contracts.CommitFailure<TaskId>(message);
      },
    );
  }

  @override
  Future<CancelResult> cancelRequested() async {
    // Unchanged capture closes immediately; a dirty draft needs confirmation
    // (`UXR-CAP-006`). Full Keep-editing/Discard handling is task 5.5.
    final bool dirty = titleController.text.trim().isNotEmpty;
    return dirty ? const CancelNeedsConfirmation() : const CancelClosed();
  }

  @override
  Future<UndoResult> undo(CommandId commandId) async {
    // Reverse the just-committed creation through the canonical superseding
    // command (`UXR-CAP-007`, `UXR-CAP-009`). Only the latest creation is
    // reversible from this surface; a mismatched/absent id is unavailable.
    final TaskId? taskId = _committedTaskId;
    if (taskId == null || _committedCommandId != commandId) {
      return const UndoUnavailable();
    }
    final UndoResult result = await _readDependencies().reverseCreation(taskId);
    if (!_disposed && result is UndoCompleted) {
      _committedTaskId = null;
      _committedCommandId = null;
      _emit();
    }
    return result;
  }

  @override
  void openCreated(TaskId taskId) {
    // Open the committed task's detail route (`UXR-CAP-009`).
    _readDependencies().openTask(taskId);
  }
}

/// The per-scope Quick Capture controller provider (`UXR-CAP-002`).
///
/// Auto-disposes when its surface is unmounted; each scope gets its own
/// instance so a dialog opened over the Today inline field never shares a focus
/// node. The controller reads its collaborators through the family's [Ref] and
/// tracks the live resolved creation area.
final quickCaptureControllerV2Provider = Provider.autoDispose
    .family<QuickCaptureController, QuickCaptureScope>((
      Ref ref,
      QuickCaptureScope scope,
    ) {
      final QuickCaptureController controller = QuickCaptureController(
        batchMode: scope.isBatch,
        area: ref.read(resolvedCreationAreaProvider),
        timing: ref.read(captureTimingProvider),
        readDependencies: () => QuickCaptureDependencies(
          commands: ref.read(taskCommandServiceProvider),
          profile: ref.read(activeProfileProvider),
          defaultArea: ref.read(quickCaptureAreaProvider),
          commandId: ref.read(commandIdFactoryProvider),
          onCommitted: () => ref.read(homeControllerProvider.notifier).reload(),
          reverseCreation: (TaskId taskId) =>
              ref.read(captureReverseCreationProvider)(taskId),
          openTask: (TaskId taskId) => ref
              .read(captureUndoControllerProvider)
              .navigateToTask
              ?.call(taskId),
        ),
      );
      // Keep the resolved-area chip live.
      ref.listen<CreationAreaContext>(resolvedCreationAreaProvider, (
        CreationAreaContext? previous,
        CreationAreaContext next,
      ) {
        controller.updateArea(next);
      });
      ref.onDispose(controller.dispose);
      return controller;
    });

/// The already-localized display name of the currently resolved creation area,
/// or `null` when the area is the Personal fallback / not found (`UXR-CTX-005`).
final Provider<String?> quickCaptureResolvedAreaNameProvider =
    Provider<String?>((Ref ref) {
      final CreationAreaContext area = ref.watch(resolvedCreationAreaProvider);
      final LifeAreaId? areaId = area.areaId;
      if (!area.hasResolvedArea || areaId == null) {
        return null;
      }
      final List<LifeAreaSummary> areas =
          ref.watch(lifeAreaListProvider).asData?.value ??
          const <LifeAreaSummary>[];
      for (final LifeAreaSummary summary in areas) {
        if (summary.id.value == areaId.value) {
          return summary.name;
        }
      }
      return null;
    });

/// Extracts the generated task id from a create-command result payload,
/// falling back to a placeholder that still satisfies the [TaskId] format when
/// no payload is available.
String _taskIdFromPayload(String? payload) {
  if (payload == null || payload.isEmpty) {
    return 'task-unknown';
  }
  final Object? decoded = jsonDecode(payload);
  if (decoded is Map<String, Object?> && decoded['id'] is String) {
    final String id = decoded['id']! as String;
    if (id.isNotEmpty) {
      return id;
    }
  }
  return 'task-unknown';
}
