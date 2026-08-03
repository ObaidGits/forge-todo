/// Supported mobile share-intent prefill for Quick Capture (`UXR-CAP-001`;
/// design.md "supported mobile share intent: prefilled preview through the same
/// surface").
///
/// The design specifies that, on platforms that support an OS share intent,
/// shared text opens Quick Capture with the title *prefilled* through the same
/// unified surface (rather than a separate capture UI). This module owns the
/// presentation-safe half of that path:
///
///  * [forgeSupportsSharePrefill] — the platform guard (Android/iOS only).
///  * [openSharePrefilledCapture] — opens the shared surface (compact bottom
///    sheet, else the desktop/medium+ dialog) with the shared text seeded as
///    the initial title, but only on a supported platform.
///
/// ## What requires a platform channel (documented, out of this task's scope)
///
/// *Obtaining* the OS-delivered payload is a plugin concern that already lives
/// behind the plugin-free `InboundCapturePort` (`ShareIntentCapturePort`, which
/// imports `package:receive_sharing_intent`). Today that port routes an
/// inbound share straight into `InboundCaptureService`, which commits a durable
/// task *idempotently* without opening any surface. Feeding that same shared
/// text into this presentation prefill (so the user can confirm/edit before it
/// commits) is a platform-integration wiring step: the share stream must be
/// surfaced to the running shell and handed to [openSharePrefilledCapture].
/// That wiring — and the choice between "commit idempotently" vs. "open a
/// prefilled preview" — is a platform-channel/lifecycle concern kept separate
/// from this presentation plumbing so this module stays plugin-free and
/// testable.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:forge/app/capture/quick_capture_dialog.dart';
import 'package:forge/app/navigation/forge_shell_class.dart';
import 'package:forge/features/redesign/presentation/quick_capture_bottom_sheet.dart';

/// Whether the current platform supports an OS share intent that can prefill
/// Quick Capture (`UXR-CAP-001`). Only mobile (Android/iOS) qualifies; desktop
/// and web fall back to the app-bar/menu/palette/shortcut paths.
///
/// [platformOverride] lets tests exercise the guard deterministically without a
/// real device; production callers omit it and read [defaultTargetPlatform].
bool forgeSupportsSharePrefill({TargetPlatform? platformOverride}) {
  final TargetPlatform platform = platformOverride ?? defaultTargetPlatform;
  return platform == TargetPlatform.android || platform == TargetPlatform.iOS;
}

/// Opens Quick Capture prefilled with [sharedText] through the same unified
/// surface (`UXR-CAP-001`), but only on a platform that supports a share intent
/// ([forgeSupportsSharePrefill]). Returns `true` when a surface was opened.
///
/// [shellClass] selects the surface: `compact` opens the bottom sheet (the FAB
/// surface); every wider class opens the desktop/medium+ dialog. Presentation-
/// only: it never dispatches a command or touches storage/network/plugins; the
/// controller seeds the title and the user commits explicitly.
Future<bool> openSharePrefilledCapture(
  BuildContext context, {
  required String sharedText,
  required ForgeShellClass shellClass,
  TargetPlatform? platformOverride,
}) async {
  if (!forgeSupportsSharePrefill(platformOverride: platformOverride)) {
    return false;
  }
  final String title = sharedText.trim();
  if (title.isEmpty) {
    return false;
  }
  if (shellClass == ForgeShellClass.compact) {
    await showQuickCaptureBottomSheet(context, initialTitle: title);
  } else {
    await showQuickCaptureDialog(context, initialTitle: title);
  }
  return true;
}
