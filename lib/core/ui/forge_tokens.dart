import 'package:flutter/material.dart';

abstract final class ForgeBreakpoints {
  static const double compact = 600;
  static const double expanded = 840;
  static const double large = 1200;
}

abstract final class ForgeSpacing {
  static const double xxs = 4;
  static const double xs = 8;
  static const double sm = 12;
  static const double md = 16;
  static const double lg = 24;
  static const double xl = 32;
  static const double xxl = 48;
  static const double xxxl = 64;
}

abstract final class ForgeRadii {
  static const double control = 8;
  static const double card = 12;
  static const double prominent = 16;
}

/// Motion durations for the five Forge Foundry motion tokens (`UXR-TKN-007`).
///
/// `micro`/`content` are preserved 1:1 from the pre-redesign token set for
/// backward compatibility; `immediate`/`spatial`/`milestone` are the additive
/// tokens introduced by the redesign. Feature code SHALL consume motion via
/// [ForgeMotionToken]/`ForgeMotion` (see `forge_motion.dart`) so reduced-motion
/// behavior is applied consistently; these raw durations are the underlying
/// token values and the single source of truth.
abstract final class ForgeDurations {
  /// Press / color feedback — 80 ms.
  static const Duration immediate = Duration(milliseconds: 80);

  /// Hover, check, small reveal — 120 ms. (Unchanged from the legacy token.)
  static const Duration micro = Duration(milliseconds: 120);

  /// List / pane state — 200 ms. (Unchanged from the legacy token.)
  static const Duration content = Duration(milliseconds: 200);

  /// Sheet / detail spatial continuity — 280 ms.
  static const Duration spatial = Duration(milliseconds: 280);

  /// One-shot genuine milestone only — 560 ms.
  static const Duration milestone = Duration(milliseconds: 560);

  /// One turn of a continuous, indeterminate progress glyph — 1200 ms.
  ///
  /// Distinct from every token above, which describe one-shot transitions between
  /// two states. This one describes a loop that runs for as long as the work does,
  /// so it is deliberately slower than [milestone]: a fast spin reads as urgency,
  /// and background sync is not urgent. Any surface using it must still honour
  /// reduced motion, because a persistent rotation is exactly the motion users
  /// disable it for.
  static const Duration indeterminateCycle = Duration(milliseconds: 1200);
}

abstract final class ForgeSizes {
  static const double minimumInteractiveDimension = 48;

  /// Prose content max width (`UXR-TKN-006`).
  static const double readableContentMaxWidth = 760;

  /// Form content max width (`UXR-TKN-006`).
  static const double formMaxWidth = 720;

  /// Dashboard content max width (`UXR-TKN-006`).
  static const double dashboardMaxWidth = 1200;

  /// Default visual desktop row height (`UXR-TKN-006`).
  static const double desktopRowDefault = 48;

  /// Dense visual desktop row height — only where the row is not the hit
  /// boundary and actions retain separate 48 dp targets (`UXR-TKN-006`).
  static const double desktopRowDense = 40;
}

/// Elevation tokens (`UXR-TKN-006`).
///
/// Only levels 0–3 exist, mapped to Material tonal elevation/shadow. No
/// surface exceeds level 3, and blur/glass and custom shadows are out of scope
/// for all critical surfaces.
abstract final class ForgeElevation {
  static const double level0 = 0;
  static const double level1 = 1;
  static const double level2 = 2;
  static const double level3 = 3;

  /// The complete, ordered set of permitted elevation levels.
  static const List<double> levels = <double>[level0, level1, level2, level3];
}

/// Border widths shared across the token system (`UXR-TKN-004`, `UXR-TKN-009`).
///
/// Normal borders are 1 dp; focus-visible rings and high-contrast outlines are
/// 2 dp.
abstract final class ForgeBorders {
  static const double normal = 1;
  static const double focus = 2;
}

/// Material state-overlay opacities applied over the component foreground
/// (`UXR-TKN-004`). These are theme-independent constants.
abstract final class ForgeStateOverlays {
  static const double hover = 0.08;
  static const double focus = 0.12;
  static const double pressed = 0.12;
  static const double dragged = 0.16;
  static const double disabledForeground = 0.38;
  static const double disabledContainer = 0.12;
}

/// Scrim opacity applied over [ColorScheme.scrim] for dialogs/sheets
/// (`UXR-TKN-004`).
abstract final class ForgeScrim {
  static const double opacity = 0.32;
}

/// Semantic color roles that are not part of the generated Material
/// [ColorScheme] but are required by the Forge Foundry token registry
/// (`UXR-TKN-003`, `UXR-TKN-004`, `UXR-TKN-009`).
///
/// Success/Warning/Info carry full container pairs. Ember is an accent role
/// only ([ember]/[onEmber]) and SHALL NOT be used as a status container. The
/// theme-dependent [focusRing] and [scrim] colors are resolved here so feature
/// code never reaches for raw literals.
///
/// Under high contrast the custom hues are not rendered: foreground/icon roles
/// collapse to [ColorScheme.onSurface] and containers collapse to
/// [ColorScheme.surface], with components adding a 2 dp [ColorScheme.outline]
/// border (see [ForgeBorders.focus]).
@immutable
final class ForgeSemanticColors extends ThemeExtension<ForgeSemanticColors> {
  const ForgeSemanticColors({
    required this.success,
    required this.onSuccess,
    required this.successContainer,
    required this.onSuccessContainer,
    required this.warning,
    required this.onWarning,
    required this.warningContainer,
    required this.onWarningContainer,
    required this.info,
    required this.onInfo,
    required this.infoContainer,
    required this.onInfoContainer,
    required this.ember,
    required this.onEmber,
    required this.focusRing,
    required this.scrim,
  });
  final Color success;
  final Color onSuccess;
  final Color successContainer;
  final Color onSuccessContainer;
  final Color warning;
  final Color onWarning;
  final Color warningContainer;
  final Color onWarningContainer;
  final Color info;
  final Color onInfo;
  final Color infoContainer;
  final Color onInfoContainer;

  /// Ember accent foreground. Accent role only — never a status container.
  final Color ember;

  /// Foreground/content color rendered on top of [ember].
  final Color onEmber;

  /// Focus-visible outer-ring color: `primary` in normal themes, `onSurface`
  /// in high contrast (`UXR-TKN-004`). Paired with [ForgeBorders.focus] width.
  final Color focusRing;

  /// [ColorScheme.scrim] pre-multiplied by [ForgeScrim.opacity] (32%).
  final Color scrim;

  @override
  ForgeSemanticColors copyWith({
    Color? success,
    Color? onSuccess,
    Color? successContainer,
    Color? onSuccessContainer,
    Color? warning,
    Color? onWarning,
    Color? warningContainer,
    Color? onWarningContainer,
    Color? info,
    Color? onInfo,
    Color? infoContainer,
    Color? onInfoContainer,
    Color? ember,
    Color? onEmber,
    Color? focusRing,
    Color? scrim,
  }) => ForgeSemanticColors(
    success: success ?? this.success,
    onSuccess: onSuccess ?? this.onSuccess,
    successContainer: successContainer ?? this.successContainer,
    onSuccessContainer: onSuccessContainer ?? this.onSuccessContainer,
    warning: warning ?? this.warning,
    onWarning: onWarning ?? this.onWarning,
    warningContainer: warningContainer ?? this.warningContainer,
    onWarningContainer: onWarningContainer ?? this.onWarningContainer,
    info: info ?? this.info,
    onInfo: onInfo ?? this.onInfo,
    infoContainer: infoContainer ?? this.infoContainer,
    onInfoContainer: onInfoContainer ?? this.onInfoContainer,
    ember: ember ?? this.ember,
    onEmber: onEmber ?? this.onEmber,
    focusRing: focusRing ?? this.focusRing,
    scrim: scrim ?? this.scrim,
  );

  @override
  ForgeSemanticColors lerp(covariant ForgeSemanticColors? other, double t) {
    if (other == null) {
      return this;
    }
    return ForgeSemanticColors(
      success: Color.lerp(success, other.success, t)!,
      onSuccess: Color.lerp(onSuccess, other.onSuccess, t)!,
      successContainer: Color.lerp(
        successContainer,
        other.successContainer,
        t,
      )!,
      onSuccessContainer: Color.lerp(
        onSuccessContainer,
        other.onSuccessContainer,
        t,
      )!,
      warning: Color.lerp(warning, other.warning, t)!,
      onWarning: Color.lerp(onWarning, other.onWarning, t)!,
      warningContainer: Color.lerp(
        warningContainer,
        other.warningContainer,
        t,
      )!,
      onWarningContainer: Color.lerp(
        onWarningContainer,
        other.onWarningContainer,
        t,
      )!,
      info: Color.lerp(info, other.info, t)!,
      onInfo: Color.lerp(onInfo, other.onInfo, t)!,
      infoContainer: Color.lerp(infoContainer, other.infoContainer, t)!,
      onInfoContainer: Color.lerp(onInfoContainer, other.onInfoContainer, t)!,
      ember: Color.lerp(ember, other.ember, t)!,
      onEmber: Color.lerp(onEmber, other.onEmber, t)!,
      focusRing: Color.lerp(focusRing, other.focusRing, t)!,
      scrim: Color.lerp(scrim, other.scrim, t)!,
    );
  }
}
