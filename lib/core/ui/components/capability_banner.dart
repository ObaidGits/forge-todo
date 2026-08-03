/// The shared `CapabilityBanner` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-STA-004`, `UXR-SAFE-004`).
///
/// `CapabilityBanner` states, honestly and calmly, when a platform capability
/// is denied, unsupported, or degraded — and confirms recovery. It names the
/// capability, the reason, an optional alternative, and an optional settings
/// action. It is presentation-only: it receives an immutable
/// [CapabilityBannerState] and emits typed [CapabilityBannerIntents], and it
/// never touches database tables, network adapters, secure storage, or platform
/// plugins (`UXR-CMP-001`).
///
/// Behavior contract:
///  * Every state pairs text with a semantic icon and a shape, never color
///    alone (`UXR-CMP-004`); high contrast collapses custom hues and adds the
///    mandatory 2 dp `outline` border.
///  * The banner is announced **only when its meaning changes** and is not
///    repeated aggressively (`UXR-STA-004`): the component tracks the last
///    announced content and only enters a live region on a real change.
///  * Announcements are polite; capability changes are not immediate
///    destructive risk (`UXR-SAFE-004`, `UXR-A11Y-005`).
///  * It never implies a guarantee the platform cannot provide (`UXR-STA-004`)
///    — the reason/alternative strings are supplied by the controller.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The mutually-exclusive capability states a [CapabilityBanner] can present.
enum CapabilityBannerKind {
  /// The user or OS denied a permission the capability needs.
  denied,

  /// The capability is not supported on this platform/build.
  unsupported,

  /// The capability is available but degraded (reduced functionality).
  degraded,

  /// The capability recovered and is available again.
  recovered,
}

/// Immutable view state for a [CapabilityBanner] (`UXR-CMP-001`).
///
/// All strings are already localized by the controller/route layer.
@immutable
final class CapabilityBannerState {
  const CapabilityBannerState({
    required this.kind,
    required this.capability,
    required this.reason,
    this.alternative,
    this.settingsActionLabel,
  });

  /// Which capability state is being presented.
  final CapabilityBannerKind kind;

  /// The human name of the capability (e.g. "Notifications").
  final String capability;

  /// Why the capability is in this state, without over-promising.
  final String reason;

  /// Optional alternative the user can rely on instead.
  final String? alternative;

  /// Optional label for the settings/resolve action.
  final String? settingsActionLabel;

  /// Whether a settings action is offered.
  bool get hasSettingsAction =>
      settingsActionLabel != null && settingsActionLabel!.isNotEmpty;

  /// A stable signature of the announced meaning, used to announce only on
  /// change (`UXR-STA-004`).
  String get announcementSignature =>
      '${kind.name}|$capability|$reason|${alternative ?? ''}';
}

/// Typed intents a [CapabilityBanner] emits (`UXR-CMP-001`).
abstract interface class CapabilityBannerIntents {
  /// The user asked to open the relevant settings / resolve the capability.
  void settingsRequested();
}

/// The shared capability banner. Stateful only to dedupe live announcements so
/// the banner announces on change and is not repeated aggressively
/// (`UXR-STA-004`). It owns no controllers or app-state focus nodes.
final class CapabilityBanner extends StatefulWidget {
  const CapabilityBanner({
    required this.state,
    required this.intents,
    super.key,
  });

  /// The immutable state to render.
  final CapabilityBannerState state;

  /// Sink for typed intents.
  final CapabilityBannerIntents intents;

  @override
  State<CapabilityBanner> createState() => _CapabilityBannerState();
}

class _CapabilityBannerState extends State<CapabilityBanner> {
  /// Whether this build should announce. True on first appearance and whenever
  /// the meaning changes; false while the meaning is unchanged so the banner is
  /// not repeated aggressively (`UXR-STA-004`).
  bool _shouldAnnounce = true;

  @override
  void didUpdateWidget(CapabilityBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    _shouldAnnounce =
        oldWidget.state.announcementSignature !=
        widget.state.announcementSignature;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final CapabilityBannerState state = widget.state;
    final _CapabilityVisual visual = _visualFor(context, state.kind);
    final bool changed = _shouldAnnounce;

    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(theme.colorScheme)
        : null;

    final Widget banner = DecoratedBox(
      decoration: BoxDecoration(
        color: visual.background,
        borderRadius: BorderRadius.circular(ForgeNoticeTokens.radius),
        border: outline == null
            ? null
            : Border.all(color: outline.color, width: outline.width),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ForgeNoticeTokens.minHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: ForgeNoticeTokens.verticalPadding,
            horizontal: ForgeNoticeTokens.horizontalPadding,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(visual.icon, color: visual.foreground),
              ),
              const SizedBox(width: ForgeSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    // The capability/reason/alternative merge into one node so
                    // the polite announcement is a single coherent message, and
                    // it enters a live region only on change (`UXR-STA-004`,
                    // `UXR-A11Y-005`). No explicit label is set, so the visible
                    // text is never read twice.
                    MergeSemantics(
                      child: Semantics(
                        liveRegion: changed,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              state.capability,
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: visual.foreground,
                              ),
                            ),
                            const SizedBox(height: ForgeSpacing.xxs),
                            Text(
                              state.reason,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: visual.foreground,
                              ),
                            ),
                            if (state.alternative != null &&
                                state.alternative!.isNotEmpty) ...<Widget>[
                              const SizedBox(height: ForgeSpacing.xxs),
                              Text(
                                state.alternative!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: visual.foreground,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    if (state.hasSettingsAction) ...<Widget>[
                      const SizedBox(height: ForgeSpacing.xs),
                      Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: TextButton(
                          onPressed: widget.intents.settingsRequested,
                          style: TextButton.styleFrom(
                            foregroundColor: visual.foreground,
                            minimumSize: const Size(
                              ForgeNoticeTokens.actionMinSize,
                              ForgeNoticeTokens.actionMinSize,
                            ),
                          ),
                          child: Text(state.settingsActionLabel!),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return banner;
  }

  _CapabilityVisual _visualFor(
    BuildContext context,
    CapabilityBannerKind kind,
  ) {
    final ColorScheme colors = Theme.of(context).colorScheme;
    final ForgeSemanticColors semantic = Theme.of(
      context,
    ).extension<ForgeSemanticColors>()!;
    return switch (kind) {
      CapabilityBannerKind.denied => _CapabilityVisual(
        icon: Icons.block_outlined,
        foreground: colors.onErrorContainer,
        background: colors.errorContainer,
      ),
      CapabilityBannerKind.unsupported => _CapabilityVisual(
        icon: Icons.do_not_disturb_on_outlined,
        foreground: colors.onSurfaceVariant,
        background: colors.surfaceContainerHighest,
      ),
      CapabilityBannerKind.degraded => _CapabilityVisual(
        icon: Icons.warning_amber_outlined,
        foreground: semantic.onWarningContainer,
        background: semantic.warningContainer,
      ),
      CapabilityBannerKind.recovered => _CapabilityVisual(
        icon: Icons.check_circle_outline,
        foreground: semantic.onSuccessContainer,
        background: semantic.successContainer,
      ),
    };
  }
}

@immutable
class _CapabilityVisual {
  const _CapabilityVisual({
    required this.icon,
    required this.foreground,
    required this.background,
  });
  final IconData icon;
  final Color foreground;
  final Color background;
}
