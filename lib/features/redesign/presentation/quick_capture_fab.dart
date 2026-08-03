/// The compact global Quick Capture affordance — the 56 dp Ember **Anvil
/// button** (`UXR-CAP-001`, `UXR-MTF-003`, `UXR-SHL-009`, `UXR-TKN-008`, `E4`;
/// design.md "Quick Capture definitive interaction" + the "Bottom-chrome
/// budget" table).
///
/// On the `compact` shell class the FAB is the one-handed thumb affordance for
/// global capture. It renders only where the bottom-chrome budget allows it
/// (`ForgeBottomChromeBudget.showFab`): it is suppressed on Today compact
/// (where the inline `QuickCaptureSurface` is the primary control) and on
/// viewports too short to honor the usable-content minimum. It is *never* shown
/// on medium/expanded/large, where the app-bar action, resolved shortcut,
/// desktop File menu, and command palette provide capture.
///
/// The affordance is the reserved dominant Ember element of its viewport
/// (`UXR-MTF-003`): it is wrapped in a [ForgeEmberAccent] with
/// [ForgeEmberPurpose.globalCapture] so it registers against the one-dominant-
/// per-viewport budget, and it renders as the shared [ForgeAnvilButton] (`E4`) —
/// a struck ember block rather than a round Material FAB. Geometry and colors
/// come exclusively from [ForgeCaptureTokens]/[ForgeAnvilTokens] (56×56,
/// elevation 3, `ember/onEmber` normally; `primary/onPrimary` with a mandatory
/// 2 dp outline in high contrast). It consumes tokens only — no raw literals
/// (`UXR-TKN-001`).
///
/// The action, route, and accessible label are unchanged by the `E4` swap: the
/// same [onPressed] opens the compact Quick Capture sheet, and the same
/// [tooltip] string is both the tooltip and the accessible label.
///
/// It never replaces a navigation destination and, because the scaffold body
/// already reserves `FAB height + 32 dp` of scroll padding
/// (`ForgeBottomChromeBudget.contentBottomPadding`), it never covers the last
/// list item (`UXR-SHL-009`).
library;

import 'package:flutter/material.dart';
import 'package:forge/core/ui/components/forge_anvil_button.dart';
import 'package:forge/core/ui/forge_component_tokens.dart';
import 'package:forge/core/ui/icons/forge_icon.dart';
import 'package:forge/core/ui/icons/forge_icon_token.dart';
import 'package:forge/core/ui/motifs/forge_ember.dart';

/// The 56 dp compact Ember capture affordance (`UXR-CAP-001`, `UXR-MTF-003`,
/// `E4`).
///
/// Placement is owned by the enclosing [Scaffold.floatingActionButton] with
/// [FloatingActionButtonLocation.endFloat], which floats it 16 dp above the
/// bottom navigation bar / safe-area boundary and 16 dp from the trailing edge,
/// matching the design's "16 dp above the safe content/navigation boundary and
/// 16 dp from the trailing edge".
final class QuickCaptureFab extends StatelessWidget {
  const QuickCaptureFab({
    required this.onPressed,
    required this.tooltip,
    super.key,
  });

  /// Opens Quick Capture (the compact bottom-sheet variant).
  final VoidCallback onPressed;

  /// The already-localized tooltip / accessible label.
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    // The Ember accent supplies the reserved purpose and the one-dominant-
    // per-viewport budget registration (`UXR-MTF-003`); the Anvil button itself
    // resolves the deterministic high-contrast palette from the capture
    // component tokens (`ember/onEmber` → `primary/onPrimary` + 2 dp outline).
    return ForgeEmberAccent(
      purpose: ForgeEmberPurpose.globalCapture,
      builder: (BuildContext context, Color _, Color _) => ForgeAnvilButton(
        onPressed: onPressed,
        label: tooltip,
        tooltip: tooltip,
        size: ForgeCaptureTokens.size,
        child: const ForgeIcon.decorative(ForgeIconToken.capture),
      ),
    );
  }
}
