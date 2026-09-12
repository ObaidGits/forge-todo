/// The Settings surface for viewing and reassigning the global Quick Capture
/// shortcut (`UXR-CAP-011`).
///
/// It shows the resolved chord (or the "Not assigned" state, naming the command
/// that took precedence), offers a **Reassign** flow that captures a new chord
/// and rejects duplicates *before* saving (naming the clash), and a
/// **Reset to default** action. It consumes Foundry spacing/size tokens
/// (`UXR-TKN-001`) and meets the minimum interactive size (`UXR-A11Y` targets).
///
/// The reassign dialog captures the next chord the user presses; a captured
/// duplicate is rejected inline and the dialog stays open so the user can pick
/// another combination. Every capture path other than the shortcut (app-bar,
/// File menu, command palette, FAB) is unaffected by this surface.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/global_capture_shortcut_providers.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/global_capture_shortcut.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// A Settings tile that shows and reassigns the global Quick Capture shortcut.
final class GlobalCaptureShortcutSettingTile extends ConsumerWidget {
  const GlobalCaptureShortcutSettingTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final GlobalCaptureShortcut shortcut = ref.watch(
      globalCaptureShortcutProvider,
    );
    final String subtitle = switch (shortcut) {
      CaptureShortcutAssigned(:final CaptureChord chord) =>
        '${chord.label} · ${l10n.captureShortcutSettingsAssigned}',
      CaptureShortcutNotAssigned(:final String? conflictingCommand) =>
        conflictingCommand == null
            ? l10n.captureShortcutSettingsNotAssigned
            : '${l10n.captureShortcutConflictNamed(conflictingCommand)} '
                  '${l10n.captureShortcutSettingsNotAssigned}',
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: ListTile(
        leading: const Icon(Icons.keyboard_outlined),
        title: Text(l10n.captureShortcutSettingsTitle),
        subtitle: Text(
          subtitle,
          style: shortcut.isAssigned
              ? null
              : theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
        ),
        trailing: Wrap(
          spacing: ForgeSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            TextButton(
              onPressed: () => unawaited(_reassign(context, ref)),
              child: Text(l10n.captureShortcutReassign),
            ),
            IconButton(
              tooltip: l10n.captureShortcutResetDefault,
              icon: const Icon(Icons.restart_alt),
              onPressed: () => ref
                  .read(globalCaptureShortcutProvider.notifier)
                  .resetToDefault(),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _reassign(BuildContext context, WidgetRef ref) async {
    final AppLocalizations l10n = context.l10n;
    final CaptureChord? chord = await showCaptureShortcutReassignDialog(
      context,
    );
    if (chord == null) {
      return;
    }
    final CaptureReassignOutcome outcome = ref
        .read(globalCaptureShortcutProvider.notifier)
        .reassign(chord);
    if (!context.mounted) {
      return;
    }
    if (outcome case CaptureReassignRejectedDuplicate(
      :final String conflictingCommand,
    )) {
      // Blocking: the chord was rejected, so the user has to read why before
      // trying another combination.
      showForgeMessage(
        context,
        l10n.captureShortcutDuplicate(conflictingCommand),
        tier: ForgeMessageTier.blocking,
      );
    }
  }
}

/// Opens a dialog that captures the next keyboard chord the user presses and
/// returns it, or null when cancelled (`UXR-CAP-011`). Duplicate rejection is
/// applied by the caller so the clash can be named.
Future<CaptureChord?> showCaptureShortcutReassignDialog(BuildContext context) =>
    showDialog<CaptureChord>(
      context: context,
      builder: (BuildContext dialogContext) => const _ReassignDialog(),
    );

class _ReassignDialog extends StatefulWidget {
  const _ReassignDialog();

  @override
  State<_ReassignDialog> createState() => _ReassignDialogState();
}

class _ReassignDialogState extends State<_ReassignDialog> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'captureReassign');
  CaptureChord? _captured;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    final LogicalKeyboardKey key = event.logicalKey;
    if (_isModifier(key)) {
      // Wait for a non-modifier key so the chord has a base key.
      return KeyEventResult.handled;
    }
    final Set<CaptureModifier> modifiers = _pressedModifiers();
    if (modifiers.isEmpty) {
      // Require at least one modifier so a bare key is never captured.
      return KeyEventResult.handled;
    }
    setState(() {
      _captured = captureChordFrom(key, modifiers: modifiers);
    });
    return KeyEventResult.handled;
  }

  static bool _isModifier(LogicalKeyboardKey key) => <LogicalKeyboardKey>{
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.meta,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.alt,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
  }.contains(key);

  Set<CaptureModifier> _pressedModifiers() {
    final Set<LogicalKeyboardKey> pressed =
        HardwareKeyboard.instance.logicalKeysPressed;
    bool any(Set<LogicalKeyboardKey> keys) => keys.any(pressed.contains);
    return <CaptureModifier>{
      if (any(<LogicalKeyboardKey>{
        LogicalKeyboardKey.control,
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.controlRight,
      }))
        CaptureModifier.control,
      if (any(<LogicalKeyboardKey>{
        LogicalKeyboardKey.meta,
        LogicalKeyboardKey.metaLeft,
        LogicalKeyboardKey.metaRight,
      }))
        CaptureModifier.meta,
      if (any(<LogicalKeyboardKey>{
        LogicalKeyboardKey.alt,
        LogicalKeyboardKey.altLeft,
        LogicalKeyboardKey.altRight,
      }))
        CaptureModifier.alt,
      if (any(<LogicalKeyboardKey>{
        LogicalKeyboardKey.shift,
        LogicalKeyboardKey.shiftLeft,
        LogicalKeyboardKey.shiftRight,
      }))
        CaptureModifier.shift,
    };
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    final CaptureChord? captured = _captured;
    return AlertDialog(
      title: Text(l10n.captureShortcutReassign),
      content: Focus(
        autofocus: true,
        focusNode: _focusNode,
        onKeyEvent: _onKeyEvent,
        child: Container(
          padding: const EdgeInsets.all(ForgeSpacing.md),
          decoration: BoxDecoration(
            border: Border.all(color: theme.colorScheme.outlineVariant),
            borderRadius: BorderRadius.circular(ForgeRadii.control),
          ),
          child: Text(
            captured == null
                ? l10n.captureShortcutSettingsAssigned
                : captured.label,
            style: theme.textTheme.titleMedium,
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionClose),
        ),
        FilledButton(
          onPressed: captured == null
              ? null
              : () => Navigator.of(context).pop(captured),
          child: Text(l10n.captureShortcutReassign),
        ),
      ],
    );
  }
}
