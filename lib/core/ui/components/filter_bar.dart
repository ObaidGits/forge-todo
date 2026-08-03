/// The shared `FilterBar` component (`UXR-CMP-001`, `UXR-CMP-003`,
/// `UXR-CMP-004`, `UXR-CMP-005`).
///
/// `FilterBar` shows the active filter summary, the applied filter dimensions
/// as removable chips, and clear-one / clear-all affordances. It is
/// presentation-only: it receives an immutable [FilterBarViewState] and emits
/// typed [FilterBarIntents], and it never touches database tables, network
/// adapters, secure storage, or platform plugins (`UXR-CMP-001`).
///
/// Behavior contract (design "Shared component contracts" table):
///  * States idle, active, invalid, and missing reference are all supported;
///    the invalid and missing-reference states pair an icon with a text message
///    and the bar shape so meaning is never color-only (`UXR-CMP-004`).
///  * Keyboard: Arrow Left/Right move focus between chips; Escape closes the
///    filter panel via [FilterBarIntents.panelDismissed].
///  * The bar is exposed as a labelled filter group.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// The mutually-exclusive states a [FilterBar] can present.
enum FilterBarKind {
  /// No filters are applied.
  idle,

  /// One or more filters are applied.
  active,

  /// The current filter input is invalid (e.g. an inverted date range).
  invalid,

  /// A referenced filter value no longer exists (e.g. a deleted tag/goal).
  missingReference,
}

/// An applied filter dimension chip.
@immutable
final class FilterChipData {
  const FilterChipData({
    required this.id,
    required this.label,
    this.removable = true,
  });

  /// The opaque dimension id round-tripped through the intents.
  final String id;

  /// The already-localized chip label (e.g. "Area: Work").
  final String label;

  /// Whether the chip can be cleared individually.
  final bool removable;
}

/// Immutable view state for a [FilterBar] (`UXR-CMP-001`).
@immutable
final class FilterBarViewState {
  const FilterBarViewState({
    this.kind = FilterBarKind.idle,
    this.summary,
    this.dimensions = const <FilterChipData>[],
    this.clearAllLabel,
    this.invalidMessage,
    this.missingReferenceMessage,
  });

  /// Which state is being presented.
  final FilterBarKind kind;

  /// The already-localized active-filter summary (e.g. "3 filters").
  final String? summary;

  /// The applied filter dimensions as chips.
  final List<FilterChipData> dimensions;

  /// Already-localized "clear all" label; when null a default is used.
  final String? clearAllLabel;

  /// Already-localized message for the invalid state.
  final String? invalidMessage;

  /// Already-localized message for the missing-reference state.
  final String? missingReferenceMessage;

  /// Whether any filters are applied.
  bool get hasFilters => dimensions.isNotEmpty;

  /// Whether the clear-all affordance is shown.
  bool get canClearAll => hasFilters;
}

/// Typed intents a [FilterBar] emits (`UXR-CMP-001`).
abstract interface class FilterBarIntents {
  /// Clear a single filter dimension.
  void clearDimension(String id);

  /// Clear every applied filter.
  void clearAll();

  /// Activate/open a filter dimension for editing.
  void dimensionActivated(String id);

  /// Close the filter panel (Escape).
  void panelDismissed();
}

/// The shared filter bar. See the library doc comment for the contract.
final class FilterBar extends StatelessWidget {
  const FilterBar({required this.state, required this.intents, super.key});

  /// The immutable state to render.
  final FilterBarViewState state;

  /// Sink for typed intents.
  final FilterBarIntents intents;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final bool highContrast = MediaQuery.highContrastOf(context);

    final List<Widget> children = <Widget>[
      if (state.summary != null && state.summary!.isNotEmpty)
        Padding(
          padding: const EdgeInsetsDirectional.only(end: ForgeSpacing.xs),
          child: Text(state.summary!, style: theme.textTheme.labelLarge),
        ),
      for (final FilterChipData d in state.dimensions)
        InputChip(
          label: Text(d.label),
          onPressed: () => intents.dimensionActivated(d.id),
          onDeleted: d.removable ? () => intents.clearDimension(d.id) : null,
          deleteIcon: const Icon(Icons.close, size: 18),
        ),
      if (state.canClearAll)
        TextButton.icon(
          onPressed: intents.clearAll,
          icon: const Icon(Icons.filter_alt_off_outlined),
          label: Text(state.clearAllLabel ?? 'Clear all'),
          style: TextButton.styleFrom(
            minimumSize: const Size(
              ForgeSizes.minimumInteractiveDimension,
              ForgeSizes.minimumInteractiveDimension,
            ),
          ),
        ),
    ];

    final Widget chips = Wrap(
      spacing: ForgeSpacing.xs,
      runSpacing: ForgeSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );

    // Invalid / missing-reference banners: icon + text + shape, never color
    // alone (`UXR-CMP-004`).
    Widget? notice;
    if (state.kind == FilterBarKind.invalid && state.invalidMessage != null) {
      notice = _FilterNotice(
        icon: Icons.error_outline,
        message: state.invalidMessage!,
        foreground: colors.onErrorContainer,
        background: colors.errorContainer,
        highContrast: highContrast,
      );
    } else if (state.kind == FilterBarKind.missingReference &&
        state.missingReferenceMessage != null) {
      notice = _FilterNotice(
        icon: Icons.link_off_outlined,
        message: state.missingReferenceMessage!,
        foreground: semantic.onWarningContainer,
        background: semantic.warningContainer,
        highContrast: highContrast,
      );
    }

    final Widget content = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        chips,
        if (notice != null) ...<Widget>[
          const SizedBox(height: ForgeSpacing.xs),
          notice,
        ],
      ],
    );

    // Escape closes the panel; the whole bar is a labelled filter group.
    return Semantics(
      container: true,
      label: 'Filters',
      child: FocusableActionDetector(
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        },
        actions: <Type, Action<Intent>>{
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              intents.panelDismissed();
              return null;
            },
          ),
        },
        child: content,
      ),
    );
  }
}

class _FilterNotice extends StatelessWidget {
  const _FilterNotice({
    required this.icon,
    required this.message,
    required this.foreground,
    required this.background,
    required this.highContrast,
  });

  final IconData icon;
  final String message;
  final Color foreground;
  final Color background;
  final bool highContrast;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(theme.colorScheme)
        : null;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: background,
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
          child: Semantics(
            liveRegion: true,
            child: Row(
              children: <Widget>[
                ExcludeSemantics(child: Icon(icon, color: foreground)),
                const SizedBox(width: ForgeSpacing.sm),
                Expanded(
                  child: Text(
                    message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
