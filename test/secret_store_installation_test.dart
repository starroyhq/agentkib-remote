import 'dart:async';
import 'dart:io';

import 'package:agentkib_remote/core/secret_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

const _markerKey = 'installation.v1';
const _oldInstallation = '11111111-1111-4111-8111-111111111111';
const _localInstallation = '22222222-2222-4222-8222-222222222222';
const _accountKey = 'account.synthetic.refresh';
const _computerKey = 'computer.synthetic.credentials';
const _oldSecrets = {
  _accountKey: 'synthetic account refresh',
  _computerKey: 'synthetic pairing credentials',
};
const _secureChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);
const _pathChannel = MethodChannel('plugins.flutter.io/path_provider');

class _SecureStorage {
  final values = <String, String>{..._oldSecrets};
  final calls = <(String, String?)>[];
  final deleteStarted = Completer<void>();
  String? failMethod, failKey;
  Completer<void>? deleteGate;

  int count(String method, [String? key]) => calls
      .where((call) => call.$1 == method && (key == null || call.$2 == key))
      .length;

  Future<Object?> handle(MethodCall call) async {
    final arguments = call.arguments as Map<Object?, Object?>;
    final key = arguments['key'] as String?;
    calls.add((call.method, key));
    if (call.method == failMethod && (failKey == null || key == failKey)) {
      failMethod = null;
      failKey = null;
      throw PlatformException(code: 'synthetic_storage_failure');
    }
    switch (call.method) {
      case 'read':
        return values[key];
      case 'write':
        values[key!] = arguments['value'] as String;
      case 'delete':
        values.remove(key);
      case 'deleteAll':
        if (!deleteStarted.isCompleted) deleteStarted.complete();
        await deleteGate?.future;
        values.clear();
      default:
        throw StateError('Unexpected synthetic storage call: ${call.method}');
    }
    return null;
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const store = PlatformSecretStore();
  late Directory directory;
  late _SecureStorage secure;
  var failPath = false;
  File marker() => File('${directory.path}/$_markerKey');

  setUp(() async {
    PlatformSecretStore.resetInstallationCheck();
    directory = await Directory.systemTemp.createTemp('agentkib-installation-');
    secure = _SecureStorage();
    failPath = false;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _secureChannel,
      secure.handle,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_pathChannel, (
      call,
    ) async {
      expect(call.method, 'getApplicationSupportDirectory');
      if (failPath) {
        failPath = false;
        throw PlatformException(code: 'synthetic_path_failure');
      }
      return directory.path;
    });
  });

  tearDown(() async {
    PlatformSecretStore.resetInstallationCheck();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _secureChannel,
      null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_pathChannel, null);
    await directory.delete(recursive: true);
  });

  test(
    'an upgrade claims an installation without erasing old credentials',
    () async {
      expect(await store.read(_accountKey), _oldSecrets[_accountKey]);
      expect(await store.read(_computerKey), _oldSecrets[_computerKey]);
      final installation = await marker().readAsString();
      expect(Uuid.isValidUUID(fromString: installation), isTrue);
      expect(secure.values[_markerKey], installation);
      expect(secure.count('deleteAll'), 0);
      expect(secure.count('write', _markerKey), 1);
      expect(await File('${marker().path}.tmp').exists(), isFalse);

      // A later process with matching markers keeps both the identity and keys.
      PlatformSecretStore.resetInstallationCheck();
      expect(await store.read(_accountKey), _oldSecrets[_accountKey]);
      expect(secure.count('deleteAll'), 0);
      expect(secure.count('write', _markerKey), 1);
    },
  );

  test(
    'a reinstall clears old account and computer credentials before use',
    () async {
      secure.values[_markerKey] = _oldInstallation;
      expect(await store.read(_accountKey), isNull);
      expect(await store.read(_computerKey), isNull);
      final installation = await marker().readAsString();
      expect(Uuid.isValidUUID(fromString: installation), isTrue);
      expect(installation, isNot(_oldInstallation));
      expect(secure.values, {_markerKey: installation});
      expect(secure.count('deleteAll'), 1);
      expect(
        secure.calls.indexOf(('deleteAll', null)),
        lessThan(secure.calls.indexOf(('read', _accountKey))),
      );
    },
  );

  test(
    'a marker from another installation cannot authorize existing keys',
    () async {
      await marker().writeAsString(_localInstallation);
      secure.values[_markerKey] = _oldInstallation;
      expect(await store.read(_computerKey), isNull);
      expect(secure.values, {_markerKey: _localInstallation});
      expect(await marker().readAsString(), _localInstallation);
      expect(secure.count('deleteAll'), 1);
    },
  );

  test('concurrent operations wait for a single reinstall claim', () async {
    secure.values[_markerKey] = _oldInstallation;
    final gate = secure.deleteGate = Completer<void>();
    final read = store.read(_accountKey);
    final write = store.write('new.synthetic', 'new installation value');
    await secure.deleteStarted.future.timeout(const Duration(seconds: 3));
    expect(secure.count('deleteAll'), 1);
    expect(secure.count('read', _accountKey), 0);
    expect(secure.count('write', 'new.synthetic'), 0);
    gate.complete();
    expect(await read, isNull);
    await write;
    expect(secure.count('deleteAll'), 1);
    expect(secure.values['new.synthetic'], 'new installation value');
  });

  test(
    'a directory lookup failure returns no secret and retries safely',
    () async {
      failPath = true;
      await expectLater(
        store.read(_accountKey),
        throwsA(isA<PlatformException>()),
      );
      expect(secure.calls, isEmpty);
      expect(await store.read(_accountKey), _oldSecrets[_accountKey]);
      expect(secure.count('deleteAll'), 0);
    },
  );

  test(
    'an unreadable marker does not erase credentials and can recover',
    () async {
      secure.values[_markerKey] = _oldInstallation;
      // A directory at the marker path deterministically causes a read error,
      // unlike chmod when a test runner has privileges to read protected files.
      final obstruction = await Directory(marker().path).create();
      await expectLater(
        store.read(_accountKey),
        throwsA(isA<FileSystemException>()),
      );
      expect(secure.calls, isEmpty);
      expect(secure.values[_accountKey], _oldSecrets[_accountKey]);
      await obstruction.delete();
      await marker().writeAsString(_oldInstallation);
      expect(await store.read(_accountKey), _oldSecrets[_accountKey]);
      expect(secure.count('deleteAll'), 0);
    },
  );

  test(
    'a failed marker write preserves an upgrade and retries the claim',
    () async {
      final obstruction = await Directory('${marker().path}.tmp').create();
      await expectLater(
        store.read(_computerKey),
        throwsA(isA<FileSystemException>()),
      );
      expect(secure.values, _oldSecrets);
      expect(secure.count('read', _computerKey), 0);
      expect(secure.count('write', _markerKey), 0);
      await obstruction.delete();
      expect(await store.read(_computerKey), _oldSecrets[_computerKey]);
      expect(secure.count('deleteAll'), 0);
      expect(secure.values[_markerKey], await marker().readAsString());
    },
  );

  test(
    'a failed secure marker read cannot expose or erase old credentials',
    () async {
      secure.failMethod = 'read';
      secure.failKey = _markerKey;
      await expectLater(
        store.read(_accountKey),
        throwsA(isA<PlatformException>()),
      );
      expect(secure.values, _oldSecrets);
      expect(secure.count('read', _accountKey), 0);
      expect(await marker().exists(), isFalse);
      expect(await store.read(_accountKey), _oldSecrets[_accountKey]);
      expect(secure.count('deleteAll'), 0);
    },
  );

  test(
    'a failed reinstall cleanup blocks reads and retries before use',
    () async {
      secure.values[_markerKey] = _oldInstallation;
      secure.failMethod = 'deleteAll';
      await expectLater(
        store.read(_accountKey),
        throwsA(isA<PlatformException>()),
      );
      expect(secure.values[_accountKey], _oldSecrets[_accountKey]);
      expect(secure.count('read', _accountKey), 0);
      expect(await marker().exists(), isFalse);
      expect(await store.read(_accountKey), isNull);
      expect(secure.count('deleteAll'), 2);
      expect(secure.values[_markerKey], await marker().readAsString());
    },
  );

  for (final reinstall in [false, true]) {
    test(
      'a failed secure marker write resumes its claim (reinstall=$reinstall)',
      () async {
        if (reinstall) secure.values[_markerKey] = _oldInstallation;
        secure.failMethod = 'write';
        secure.failKey = _markerKey;
        await expectLater(
          store.read(_accountKey),
          throwsA(isA<PlatformException>()),
        );
        final installation = await marker().readAsString();
        expect(secure.values[_markerKey], isNull);
        expect(secure.count('read', _accountKey), 0);
        expect(
          await store.read(_accountKey),
          reinstall ? isNull : _oldSecrets[_accountKey],
        );
        expect(secure.values[_markerKey], installation);
        expect(secure.count('deleteAll'), reinstall ? 1 : 0);
        expect(secure.count('write', _markerKey), 2);
      },
    );
  }
}
