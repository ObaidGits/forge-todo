/// An opaque, allowlisted route identifier for the behavior-preserving
/// redesign rollout layer (`UXR-ROL-002`).
///
/// The rollout gates *presentation only*. A [RedesignRoute] therefore carries
/// nothing but the route *shape* — the same opaque route/ID space the existing
/// router already uses (e.g. `/today`, `/tasks`, `/tasks/:taskId`). It never
/// holds search text, note content, tokens, file paths, or any content
/// (`UXR-ROL-001`, mirroring the "session navigation … opaque IDs only" class
/// in design.md's UI-state classification).
///
/// The value is validated so a corrupt or hostile stored payload can never
/// smuggle a delimiter or content string into the flag state; decoding uses
/// [tryParse] so an unknown route is dropped rather than throwing.
final class RedesignRoute {
  RedesignRoute(String value) : value = _validate(value);

  const RedesignRoute._trusted(this.value);

  /// The opaque route path (e.g. `/today`). Always starts with `/` and
  /// contains only route-shape characters.
  final String value;

  /// Route-shape characters only: leading `/`, then path/param characters.
  ///
  /// Deliberately excludes the `,` and `;` used as codec delimiters, so a
  /// serialized route can never break out of its field.
  static final RegExp _valid = RegExp(r'^/[A-Za-z0-9/_:%.\-]{0,255}$');

  static String _validate(String value) {
    if (!_valid.hasMatch(value)) {
      throw FormatException('Invalid RedesignRoute: "$value".');
    }
    return value;
  }

  /// Parses [value] into a [RedesignRoute], or returns null when it is not a
  /// valid route shape. Never throws — used by the fail-closed codec so an
  /// unknown/corrupt entry is simply ignored.
  static RedesignRoute? tryParse(String value) =>
      _valid.hasMatch(value) ? RedesignRoute._trusted(value) : null;

  @override
  bool operator ==(Object other) =>
      other is RedesignRoute && other.value == value;

  @override
  int get hashCode => value.hashCode;

  @override
  String toString() => value;
}
