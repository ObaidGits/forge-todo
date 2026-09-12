/// The platform-channel [DocumentTransfer] (R-BACKUP-001, R-BACKUP-003).
///
/// Talks to the Android Storage Access Framework bridge, which needs no storage
/// permission and produces a document the OS does **not** delete when Forge is
/// uninstalled. This is the only adapter allowed to touch a `MethodChannel`; the
/// rest of the backup feature depends on the port.
library;

import 'package:flutter/services.dart';
import 'package:forge/features/backup/domain/document_transfer.dart';

/// The [DocumentTransfer] backed by the host platform's document chooser.
final class PlatformDocumentTransfer implements DocumentTransfer {
  const PlatformDocumentTransfer({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'app.forge.forge/documents';

  final MethodChannel _channel;

  /// True: this adapter is only composed on platforms that host the bridge, so
  /// asking the channel would be a needless round trip on the first frame.
  @override
  bool get isSupported => true;

  @override
  Future<String?> save({
    required String fileName,
    required List<int> bytes,
    String mimeType = 'application/octet-stream',
  }) async {
    try {
      // Bytes cross as a typed list so the platform receives a byte array rather
      // than a boxed integer list.
      return await _channel.invokeMethod<String>(
        'createDocument',
        <String, Object?>{
          'fileName': fileName,
          'mimeType': mimeType,
          'bytes': Uint8List.fromList(bytes),
        },
      );
    } on PlatformException catch (error) {
      throw DocumentTransferException(error.code);
    } on MissingPluginException {
      throw const DocumentTransferException('unavailable');
    }
  }

  @override
  Future<List<int>?> open({List<String> mimeTypes = const <String>[]}) async {
    try {
      final Uint8List? bytes = await _channel.invokeMethod<Uint8List>(
        'openDocument',
        <String, Object?>{'mimeTypes': mimeTypes},
      );
      return bytes;
    } on PlatformException catch (error) {
      throw DocumentTransferException(error.code);
    } on MissingPluginException {
      throw const DocumentTransferException('unavailable');
    }
  }
}
