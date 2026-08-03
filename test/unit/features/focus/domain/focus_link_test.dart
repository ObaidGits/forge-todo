import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/focus/domain/focus_link.dart';

/// A [FocusLink] is an optional polymorphic reference (R-FOCUS-001): the link
/// type parses from wire and the link has value equality and a stable string
/// form.
void main() {
  group('FocusLinkType.fromWire', () {
    test('maps every known wire value', () {
      expect(FocusLinkType.fromWire('task'), FocusLinkType.task);
      expect(FocusLinkType.fromWire('course'), FocusLinkType.learningResource);
      expect(FocusLinkType.fromWire('goal'), FocusLinkType.goal);
      expect(FocusLinkType.fromWire('habit'), FocusLinkType.habit);
    });

    test('rejects an unknown wire value', () {
      expect(() => FocusLinkType.fromWire('note'), throwsFormatException);
    });
  });

  group('FocusLink', () {
    test('equality is by type and target id', () {
      const FocusLink a = FocusLink(type: FocusLinkType.task, targetId: 't-1');
      const FocusLink b = FocusLink(type: FocusLinkType.task, targetId: 't-1');
      const FocusLink other = FocusLink(
        type: FocusLinkType.goal,
        targetId: 't-1',
      );
      expect(a, equals(b));
      expect(a, isNot(equals(other)));
      expect(a == Object(), isFalse);
    });

    test('equal links share a hashCode', () {
      const FocusLink a = FocusLink(type: FocusLinkType.habit, targetId: 'h-1');
      const FocusLink b = FocusLink(type: FocusLinkType.habit, targetId: 'h-1');
      expect(a.hashCode, b.hashCode);
    });

    test('toString renders wire:targetId', () {
      const FocusLink link = FocusLink(
        type: FocusLinkType.learningResource,
        targetId: 'c-1',
      );
      expect(link.toString(), 'course:c-1');
    });
  });
}
