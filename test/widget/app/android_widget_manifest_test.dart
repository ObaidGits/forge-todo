import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Release-manifest regression for Android home-screen widgets (R-WIDGET-001).
///
/// Forge shipped five widget surfaces that the launcher never offered, because
/// every receiver was declared `android:exported="false"`. An `AppWidgetProvider`
/// is driven by the system `AppWidgetHost` — the launcher, a DIFFERENT app — so a
/// non-exported receiver is invisible to it: the widget is absent from the picker
/// and `APPWIDGET_UPDATE` is never delivered. The Kotlin, the layouts, the provider
/// XML and the Dart publisher were all correct; one attribute made the whole
/// feature unreachable.
///
/// Nothing else caught it. The Kotlin compiled, the Dart tests passed, and the
/// capability probe only checked the platform rather than the manifest — so this
/// test exists to assert the exact attribute a launcher depends on.
void main() {
  const List<String> providers = <String>[
    'TodayTasksWidgetProvider',
    'HabitChecklistWidgetProvider',
    'QuickNoteWidgetProvider',
    'StudyFocusWidgetProvider',
    'RoadmapProgressWidgetProvider',
  ];

  late String manifest;

  setUpAll(() {
    manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
  });

  test('every widget receiver is exported so the launcher can offer it', () {
    for (final String provider in providers) {
      expect(
        manifest,
        contains(
          '<receiver android:name=".widgets.$provider" '
          'android:exported="true">',
        ),
        reason:
            '$provider must be exported. A non-exported AppWidgetProvider is '
            'invisible to the launcher, so the widget never appears in the '
            'picker and receives no updates.',
      );
    }
  });

  test('no widget PROVIDER is left unexported', () {
    // Asserted as an absence too, so adding a sixth surface with the wrong flag
    // fails even though the five names above still pass.
    //
    // Scoped to `*WidgetProvider` on purpose. Providers are driven by the
    // launcher — a different app — so a non-exported one is invisible. The
    // action receiver in the same package is the opposite case: it is only ever
    // the target of Forge's own PendingIntents and MUST stay unexported, which
    // an unqualified pattern here would have forbidden (R-WIDGET-003).
    expect(
      RegExp(
        r'<receiver android:name="\.widgets\.[A-Za-z]*WidgetProvider" '
        r'android:exported="false"',
      ).hasMatch(manifest),
      isFalse,
      reason: 'A widget provider declared exported="false" cannot be used.',
    );
  });

  test('each receiver declares the update action and its provider info', () {
    // Exporting alone is not enough: without the APPWIDGET_UPDATE filter the
    // system has nothing to broadcast to, and without the provider meta-data the
    // launcher has no size, preview or layout to render.
    expect(
      RegExp(
        'android.appwidget.action.APPWIDGET_UPDATE',
      ).allMatches(manifest).length,
      providers.length,
      reason: 'Every widget surface needs exactly one update filter.',
    );
    expect(
      RegExp(
        'android:name="android.appwidget.provider"',
      ).allMatches(manifest).length,
      providers.length,
      reason: 'Every widget surface needs its provider meta-data.',
    );
  });

  test('every declared provider info resource exists', () {
    // A receiver pointing at a missing @xml resource installs but cannot be
    // listed, which would look exactly like the bug this file guards.
    final Iterable<RegExpMatch> resources = RegExp(
      r'android:resource="@xml/(widget_[a-z_]+)"',
    ).allMatches(manifest);
    expect(resources, hasLength(providers.length));
    for (final RegExpMatch match in resources) {
      final String name = match.group(1)!;
      expect(
        File('android/app/src/main/res/xml/$name.xml').existsSync(),
        isTrue,
        reason: 'Missing widget provider info res/xml/$name.xml.',
      );
    }
  });
}
