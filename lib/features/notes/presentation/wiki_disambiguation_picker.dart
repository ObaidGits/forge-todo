import 'package:flutter/material.dart';
import 'package:forge/core/domain/id.dart';
import 'package:forge/core/ui/localization.dart';
import 'package:forge/features/notes/domain/note.dart';
import 'package:forge/features/notes/domain/note_link.dart';
import 'package:forge/l10n/generated/app_localizations.dart';

/// One disambiguation row: a candidate note plus a pre-computed distinguishing
/// detail line that is guaranteed unique within the presented set so that no
/// two rows ever appear identical (R-NOTE-003, Requirement 4.2).
@immutable
final class WikiLinkCandidate {
  const WikiLinkCandidate({required this.note, required this.detail});

  final Note note;

  /// A human-readable line distinguishing this candidate from the others in the
  /// picker — a body excerpt, falling back to a last-modified date, with a
  /// short stable id suffix appended only when two rows would otherwise read
  /// the same.
  final String detail;
}

/// Pure ordering + descriptor logic for wiki-link disambiguation (R-NOTE-003).
///
/// Candidates are placed in a deterministic total order — normalized title,
/// then `updatedAtUtc`, then id — so repeated resolutions of the same candidate
/// set are byte-for-byte identical (Requirement 4.3). Each candidate is given a
/// distinguishing [WikiLinkCandidate.detail] line, and when two details would
/// otherwise collide a short stable id suffix is appended so the rendered rows
/// are never visually identical (Requirement 4.2).
///
/// Keeping this logic pure and separate from the widget makes the determinism
/// and totality property (Wave 13 property suite) directly testable without a
/// widget pump.
abstract final class WikiDisambiguation {
  /// The candidates in the deterministic total order (normalized title, then
  /// `updatedAtUtc`, then id).
  static List<Note> order(Iterable<Note> candidates) {
    final List<Note> sorted = candidates.toList(growable: true)..sort(_compare);
    return List<Note>.unmodifiable(sorted);
  }

  static int _compare(Note a, Note b) {
    final int byTitle = normalizeNoteTitle(
      a.title,
    ).compareTo(normalizeNoteTitle(b.title));
    if (byTitle != 0) {
      return byTitle;
    }
    final int byUpdated = a.updatedAtUtc.compareTo(b.updatedAtUtc);
    if (byUpdated != 0) {
      return byUpdated;
    }
    return a.id.value.compareTo(b.id.value);
  }

  /// The ordered candidates paired with unique distinguishing detail lines.
  static List<WikiLinkCandidate> describe(Iterable<Note> candidates) {
    final List<Note> ordered = order(candidates);
    final List<String> base = <String>[
      for (final Note n in ordered) _baseDetail(n),
    ];
    final Map<String, int> occurrences = <String, int>{};
    for (final String detail in base) {
      occurrences[detail] = (occurrences[detail] ?? 0) + 1;
    }
    final List<WikiLinkCandidate> out = <WikiLinkCandidate>[];
    for (int i = 0; i < ordered.length; i++) {
      final Note note = ordered[i];
      String detail = base[i];
      // A body excerpt or last-modified date can still coincide for two notes;
      // fall back to a short id suffix so the rows are visibly distinct.
      if ((occurrences[detail] ?? 0) > 1) {
        detail = '$detail · #${_shortId(note.id)}';
      }
      out.add(WikiLinkCandidate(note: note, detail: detail));
    }
    return List<WikiLinkCandidate>.unmodifiable(out);
  }

  static String _baseDetail(Note note) {
    final String excerpt = _excerpt(note.body);
    return excerpt.isNotEmpty ? excerpt : _formatDate(note.updatedAtUtc);
  }

  /// The first non-empty, whitespace-collapsed line of [body], truncated for a
  /// single-line subtitle. Empty when the body has no textual content.
  static String _excerpt(String body) {
    for (final String rawLine in body.split('\n')) {
      final String line = rawLine.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (line.isNotEmpty) {
        return line.length <= 80 ? line : '${line.substring(0, 79)}…';
      }
    }
    return '';
  }

  static String _shortId(NoteId id) {
    final String raw = id.value;
    return raw.length <= 6 ? raw : raw.substring(raw.length - 6);
  }

  /// Formats a UTC-micros instant as a plain `YYYY-MM-DD` date, mirroring the
  /// app's other read-only date presentation. No derived interpretation.
  static String _formatDate(int utcMicros) {
    final DateTime dt = DateTime.fromMicrosecondsSinceEpoch(
      utcMicros,
      isUtc: true,
    );
    final String month = dt.month.toString().padLeft(2, '0');
    final String day = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$month-$day';
  }
}

/// Presents the ambiguous wiki-link candidates and returns the chosen
/// [NoteId], or null when the user dismisses without choosing (R-NOTE-003,
/// Requirement 4.2/4.3/4.4/4.5).
///
/// Dismissing (barrier tap, back, or Cancel) resolves to null; the caller then
/// leaves the note content unchanged. All copy is sourced from [context.l10n].
Future<NoteId?> showWikiDisambiguationPicker(
  BuildContext context, {
  required String target,
  required List<Note> candidates,
}) {
  final List<WikiLinkCandidate> rows = WikiDisambiguation.describe(candidates);
  return showDialog<NoteId>(
    context: context,
    builder: (BuildContext context) =>
        _WikiDisambiguationDialog(target: target, rows: rows),
  );
}

class _WikiDisambiguationDialog extends StatelessWidget {
  const _WikiDisambiguationDialog({required this.target, required this.rows});

  final String target;
  final List<WikiLinkCandidate> rows;

  @override
  Widget build(BuildContext context) {
    final AppLocalizations l10n = context.l10n;
    final ThemeData theme = Theme.of(context);
    return AlertDialog(
      title: Text(l10n.noteWikiLinkChooseTitle(target)),
      content: SizedBox(
        width: 420,
        child: Scrollbar(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: rows.length,
            itemBuilder: (BuildContext context, int index) {
              final WikiLinkCandidate row = rows[index];
              return ListTile(
                title: Text(row.note.title),
                subtitle: Text(
                  row.detail,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                onTap: () => Navigator.of(context).pop(row.note.id),
              );
            },
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.dialogCancel),
        ),
      ],
    );
  }
}
