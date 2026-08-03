import 'package:flutter_test/flutter_test.dart';
import 'package:forge/features/notes/application/attachments/attachment_store.dart';

/// Exception value types raised by the attachment store contract
/// (R-NOTE-006, R-SEC-005).
void main() {
  test('AttachmentConfirmationRequired renders a stable toString', () {
    expect(
      const AttachmentConfirmationRequired().toString(),
      'AttachmentConfirmationRequired()',
    );
  });

  test('AttachmentNotFound carries its id and renders a stable toString', () {
    const AttachmentNotFound error = AttachmentNotFound('att-1');
    expect(error.attachmentId, 'att-1');
    expect(error.toString(), 'AttachmentNotFound(att-1)');
  });
}
