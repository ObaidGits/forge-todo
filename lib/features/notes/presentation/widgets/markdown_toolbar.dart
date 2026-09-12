import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/presentation/markdown_editing.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The Markdown formatting toolbar (R-NOTE-001).
///
/// Every button maps to a [MarkdownCommand] with an equivalent keyboard command
/// wired by the editor (ux-design §4, NFR-A11Y-001). Each control carries a
/// text tooltip/semantic label and a 48×48 dp hit target, and color is never
/// the sole signal — the icon always pairs with an accessible name.
final class MarkdownToolbar extends StatelessWidget {
  const MarkdownToolbar({
    required this.onCommand,
    this.enabled = true,
    this.compact = false,
    super.key,
  });

  /// Invoked with the chosen command. The editor applies it to the current
  /// selection.
  final void Function(MarkdownCommand command) onCommand;
  final bool enabled;

  /// Whether to show four primaries inline and the rest in an overflow menu.
  ///
  /// Seven 48 dp buttons need 336 dp of width. On a 360 dp phone, minus padding,
  /// the row scrolled horizontally with no visible cue that it could — so the
  /// commands past the edge were effectively undiscoverable. An explicit overflow
  /// menu makes them findable and keeps every one of them reachable.
  final bool compact;

  /// The commands kept inline on compact, in order. Chosen because they are what a
  /// note body actually uses: emphasis, structure, tasks, and references.
  static const List<MarkdownCommand> _compactPrimary = <MarkdownCommand>[
    MarkdownCommand.bold,
    MarkdownCommand.bulletList,
    MarkdownCommand.checkbox,
    MarkdownCommand.link,
  ];

  static const List<MarkdownCommand> _order = <MarkdownCommand>[
    MarkdownCommand.bold,
    MarkdownCommand.italic,
    MarkdownCommand.heading,
    MarkdownCommand.bulletList,
    MarkdownCommand.checkbox,
    MarkdownCommand.code,
    MarkdownCommand.link,
  ];

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final List<MarkdownCommand> inline = compact ? _compactPrimary : _order;
    final List<MarkdownCommand> overflow = compact
        ? <MarkdownCommand>[
            for (final MarkdownCommand c in _order)
              if (!_compactPrimary.contains(c)) c,
          ]
        : const <MarkdownCommand>[];
    return Semantics(
      container: true,
      label: l10n.noteFormattingToolbar,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: <Widget>[
            for (final MarkdownCommand command in inline)
              _button(
                context,
                icon: _iconFor(command),
                label: _labelFor(l10n, command),
                command: command,
              ),
            if (overflow.isNotEmpty)
              PopupMenuButton<MarkdownCommand>(
                key: const ValueKey<String>('markdown-toolbar-overflow'),
                enabled: enabled,
                tooltip: l10n.noteFormatMoreOptions,
                icon: const Icon(Icons.more_horiz),
                onSelected: onCommand,
                itemBuilder: (BuildContext context) =>
                    <PopupMenuEntry<MarkdownCommand>>[
                      for (final MarkdownCommand command in overflow)
                        PopupMenuItem<MarkdownCommand>(
                          value: command,
                          child: Row(
                            children: <Widget>[
                              Icon(_iconFor(command)),
                              const SizedBox(width: ForgeSpacing.sm),
                              Text(_labelFor(l10n, command)),
                            ],
                          ),
                        ),
                    ],
              ),
          ],
        ),
      ),
    );
  }

  static IconData _iconFor(MarkdownCommand command) => switch (command) {
    MarkdownCommand.bold => Icons.format_bold,
    MarkdownCommand.italic => Icons.format_italic,
    MarkdownCommand.heading => Icons.title,
    MarkdownCommand.bulletList => Icons.format_list_bulleted,
    MarkdownCommand.checkbox => Icons.check_box_outlined,
    MarkdownCommand.code => Icons.code,
    MarkdownCommand.link => Icons.link,
  };

  static String _labelFor(AppLocalizations l10n, MarkdownCommand command) =>
      switch (command) {
        MarkdownCommand.bold => l10n.noteFormatBold,
        MarkdownCommand.italic => l10n.noteFormatItalic,
        MarkdownCommand.heading => l10n.noteFormatHeading,
        MarkdownCommand.bulletList => l10n.noteFormatBulletList,
        MarkdownCommand.checkbox => l10n.noteFormatCheckbox,
        MarkdownCommand.code => l10n.noteFormatCode,
        MarkdownCommand.link => l10n.noteFormatLink,
      };

  Widget _button(
    BuildContext context, {
    required IconData icon,
    required String label,
    required MarkdownCommand command,
  }) {
    return IconButton(
      icon: Icon(icon),
      tooltip: label,
      onPressed: enabled ? () => onCommand(command) : null,
      // The default IconButton constraints already meet 48×48; keep it explicit.
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    );
  }
}
