/// The device-local **developer options** preference.
///
/// Forge's surfaces are written for someone who has never read the code: a
/// person who sees `sync.conflict.open` on the Account & Sync screen learns
/// nothing from it and reasonably concludes something is broken. But the same
/// string is the single most useful fact in a bug report, and it is deliberately
/// content-free so it is safe to publish.
///
/// Both things can be true at once, so the resolution is a switch rather than a
/// compromise: **off by default**, every surface speaks plain language and shows
/// no codes; **on**, the same surfaces additionally expose their stable
/// diagnostics codes and per-feature technical detail in place.
///
/// This is a device-local presentation preference in the R-SYNC-002 local-only
/// class: it is never replicated, never leaves the device, and enabling it
/// changes only what is *shown* — never what Forge does, what it stores, or what
/// it sends.
library;

/// The developer options a device has chosen.
final class DeveloperOptions {
  const DeveloperOptions({required this.enabled});

  /// The default: plain-language surfaces with no technical codes.
  static const DeveloperOptions defaults = DeveloperOptions(enabled: false);

  /// True when surfaces may show stable diagnostics codes and technical detail.
  final bool enabled;

  DeveloperOptions copyWith({bool? enabled}) =>
      DeveloperOptions(enabled: enabled ?? this.enabled);

  @override
  bool operator ==(Object other) =>
      other is DeveloperOptions && other.enabled == enabled;

  @override
  int get hashCode => enabled.hashCode;

  @override
  String toString() => 'DeveloperOptions(enabled: $enabled)';
}
