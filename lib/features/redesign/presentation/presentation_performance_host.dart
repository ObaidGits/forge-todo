/// Wires the app-wide [PresentationPerformanceRecorder] to real engine frame
/// timings for the life of the wired app (`UXR-PRF-001`).
///
/// It is a pass-through host: it renders [child] unchanged and only subscribes
/// the shared recorder to `SchedulerBinding.instance.addTimingsCallback` on
/// mount, unsubscribing on dispose. Because the recorder is plugin-free and
/// side-effect-free, this adds no behavior — it only lets the frame p99 budget
/// be *measured* from production frames and read by the performance evidence
/// matrix (task 7.3).
library;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:forge/features/redesign/presentation/presentation_performance_recorder.dart';

/// Subscribes the shared recorder to engine frame timings while mounted.
final class PresentationPerformanceHost extends ConsumerStatefulWidget {
  const PresentationPerformanceHost({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<PresentationPerformanceHost> createState() =>
      _PresentationPerformanceHostState();
}

class _PresentationPerformanceHostState
    extends ConsumerState<PresentationPerformanceHost> {
  VoidCallback? _detach;

  @override
  void initState() {
    super.initState();
    final PresentationPerformanceRecorder recorder = ref.read(
      presentationPerformanceRecorderProvider,
    );
    final SchedulerBinding binding = SchedulerBinding.instance;
    _detach = recorder.attachFrameTimings(
      binding.addTimingsCallback,
      binding.removeTimingsCallback,
    );
  }

  @override
  void dispose() {
    _detach?.call();
    _detach = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
