import 'package:flutter/material.dart';
import 'package:forge/core/ui/forge_tokens.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/search/domain/search_date_range.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// An accessible inclusive `[start, end]` date-range control for the global
/// search date filter (R-SEARCH-006).
///
/// The two day fields open the platform date picker; the range is applied only
/// when both ends are chosen. A start-after-end range is surfaced inline and
/// not emitted, so the engine never receives an invalid range (the caller
/// retains its previous results). Clearing removes the dimension. Every control
/// is keyboard-operable with a localized accessible name (NFR-A11Y-001).
final class DateRangePicker extends StatefulWidget {
  const DateRangePicker({
    required this.value,
    required this.onChanged,
    super.key,
  });

  /// The current range, or null when the date dimension is unapplied.
  final SearchDateRange? value;

  /// Called with a valid range when both ends are chosen, or null when cleared.
  final ValueChanged<SearchDateRange?> onChanged;

  @override
  State<DateRangePicker> createState() => _DateRangePickerState();
}

class _DateRangePickerState extends State<DateRangePicker> {
  DateTime? _start;
  DateTime? _end;

  @override
  void initState() {
    super.initState();
    _start = widget.value?.start;
    _end = widget.value?.end;
  }

  @override
  void didUpdateWidget(DateRangePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      _start = widget.value?.start;
      _end = widget.value?.end;
    }
  }

  bool get _invalid =>
      _start != null &&
      _end != null &&
      _dayStart(_start!).isAfter(_dayStart(_end!));

  static DateTime _dayStart(DateTime d) => DateTime.utc(d.year, d.month, d.day);

  Future<void> _pick(BuildContext context, {required bool isStart}) async {
    final DateTime now = DateTime.now();
    final DateTime initial = (isStart ? _start : _end) ?? now;
    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 25),
    );
    if (picked == null) {
      return;
    }
    setState(() {
      final DateTime day = DateTime.utc(picked.year, picked.month, picked.day);
      if (isStart) {
        _start = day;
      } else {
        _end = day;
      }
    });
    _emit();
  }

  void _emit() {
    if (_start != null && _end != null && !_invalid) {
      widget.onChanged(SearchDateRange(start: _start!, end: _end!));
    }
  }

  void _clear() {
    setState(() {
      _start = null;
      _end = null;
    });
    widget.onChanged(null);
  }

  String _label(AppLocalizations l10n, DateTime? day, String placeholder) {
    if (day == null) {
      return placeholder;
    }
    return MaterialLocalizations.of(
      context,
    ).formatMediumDate(DateTime(day.year, day.month, day.day));
  }

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.event_outlined),
                label: Text(
                  _label(l10n, _start, l10n.searchFilterDatePickStart),
                ),
                onPressed: () => _pick(context, isStart: true),
              ),
            ),
            const SizedBox(width: ForgeSpacing.sm),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.event_outlined),
                label: Text(_label(l10n, _end, l10n.searchFilterDatePickEnd)),
                onPressed: () => _pick(context, isStart: false),
              ),
            ),
          ],
        ),
        if (_invalid)
          Padding(
            padding: const EdgeInsets.only(top: ForgeSpacing.xs),
            child: Text(
              l10n.searchFilterInvalidRange,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: (_start == null && _end == null) ? null : _clear,
            child: Text(l10n.searchFilterDateClear),
          ),
        ),
      ],
    );
  }
}
