import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class PlatformSecretStore implements SecretStore {
  const PlatformSecretStore();
  static const _storage = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
  );
  static const _androidPersistence = MethodChannel(
    'ai.agentkib.remote/diagnostics_secure_storage',
  );

  /// Names this installation, in the secure store and in a file of the app.
  static const _installationKey = 'installation.v1';
  static Future<void>? _installation;

  /// Simulates a new process after all storage operations have settled.
  @visibleForTesting
  static void resetInstallationCheck() => _installation = null;

  @override
  Future<String?> read(String key) async {
    await _installed();
    return _storage.read(key: key);
  }

  @override
  Future<void> write(String key, String value) async {
    await _installed();
    await _storage.write(key: key, value: value);
  }

  @override
  Future<void> delete(String key) async {
    await _installed();
    await _storage.delete(key: key);
  }

  /// Wait for the encrypted write to survive Android process termination.
  Future<void> writeDurably(String key, String value) async {
    await write(key, value);
    await _confirmAndroidPersistence();
  }

  /// Wait for the encrypted delete to survive Android process termination.
  Future<void> deleteDurably(String key) async {
    await delete(key);
    await _confirmAndroidPersistence();
  }

  static Future<void> _confirmAndroidPersistence() async {
    if (!Platform.isAndroid) return;
    if (await _androidPersistence.invokeMethod<bool>('commit') != true) {
      throw PlatformException(code: 'secure_storage_commit_failed');
    }
  }

  /// Runs [_claimInstallation] once per process, before the first read or
  /// write; a failed check runs again on the next use.
  static Future<void> _installed() => _installation ??= () async {
    try {
      await _claimInstallation();
    } catch (_) {
      _installation = null;
      rethrow;
    }
  }();

  /// iOS keeps an app's keychain items after the app is deleted, so a
  /// reinstalled app would come back signed in and paired with computers.
  /// The app's own files are deleted with it. An installation ID in the
  /// keychain without the same ID in the app's files therefore belongs to an
  /// earlier installation, and the keychain is cleared before anything reads
  /// it. Android deletes both with the app, so there is nothing to clear there.
  ///
  /// Earlier versions wrote no ID, and their data is kept on the first launch
  /// after an update. An earlier version deleted before it was ever updated
  /// cannot be told apart from an update, so its keychain is kept once.
  static Future<void> _claimInstallation() async {
    final marker = File(
      '${(await getApplicationSupportDirectory()).path}/$_installationKey',
    );
    final local = await _readMarker(marker);
    final stored = await _storage.read(key: _installationKey);
    if (local != null && local == stored) return;
    if (stored != null) await _storage.deleteAll();
    // The file first: an interrupted claim then never looks like a reinstall
    // on the next launch.
    final id = local ?? const Uuid().v4();
    if (local == null) await _writeMarker(marker, id);
    await _storage.write(key: _installationKey, value: id);
  }

  static Future<String?> _readMarker(File marker) async {
    try {
      final value = (await marker.readAsString()).trim();
      return Uuid.isValidUUID(fromString: value) ? value : null;
    } on FileSystemException catch (error) {
      // Only absence proves that the app's marker is gone. A locked or
      // unreadable file must not be mistaken for a reinstall and erase keys.
      if (error.osError?.errorCode == 2) return null;
      rethrow;
    }
  }

  /// Written to a temporary file and renamed, so the marker is either
  /// complete or absent.
  static Future<void> _writeMarker(File marker, String id) async {
    await marker.parent.create(recursive: true);
    final next = File('${marker.path}.tmp');
    await next.writeAsString(id, flush: true);
    await next.rename(marker.path);
  }
}
