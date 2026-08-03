/// Additional coverage for [WidgetSnapshotItem] / [WidgetSnapshot] value
/// semantics and validation (R-WIDGET-002, R-WIDGET-004).
///
/// Complements the builder/codec suite by exercising the item and snapshot
/// constructors' argument validation, JSON (de)serialization edge cases, and
/// equality/hashCode across each discriminating field.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/widgets/domain/widget_snapshot.dart';

WidgetSnapshot _snapshot({
  int version = 1,
  String surfaceWire = 'today_tasks',
  String profileId = 'p1',
  int generatedAtUtcMicros = 1000,
  int stalenessThresholdSeconds = 1800,
  bool redacted = false,
  List<WidgetSnapshotItem>? items,
}) => WidgetSnapshot(
  version: version,
  surfaceWire: surfaceWire,
  profileId: profileId,
  generatedAtUtcMicros: generatedAtUtcMicros,
  stalenessThresholdSeconds: stalenessThresholdSeconds,
  redacted: redacted,
  items: items ?? <WidgetSnapshotItem>[],
);

void main() {
  group('WidgetSnapshotItem validation', () {
    test('rejects an empty id', () {
      expect(
        () => WidgetSnapshotItem(id: '', title: 'x'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects a negative countdown', () {
      expect(
        () => WidgetSnapshotItem(
          id: 'a',
          title: 'x',
          countdownRemainingSeconds: -1,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('accepts a zero countdown and optional fields', () {
      final WidgetSnapshotItem item = WidgetSnapshotItem(
        id: 'a',
        title: 'x',
        subtitle: 'due',
        isComplete: true,
        countdownRemainingSeconds: 0,
      );
      expect(item.countdownRemainingSeconds, 0);
      expect(item.subtitle, 'due');
      expect(item.isComplete, isTrue);
    });
  });

  group('WidgetSnapshotItem JSON', () {
    test('toJson omits null optional fields', () {
      final Map<String, Object?> json = WidgetSnapshotItem(
        id: 'a',
        title: 'Title',
      ).toJson();
      expect(json.containsKey('subtitle'), isFalse);
      expect(json.containsKey('countdown_seconds'), isFalse);
      expect(json['complete'], isFalse);
    });

    test('toJson includes present optional fields', () {
      final Map<String, Object?> json = WidgetSnapshotItem(
        id: 'a',
        title: 'Title',
        subtitle: 'sub',
        isComplete: true,
        countdownRemainingSeconds: 42,
      ).toJson();
      expect(json['subtitle'], 'sub');
      expect(json['countdown_seconds'], 42);
      expect(json['complete'], isTrue);
    });

    test('fromJson round-trips and defaults complete to false', () {
      final WidgetSnapshotItem source = WidgetSnapshotItem(
        id: 'a',
        title: 'Title',
        subtitle: 'sub',
        countdownRemainingSeconds: 5,
      );
      final WidgetSnapshotItem parsed = WidgetSnapshotItem.fromJson(
        source.toJson(),
      );
      expect(parsed, source);

      final WidgetSnapshotItem missingComplete = WidgetSnapshotItem.fromJson(
        <String, Object?>{'id': 'a', 'title': 'Title'},
      );
      expect(missingComplete.isComplete, isFalse);
    });
  });

  group('WidgetSnapshotItem equality/hashCode', () {
    final WidgetSnapshotItem base = WidgetSnapshotItem(
      id: 'a',
      title: 'Title',
      subtitle: 'sub',
      isComplete: true,
      countdownRemainingSeconds: 9,
    );

    test('equal items share a hash code', () {
      final WidgetSnapshotItem same = WidgetSnapshotItem(
        id: 'a',
        title: 'Title',
        subtitle: 'sub',
        isComplete: true,
        countdownRemainingSeconds: 9,
      );
      expect(same, base);
      expect(same.hashCode, base.hashCode);
    });

    test('differs on each discriminating field', () {
      expect(
        WidgetSnapshotItem(
          id: 'b',
          title: 'Title',
          subtitle: 'sub',
          isComplete: true,
          countdownRemainingSeconds: 9,
        ),
        isNot(base),
      );
      expect(
        WidgetSnapshotItem(
          id: 'a',
          title: 'Other',
          subtitle: 'sub',
          isComplete: true,
          countdownRemainingSeconds: 9,
        ),
        isNot(base),
      );
      expect(
        WidgetSnapshotItem(
          id: 'a',
          title: 'Title',
          isComplete: true,
          countdownRemainingSeconds: 9,
        ),
        isNot(base),
      );
      expect(
        WidgetSnapshotItem(
          id: 'a',
          title: 'Title',
          subtitle: 'sub',
          countdownRemainingSeconds: 9,
        ),
        isNot(base),
      );
      expect(
        WidgetSnapshotItem(
          id: 'a',
          title: 'Title',
          subtitle: 'sub',
          isComplete: true,
        ),
        isNot(base),
      );
    });

    test('is not equal to a different type', () {
      expect(base == Object(), isFalse);
    });
  });

  group('WidgetSnapshot validation', () {
    test('rejects a non-positive staleness threshold', () {
      expect(
        () => _snapshot(stalenessThresholdSeconds: 0),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects a redacted snapshot that carries items', () {
      expect(
        () => _snapshot(
          redacted: true,
          items: <WidgetSnapshotItem>[WidgetSnapshotItem(id: 'a', title: 'x')],
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('rejects more items than the cap', () {
      expect(
        () => _snapshot(
          items: <WidgetSnapshotItem>[
            for (int i = 0; i <= WidgetSnapshot.maxItems; i += 1)
              WidgetSnapshotItem(id: 'id-$i', title: 'x'),
          ],
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('exposes an unmodifiable item list', () {
      final WidgetSnapshot snapshot = _snapshot(
        items: <WidgetSnapshotItem>[WidgetSnapshotItem(id: 'a', title: 'x')],
      );
      expect(
        () => snapshot.items.add(WidgetSnapshotItem(id: 'b', title: 'y')),
        throwsUnsupportedError,
      );
    });
  });

  group('WidgetSnapshot equality/hashCode', () {
    test('equal snapshots share a hash code', () {
      final WidgetSnapshot a = _snapshot(
        items: <WidgetSnapshotItem>[WidgetSnapshotItem(id: 'i', title: 't')],
      );
      final WidgetSnapshot b = _snapshot(
        items: <WidgetSnapshotItem>[WidgetSnapshotItem(id: 'i', title: 't')],
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('differs on each discriminating field', () {
      final WidgetSnapshot base = _snapshot();
      expect(_snapshot(version: 2), isNot(base));
      expect(_snapshot(surfaceWire: 'habit_checklist'), isNot(base));
      expect(_snapshot(profileId: 'other'), isNot(base));
      expect(_snapshot(generatedAtUtcMicros: 2000), isNot(base));
      expect(_snapshot(stalenessThresholdSeconds: 60), isNot(base));
      expect(_snapshot(redacted: true), isNot(base));
      expect(
        _snapshot(
          items: <WidgetSnapshotItem>[WidgetSnapshotItem(id: 'x', title: 't')],
        ),
        isNot(base),
      );
    });

    test('differs when item lists have different lengths or contents', () {
      final WidgetSnapshot one = _snapshot(
        items: <WidgetSnapshotItem>[WidgetSnapshotItem(id: 'a', title: 't')],
      );
      final WidgetSnapshot two = _snapshot(
        items: <WidgetSnapshotItem>[
          WidgetSnapshotItem(id: 'a', title: 't'),
          WidgetSnapshotItem(id: 'b', title: 't'),
        ],
      );
      final WidgetSnapshot differentContent = _snapshot(
        items: <WidgetSnapshotItem>[WidgetSnapshotItem(id: 'z', title: 't')],
      );
      expect(one, isNot(two));
      expect(one, isNot(differentContent));
    });

    test('is not equal to a different type', () {
      expect(_snapshot() == Object(), isFalse);
    });
  });

  group('WidgetSnapshot codec item round-trip', () {
    test('encode/decode preserves populated items', () {
      final WidgetSnapshot snapshot = _snapshot(
        items: <WidgetSnapshotItem>[
          WidgetSnapshotItem(
            id: 'a',
            title: 'Title',
            subtitle: 'due',
            isComplete: true,
            countdownRemainingSeconds: 12,
          ),
        ],
      );
      final String encoded = WidgetSnapshotCodec.encode(snapshot);
      expect(WidgetSnapshotCodec.decode(encoded), snapshot);
    });

    test('decode returns null when a required field has the wrong type', () {
      expect(
        WidgetSnapshotCodec.decode(
          '{"version":1,"surface":123,"profile_id":"p",'
          '"generated_at_utc_micros":1,"staleness_threshold_seconds":60,'
          '"redacted":false,"items":[]}',
        ),
        isNull,
      );
    });

    test('decode returns null when an item is malformed', () {
      expect(
        WidgetSnapshotCodec.decode(
          '{"version":1,"surface":"today_tasks","profile_id":"p",'
          '"generated_at_utc_micros":1,"staleness_threshold_seconds":60,'
          '"redacted":false,"items":[{"title":"no id"}]}',
        ),
        isNull,
      );
    });
  });
}
