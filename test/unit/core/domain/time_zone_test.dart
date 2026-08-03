import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/time_zone.dart';

/// The pure timezone value types: [ZonedInstant] has value equality and
/// [UnknownTimeZoneError] renders its offending id (R-GEN-004).
void main() {
  group('ZonedInstant', () {
    ZonedInstant instant() => const ZonedInstant(
      utcMicros: 1000,
      timezoneId: 'Europe/Berlin',
      offsetSeconds: 3600,
      wasGap: true,
    );

    test('equality is by every field', () {
      expect(
        instant(),
        equals(
          const ZonedInstant(
            utcMicros: 1000,
            timezoneId: 'Europe/Berlin',
            offsetSeconds: 3600,
            wasGap: true,
          ),
        ),
      );
      expect(
        instant(),
        isNot(
          equals(
            const ZonedInstant(
              utcMicros: 2000,
              timezoneId: 'Europe/Berlin',
              offsetSeconds: 3600,
            ),
          ),
        ),
      );
      expect(instant() == Object(), isFalse);
    });

    test('equal instants share a hashCode', () {
      expect(
        instant().hashCode,
        const ZonedInstant(
          utcMicros: 1000,
          timezoneId: 'Europe/Berlin',
          offsetSeconds: 3600,
          wasGap: true,
        ).hashCode,
      );
    });

    test('defaults leave gap/overlap false', () {
      const ZonedInstant plain = ZonedInstant(
        utcMicros: 0,
        timezoneId: 'UTC',
        offsetSeconds: 0,
      );
      expect(plain.wasGap, isFalse);
      expect(plain.wasOverlap, isFalse);
    });
  });

  group('UnknownTimeZoneError', () {
    test('toString names the offending id', () {
      expect(
        const UnknownTimeZoneError('Mars/Olympus').toString(),
        'Unknown IANA timezone: Mars/Olympus',
      );
    });
  });
}
