import 'package:flutter_test/flutter_test.dart';
import 'package:forge/core/domain/local_date.dart';
import 'package:forge/core/ui/components/presentation_contracts.dart';

void main() {
  group('DueIntent never stores both forms (UXR-CMP-002)', () {
    test('a DueIntent value is exactly one subtype', () {
      final List<DueIntent> intents = <DueIntent>[
        const NoDueIntent(),
        FloatingDueDate(LocalDate(2025, 6, 1)),
        ExactDueInstant(
          instantUtc: DateTime.utc(2025, 6, 1, 12),
          displayTimeZone: 'America/New_York',
        ),
      ];

      for (final DueIntent intent in intents) {
        // A floating date is never simultaneously an instant, and vice-versa;
        // the sealed hierarchy makes the two mutually exclusive by type.
        final bool isFloating = intent is FloatingDueDate;
        final bool isInstant = intent is ExactDueInstant;
        expect(isFloating && isInstant, isFalse);
      }
    });

    test('dueIntentMatchesMode enforces mode/value consistency', () {
      // Date-only mode admits none + floating, never an instant.
      expect(
        dueIntentMatchesMode(const NoDueIntent(), exactTime: false),
        isTrue,
      );
      expect(
        dueIntentMatchesMode(
          FloatingDueDate(LocalDate(2025, 1, 1)),
          exactTime: false,
        ),
        isTrue,
      );
      expect(
        dueIntentMatchesMode(
          ExactDueInstant(
            instantUtc: DateTime.utc(2025, 1, 1),
            displayTimeZone: 'UTC',
          ),
          exactTime: false,
        ),
        isFalse,
      );

      // Exact-time mode admits none + instant, never a floating date.
      expect(
        dueIntentMatchesMode(const NoDueIntent(), exactTime: true),
        isTrue,
      );
      expect(
        dueIntentMatchesMode(
          ExactDueInstant(
            instantUtc: DateTime.utc(2025, 1, 1),
            displayTimeZone: 'UTC',
          ),
          exactTime: true,
        ),
        isTrue,
      );
      expect(
        dueIntentMatchesMode(
          FloatingDueDate(LocalDate(2025, 1, 1)),
          exactTime: true,
        ),
        isFalse,
      );
    });

    test('a floating date is never converted to an instant automatically', () {
      final FloatingDueDate floating = FloatingDueDate(LocalDate(2025, 3, 15));
      // Converting requires an explicit new ExactDueInstant construction; there
      // is no implicit path, so the floating value keeps its date-only identity.
      expect(floating.date.iso, '2025-03-15');
      expect(floating, isNot(isA<ExactDueInstant>()));
    });
  });

  group('CommitResult (UXR-CMP-002)', () {
    test('committed reports isCommitted; failures do not', () {
      const CommitResult<OpaqueRouteId> committed =
          CommitCommitted<OpaqueRouteId>(OpaqueRouteId('x'));
      const CommitResult<OpaqueRouteId> validation =
          CommitValidationFailure<OpaqueRouteId>('bad');
      const CommitResult<OpaqueRouteId> failure = CommitFailure<OpaqueRouteId>(
        'boom',
      );

      expect(committed.isCommitted, isTrue);
      expect(validation.isCommitted, isFalse);
      expect(failure.isCommitted, isFalse);
    });
  });
}
