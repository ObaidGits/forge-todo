import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/domain/markdown/wiki_link.dart';

/// Value equality for parsed wiki-link references (R-NOTE-003, R-NOTE-004).
void main() {
  WikiLinkRef ref({
    String target = 'Target',
    String label = 'Target',
    int start = 0,
    int end = 10,
  }) => WikiLinkRef(target: target, label: label, start: start, end: end);

  test('references with identical fields are equal and share a hash', () {
    expect(ref(), ref());
    expect(ref().hashCode, ref().hashCode);
  });

  test('references differing in target are not equal', () {
    expect(ref(target: 'A'), isNot(ref(target: 'B')));
  });

  test('references differing in label are not equal', () {
    expect(ref(label: 'A'), isNot(ref(label: 'B')));
  });

  test('references differing in span offsets are not equal', () {
    expect(ref(start: 0), isNot(ref(start: 1)));
    expect(ref(end: 10), isNot(ref(end: 11)));
  });

  test('a reference is not equal to a non-reference value', () {
    expect(ref() == Object(), isFalse);
  });

  test('extract populates fields that round-trip through equality', () {
    final List<WikiLinkRef> refs = WikiLink.extract('see [[Target]] here');
    expect(refs, hasLength(1));
    final WikiLinkRef parsed = refs.single;
    expect(
      parsed,
      WikiLinkRef(
        target: 'Target',
        label: 'Target',
        start: parsed.start,
        end: parsed.end,
      ),
    );
  });
}
