/// Runs focus time reconciliation on launch and on every app resume
/// (R-FOCUS-002).
///
/// A running focus session persists *anchored* timer truth — a wall anchor, a
/// monotonic anchor, and the boot id they were captured under — rather than a
/// ticking counter. That is what makes elapsed time survive process death, but it
/// also means the current segment has to be re-resolved against a fresh clock
/// reading whenever the app comes back:
///
///  * same boot → the monotonic clock is authoritative and the segment is exact;
///  * after a reboot → only the wall delta remains, and an implausible delta is
///    reported as ambiguous rather than recorded as focused work;
///  * a backwards clock → likewise ambiguous.
///
/// The reconciler and its ambiguity notice were both implemented but nothing ever
/// called them, so the app silently trusted whatever the wall clock said. This
/// binder closes that gap. It is deliberately a tiny widget mounted inside the
/// wired provider scope — the same pattern as the desktop shell binder — so the
/// lifecycle observer can reach the controller through Riverpod without the
/// composition root reaching into presentation state.
///
/// It writes nothing and blocks nothing: reconciliation is a pure read plus
/// policy, and a failure leaves the previous explanation untouched.
library;

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/features/focus/presentation/focus_providers.dart';

/// Mounts inside the wired [ProviderScope] and reconciles focus time on launch
/// and on each resume.
final class FocusResumeBinder extends ConsumerStatefulWidget {
  const FocusResumeBinder({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<FocusResumeBinder> createState() => _FocusResumeBinderState();
}

class _FocusResumeBinderState extends ConsumerState<FocusResumeBinder>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Launch trigger. Deferred to after the first frame so a slow read can never
    // delay the first paint, and so the wired overrides are certainly in place.
    WidgetsBinding.instance.addPostFrameCallback((_) => _reconcile());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // Resume trigger: time passed, and the device may have rebooted or had its
      // clock changed while Forge was backgrounded.
      _reconcile();
    }
  }

  void _reconcile() {
    if (!mounted) {
      return;
    }
    // Fire and forget: an unresolvable read must never surface as an unhandled
    // error, and the previous explanation (if any) stays on screen.
    unawaited(
      ref
          .read(focusTimeCorrectionProvider.notifier)
          .reconcile()
          .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
