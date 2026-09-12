/// The Settings section that turns **developer options** on and off.
///
/// Off by default, and phrased for someone who does not know what a diagnostics
/// code is — the row explains what turning it on *does to the screens they
/// already use*, not what it means internally. Turning it on never changes
/// behaviour, only what is displayed, and the copy says so plainly so nobody
/// avoids the switch for fear of breaking their data.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/developer/developer_options_providers.dart';
import 'package:forge/core/ui/components/section.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Proposed l10n key `settingsDeveloperSectionTitle`.
const String kDeveloperOptionsSectionTitle = 'Developer options';

/// Proposed l10n key `settingsDeveloperToggleTitle`.
const String kDeveloperOptionsToggleTitle = 'Show technical details';

/// Proposed l10n key `settingsDeveloperToggleSubtitleOff`.
const String kDeveloperOptionsToggleSubtitle =
    'Adds error codes and technical detail to screens like Account & sync. '
    'Useful when reporting a problem. This changes only what you see — never '
    'your data or how Forge works.';

/// The developer-options toggle, ready to drop into the Settings list.
final class DeveloperOptionsSection extends ConsumerWidget {
  const DeveloperOptionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bool enabled = ref.watch(developerOptionsEnabledProvider);
    return Section(
      state: const SectionViewState(title: kDeveloperOptionsSectionTitle),
      intents: const _DeveloperOptionsSectionIntents(),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ForgeSizes.minimumInteractiveDimension,
        ),
        child: SwitchListTile.adaptive(
          key: const Key('settings-developer-options-toggle'),
          value: enabled,
          title: const Text(kDeveloperOptionsToggleTitle),
          subtitle: const Text(kDeveloperOptionsToggleSubtitle),
          onChanged: (bool value) async {
            await ref.read(developerOptionsProvider.notifier).setEnabled(value);
          },
        ),
      ),
    );
  }
}

/// The section heading is inert here: there is no action, no collapse, and
/// nothing to retry — the switch itself is the whole surface.
final class _DeveloperOptionsSectionIntents implements SectionIntents {
  const _DeveloperOptionsSectionIntents();

  @override
  void actionInvoked() {}

  @override
  void collapseToggled() {}

  @override
  void retryRequested() {}
}
