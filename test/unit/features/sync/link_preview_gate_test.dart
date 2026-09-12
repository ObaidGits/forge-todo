import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/sync/domain/sync_identity.dart';

void main() {
  group('automatic same-account setup gate', () {
    test('setup cannot exchange before staged adoption settles', () {
      expect(SyncLinkState.linkPreview.canExchange, isFalse);
      expect(SyncLinkState.linked.canExchange, isTrue);
    });
  });
}
