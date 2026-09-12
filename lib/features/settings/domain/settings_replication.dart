/// Which settings rows may leave the device (R-SYNC-002, `settings_portable`).
///
/// ## Why there is no default
///
/// The obvious designs are "private unless listed portable" and "portable unless
/// listed private". Both were rejected, because each has a silent failure mode and
/// the two failures are not equally survivable:
///
///  * **Private by default** is what shipped, and it is why settings sync has
///    never worked: `settings_portable` is allowlisted by the server and declared
///    in the client manifest, yet no row was ever produced for it. Every setting
///    added since has quietly not replicated, and nothing reported that.
///  * **Portable by default** looks like the fix until you read the table. The
///    `settings` row `sync.content_key.envelopes.v1` holds **wrapped key
///    material**, and `settings.developer_options.v1` and
///    `redesign.pane_widths.v1` are meaningless on another device. A default that
///    replicates would have uploaded key material the first time someone added a
///    key and forgot a denylist entry.
///
/// So there is no default. Every key is classified explicitly, and a key that is
/// classified nowhere is a **build failure** rather than a guess in either
/// direction. That makes both mistakes loud: forgetting to mark a preference
/// portable fails, and forgetting to mark a secret private fails identically.
///
/// ## What "portable" means
///
/// A portable setting is a *user's* choice that should follow them to any device
/// they sign in on: the theme they picked, the filters they saved. A
/// device-private setting is either a secret, or an answer that is only true of
/// one device — a pane width belongs to a screen, not to a person.
library;

/// How one settings key is treated by replication.
enum SettingsReplicationClass {
  /// Replicated as `settings_portable`. The user's choice, not the device's.
  portable,

  /// Never leaves the device: secret, or only meaningful on this device.
  devicePrivate,
}

/// The explicit classification of every settings key Forge writes.
abstract final class SettingsReplication {
  /// The wire entity type portable settings replicate as. Already allowlisted by
  /// the server (`0001_forge_sync_schema.sql`) and declared in the client
  /// manifest, so this populates an existing contract rather than adding one.
  static const String entityType = 'settings_portable';

  /// Every settings key, classified. Adding a key without adding it here fails
  /// `settings_replication_test.dart`, which scans `lib/` for key literals.
  static const Map<String, SettingsReplicationClass>
  classification = <String, SettingsReplicationClass>{
    // --- Portable: the user's own choices -------------------------------
    //
    // The theme someone picked is the clearest case of a preference that
    // should not have to be re-picked on every device they own.
    'settings.appearance.v1': SettingsReplicationClass.portable,

    // Saved filters are authored content in everything but name — a user
    // builds them deliberately and would be annoyed to rebuild them.
    'search.saved_filters.v1': SettingsReplicationClass.portable,

    // Which cards the Today screen shows, and in what order. A layout choice
    // rather than a screen measurement, so it travels.
    'home.layout.v1': SettingsReplicationClass.portable,

    // A feature toggle the user flipped, not a device capability.
    'fitness.water_tracking.enabled.v1': SettingsReplicationClass.portable,

    // How many rows each home-screen widget shows. A choice about what the user
    // wants to see, like the Today layout, not a measurement of one screen — so
    // a widget placed on a second device inherits the same density.
    'widgets.preferences.v1': SettingsReplicationClass.portable,

    // Quiet hours and per-category reminder toggles. Portable because the
    // row holds only the user's preferences — `NotificationSettings` carries
    // quiet hours and category switches, and deliberately holds no
    // permission or platform-capability state, which IS per-device and is
    // recorded on reminder rows instead.
    'notifications.settings.v1': SettingsReplicationClass.portable,

    // --- Device-private -------------------------------------------------
    //
    // Wrapped content-key material. It already has a purpose-built
    // cross-device path (`forge.content_key_envelopes` and its RPCs, migration
    // 0006); replicating it through entity sync as well would duplicate that
    // mechanism and let two paths disagree about the same secret.
    'sync.content_key.envelopes.v1': SettingsReplicationClass.devicePrivate,

    // Whether THIS device shows diagnostic codes. Replicating it would turn
    // one debugging session into technical text on a layman's phone.
    'settings.developer_options.v1': SettingsReplicationClass.devicePrivate,

    // Pane widths belong to a screen. A laptop's split sizes applied to a
    // phone are not a preference, they are damage.
    'redesign.pane_widths.v1': SettingsReplicationClass.devicePrivate,

    // Local experiment flags, per-install by intent.
    'redesign.flags.v1': SettingsReplicationClass.devicePrivate,
  };

  /// The class for [key], or null when the key is not classified at all.
  ///
  /// Null is never treated as a default. Callers must fail closed — a write path
  /// that cannot classify a key must not replicate it, and the test suite fails
  /// so the omission is fixed rather than lived with.
  static SettingsReplicationClass? classify(String key) => classification[key];

  /// True only for a key explicitly classified portable.
  ///
  /// An unknown key returns false: if the classification is ever out of date at
  /// runtime, the safe outcome is "stays on the device", not "uploaded".
  static bool isPortable(String key) =>
      classification[key] == SettingsReplicationClass.portable;

  /// Keys that replicate.
  static Iterable<String> get portableKeys => classification.entries
      .where(
        (MapEntry<String, SettingsReplicationClass> e) =>
            e.value == SettingsReplicationClass.portable,
      )
      .map((MapEntry<String, SettingsReplicationClass> e) => e.key);

  /// Keys that never leave the device.
  static Iterable<String> get devicePrivateKeys => classification.entries
      .where(
        (MapEntry<String, SettingsReplicationClass> e) =>
            e.value == SettingsReplicationClass.devicePrivate,
      )
      .map((MapEntry<String, SettingsReplicationClass> e) => e.key);

  /// Substrings that mark a key as carrying secret material.
  ///
  /// Used by the guard test, not at runtime: any key containing one of these must
  /// be classified [SettingsReplicationClass.devicePrivate]. This is the rule
  /// that survives someone adding `foo.api_key.v1` in a hurry — the build refuses
  /// it rather than a reviewer having to notice.
  static const List<String> secretMarkers = <String>[
    'key',
    'secret',
    'token',
    'password',
    'passphrase',
    'pin',
    'credential',
  ];
}
