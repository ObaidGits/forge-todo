/// The classification in `SettingsReplication` is only as good as its
/// completeness, and completeness is exactly what a hand-maintained map loses
/// first. These tests scan `lib/` for settings-key literals so that adding a key
/// without classifying it fails the build instead of silently either leaking or
/// silently not syncing.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/settings/domain/settings_replication.dart';

import '../../../helpers/helpers.dart';

EvidenceMetadata _evidence(String suffix) => EvidenceMetadata(
  evidenceId: EvidenceId('TEST-SETTINGS-REPLICATION-$suffix'),
  releaseTag: ReleaseTag.v1,
  taskId: SpecTaskId('9.1'),
  requirements: <RequirementId>[
    RequirementId('R-SYNC-002'),
    RequirementId('R-SEC-002'),
  ],
);

/// Matches a versioned settings key literal: `some.dotted.name.v1`.
///
/// Deliberately narrow. A broader pattern would sweep up unrelated dotted
/// strings (asset paths, MIME types) and make the guard noisy enough that
/// somebody would delete it.
final RegExp _keyLiteral = RegExp(
  r"'([a-z][a-z0-9_]*(?:\.[a-z0-9_]+)+\.v\d+)'",
);

/// Keys that live in the OS secret store or another table, not in `settings`.
///
/// Enumerated rather than pattern-matched: each one is a deliberate exclusion
/// with a reason, and a new secret-store key should have to be added here
/// consciously.
const Set<String> _notSettingsRows = <String>{
  // OS secret store (libsecret / Keychain / Keystore), never a settings row.
  'forge.device.key.v1',
  'forge.sync.auth.tokens.v1',
  'forge.sync.auth.pending.v1',
  'forge.sync.auth.receipts.v1',
  'forge.sync.content_key.v1',
  // Cipher domain-separation labels, not stored values at all. These are mixed
  // into an AEAD's associated data so a wrapped-key envelope cannot be opened as
  // a content envelope; nothing ever writes them to a settings row.
  'forge.attachment.dek.v1',
  'forge.attachment.content.v1',
};

Iterable<File> _dartFiles(Directory root) => root
    .listSync(recursive: true, followLinks: false)
    .whereType<File>()
    .where((File f) => f.path.endsWith('.dart'))
    // Generated Drift/l10n output is regenerated and analyzer-excluded; a key
    // literal there is an echo of a source file already scanned.
    .where((File f) => !f.path.endsWith('.g.dart'))
    .where((File f) => !f.path.contains('/l10n/generated/'));

void main() {
  final Directory lib = Directory('lib');

  testWithEvidence(
    _evidence('EVERY-KEY-IN-SOURCE-IS-CLASSIFIED'),
    'every settings key literal in lib/ is explicitly classified',
    () {
      expect(
        lib.existsSync(),
        isTrue,
        reason: 'the scan must run from the package root',
      );

      final Map<String, String> unclassified = <String, String>{};
      for (final File file in _dartFiles(lib)) {
        final String source = file.readAsStringSync();
        for (final RegExpMatch match in _keyLiteral.allMatches(source)) {
          final String key = match.group(1)!;
          if (_notSettingsRows.contains(key)) {
            continue;
          }
          if (SettingsReplication.classify(key) == null) {
            unclassified[key] = file.path;
          }
        }
      }

      expect(
        unclassified,
        isEmpty,
        reason:
            'these settings keys are classified nowhere, so replication would '
            'have to guess. Add each to SettingsReplication.classification — '
            'portable for a user choice, devicePrivate for a secret or a '
            'device-shaped value: $unclassified',
      );
    },
  );

  testWithEvidence(
    _evidence('NO-SECRET-IS-PORTABLE'),
    'no key naming secret material is classified portable',
    () {
      final List<String> offenders = <String>[];
      for (final String key in SettingsReplication.portableKeys) {
        for (final String marker in SettingsReplication.secretMarkers) {
          if (key.contains(marker)) {
            offenders.add('$key (matched "$marker")');
          }
        }
      }

      expect(
        offenders,
        isEmpty,
        reason:
            'a key whose name says it carries secret material must never be '
            'portable. If the name is misleading, rename the key rather than '
            'weakening this rule: $offenders',
      );
    },
  );

  testWithEvidence(
    _evidence('SECRET-MARKER-RULE-ACTUALLY-BITES'),
    'the secret-marker rule would reject a portable secret key',
    () {
      // Without this, the test above passes trivially on any classification that
      // happens to contain no matching key — including a broken rule.
      const List<String> hypothetical = <String>[
        'integrations.api_key.v1',
        'security.app_lock.pin.v1',
        'sync.refresh_token.v1',
      ];

      for (final String key in hypothetical) {
        expect(
          SettingsReplication.secretMarkers.any(key.contains),
          isTrue,
          reason: '$key must be recognised as secret-bearing',
        );
      }
    },
  );

  testWithEvidence(
    _evidence('CLASSES-ARE-DISJOINT-AND-TOTAL'),
    'each classified key has exactly one class, and both classes are populated',
    () {
      final Set<String> portable = SettingsReplication.portableKeys.toSet();
      final Set<String> private = SettingsReplication.devicePrivateKeys.toSet();

      expect(portable.intersection(private), isEmpty);
      expect(
        portable.length + private.length,
        SettingsReplication.classification.length,
        reason: 'a key was classified as neither, or counted twice',
      );
      // A populated map on both sides is what makes the feature real: an empty
      // portable set is precisely the bug this work exists to fix.
      expect(portable, isNotEmpty);
      expect(private, isNotEmpty);
    },
  );

  testWithEvidence(
    _evidence('UNKNOWN-KEY-FAILS-CLOSED'),
    'an unclassified key is not portable at runtime',
    () {
      // The runtime rule must be safe even if the map is out of date: unknown
      // means "stays on the device", never "upload it".
      expect(SettingsReplication.classify('brand.new.setting.v1'), isNull);
      expect(SettingsReplication.isPortable('brand.new.setting.v1'), isFalse);
      // And the discriminator: a known portable key still reports true, so the
      // assertion above is not passing because isPortable always returns false.
      expect(SettingsReplication.isPortable('settings.appearance.v1'), isTrue);
    },
  );

  testWithEvidence(
    _evidence('THE-KEY-KNOWN-TO-CARRY-KEY-MATERIAL-IS-PRIVATE'),
    'the content-key envelope row is device-private',
    () {
      // Named explicitly because it is the one settings row that would have been
      // uploaded by a portable-by-default design, and the reason that design was
      // rejected.
      expect(
        SettingsReplication.classify('sync.content_key.envelopes.v1'),
        SettingsReplicationClass.devicePrivate,
      );
    },
  );
}
