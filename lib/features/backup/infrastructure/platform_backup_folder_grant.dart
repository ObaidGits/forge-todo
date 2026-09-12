/// The platform-channel [BackupFolderGrant] (R-BACKUP-003).
///
/// Talks to `ForgeDocumentPlugin`, which owns the `ACTION_OPEN_DOCUMENT_TREE`
/// request and the persisted permission. This side does no policy: it maps channel
/// errors onto the port's two outcomes and nothing else.
///
/// ## Error mapping is the whole job
///
/// The plugin distinguishes "the folder is gone or the grant was withdrawn"
/// (`no_folder`) from an ordinary transfer failure. That distinction is what lets a
/// caller ask for the folder again instead of retrying forever against a permission
/// it no longer has, so it is preserved as a typed exception rather than flattened
/// into a generic failure.
library;

import 'package:flutter/services.dart';
import 'package:forge/features/backup/domain/backup_folder_grant.dart';

final class PlatformBackupFolderGrant implements BackupFolderGrant {
  const PlatformBackupFolderGrant({
    required this.isSupported,
    MethodChannel? channel,
  }) : _channel = channel ?? const MethodChannel(_channelName);

  static const String _channelName = 'app.forge.forge/documents';

  final MethodChannel _channel;

  /// Passed in rather than probed so the composition root decides, and so a test
  /// can exercise the supported path on any host.
  @override
  final bool isSupported;

  @override
  Future<bool> isGranted() async {
    if (!isSupported) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('hasFolder') ?? false;
    } on PlatformException {
      // Unreadable is reported as "no grant". Claiming one exists would be the
      // dangerous direction: the caller would skip asking the user and then fail
      // every backup.
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<String?> request() async {
    if (!isSupported) {
      return null;
    }
    try {
      return await _channel.invokeMethod<String>('requestFolder');
    } on PlatformException {
      // Includes the user declining a lasting grant. Treated as a cancel: there is
      // nothing to report and nothing went wrong.
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<String?> label() async {
    if (!isSupported) {
      return null;
    }
    try {
      return await _channel.invokeMethod<String>('folderLabel');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<void> forget() async {
    if (!isSupported) {
      return;
    }
    try {
      await _channel.invokeMethod<bool>('forgetFolder');
    } on PlatformException {
      // Already released or never held; the caller's intent is satisfied.
    } on MissingPluginException {
      // Nothing to release.
    }
  }

  @override
  Future<void> write(String name, Uint8List bytes) async {
    _requireSupported();
    try {
      await _channel.invokeMethod<bool>('writeInFolder', <String, Object?>{
        'name': name,
        'bytes': bytes,
      });
    } on PlatformException catch (error) {
      throw _mapped(error);
    } on MissingPluginException {
      throw const BackupFolderUnavailable('no_plugin');
    }
  }

  @override
  Future<Uint8List?> read(String name) async {
    _requireSupported();
    try {
      return await _channel.invokeMethod<Uint8List>(
        'readInFolder',
        <String, Object?>{'name': name},
      );
    } on PlatformException catch (error) {
      throw _mapped(error);
    } on MissingPluginException {
      throw const BackupFolderUnavailable('no_plugin');
    }
  }

  @override
  Future<List<String>> list() async {
    _requireSupported();
    try {
      final List<Object?>? names = await _channel.invokeMethod<List<Object?>>(
        'listFolder',
      );
      return <String>[
        for (final Object? name in names ?? const <Object?>[])
          if (name is String) name,
      ];
    } on PlatformException catch (error) {
      throw _mapped(error);
    } on MissingPluginException {
      throw const BackupFolderUnavailable('no_plugin');
    }
  }

  @override
  Future<void> delete(String name) async {
    _requireSupported();
    try {
      await _channel.invokeMethod<bool>('deleteInFolder', <String, Object?>{
        'name': name,
      });
    } on PlatformException catch (error) {
      throw _mapped(error);
    } on MissingPluginException {
      throw const BackupFolderUnavailable('no_plugin');
    }
  }

  void _requireSupported() {
    if (!isSupported) {
      throw const BackupFolderUnavailable('unsupported');
    }
  }

  /// Preserves the plugin's distinction between a lost folder and a failed
  /// transfer, because only the first is worth re-prompting the user for.
  Exception _mapped(PlatformException error) =>
      error.code == 'no_folder' ? BackupFolderUnavailable(error.code) : error;
}
