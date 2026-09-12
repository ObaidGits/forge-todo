/// Keyboard shortcuts reference, in Settings (`UXR-A11Y-002`).
///
/// ## Why it lives here and not in the app bar
///
/// The cheatsheet used to be a top-bar icon on every screen. It is reference
/// material read once or twice, not an action taken repeatedly, so it occupied a
/// permanent slot in the most contested row in the app to display something that
/// never changes. Settings is where people look for reference, and it is the one
/// place a user can reach it on a phone — the old app-bar button was gated on a
/// keyboard being present, so on a touch device the shortcuts were documented
/// nowhere at all.
///
/// ## Shown on every device, deliberately
///
/// The tile is not hidden on touch-only devices. A phone can have a keyboard
/// attached later, tablets are routinely docked, and the shortcuts stay bound
/// regardless of what the app happened to detect at launch. Hiding the
/// documentation never unbinds a working key — it only makes a working key
/// undiscoverable.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/capture/global_capture_shortcut_providers.dart';
import 'package:forge/app/navigation/forge_shortcuts.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

final class KeyboardShortcutsSettingTile extends ConsumerWidget {
  const KeyboardShortcutsSettingTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AppLocalizations l10n = context.l10n;
    return ListTile(
      key: const Key('settings-keyboard-shortcuts'),
      leading: const Icon(Icons.keyboard_outlined),
      title: Text(l10n.actionShowShortcuts),
      subtitle: Text(l10n.settingsShortcutsSubtitle),
      trailing: const Icon(Icons.chevron_right, size: 20),
      onTap: () => showForgeShortcutsSheet(context, ref),
    );
  }
}

/// Shows the shortcut reference.
///
/// Reads the resolved capture chord so the Quick Capture line shows the binding
/// actually in effect — including "Not assigned" when a higher-priority binding
/// won the chord (`UXR-CAP-011`). A static default label here would tell the user
/// to press a key that does nothing.
Future<void> showForgeShortcutsSheet(BuildContext context, WidgetRef ref) {
  final AppLocalizations l10n = context.l10n;
  final List<String> entries = forgeShortcutHelpEntries(
    l10n,
    capture: ref.read(globalCaptureShortcutProvider),
  );
  return showDialog<void>(
    context: context,
    builder: (BuildContext dialogContext) => AlertDialog(
      title: Text(l10n.actionShowShortcuts),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final String entry in entries) ...<Widget>[
              Text(entry),
              const SizedBox(height: ForgeSpacing.sm),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(l10n.actionClose),
        ),
      ],
    ),
  );
}
