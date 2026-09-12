/// The task editor's two optional relations (R-TASK-003, R-NOTE-002).
///
/// Pure data so the presentation layer can describe *which* relation it is
/// picking without importing another feature's types.
library;

/// Which relation the editor is choosing a target for.
enum TaskRelationKind {
  /// The task this task is a subtask of.
  parentTask('task'),

  /// The note this task references.
  linkedNote('note');

  const TaskRelationKind(this.wire);

  /// Stable wire value used by the search seam.
  final String wire;
}

/// The debounce window the relation picker waits after the last keystroke before
/// dispatching a candidate search.
///
/// An interaction-timing business value (how eagerly the picker queries), not a
/// Foundry motion token, so it lives in the domain and the presentation
/// references it by name.
const Duration kTaskRelationSearchDebounce = Duration(milliseconds: 250);
