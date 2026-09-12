import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/action_row.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/forge_heat.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/tasks/application/task_query_service.dart';

/// A single task row with an inline completion control (R-HOME-003, ActionRow).
///
/// The checkbox toggles completion without leaving the screen. The whole row is
/// a single semantic node with a clear name, value (checked state), and a
/// 48×48 dp hit target (NFR-A11Y-001/002).
///
/// The row carries the shared [ForgeHeatSpine] on its leading edge (`B7`): the
/// spine was built for the shared `ActionRow` and this row never wired it, which
/// is why Today's task rows showed no urgency signal at all. Overdue burns hot,
/// due-today warms, and an undated row reads cold in the visible
/// [ForgeHeat.coldEdge] steel. Heat is never the only carrier — the overdue chip
/// pairs an icon with a text label, and the due date is always spelled out.
final class TaskActionRow extends StatefulWidget {
  const TaskActionRow({
    required this.task,
    required this.onToggleComplete,
    this.busy = false,
    super.key,
  });

  final TaskSummary task;

  /// Called with the desired completion state when the user toggles the row.
  final ValueChanged<bool> onToggleComplete;

  final bool busy;

  @override
  State<TaskActionRow> createState() => _TaskActionRowState();
}

class _TaskActionRowState extends State<TaskActionRow> {
  bool _hovered = false;
  bool _pressed = false;

  /// The row's urgency on the shared ramp. A completed row has cooled off.
  RowHeat get _heat {
    final TaskSummary task = widget.task;
    if (task.isCompleted) {
      return RowHeat.cold;
    }
    if (task.isOverdue) {
      return RowHeat.hot;
    }
    return task.dueDate != null || task.scheduledDate != null
        ? RowHeat.warming
        : RowHeat.cold;
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final ForgeSemanticColors semantic = theme
        .extension<ForgeSemanticColors>()!;
    final ForgeHeat heat = ForgeHeat.of(context);
    final bool highContrast = MediaQuery.highContrastOf(context);
    final TaskSummary task = widget.task;
    final bool completed = task.isCompleted;
    final String actionLabel = completed
        ? context.l10n.taskMarkIncomplete
        : context.l10n.taskMarkComplete;

    // Hover / pressed are restrained ember washes over the panel the row sits
    // on (`B8`); the resting row stays transparent so the metal shows through.
    final ForgeRowStateColors rowColors = ForgeActionRowTokens.stateColors(
      colors,
      semantic,
      highContrast: highContrast,
      hovered: _hovered && !widget.busy,
      pressed: _pressed && !widget.busy,
    );
    final Color spine = ForgeHeatSpine.colorFor(heat, _heat);
    // Overdue is the one state that has earned heat: the chip is ember, and it
    // keeps its icon + text so colour is never the signal (`B8`, `B9`).
    final Color overdue = highContrast
        ? colors.onSurface
        : ForgeActionRowTokens.overdueForeground(semantic);

    final List<String> metadata = <String>[
      if (task.dueDate != null) context.l10n.taskDueLabel(task.dueDate!),
      if (task.dueDate == null && task.scheduledDate != null)
        context.l10n.taskScheduledLabel(task.scheduledDate!),
    ];

    return Semantics(
      button: true,
      checked: completed,
      label: task.title,
      value: task.isOverdue ? context.l10n.taskOverdueBadge : null,
      hint: actionLabel,
      excludeSemantics: true,
      child: InkWell(
        onTap: widget.busy ? null : () => widget.onToggleComplete(!completed),
        // Hover / pressed come from the ink well itself rather than a competing
        // MouseRegion + GestureDetector, so the row and its inner controls never
        // fight over the gesture arena. Both are instant colour swaps, so
        // reduced motion has nothing to suppress (`UXR-TKN-007`).
        onHover: (bool value) => setState(() => _hovered = value),
        onHighlightChanged: (bool value) => setState(() => _pressed = value),
        borderRadius: BorderRadius.circular(ForgeRadii.control),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: rowColors.container,
            borderRadius: BorderRadius.circular(ForgeRadii.control),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: ForgeSizes.minimumInteractiveDimension,
            ),
            // The spine is stretched by the Stack rather than an
            // intrinsic-height pass, so a wrapped row at 200% text scale
            // still gets a full-height spine.
            child: Stack(
              children: <Widget>[
                Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: ForgeActionRowTokens.spineWidth + ForgeSpacing.xs,
                    end: ForgeSpacing.xs,
                    top: ForgeSpacing.xs,
                    bottom: ForgeSpacing.xs,
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: <Widget>[
                      SizedBox(
                        width: ForgeSizes.minimumInteractiveDimension,
                        height: ForgeSizes.minimumInteractiveDimension,
                        child: widget.busy
                            ? const Padding(
                                padding: EdgeInsets.all(ForgeSpacing.sm),
                                child: CircularProgressIndicator(
                                  strokeWidth: ForgeBorders.focus,
                                ),
                              )
                            : Checkbox(
                                value: completed,
                                onChanged: (bool? next) =>
                                    widget.onToggleComplete(next ?? !completed),
                              ),
                      ),
                      const SizedBox(width: ForgeSpacing.xs),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            CustomPaint(
                              foregroundPainter: completed
                                  ? _CenteredStrikePainter(
                                      color: colors.onSurfaceVariant,
                                    )
                                  : null,
                              child: Text(
                                task.title,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  decoration: completed
                                      ? TextDecoration.lineThrough
                                      : null,
                                  color: completed
                                      ? colors.onSurfaceVariant
                                      : null,
                                ),
                              ),
                            ),
                            if (task.isOverdue || metadata.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: ForgeSpacing.xxs,
                                ),
                                // Wrap so the chip and the dates flow onto
                                // further lines at 200% text scale instead
                                // of being squeezed.
                                child: Wrap(
                                  spacing: ForgeSpacing.xs,
                                  runSpacing: ForgeSpacing.xxs,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: <Widget>[
                                    if (task.isOverdue)
                                      _OverdueChip(foreground: overdue),
                                    if (metadata.isNotEmpty)
                                      Text(
                                        metadata.join(' · '),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: colors.onSurfaceVariant,
                                            ),
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                PositionedDirectional(
                  start: 0,
                  top: 0,
                  bottom: 0,
                  width: ForgeActionRowTokens.spineWidth,
                  child: ForgeHeatSpine(color: spine),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

final class _CenteredStrikePainter extends CustomPainter {
  const _CenteredStrikePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint()
      ..color = color
      ..strokeWidth = 1.5
      ..strokeCap = StrokeCap.round;
    final double y = size.height / 2;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
  }

  @override
  bool shouldRepaint(_CenteredStrikePainter oldDelegate) =>
      oldDelegate.color != color;
}

/// The overdue badge: an ember icon **and** its localized label, so overdue is
/// carried by text and shape as well as heat (`B8`, `B9`, `UXR-CMP-004`).
class _OverdueChip extends StatelessWidget {
  const _OverdueChip({required this.foreground});

  final Color foreground;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(Icons.whatshot_outlined, size: ForgeSpacing.md, color: foreground),
        const SizedBox(width: ForgeSpacing.xxs),
        Text(
          context.l10n.taskOverdueBadge,
          style: theme.textTheme.bodySmall?.copyWith(color: foreground),
        ),
      ],
    );
  }
}
