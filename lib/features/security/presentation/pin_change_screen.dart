import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/security/presentation/pin_field.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Changes the optional app-lock PIN (`R-SEC-006`).
///
/// Changing requires the current PIN, which is verified through an
/// unlock/[ChangePassphrase] round trip in [PinLockController.changePin]. An
/// incorrect current PIN leaves the existing PIN in effect and re-wraps
/// nothing. On success the *existing* key is re-wrapped under the new PIN — no
/// key is minted. Reached from the Settings "App lock (PIN)" tile when a PIN is
/// already configured.
final class PinChangeScreen extends ConsumerStatefulWidget {
  const PinChangeScreen({super.key});

  @override
  ConsumerState<PinChangeScreen> createState() => _PinChangeScreenState();
}

class _PinChangeScreenState extends ConsumerState<PinChangeScreen> {
  final TextEditingController _current = TextEditingController();
  final TextEditingController _next = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _change() {
    final AppLocalizations l10n = context.l10n;
    final String next = _next.text;
    if (!isValidPin(next)) {
      setState(() => _error = l10n.pinFormatError);
      return;
    }
    if (next != _confirm.text) {
      setState(() => _error = l10n.pinMismatchError);
      return;
    }
    final PinChangeStatus status = ref
        .read(pinLockControllerProvider.notifier)
        .changePin(current: _current.text, next: next);
    switch (status) {
      case PinChangeStatus.success:
        setState(() => _error = null);
        _announce(l10n.pinChangeSuccess);
        if (mounted) {
          unawaited(Navigator.of(context).maybePop());
        }
      case PinChangeStatus.invalidFormat:
        setState(() => _error = l10n.pinFormatError);
      case PinChangeStatus.incorrectCurrent:
        _current.clear();
        setState(() => _error = l10n.pinIncorrectCurrent);
      case PinChangeStatus.retryLimited:
        setState(() => _error = l10n.pinRetryLimited);
      case PinChangeStatus.recoveryRequired:
        setState(() => _error = l10n.recoveryReasonKeyUnavailable);
      case PinChangeStatus.unavailable:
        setState(() => _error = l10n.pinUnavailableMessage);
      case PinChangeStatus.rejected:
        setState(() => _error = l10n.pinRejected);
    }
  }

  void _announce(String message) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final PinLockState lock = ref.watch(pinLockControllerProvider);
    final bool available = lock.phase != PinLockPhase.unavailable;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.pinChangeTitle)),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(ForgeSpacing.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: ForgeSizes.formMaxWidth,
              ),
              child: FocusTraversalGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text(
                      l10n.pinChangeInstructions,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: ForgeSpacing.lg),
                    if (!available)
                      _InlineNotice(message: l10n.pinUnavailableMessage)
                    else ...<Widget>[
                      PinField(
                        controller: _current,
                        label: l10n.pinCurrentLabel,
                        autofocus: true,
                      ),
                      const SizedBox(height: ForgeSpacing.md),
                      PinField(controller: _next, label: l10n.pinNewLabel),
                      const SizedBox(height: ForgeSpacing.md),
                      PinField(
                        controller: _confirm,
                        label: l10n.pinConfirmLabel,
                        onSubmitted: (_) => _change(),
                      ),
                      if (_error case final String error) ...<Widget>[
                        const SizedBox(height: ForgeSpacing.sm),
                        _InlineError(error),
                      ],
                      const SizedBox(height: ForgeSpacing.lg),
                      FilledButton(
                        onPressed: _change,
                        child: Text(l10n.pinActionChange),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final class _InlineNotice extends StatelessWidget {
  const _InlineNotice({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(ForgeRadii.card),
      ),
      child: Padding(
        padding: const EdgeInsets.all(ForgeSpacing.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Icon(Icons.info_outline, color: colors.onSurfaceVariant),
            const SizedBox(width: ForgeSpacing.sm),
            Expanded(child: Text(message)),
          ],
        ),
      ),
    );
  }
}

final class _InlineError extends StatelessWidget {
  const _InlineError(this.message);

  final String message;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.error_outline, size: 20, color: colors.error),
          const SizedBox(width: ForgeSpacing.xs),
          Expanded(
            child: Text(message, style: TextStyle(color: colors.error)),
          ),
        ],
      ),
    );
  }
}
