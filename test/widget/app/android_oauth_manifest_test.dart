import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Release-manifest regression for Android OAuth.
///
/// Debug/profile manifests grant INTERNET for Flutter tooling, so debug builds
/// can hide a missing release permission. OAuth token exchange happens inside
/// Forge after browser return and therefore needs main-manifest access.
///
/// Validates R-SYNC-001, R-SYNC-007; tasks 9.4, 9.10.
void main() {
  test(
    'release manifest grants network access and declares exact callback',
    () {
      final String manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();

      expect(
        manifest,
        contains('android.permission.INTERNET'),
        reason: 'Release OAuth token exchange requires INTERNET.',
      );
      expect(manifest, contains('android:scheme="forge"'));
      expect(manifest, contains('android:host="auth"'));
      expect(manifest, contains('android:path="/callback"'));
    },
  );
}
