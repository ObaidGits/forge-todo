/// The four Forge brand motifs as tokenized primitives (`UXR-MTF-001`..005).
///
/// - [ForgeThreadline] — relationship/hierarchy thread.
/// - [ForgeHorizon] — "now"/boundary marker with a required label.
/// - [ForgeEmberAccent] / [ForgeEmberScope] — the reserved Ember accent.
/// - [ForgeLayeredClarity] — tonal-step grouping (max two nested levels).
///
/// All dimensions resolve from [ForgeMotifTokens], which aliases the existing
/// spacing/border/radius primitives. High-contrast and reduced-motion behavior
/// is centralized in [ForgeMotifTokens] (`UXR-MTF-005`).
library;

export 'package:forge/core/ui/motifs/forge_ember.dart';
export 'package:forge/core/ui/motifs/forge_horizon.dart';
export 'package:forge/core/ui/motifs/forge_layered_clarity.dart';
export 'package:forge/core/ui/motifs/forge_motif_tokens.dart';
export 'package:forge/core/ui/motifs/forge_threadline.dart';
