import 'package:flutter/material.dart';
import 'package:forge/core/domain/result.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

final class ForgeErrorView extends StatelessWidget {
  const ForgeErrorView({
    required this.title,
    required this.message,
    this.onRetry,
    this.onReturnToday,
    super.key,
  });

  factory ForgeErrorView.forFailure({
    required BuildContext context,
    required Failure failure,
    VoidCallback? onRetry,
    VoidCallback? onReturnToday,
    Key? key,
  }) => ForgeErrorView(
    key: key,
    title: context.l10n.errorTitle,
    message: localizedFailureMessage(context, failure),
    onRetry: failure.retryable ? onRetry : null,
    onReturnToday: onReturnToday,
  );

  final String title;
  final String message;
  final VoidCallback? onRetry;
  final VoidCallback? onReturnToday;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(ForgeSpacing.lg),
        child: Semantics(
          container: true,
          liveRegion: true,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.error_outline,
                  size: ForgeSizes.minimumInteractiveDimension,
                  color: Theme.of(context).colorScheme.error,
                ),
                const SizedBox(height: ForgeSpacing.md),
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: Theme.of(context).textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: ForgeSpacing.sm),
                Text(message, textAlign: TextAlign.center),
                const SizedBox(height: ForgeSpacing.lg),
                Wrap(
                  spacing: ForgeSpacing.sm,
                  runSpacing: ForgeSpacing.sm,
                  alignment: WrapAlignment.center,
                  children: <Widget>[
                    if (onRetry != null)
                      FilledButton.icon(
                        onPressed: onRetry,
                        icon: const Icon(Icons.refresh),
                        label: Text(context.l10n.actionRetry),
                      ),
                    if (onReturnToday != null)
                      OutlinedButton.icon(
                        onPressed: onReturnToday,
                        icon: const Icon(Icons.today_outlined),
                        label: Text(context.l10n.actionReturnToday),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class ForgeInlineError extends StatelessWidget {
  const ForgeInlineError({required this.message, this.onRetry, super.key});

  final String message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.errorContainer,
          borderRadius: BorderRadius.circular(ForgeRadii.control),
        ),
        child: Padding(
          padding: const EdgeInsets.all(ForgeSpacing.md),
          child: Row(
            children: <Widget>[
              Icon(Icons.error_outline, color: colors.onErrorContainer),
              const SizedBox(width: ForgeSpacing.sm),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(color: colors.onErrorContainer),
                ),
              ),
              if (onRetry != null)
                IconButton(
                  onPressed: onRetry,
                  tooltip: context.l10n.actionRetry,
                  icon: const Icon(Icons.refresh),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The user-facing message for [failure].
///
/// Resolution is **code first, kind second**. Dispatching on the kind alone made
/// three unrelated, purely *local* guards all read "This item has conflicting
/// changes that need review" — a sentence describing a sync conflict that had not
/// happened, pointing at a review screen that does not exist:
///
///  * `focus.session_already_open` — the one-open-session rule (R-FOCUS-003)
///  * `command.receipt_hash_mismatch` — the same command id replayed with
///    different arguments (R-GEN-005 idempotency)
///  * `purge.blocked` — a hard purge still referenced by other rows
///
/// Each now says what actually happened and what to do about it. Anything without
/// a specific message falls back to its kind, so an unmapped code is still
/// reported rather than swallowed.
String localizedFailureMessage(BuildContext context, Failure failure) {
  final AppLocalizations l10n = context.l10n;
  return switch (failure.code) {
    'focus.session_already_open' => l10n.focusAlreadyRunning,
    'command.receipt_hash_mismatch' => l10n.errorCommandReplayMismatch,
    'purge.blocked' => l10n.errorPurgeBlocked,
    _ => switch (failure.kind) {
      FailureKind.validation => l10n.errorValidation,
      FailureKind.permission => l10n.errorPermission,
      FailureKind.storage => l10n.errorStorage,
      FailureKind.network => l10n.errorNetwork,
      FailureKind.conflict => l10n.errorConflict,
      FailureKind.unavailableCapability => l10n.errorCapability,
      FailureKind.maintenanceLocked => l10n.errorMaintenance,
      FailureKind.unexpected => l10n.errorUnexpected,
    },
  };
}
