import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/security/presentation/pin_field.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// Sets or replaces the optional app-lock PIN (`R-SEC-006`).
///
/// This surface only ever ADDS or REPLACES the `pinFallback` protection by
/// re-wrapping the *existing* key on an already-provisioned, currently-available
/// vault (via [PinLockController.setOrReplacePin]). It never mints a new key,
/// never creates a second vault, and — if ciphertext exists but no key can be
/// released — routes to Recovery Mode rather than minting a replacement
/// (`R-SEC-001`). Reached from the Settings "App lock (PIN)" tile.
final class PinSetScreen extends ConsumerStatefulWidget {
  const PinSetScreen({super.key});

  @override
  ConsumerState<PinSetScreen> createState() => _PinSetScreenState();
}

class _PinSetScreenState extends ConsumerState<PinSetScreen> {
  final TextEditingController _pin = TextEditingController();
  final TextEditingController _confirm = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _save() {
    final AppLocalizations l10n = context.l10n;
    final String pin = _pin.text;
    if (!isValidPin(pin)) {
      setState(() => _error = l10n.pinFormatError);
      return;
    }
    if (pin != _confirm.text) {
      setState(() => _error = l10n.pinMismatchError);
      return;
    }
    final PinSetStatus status = ref
        .read(pinLockControllerProvider.notifier)
        .setOrReplacePin(pin);
    switch (status) {
      case PinSetStatus.success:
        setState(() => _error = null);
        _announce(l10n.pinSetSuccess);
        if (mounted) {
          unawaited(Navigator.of(context).maybePop());
        }
      case PinSetStatus.invalidFormat:
        setState(() => _error = l10n.pinFormatError);
      case PinSetStatus.unavailable:
        setState(() => _error = l10n.pinUnavailableMessage);
      case PinSetStatus.recoveryRequired:
        setState(() => _error = l10n.recoveryReasonKeyUnavailable);
      case PinSetStatus.rejected:
        setState(() => _error = l10n.pinRejected);
    }
  }

  void _announce(String message) {
    final ScaffoldMessengerState? messenger = ScaffoldMessenger.maybeOf(
      context,
    );
    messenger?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final PinLockState lock = ref.watch(pinLockControllerProvider);
    final bool available = lock.phase != PinLockPhase.unavailable;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.pinSetTitle)),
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
                      l10n.pinSetInstructions,
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: ForgeSpacing.lg),
                    if (!available)
                      _UnavailableNotice(message: l10n.pinUnavailableMessage)
                    else ...<Widget>[
                      PinField(
                        controller: _pin,
                        label: l10n.pinFieldLabel,
                        autofocus: true,
                        onSubmitted: (_) => _save(),
                      ),
                      const SizedBox(height: ForgeSpacing.md),
                      PinField(
                        controller: _confirm,
                        label: l10n.pinConfirmLabel,
                        onSubmitted: (_) => _save(),
                      ),
                      if (_error case final String error) ...<Widget>[
                        const SizedBox(height: ForgeSpacing.sm),
                        _ErrorText(error),
                      ],
                      const SizedBox(height: ForgeSpacing.lg),
                      FilledButton(
                        onPressed: _save,
                        child: Text(l10n.pinActionSave),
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

/// A calm inline notice that PIN app lock is unavailable in this build.
final class _UnavailableNotice extends StatelessWidget {
  const _UnavailableNotice({required this.message});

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

/// An accessible, non-color-only error line for form feedback.
final class _ErrorText extends StatelessWidget {
  const _ErrorText(this.message);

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
