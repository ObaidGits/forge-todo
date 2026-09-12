import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/routing/uri_policy.dart';
import 'package:forge/core/ui/forge_messenger.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/learning/presentation/learning_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The explicit "Open source" action for a Learning Resource or item
/// (`UXR-SCR-006`).
///
/// A stored source URL is never fetched, scraped, or auto-opened; it is opened
/// only by this explicit, user-initiated action. The tap is routed through the
/// centralized [UriPolicy] (scheme/host allowlist, R-SEC-005) and confirmed
/// before any OS handoff, mirroring the notes external-link contract. When the
/// source is missing or empty the action is not shown, so the button is present
/// exactly when there is something to open (`UXR-SCR-001` (b)).
final class LearningSourceOpenButton extends ConsumerWidget {
  const LearningSourceOpenButton({required this.sourceUri, super.key});

  /// The stored, opaque source URL. When null/blank the button renders nothing.
  final String? sourceUri;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final String? raw = sourceUri?.trim();
    if (raw == null || raw.isEmpty) {
      return const SizedBox.shrink();
    }
    final AppLocalizations l10n = context.l10n;
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: OutlinedButton.icon(
        key: const ValueKey<String>('learn-open-source'),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(
            ForgeSizes.minimumInteractiveDimension,
          ),
        ),
        onPressed: () => unawaited(_open(context, ref, raw)),
        icon: const Icon(Icons.open_in_new),
        label: Text(l10n.learnOpenSource),
      ),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, String raw) async {
    final AppLocalizations l10n = context.l10n;
    final UriPolicy policy = ref.read(learningUriPolicyProvider);

    final Uri uri;
    try {
      uri = Uri.parse(raw);
    } on FormatException {
      _blocked(context, l10n.learnOpenSourceBlocked);
      return;
    }

    // The tap is user-initiated; the policy still enforces the scheme/host
    // allowlist (R-SEC-005). A source never opens without passing the allowlist.
    final UriPolicyDecision decision = policy.evaluateOutbound(
      uri,
      userInitiated: true,
    );
    if (!decision.allowed || decision.canonicalUri == null) {
      _blocked(context, l10n.learnOpenSourceBlocked);
      return;
    }

    final bool confirmed = await _confirm(
      context,
      l10n,
      decision.canonicalUri!,
    );
    if (!confirmed) {
      return;
    }

    final Future<bool> Function(Uri uri) launcher = ref.read(
      learningLinkLauncherProvider,
    );
    final bool opened = await launcher(decision.canonicalUri!);
    // The launcher is awaited, so the context may have been torn down while the
    // OS handled the intent. Previously a pre-captured messenger hid this; now
    // the guard is explicit.
    if (!opened && context.mounted) {
      _blocked(context, l10n.learnOpenSourceFailed);
    }
  }

  Future<bool> _confirm(
    BuildContext context,
    AppLocalizations l10n,
    Uri uri,
  ) async {
    final bool? ok = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        title: Text(l10n.learnOpenSourceTitle),
        content: Text(l10n.learnOpenSourceBody(uri.host)),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(l10n.dialogCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(l10n.learnOpenSourceConfirm),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  /// A blocked or failed source open. Blocking tier: the user needs to read why
  /// the link did not open, so it must not disappear on a timer.
  void _blocked(BuildContext context, String text) {
    showForgeMessage(context, text, tier: ForgeMessageTier.blocking);
  }
}
