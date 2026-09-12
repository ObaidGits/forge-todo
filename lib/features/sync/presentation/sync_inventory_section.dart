/// Per-category local inventory with truthful synced-ratio suppression.
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';

@immutable
final class SyncInventoryRowViewState {
  const SyncInventoryRowViewState({
    required this.id,
    required this.label,
    required this.syncedCount,
    required this.totalCount,
    required this.pendingCount,
  });

  final String id;
  final String label;

  /// Null while inbound completeness is unknown or incomplete.
  final int? syncedCount;
  final int totalCount;
  final int pendingCount;

  bool get hasCompleteRatio => syncedCount != null;

  bool get isFullySynced =>
      hasCompleteRatio && pendingCount == 0 && totalCount > 0;

  double? get fraction {
    final int? synced = syncedCount;
    if (synced == null || totalCount == 0) {
      return null;
    }
    return (synced / totalCount).clamp(0.0, 1.0);
  }
}

@immutable
final class SyncInventoryViewState {
  const SyncInventoryViewState({
    required this.rows,
    required this.syncedCount,
    required this.totalCount,
    this.isLoading = false,
  });

  const SyncInventoryViewState.loading()
    : rows = const <SyncInventoryRowViewState>[],
      syncedCount = null,
      totalCount = 0,
      isLoading = true;

  final List<SyncInventoryRowViewState> rows;

  /// Null while a complete inbound inventory cannot be proved.
  final int? syncedCount;
  final int totalCount;
  final bool isLoading;

  bool get isEmpty => rows.isEmpty;

  bool get hasCompleteRatio => syncedCount != null;

  double? get fraction {
    final int? synced = syncedCount;
    if (synced == null || totalCount == 0) {
      return null;
    }
    return (synced / totalCount).clamp(0.0, 1.0);
  }
}

final class SyncInventorySection extends StatelessWidget {
  const SyncInventorySection({required this.state, super.key});

  final SyncInventoryViewState state;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;

    if (state.isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: ForgeSpacing.md),
        child: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator.adaptive(strokeWidth: 2),
          ),
        ),
      );
    }

    if (state.isEmpty) {
      return Text(
        'Nothing on this device to sync yet.',
        key: const Key('sync-inventory-empty'),
        style: theme.textTheme.bodySmall?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      );
    }

    final bool complete = state.hasCompleteRatio;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                complete ? 'Synced items' : 'Items on this device',
                style: theme.textTheme.titleSmall,
              ),
            ),
            Text(
              complete
                  ? '${state.syncedCount} of ${state.totalCount}'
                  : '${state.totalCount} local',
              key: const Key('sync-inventory-total'),
              style: theme.textTheme.titleSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
        if (complete) ...<Widget>[
          const SizedBox(height: ForgeSpacing.xs),
          ClipRRect(
            borderRadius: BorderRadius.circular(ForgeRadii.control),
            child: LinearProgressIndicator(
              key: const Key('sync-inventory-overall'),
              value: state.fraction ?? 0,
              minHeight: 8,
              backgroundColor: colors.surfaceContainerHighest,
            ),
          ),
        ] else ...<Widget>[
          const SizedBox(height: ForgeSpacing.xs),
          Text(
            'Inbound sync check incomplete.',
            key: const Key('sync-inventory-incomplete'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: ForgeSpacing.md),
        for (final SyncInventoryRowViewState row in state.rows)
          Padding(
            padding: const EdgeInsets.only(bottom: ForgeSpacing.sm),
            child: _InventoryRow(row: row),
          ),
      ],
    );
  }
}

class _InventoryRow extends StatelessWidget {
  const _InventoryRow({required this.row});

  final SyncInventoryRowViewState row;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme colors = theme.colorScheme;
    final bool complete = row.hasCompleteRatio;
    final bool done = row.isFullySynced;
    final String semantics = complete
        ? (done
              ? '${row.label}: all ${row.totalCount} synced'
              : '${row.label}: ${row.syncedCount} of ${row.totalCount} synced, '
                    '${row.pendingCount} waiting')
        : '${row.label}: ${row.totalCount} local, inbound sync check '
              'incomplete, ${row.pendingCount} waiting to upload';

    return Semantics(
      container: true,
      label: semantics,
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  done
                      ? Icons.cloud_done_outlined
                      : (complete
                            ? Icons.cloud_upload_outlined
                            : Icons.cloud_sync_outlined),
                  size: 18,
                  color: done ? colors.primary : colors.onSurfaceVariant,
                ),
                const SizedBox(width: ForgeSpacing.xs),
                Expanded(
                  child: Text(row.label, style: theme.textTheme.bodyMedium),
                ),
                Text(
                  complete
                      ? (done
                            ? '${row.totalCount}'
                            : '${row.syncedCount}/${row.totalCount}')
                      : '${row.totalCount} local',
                  key: Key('sync-inventory-count-${row.id}'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            if (complete) ...<Widget>[
              const SizedBox(height: ForgeSpacing.xxs),
              ClipRRect(
                borderRadius: BorderRadius.circular(ForgeRadii.control),
                child: LinearProgressIndicator(
                  key: Key('sync-inventory-bar-${row.id}'),
                  value: row.fraction ?? 0,
                  minHeight: 4,
                  backgroundColor: colors.surfaceContainerHighest,
                ),
              ),
            ],
            if (row.pendingCount > 0) ...<Widget>[
              const SizedBox(height: ForgeSpacing.xxs),
              Text(
                '${row.pendingCount} waiting to upload',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
