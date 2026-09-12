/// The app-bar account control.
///
/// Three deliberate constraints shape this widget:
///
///  * **It never starts sign-in.** Tapping it navigates to `/account-sync`,
///    where the trust disclosure ("transport-encrypted, not end-to-end") is
///    stated next to the sign-in buttons. A one-tap OAuth launch from the chrome
///    would let a user hand their data to a backend without reading what the
///    backend can see.
///  * **It disappears entirely when sync is not configured.** A local-only build
///    has no account concept, so an always-visible "Sign in" affordance would be
///    both dead space and a nag in an app whose default is that nothing leaves
///    the device.
///  * **It does not force a `ProviderScope` on the shell.** `ForgeScaffold` is
///    mounted without Riverpod in bare widget tests and other embedders, a
///    property [CaptureUndoHost] also preserves. With no scope there is no wired
///    sync facade either, so rendering nothing is both safe and correct.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/app/composition/account_identity_seams.dart';
import 'package:forge/core/domain/avatar_image_cache.dart';
import 'package:forge/core/ui/components/forge_account_avatar.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/sync/application/account_sync_facade.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';
import 'package:forge/features/sync/domain/sync_state.dart';
import 'package:forge/features/sync/presentation/sync_providers.dart';
import 'package:forge/l10n/generated/app_localizations.dart';
import 'package:go_router/go_router.dart';

/// Sizing for the account chip's attention indicator.
abstract final class ForgeAccountChipTokens {
  /// Diameter of the attention dot (component-specific; no primitive).
  static const double attentionDotDiameter = 10;

  /// Width of the ring drawn around the dot so it stays legible against the
  /// avatar beneath it — aliases the 1 dp normal border.
  static const double attentionDotRingWidth = ForgeBorders.normal;

  /// Diameter of the in-flight sign-in spinner — aliases the 16 dp spacing step.
  static const double spinnerDiameter = ForgeSpacing.md;

  /// Stroke width of that spinner — aliases the 2 dp focus border.
  static const double spinnerStrokeWidth = ForgeBorders.focus;
}

/// The visual form the chip takes, derived from the sync link state.
///
/// Kept as an explicit enum rather than branching inline so the mapping is
/// exhaustive over [SyncLinkState] and a future link state cannot silently fall
/// into a wrong-looking default.
enum ForgeAccountChipForm {
  /// No account is linked. Shows the account glyph.
  signedOut,

  /// A redirect sign-in is in flight. Shows a progress indicator.
  signingIn,

  /// Same-account sync setup is progressing automatically.
  settingUp,

  /// An account is linked and healthy. Shows the initials avatar.
  linked,

  /// An account is linked but the session needs user action (expired, revoked,
  /// account swapped, or a reauth-gated remote delete). Shows the avatar plus an
  /// attention dot.
  ///
  /// Transient sync errors (network, server, conflict) deliberately do NOT land
  /// here. They are not something a user can act on from the chrome, and putting
  /// them in the app bar would keep a permanent warning on screen for an offline
  /// device. They stay on the sync status panel.
  needsAttention;

  /// Maps a link state onto a chip form.
  static ForgeAccountChipForm fromLinkState(SyncLinkState state) =>
      switch (state) {
        SyncLinkState.signedOut => ForgeAccountChipForm.signedOut,
        SyncLinkState.authenticating => ForgeAccountChipForm.signingIn,
        SyncLinkState.linkPreview => ForgeAccountChipForm.settingUp,
        SyncLinkState.linked => ForgeAccountChipForm.linked,
        SyncLinkState.expired ||
        SyncLinkState.revoked ||
        SyncLinkState.accountChanged ||
        SyncLinkState.remoteDeleteReauth => ForgeAccountChipForm.needsAttention,
      };
}

/// An app-bar control that shows the account state and opens `/account-sync`.
final class ForgeAccountChip extends StatelessWidget {
  const ForgeAccountChip({super.key});

  @override
  Widget build(BuildContext context) {
    // Resolved before descending into a ConsumerWidget: a ConsumerWidget throws
    // when it cannot find a scope, so the check has to happen outside one.
    if (!_hasProviderScope(context)) {
      return const SizedBox.shrink();
    }
    return const _ScopedAccountChip();
  }

  static bool _hasProviderScope(BuildContext context) {
    try {
      ProviderScope.containerOf(context, listen: false);
      return true;
    } on StateError {
      return false;
    }
  }
}

final class _ScopedAccountChip extends ConsumerWidget {
  const _ScopedAccountChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final AccountSyncFacade? facade = ref.watch(supabaseSyncServiceProvider);
    if (facade == null) {
      return const SizedBox.shrink();
    }
    final String? displayName = ref.watch(profileDisplayNameProvider);
    final String? avatarUrl = ref.watch(profileAvatarUrlProvider);
    final AvatarImageCache cache = ref.watch(avatarImageCacheProvider);
    // The facade exposes status as a ValueListenable rather than a provider, so
    // the rebuild scope stays inside this subtree instead of being promoted into
    // Riverpod and rebuilding the whole shell on every pending-count change.
    return ValueListenableBuilder<SyncStatus>(
      valueListenable: facade.status,
      builder: (BuildContext context, SyncStatus status, Widget? _) =>
          AccountChipBody(
            form: ForgeAccountChipForm.fromLinkState(status.linkState),
            displayName: displayName,
            avatarUrl: avatarUrl,
            avatarCache: cache,
          ),
    );
  }
}

/// The chip's rendered form, split out so its five states can be widget-tested
/// without standing up a sync facade.
@visibleForTesting
final class AccountChipBody extends StatelessWidget {
  const AccountChipBody({
    required this.form,
    required this.displayName,
    this.avatarUrl,
    this.avatarCache = const NullAvatarImageCache(),
    super.key,
  });

  final ForgeAccountChipForm form;
  final String? displayName;

  /// The account photo URL, or null. Resolved through [avatarCache]; never
  /// fetched per paint.
  final String? avatarUrl;

  final AvatarImageCache avatarCache;

  @override
  Widget build(BuildContext context) {
    // IconButton's own tooltip supplies both the hover tooltip and the semantic
    // label, so the state is named in text for assistive technology without
    // wrapping the button in a Semantics node that would strip its tap action.
    return IconButton(
      onPressed: () => context.go('/account-sync'),
      tooltip: _label(context),
      icon: _icon(context),
      constraints: const BoxConstraints(
        minWidth: ForgeSizes.minimumInteractiveDimension,
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
    );
  }

  String _label(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final String? name = displayName;
    return switch (form) {
      ForgeAccountChipForm.signedOut =>
        name == null
            ? l10n.accountChipSignedOutLabel
            : l10n.accountChipLocalOnlyLabel(name),
      ForgeAccountChipForm.signingIn => l10n.accountChipSigningInLabel,
      ForgeAccountChipForm.settingUp => l10n.accountChipSettingUpLabel,
      ForgeAccountChipForm.linked => l10n.accountChipLinkedLabel(
        name ?? l10n.accountChipSignedOutLabel,
      ),
      ForgeAccountChipForm.needsAttention => l10n.accountChipAttentionLabel(
        name ?? l10n.accountChipSignedOutLabel,
      ),
    };
  }

  Widget _icon(BuildContext context) {
    switch (form) {
      case ForgeAccountChipForm.signedOut:
      case ForgeAccountChipForm.settingUp:
        return const ForgeIcon.decorative(ForgeIconToken.accountSync);
      case ForgeAccountChipForm.signingIn:
        return const SizedBox.square(
          dimension: ForgeAccountChipTokens.spinnerDiameter,
          child: CircularProgressIndicator(
            strokeWidth: ForgeAccountChipTokens.spinnerStrokeWidth,
          ),
        );
      case ForgeAccountChipForm.linked:
        return _avatar();
      case ForgeAccountChipForm.needsAttention:
        return _WithAttentionDot(child: _avatar());
    }
  }

  Widget _avatar() => ForgeAccountAvatar(
    displayName: displayName ?? '',
    avatarUrl: avatarUrl,
    cache: avatarCache,
  );
}

/// Overlays a small attention dot on the trailing-top corner of [child].
///
/// Purely additive: the accessible label already says "needs attention", so the
/// dot is a redundant visual cue rather than the carrier of the state.
final class _WithAttentionDot extends StatelessWidget {
  const _WithAttentionDot({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    return Stack(
      clipBehavior: Clip.none,
      children: <Widget>[
        child,
        Positioned.directional(
          textDirection: Directionality.of(context),
          top: 0,
          end: 0,
          child: SizedBox.square(
            dimension: ForgeAccountChipTokens.attentionDotDiameter,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.error,
                shape: BoxShape.circle,
                border: Border.all(
                  color: colors.surface,
                  width: ForgeAccountChipTokens.attentionDotRingWidth,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
