/// The visible **resolved-area chip** shown in capture before commit
/// (`UXR-CTX-005`).
///
/// When the resolved creation area is not Personal, the capture surface shows
/// the area as an *editable* chip before the record is committed; tapping it
/// lets the user change the area. This widget is that chip: it is
/// presentation-only, receiving an immutable [ResolvedAreaChipViewState] and
/// emitting a typed [ResolvedAreaChipIntents], and it touches no database
/// tables, network, secure storage, or platform plugins.
///
/// It consumes Forge Foundry tokens only (no raw color / spacing / radius
/// literals) and never relies on color alone: the meaning is carried by the
/// visible localized label and its button semantics, and high contrast adds the
/// mandatory 2 dp `outline` border (`UXR-TKN-009`).
///
/// Callers render the chip only when there is a resolved, non-Personal area to
/// show ([CreationAreaContext.hasResolvedArea]) and the record is not area-free
/// (`UXR-CTX-006`: an area-free record renders no area control).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_tokens.dart';

/// Immutable view state for a [ResolvedAreaChip] (`UXR-CTX-005`).
///
/// The [areaName] is the already-localized display name of the resolved area;
/// the chip performs no formatting or lookups. [editable] is true in capture
/// before commit, where the area may still be changed; a non-editable chip
/// renders the same label as a static, non-interactive tag (e.g. an
/// always-visible detail field).
@immutable
final class ResolvedAreaChipViewState {
  const ResolvedAreaChipViewState({
    required this.areaName,
    this.editable = true,
  });

  /// The already-localized display name of the resolved Life Area.
  final String areaName;

  /// Whether the chip may be tapped to change the area.
  final bool editable;
}

/// Typed intents a [ResolvedAreaChip] emits (`UXR-CTX-005`).
abstract interface class ResolvedAreaChipIntents {
  /// The user asked to change the resolved creation area.
  void editRequested();
}

/// The editable resolved-area chip. See the library doc comment for the
/// contract.
final class ResolvedAreaChip extends StatelessWidget {
  const ResolvedAreaChip({
    required this.state,
    required this.intents,
    this.semanticLabel,
    super.key,
  });

  /// The immutable state to render.
  final ResolvedAreaChipViewState state;

  /// Sink for typed intents.
  final ResolvedAreaChipIntents intents;

  /// Optional already-localized accessible label (e.g. "Life Area: Health,
  /// edit"). Falls back to [ResolvedAreaChipViewState.areaName] when null.
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool highContrast = MediaQuery.highContrastOf(context);

    final ForgeStateColors selected = ForgeStateTokens.selected(colors);
    final ForgeHighContrastOutline? outline = highContrast
        ? ForgeHighContrastOutline.of(colors)
        : null;

    final Widget label = Text(
      state.areaName,
      style: theme.textTheme.labelLarge?.copyWith(color: selected.foreground),
      overflow: TextOverflow.ellipsis,
    );

    final Widget content = ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: ForgeSizes.minimumInteractiveDimension,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: ForgeSpacing.sm,
          vertical: ForgeSpacing.xs,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[label]),
      ),
    );

    final ShapeBorder shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(ForgeStateTokens.selectedRadius),
      side: outline == null
          ? BorderSide.none
          : BorderSide(color: outline.color, width: outline.width),
    );

    if (!state.editable) {
      return Semantics(
        label: semanticLabel ?? state.areaName,
        readOnly: true,
        excludeSemantics: true,
        child: Material(
          color: selected.container,
          shape: shape,
          child: content,
        ),
      );
    }

    return Semantics(
      button: true,
      label: semanticLabel ?? state.areaName,
      onTap: intents.editRequested,
      excludeSemantics: true,
      child: Material(
        color: selected.container,
        shape: shape,
        child: InkWell(
          onTap: intents.editRequested,
          customBorder: shape,
          child: content,
        ),
      ),
    );
  }
}
