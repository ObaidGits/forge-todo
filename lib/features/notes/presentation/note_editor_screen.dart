import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/app/infrastructure/database/command/command_write.dart';
import 'package:forge/app/navigation/forge_navigation_safety.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/components/relationship_inspector_scaffold.dart';
import 'package:forge/core/ui/components/status_indicator.dart';
import 'package:forge/core/ui/feedback_timing_constants.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/application/note_commands.dart';
import 'package:forge/features/notes/application/note_draft_journal.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_repository.dart';
import 'package:forge/features/notes/presentation/attachment_section.dart';
import 'package:forge/features/notes/presentation/markdown_editing.dart';
import 'package:forge/features/notes/presentation/note_labels.dart';
import 'package:forge/features/notes/presentation/note_link_section.dart';
import 'package:forge/features/notes/presentation/note_options_sheet.dart';
import 'package:forge/features/notes/presentation/note_providers.dart';
import 'package:forge/features/notes/presentation/widgets/markdown_preview.dart';
import 'package:forge/features/notes/presentation/widgets/markdown_toolbar.dart';
import 'package:forge/features/notes/presentation/wiki_disambiguation_picker.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// The accessible, adaptive Markdown editor + preview for a single note
/// migrated to the Forge Foundry composed anatomy (`UXR-SCR-005`,
/// `UXR-STA-001`, `UXR-SAFE-003`; `[preserves: R-NOTE-001, R-NOTE-005,
/// R-SEC-005]`).
///
/// The editor composes the title, the Markdown body + accessible toolbar, the
/// edit/preview toggle, a **quiet** local save-status progression
/// (`clean → dirty → journaling → saved`) via [StatusIndicator], a conflict
/// banner that preserves both copies, and the release-applicable
/// backlink/attachment controls (preserved unchanged in Tranche A). The
/// route/controller owns the text/focus controllers and the encrypted
/// draft-journal bridge.
///
/// Safety contract:
///  * Routine save churn is quiet — the `clean`/`dirty`/`journaling`/`saved`
///    statuses never enter a live region (`UXR-SCR-005`, `UXR-FBK-001`).
///  * A save/journal failure retains all input and exposes Retry; success is
///    never reported falsely (`UXR-SAFE-003`).
///  * A save conflict preserves the local, remote, and base copies and offers
///    resolution without overwriting either (`UXR-SCR-005`, `UXR-SAFE-003`).
///  * Back with unjournaled edits offers Keep editing / Discard via
///    [ForgeDirtyDraftGuard]; Escape never discards (`UXR-SCR-005`,
///    `UXR-IA-006`).
final class NoteEditorScreen extends ConsumerWidget {
  const NoteEditorScreen({required this.noteId, super.key});

  final String noteId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    if (!ref.watch(notesConfiguredProvider)) {
      return _NotFound(message: l10n.notesUnavailable);
    }
    final AsyncValue<Note?> note = ref.watch(noteDetailProvider(noteId));
    return note.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (Object error, _) => Center(child: Text(l10n.errorUnexpected)),
      data: (Note? value) {
        if (value == null) {
          return _NotFound(message: l10n.noteNotFound);
        }
        return _NoteEditorBody(
          key: ValueKey<String>(value.id.value),
          note: value,
        );
      },
    );
  }
}

enum _Mode { edit, preview }

/// The quiet local save-status progression the [MarkdownEditor] contract
/// defines (`clean → dirty → journaling → saved`), plus the two non-routine
/// states that break the silence: `conflict` and `failure`.
enum _EditorStatus { saved, dirty, journaling, conflict, failure }

final class _NoteEditorBody extends ConsumerStatefulWidget {
  const _NoteEditorBody({required this.note, super.key});

  final Note note;

  @override
  ConsumerState<_NoteEditorBody> createState() => _NoteEditorBodyState();
}

class _NoteEditorBodyState extends ConsumerState<_NoteEditorBody>
    with WidgetsBindingObserver {
  late final TextEditingController _title;
  late final TextEditingController _body;
  final FocusNode _bodyFocus = FocusNode();

  _Mode _mode = _Mode.edit;
  bool _saving = false;
  bool _dirty = false;
  bool _saveFailed = false;
  bool _conflict = false;
  bool _discarded = false;
  String? _remoteBody;
  int _baseRevision = 1;
  Timer? _debounceTimer;

  // Provider values captured for safe use in dispose(), where `ref` is unsafe
  // (Riverpod forbids reading providers after the element is deactivated).
  NoteDraftJournal? _journal;
  ProfileId? _profile;
  // The initial value is immediately replaced in build() by the provider-driven
  // debounce; it references the shared domain constant rather than an inline
  // literal (`UXR-TKN-001`, `UXR-FBK-001`).
  Duration _debounceDuration = kAutosaveDebounce;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _title = TextEditingController(text: widget.note.title);
    _body = TextEditingController(text: widget.note.body);
    _baseRevision = widget.note.revision;
    _title.addListener(_onEditorChanged);
    _body.addListener(_onBodyChanged);
    // Offer crash/restart recovery once the first frame is up (R-NOTE-005).
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeOfferRecovery());
  }

  @override
  void didUpdateWidget(_NoteEditorBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The canonical note changed underneath the open editor. When the editor
    // holds diverging local edits this is a conflict: keep both copies and let
    // the user resolve without overwriting either (`UXR-SCR-005`,
    // `UXR-SAFE-003`). Otherwise silently adopt the new base revision.
    final int incoming = widget.note.revision;
    if (incoming > _baseRevision) {
      final bool diverges = _dirty && widget.note.body != _body.text;
      setState(() {
        if (diverges) {
          _conflict = true;
          _remoteBody = widget.note.body;
        } else {
          _baseRevision = incoming;
        }
      });
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    // Flush any pending edit to the durable draft journal on navigation away
    // (R-NOTE-005) unless the user explicitly discarded. Fire-and-forget: the
    // write is a local transaction. Uses the captured fields because `ref` is
    // unsafe once the element is deactivated.
    if (!_discarded) {
      _flushDraft();
    }
    WidgetsBinding.instance.removeObserver(this);
    _title.removeListener(_onEditorChanged);
    _body.removeListener(_onBodyChanged);
    _title.dispose();
    _body.dispose();
    _bodyFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // On background, flush and mark the draft as the authoritative unsaved copy
    // so editor memory can be discarded safely (R-NOTE-005).
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _flushDraft(markAwaitingRecovery: true);
    }
  }

  _EditorStatus get _status {
    if (_conflict) {
      return _EditorStatus.conflict;
    }
    if (_saveFailed) {
      return _EditorStatus.failure;
    }
    if (_saving) {
      return _EditorStatus.journaling;
    }
    if (_dirty) {
      return _EditorStatus.dirty;
    }
    return _EditorStatus.saved;
  }

  void _onBodyChanged() {
    _onEditorChanged();
  }

  void _onEditorChanged() {
    if (!_dirty || _saveFailed) {
      setState(() {
        _dirty = true;
        _saveFailed = false;
      });
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDuration, _flushDraft);
  }

  void _flushDraft({bool markAwaitingRecovery = false}) {
    if (!_dirty || _discarded) {
      return;
    }
    final NoteDraftJournal? journal = _journal;
    final ProfileId? profile = _profile;
    if (journal == null || profile == null) {
      return;
    }
    unawaited(
      journal.save(
        profileId: profile,
        noteId: widget.note.id,
        baseRevision: _baseRevision,
        title: _title.text,
        body: _body.text,
        markAwaitingRecovery: markAwaitingRecovery,
      ),
    );
  }

  /// Discards the transient unsaved draft when the user explicitly chooses to
  /// leave (via [ForgeDirtyDraftGuard]). Never called by Escape (`UXR-SCR-005`).
  void _discardDraft() {
    _discarded = true;
    _debounceTimer?.cancel();
    final NoteDraftJournal? journal = _journal;
    final ProfileId? profile = _profile;
    if (journal != null && profile != null) {
      unawaited(journal.discard(profileId: profile, noteId: widget.note.id));
    }
  }

  Future<void> _maybeOfferRecovery() async {
    final NoteDraftJournal? journal = ref.read(notesDraftJournalProvider);
    final ProfileId? profile = ref.read(notesProfileProvider);
    if (journal == null || profile == null || !mounted) {
      return;
    }
    final draft = await journal.load(
      profileId: profile,
      noteId: widget.note.id,
    );
    if (!mounted ||
        draft == null ||
        (draft.body == _body.text && draft.title == _title.text)) {
      return;
    }
    final AppLocalizations l10n = context.l10n;
    final bool? recover = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(l10n.noteRecoveryTitle),
        content: Text(l10n.noteRecoveryBody),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.noteRecoveryDiscard),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.noteRecoveryRestore),
          ),
        ],
      ),
    );
    if (!mounted) {
      return;
    }
    if (recover ?? false) {
      if (draft.title.isNotEmpty) {
        _title.text = draft.title;
      }
      _body.text = draft.body;
      setState(() => _dirty = true);
    } else {
      await journal.discard(profileId: profile, noteId: widget.note.id);
    }
  }

  Future<void> _save() async {
    final AppLocalizations l10n = context.l10n;
    final commands = ref.read(notesCommandServiceProvider);
    final ProfileId? profile = ref.read(notesProfileProvider);
    if (commands == null || profile == null) {
      setState(() => _saveFailed = true);
      _showMessage(NoteLabels.failure(l10n, 'notes.unavailable'));
      return;
    }
    if (_title.text.trim().isEmpty) {
      // Validation failure: retain input, identify the field, no false success
      // and no command dispatched (`UXR-SAFE-003`).
      _showMessage(l10n.noteTitleRequired);
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    _debounceTimer?.cancel();
    final Result<CommittedCommandResult> result = await commands.update(
      commandId: ref.read(notesCommandIdFactoryProvider)(),
      profileId: profile,
      noteId: widget.note.id,
      input: UpdateNoteInput(title: _title.text.trim(), body: _body.text),
    );
    if (!mounted) {
      return;
    }
    switch (result) {
      case Success<CommittedCommandResult>():
        // A successful save removes the draft and advances the base revision so
        // subsequent autosaves pin the new exact base (R-NOTE-005). The
        // conflict, if any, is now resolved in favor of the committed copy.
        setState(() {
          _saving = false;
          _dirty = false;
          _saveFailed = false;
          _conflict = false;
          _remoteBody = null;
          _baseRevision += 1;
        });
        ref.invalidate(noteDetailProvider(widget.note.id.value));
        ref.invalidate(noteListProvider);
      case Failed<CommittedCommandResult>(failure: final Failure failure):
        // A save conflict preserves both copies and offers resolution without
        // overwriting either (`UXR-SCR-005`, `UXR-SAFE-003`). Any other
        // storage/validation failure retains the text and exposes Retry; a
        // failure never reports false success (`UXR-SAFE-003`).
        setState(() {
          _saving = false;
          if (failure.kind == FailureKind.conflict) {
            _conflict = true;
            _remoteBody = widget.note.body;
          } else {
            _saveFailed = true;
          }
        });
    }
  }

  void _applyCommand(MarkdownCommand command) {
    final AppLocalizations l10n = context.l10n;
    if (command == MarkdownCommand.link) {
      unawaited(_promptLink(l10n));
      return;
    }
    final MarkdownEditState next = MarkdownEditing.apply(
      command,
      MarkdownEditState.fromValue(_body.value),
    );
    _body.value = next.toValue();
    _bodyFocus.requestFocus();
  }

  Future<void> _promptLink(AppLocalizations l10n) async {
    final MarkdownEditState before = MarkdownEditState.fromValue(_body.value);
    final String? url = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const _LinkUrlDialog(),
    );
    if (!mounted || url == null) {
      return;
    }
    final MarkdownEditState next = MarkdownEditing.apply(
      MarkdownCommand.link,
      before,
      linkUrl: url.trim(),
    );
    _body.value = next.toValue();
    _bodyFocus.requestFocus();
  }

  /// Resolves a `[[wiki-link]]` tap deterministically (R-NOTE-003):
  /// exactly one live candidate navigates directly with no prompt; more than
  /// one opens the [showWikiDisambiguationPicker] so the user chooses; none
  /// offers to create a matching note. Dismissing the picker or declining the
  /// create offer leaves the note content unchanged.
  Future<void> _openWikiLink(String target) async {
    final NoteRepository? repo = ref.read(notesRepositoryProvider);
    final ProfileId? profile = ref.read(notesProfileProvider);
    if (repo == null || profile == null) {
      return;
    }
    final List<Note> matches = await repo.findByNormalizedTitle(
      profile,
      target,
    );
    if (!mounted) {
      return;
    }
    if (matches.length == 1) {
      unawaited(context.push('/notes/${matches.single.id.value}'));
      return;
    }
    if (matches.isEmpty) {
      await _offerCreateForWikiLink(target);
      return;
    }
    final NoteId? chosen = await showWikiDisambiguationPicker(
      context,
      target: target,
      candidates: matches,
    );
    // A null result is a dismissal: navigate to nothing, change nothing.
    if (!mounted || chosen == null) {
      return;
    }
    unawaited(context.push('/notes/${chosen.value}'));
  }

  /// Offers to create a note titled [target] when the wiki-link matches no live
  /// note (R-NOTE-003, Requirement 4.6/4.7). Declining leaves the content
  /// unchanged and shows a "no match" indication.
  Future<void> _offerCreateForWikiLink(String target) async {
    final AppLocalizations l10n = context.l10n;
    final String title = target.trim();
    final bool? create = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(l10n.noteWikiLinkCreateTitle),
        content: Text(l10n.noteWikiLinkCreateBody(title)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.dialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.noteWikiLinkCreate),
          ),
        ],
      ),
    );
    if (!mounted) {
      return;
    }
    if (!(create ?? false)) {
      // Declined: indicate no match, leave the note content untouched.
      _showMessage(l10n.noteWikiLinkUnresolved(title));
      return;
    }
    final String? createdId = await ref
        .read(noteActionsProvider.notifier)
        .create(title: title);
    if (!mounted) {
      return;
    }
    if (createdId == null) {
      _showMessage(l10n.noteWikiLinkUnresolved(title));
      return;
    }
    unawaited(context.push('/notes/$createdId'));
  }

  Future<void> _openExternalLink(String href) async {
    final AppLocalizations l10n = context.l10n;
    final UriPolicy policy = ref.read(notesUriPolicyProvider);
    final Uri uri;
    try {
      uri = Uri.parse(href);
    } on FormatException {
      _showMessage(l10n.noteLinkBlocked);
      return;
    }
    // The tap is user-initiated; the policy still enforces scheme/host allowlist
    // (R-SEC-005). External links never open without passing the allowlist.
    final UriPolicyDecision decision = policy.evaluateOutbound(
      uri,
      userInitiated: true,
    );
    if (!decision.allowed || decision.canonicalUri == null) {
      _showMessage(l10n.noteLinkBlocked);
      return;
    }
    final bool confirmed = await _confirmExternal(l10n, decision.canonicalUri!);
    if (!confirmed || !mounted) {
      return;
    }
    final launcher = ref.read(notesLinkLauncherProvider);
    final bool opened = await launcher(decision.canonicalUri!);
    if (!mounted) {
      return;
    }
    if (!opened) {
      _showMessage(l10n.noteLinkOpenFailed);
    }
  }

  Future<bool> _confirmExternal(AppLocalizations l10n, Uri uri) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(l10n.noteLinkOpenTitle),
        content: Text(l10n.noteLinkOpenBody(uri.host)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.dialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.noteLinkOpen),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// A blocked / unresolved / failed editor outcome.
  ///
  /// Blocking tier: every caller reports something that could not be done (a
  /// missing title, an unresolved wiki link, a blocked or failed link open), so
  /// the message must not disappear while it is being read.
  void _showMessage(String message) =>
      showForgeMessage(context, message, tier: ForgeMessageTier.blocking);

  /// Shows the other (remote) version's content in a read-only dialog. This is
  /// an explicit user action that never overwrites the local editor buffer
  /// (`UXR-SCR-005`, `UXR-SAFE-003`).
  Future<void> _viewOtherVersion() async {
    final AppLocalizations l10n = context.l10n;
    final String other = _remoteBody ?? widget.note.body;
    await showDialog<void>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(l10n.noteConflictOtherTitle),
        content: SingleChildScrollView(
          child: SelectableText(other.isEmpty ? l10n.notePreviewEmpty : other),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.noteConflictClose),
          ),
        ],
      ),
    );
  }

  /// Keeps the local edits and clears the conflict by adopting the new base
  /// revision, so a subsequent explicit Save is based on the latest revision.
  /// Neither copy is overwritten until the user saves (`UXR-SCR-005`).
  void _keepMyVersion() {
    setState(() {
      _conflict = false;
      _remoteBody = null;
      _baseRevision = widget.note.revision;
    });
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    // Capture provider values for safe use from dispose()/timers.
    _journal = ref.watch(notesDraftJournalProvider);
    _profile = ref.watch(notesProfileProvider);
    _debounceDuration = ref.watch(notesAutosaveDebounceProvider);

    // Back with unjournaled edits offers Keep editing / Discard; Escape never
    // discards (`UXR-SCR-005`, `UXR-IA-006`). The guard mediates navigation
    // only; discarding drops the transient draft via [_discardDraft].
    return ForgeDirtyDraftGuard(
      isDirty: _dirty,
      onDiscard: _discardDraft,
      child: RelationshipInspectorScaffold(
        selectedId: widget.note.id.value,
        inspectorLabel: l10n.noteRelationshipsInspector,
        inspector: (BuildContext context) =>
            _relationshipInspector(context, l10n),
        content: (BuildContext context, bool inspectorVisible) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                ForgeSpacing.md,
                ForgeSpacing.sm,
                ForgeSpacing.md,
                0,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      controller: _title,
                      textInputAction: TextInputAction.done,
                      style: theme.textTheme.titleLarge,
                      decoration: InputDecoration(
                        labelText: l10n.noteTitleLabel,
                        border: InputBorder.none,
                      ),
                      onChanged: (_) {
                        if (!_dirty || _saveFailed) {
                          setState(() {
                            _dirty = true;
                            _saveFailed = false;
                          });
                        }
                        _debounceTimer?.cancel();
                        _debounceTimer = Timer(_debounceDuration, _flushDraft);
                      },
                    ),
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  // One entry point for everything that is not writing: links,
                  // files and the formatting toggle. Replaces a link button, an
                  // attachment section, a sync notice and a toolbar that together
                  // had pushed the text field into the bottom third of a phone.
                  IconButton(
                    key: const Key('note-options-open'),
                    onPressed: () => unawaited(
                      showNoteOptionsSheet(
                        context,
                        noteId: widget.note.id.value,
                      ),
                    ),
                    icon: const Icon(Icons.tune),
                    tooltip: l10n.noteOptionsButton,
                  ),
                  const SizedBox(width: ForgeSpacing.xs),
                  FilledButton.icon(
                    onPressed: _saving ? null : _save,
                    icon: _saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined),
                    label: Text(l10n.noteEditorSave),
                  ),
                ],
              ),
            ),
            if (_conflict)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  ForgeSpacing.md,
                  ForgeSpacing.xs,
                  ForgeSpacing.md,
                  0,
                ),
                child: _ConflictBanner(
                  onKeepMine: _keepMyVersion,
                  onViewOther: () => unawaited(_viewOtherVersion()),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.md),
              child: Row(
                children: <Widget>[
                  Flexible(child: _statusIndicator(context, l10n)),
                  const SizedBox(width: ForgeSpacing.sm),
                  // Icon-only. The labelled segmented button cost a full row of
                  // height on every note to switch between two states the icons
                  // already say.
                  IconButton(
                    key: const Key('note-mode-toggle'),
                    tooltip: _mode == _Mode.edit
                        ? l10n.notePreviewTab
                        : l10n.noteEditTab,
                    isSelected: _mode == _Mode.preview,
                    icon: const Icon(Icons.visibility_outlined),
                    selectedIcon: const Icon(Icons.edit_outlined),
                    onPressed: () {
                      // Leaving edit mode flushes the current draft (R-NOTE-005).
                      _flushDraft();
                      setState(
                        () => _mode = _mode == _Mode.edit
                            ? _Mode.preview
                            : _Mode.edit,
                      );
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: ForgeSpacing.xs),
            // Attachments and links are NOT inline any more. They live in the
            // options sheet below `large`, so the editor body is writing and
            // nothing else. At `large` there is room for the inspector, and it
            // still shows them beside the editor rather than over it.
            Expanded(
              child: _mode == _Mode.edit
                  ? _buildEditor(context, l10n)
                  : MarkdownPreview(
                      body: _body.text,
                      onWikiLink: _openWikiLink,
                      onExternalLink: _openExternalLink,
                      largeDocumentNotice: l10n.noteLargeDocumentNotice,
                      emptyPlaceholder: l10n.notePreviewEmpty,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// The relationship inspector shown at `large`: the note's linked items and
  /// its local attachment controls, surfaced beside the editor via the shared
  /// [RelationshipInspectorScaffold]/`PaneHost` pattern (`UXR-SCR-005`,
  /// `UXR-SHL-005`). Below `large` these render inline in the editor body, so a
  /// relationship is never presented twice. It is presentation-only and reuses
  /// the same note-link/attachment providers as the inline controls.
  Widget _relationshipInspector(BuildContext context, AppLocalizations l10n) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        NoteLinkSection(noteId: widget.note.id.value),
        const SizedBox(height: ForgeSpacing.md),
        _AttachmentSyncNotice(),
        AttachmentSection(noteId: widget.note.id.value),
      ],
    );
  }

  /// The quiet save-status chip driven by the [MarkdownEditor] status
  /// progression. Routine states (`saved`/`dirty`/`journaling`) use the
  /// silent [StatusKind.localSaved]/[StatusKind.pending] chips; only the
  /// non-routine `conflict` and `failure` states announce and expose an action
  /// (`UXR-SCR-005`, `UXR-FBK-001`, `UXR-SAFE-003`).
  Widget _statusIndicator(BuildContext context, AppLocalizations l10n) {
    final StatusIndicatorViewState state = switch (_status) {
      _EditorStatus.saved => StatusIndicatorViewState(
        kind: StatusKind.localSaved,
        label: l10n.noteStatusSavedLabel,
      ),
      _EditorStatus.dirty => StatusIndicatorViewState(
        kind: StatusKind.pending,
        label: l10n.noteStatusUnsavedLabel,
      ),
      _EditorStatus.journaling => StatusIndicatorViewState(
        kind: StatusKind.pending,
        label: l10n.noteStatusSavingLabel,
      ),
      _EditorStatus.conflict => StatusIndicatorViewState(
        kind: StatusKind.conflict,
        label: l10n.noteStatusConflictLabel,
        detailActionLabel: l10n.noteStatusResolveAction,
      ),
      _EditorStatus.failure => StatusIndicatorViewState(
        kind: StatusKind.syncError,
        label: l10n.noteStatusFailureLabel,
        detailActionLabel: l10n.actionRetry,
      ),
    };
    return StatusIndicator(
      state: state,
      intents: _EditorStatusIntents(
        onResolve: _viewOtherVersion,
        onRetry: _save,
      ),
    );
  }

  Widget _buildEditor(BuildContext context, AppLocalizations l10n) {
    // Whether the user asked for formatting tools. Read here so flipping the
    // toggle in the options sheet rebuilds the editor immediately.
    final bool advanced = ref.watch(advancedNoteFormattingProvider);
    // On a phone the keyboard already takes half the screen, so the body field
    // drops its outline box and floating label: a note body needs no label to be
    // recognisable, and the border plus label cost two lines of writing space for
    // nothing. The hint still explains the empty field.
    final bool isCompact =
        MediaQuery.sizeOf(context).width < ForgeBreakpoints.compact;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        for (final MapEntry<ShortcutActivator, MarkdownCommand> entry
            in MarkdownShortcuts.bindings().entries)
          entry.key: () => _applyCommand(entry.value),
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // The toolbar appears only when the user asked for formatting tools.
          // A plain page is the right default for a note: the buttons cost a row
          // of height on every screen to offer syntax most notes never use, and
          // Markdown still works when typed by hand either way.
          if (advanced) ...<Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: ForgeSpacing.xs),
              child: MarkdownToolbar(
                onCommand: _applyCommand,
                // Compact keeps four primaries inline and moves the rest into an
                // overflow menu. Seven 48 dp buttons need 336 dp, so on a 360 dp
                // screen the row scrolled horizontally with no visible
                // affordance — the hidden commands were undiscoverable.
                compact: isCompact,
              ),
            ),
            const Divider(height: 1),
          ],
          Expanded(
            child: Padding(
              padding: EdgeInsets.all(
                isCompact ? ForgeSpacing.sm : ForgeSpacing.md,
              ),
              child: TextField(
                controller: _body,
                focusNode: _bodyFocus,
                maxLines: null,
                expands: true,
                textAlignVertical: TextAlignVertical.top,
                keyboardType: TextInputType.multiline,
                decoration: InputDecoration(
                  labelText: isCompact ? null : l10n.noteBodyLabel,
                  hintText: advanced ? l10n.noteBodyHint : l10n.noteWriteHint,
                  alignLabelWithHint: true,
                  border: isCompact
                      ? InputBorder.none
                      : const OutlineInputBorder(),
                  isCollapsed: isCompact,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The editor conflict banner: it names the conflict, states both copies are
/// kept, and offers non-overwriting resolution actions (`UXR-SCR-005`,
/// `UXR-SAFE-003`). Icon + text + shape carry the meaning (never color alone).
final class _ConflictBanner extends StatelessWidget {
  const _ConflictBanner({required this.onKeepMine, required this.onViewOther});

  final VoidCallback onKeepMine;
  final VoidCallback onViewOther;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final bool highContrast = MediaQuery.highContrastOf(context);
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(theme.colorScheme)
        : null;
    return Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: semantic.warningContainer,
          borderRadius: BorderRadius.circular(ForgeNoticeTokens.radius),
          border: outline == null
              ? null
              : Border.all(color: outline.color, width: outline.width),
        ),
        child: Padding(
          padding: const EdgeInsets.all(ForgeSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Row(
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      Icons.merge_type_outlined,
                      color: semantic.onWarningContainer,
                    ),
                  ),
                  const SizedBox(width: ForgeSpacing.sm),
                  Expanded(
                    child: Text(
                      l10n.noteConflictTitle,
                      style: theme.textTheme.titleSmall?.copyWith(
                        color: semantic.onWarningContainer,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ForgeSpacing.xs),
              Text(
                l10n.noteConflictBody,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: semantic.onWarningContainer,
                ),
              ),
              const SizedBox(height: ForgeSpacing.xs),
              Wrap(
                spacing: ForgeSpacing.sm,
                runSpacing: ForgeSpacing.xs,
                children: <Widget>[
                  TextButton(
                    onPressed: onViewOther,
                    child: Text(l10n.noteConflictViewOther),
                  ),
                  FilledButton(
                    onPressed: onKeepMine,
                    child: Text(l10n.noteConflictKeepMine),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The Post-V1 attachment-sync notice: attachment import is local-only for now
/// and remote attachment sync is planned after V1 (`UXR-SCR-005`).
final class _AttachmentSyncNotice extends StatelessWidget {
  const _AttachmentSyncNotice();

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        ForgeSpacing.md,
        0,
        ForgeSpacing.md,
        0,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ExcludeSemantics(
            child: Icon(
              Icons.cloud_off_outlined,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: ForgeSpacing.xxs),
          Flexible(
            child: Text(
              l10n.attachmentRemoteSyncPostV1,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A [StatusIndicatorIntents] adapter mapping the conflict detail action to the
/// non-overwriting "view other version" flow and the failure detail action to
/// a Retry of the save.
final class _EditorStatusIntents implements StatusIndicatorIntents {
  const _EditorStatusIntents({required this.onResolve, required this.onRetry});

  final Future<void> Function() onResolve;
  final Future<void> Function() onRetry;

  @override
  void detailsRequested(StatusKind kind) => unawaited(onResolve());

  @override
  void retryRequested(StatusKind kind) => unawaited(onRetry());
}

/// A small stateful dialog for entering a link target. It owns its controller
/// so disposal happens only after the dialog route is fully gone.
final class _LinkUrlDialog extends StatefulWidget {
  const _LinkUrlDialog();

  @override
  State<_LinkUrlDialog> createState() => _LinkUrlDialogState();
}

class _LinkUrlDialogState extends State<_LinkUrlDialog> {
  final TextEditingController _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.noteFormatLink),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: InputDecoration(labelText: l10n.noteLinkUrlLabel),
        onSubmitted: (String value) => Navigator.of(context).pop(value),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l10n.noteFormatLink),
        ),
      ],
    );
  }
}

final class _NotFound extends StatelessWidget {
  const _NotFound({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: ForgeSpacing.md),
            FilledButton(
              onPressed: () => context.go('/notes'),
              child: Text(context.l10n.notesTitle),
            ),
          ],
        ),
      ),
    );
  }
}
