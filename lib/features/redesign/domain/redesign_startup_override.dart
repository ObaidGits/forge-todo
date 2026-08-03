/// An ephemeral, packaged startup-argument override for the redesign rollout
/// layer (`UXR-ROL-004`).
///
/// A packaged startup argument MAY force the old interface for a single run
/// **without changing any stored preference or content**. It is a recovery /
/// support affordance: if a device-local flag state ever produced a broken new
/// presentation, launching with the classic-UI flag guarantees the old shell
/// and routes for that start only, while leaving the durable
/// [RedesignFlagState] (including any user pin or promotion) completely
/// untouched.
///
/// This value is therefore *pure and ephemeral*: it is derived from the process
/// launch arguments, consumed by the deterministic resolver for the current
/// run, and never persisted. The resolver treats [forceOldOnly] exactly like a
/// transient old-only request that sits *above* the stored channel but *below*
/// nothing — it can only ever weaken the redesign toward old, never enable it.
final class RedesignStartupOverride {
  const RedesignStartupOverride({required this.forceOldOnly});

  /// The absence of any override: resolution follows the stored flag state.
  static const RedesignStartupOverride none = RedesignStartupOverride(
    forceOldOnly: false,
  );

  /// Whether this run must force the old shell/routes regardless of the stored
  /// flag state. Never persisted.
  final bool forceOldOnly;

  /// The packaged flag that forces the previous interface for one run.
  ///
  /// Deliberately explicit and namespaced so it cannot collide with an
  /// unrelated argument. Both the long form and a short alias are accepted.
  static const String classicUiFlag = '--forge-classic-ui';
  static const String classicUiAlias = '--classic-ui';

  /// Parses process launch [arguments] into an override.
  ///
  /// The presence of [classicUiFlag] (or [classicUiAlias]) in any position
  /// forces old-only for the run. Parsing is total and never throws: an empty
  /// or unrelated argument list yields [none]. Because this reads only the
  /// argument vector and returns a pure value, it performs no I/O and mutates
  /// nothing.
  factory RedesignStartupOverride.fromArguments(List<String> arguments) {
    for (final String argument in arguments) {
      final String normalized = argument.trim();
      if (normalized == classicUiFlag || normalized == classicUiAlias) {
        return const RedesignStartupOverride(forceOldOnly: true);
      }
    }
    return none;
  }

  @override
  bool operator ==(Object other) =>
      other is RedesignStartupOverride && other.forceOldOnly == forceOldOnly;

  @override
  int get hashCode => forceOldOnly.hashCode;

  @override
  String toString() => 'RedesignStartupOverride(forceOldOnly: $forceOldOnly)';
}
