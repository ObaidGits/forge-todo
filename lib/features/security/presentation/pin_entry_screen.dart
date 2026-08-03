import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/appearance/appearance_providers.dart';
import 'package:forge/app/infrastructure/database/recovery_mode.dart';
import 'package:forge/core/ui/forge_theme.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/security/presentation/pin_field.dart';
import 'package:forge/features/security/presentation/pin_providers.dart';
import 'package:forge/features/security/presentation/recovery_mode_screen.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// The full-screen PIN unlock surface (`R-SEC-006`).
///
/// Presented by [AppLockGateHost] before the shell, mirroring
/// [RecoveryModeScreen]. It dispatches an unlock through
/// [PinLockController.enterPin]; on success the shared session gate is marked
/// unlocked (≤2 s, no key derivation on the UI thread here — the machine ports
/// own that) and the host reveals content. A wrong PIN shows the remaining
/// attempts; at the retry limit the vault fails closed and the surface refuses
/// further entry (`R-SEC-001`). It carries its own [Scaffold] and offers no
/// back affordance — the session is genuinely locked.
final class PinEntryScreen extends ConsumerStatefulWidget {
  const PinEntryScreen({super.key});

  @override
  ConsumerState<PinEntryScreen> createState() => _PinEntryScreenState();
}

class _PinEntryScreenState extends ConsumerState<PinEntryScreen> {
  final TextEditingController _pin = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  void _unlock() {
    final AppLocalizations l10n = context.l10n;
    final PinEntryOutcome outcome = ref
        .read(pinLockControllerProvider.notifier)
        .enterPin(_pin.text);
    switch (outcome.status) {
      case PinEntryStatus.unlocked:
        // The gate is now unlocked; the host rebuilds to reveal content.
        setState(() => _error = null);
      case PinEntryStatus.incorrect:
        _pin.clear();
        setState(
          () => _error = l10n.pinRemainingAttempts(
            outcome.remainingAttempts ?? 0,
          ),
        );
      case PinEntryStatus.retryLimited:
        _pin.clear();
        setState(() => _error = l10n.pinRetryLimited);
      case PinEntryStatus.recoveryRequired:
        setState(() => _error = l10n.recoveryReasonKeyUnavailable);
      case PinEntryStatus.unavailable:
        setState(() => _error = l10n.pinUnavailableMessage);
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final PinLockState lock = ref.watch(pinLockControllerProvider);
    final bool retryLimited = lock.phase == PinLockPhase.retryLimited;
    final ThemeData theme = Theme.of(context);
    return Scaffold(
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
                    ExcludeSemantics(
                      child: Icon(
                        Icons.lock_outline,
                        size: ForgeSizes.minimumInteractiveDimension,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(height: ForgeSpacing.md),
                    Semantics(
                      header: true,
                      child: Text(
                        l10n.pinEntryTitle,
                        style: theme.textTheme.headlineSmall,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: ForgeSpacing.sm),
                    Text(
                      l10n.pinEntrySubtitle,
                      style: theme.textTheme.bodyLarge,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: ForgeSpacing.lg),
                    if (retryLimited)
                      _EntryMessage(
                        message: l10n.pinRetryLimited,
                        isError: true,
                      )
                    else ...<Widget>[
                      PinField(
                        controller: _pin,
                        label: l10n.pinFieldLabel,
                        autofocus: true,
                        onSubmitted: (_) => _unlock(),
                      ),
                      if (_error case final String error) ...<Widget>[
                        const SizedBox(height: ForgeSpacing.sm),
                        _EntryMessage(message: error, isError: true),
                      ],
                      const SizedBox(height: ForgeSpacing.lg),
                      FilledButton(
                        onPressed: _unlock,
                        child: Text(l10n.pinActionUnlock),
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

/// An accessible, non-color-only status/error line for the unlock surface.
final class _EntryMessage extends StatelessWidget {
  const _EntryMessage({required this.message, this.isError = false});

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final Color color = isError ? colors.error : colors.onSurface;
    return Semantics(
      liveRegion: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Icon(
            isError ? Icons.error_outline : Icons.info_outline,
            size: 20,
            color: color,
          ),
          const SizedBox(width: ForgeSpacing.xs),
          Flexible(
            child: Text(message, style: TextStyle(color: color)),
          ),
        ],
      ),
    );
  }
}

/// Presents the PIN lock full-screen, outside the shell, mirroring how
/// [RecoveryModeScreen] is presented in `ForgeBootstrap` (`R-SEC-006`,
/// `R-SEC-001`).
///
/// When a machine-backed vault is configured and its key is not released, this
/// host shows [PinEntryScreen]; when the vault has failed closed to Recovery
/// Mode it shows [RecoveryModeScreen]; otherwise it passes [child] through
/// unchanged. The default composition wires no machine, so the local-first
/// build renders [child] directly and behavior is unchanged.
final class AppLockGateHost extends ConsumerWidget {
  const AppLockGateHost({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final PinLockState lock = ref.watch(pinLockControllerProvider);
    return switch (lock.phase) {
      PinLockPhase.locked || PinLockPhase.retryLimited =>
        const _FullScreenLockShell(child: PinEntryScreen()),
      PinLockPhase.recovery => _FullScreenLockShell(
        child: RecoveryModeScreen(
          info: RecoveryModeInfo(
            reason: RecoveryReason.keyUnavailable,
            detail: lock.recoveryReason?.name,
          ),
        ),
      ),
      PinLockPhase.unavailable ||
      PinLockPhase.notConfigured ||
      PinLockPhase.unlocked => child,
    };
  }
}

/// A minimal localized [MaterialApp] shell for the full-screen lock/recovery
/// surfaces, so they render with theme, localization, and directionality even
/// before the routed shell is available (mirrors the bootstrap shell).
final class _FullScreenLockShell extends ConsumerWidget {
  const _FullScreenLockShell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      onGenerateTitle: (BuildContext context) =>
          AppLocalizations.of(context).appName,
      theme: ForgeTheme.light(),
      darkTheme: ForgeTheme.dark(),
      highContrastTheme: ForgeTheme.light(highContrast: true),
      highContrastDarkTheme: ForgeTheme.dark(highContrast: true),
      // The lock surface honors the same device-local theme preference as the
      // routed app (`G1`), so unlocking never flips the theme under the user.
      themeMode: ref.watch(forgeThemeModeProvider),
      home: child,
    );
  }
}
