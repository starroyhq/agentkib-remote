import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_remote/core/diagnostics.dart';
import 'package:agentkib_remote/core/diagnostics_screen.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef DiagnosticDisk = ({
  Map<String, String> secrets,
  Map<String, Object> prefs,
});

/// Every simulated process starts with its own copy of the persisted keys.
class DiagnosticPreferences implements SharedPreferences {
  DiagnosticPreferences([Map<String, Object>? image]) : values = {...?image};

  final Map<String, Object> values;
  void Function(String)? beforeRemoval;

  @override
  Object? get(String key) => values[key];

  @override
  String? getString(String key) => values[key] as String?;

  @override
  Future<void> reload() async {}

  @override
  Future<bool> remove(String key) async {
    beforeRemoval?.call(key);
    values.remove(key);
    return true;
  }

  @override
  Future<bool> setString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The native channel reads the file instead of trusting the pre-write JSON.
class DiagnosticShareProbe {
  static const _pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  static const _shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
  static const _origin = Rect.fromLTWH(1, 1, 10, 10);

  DiagnosticShareProbe() {
    _messenger.setMockMethodCallHandler(_pathChannel, (call) async {
      expect(call.method, 'getTemporaryDirectory');
      return _directory.path;
    });
    _messenger.setMockMethodCallHandler(_shareChannel, (call) async {
      expect(call.method, 'share');
      final path = (call.arguments['paths'] as List).single as String;
      final source = File(path);
      _delivered.add(jsonDecode(source.readAsStringSync()) as Map);
      return null;
    });
  }

  final _directory = Directory.systemTemp.createTempSync(
    'diagnostics-terminal-',
  );
  final _messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final _delivered = <Map>[];

  /// Verifies one normal channel delivery, then discards the captured bytes.
  Future<Map> deliver(DiagnosticExport output, {required String reason}) async {
    expect(_delivered, isEmpty, reason: reason);
    await shareDiagnosticFile(output.document, _origin, output.isCurrent);
    expect(_delivered, hasLength(1), reason: reason);
    final file = _delivered.removeLast();
    expect(_directory.listSync(), isEmpty, reason: reason);
    return file;
  }

  /// Let the real writer finish, but hold completion before the last guard.
  Future<PendingDiagnosticShare> holdWritten(DiagnosticExport output) async {
    final entered = Completer<File>();
    final release = Completer<void>();
    final fileZone = Zone.current;
    final deliveredBefore = _delivered.length;
    final handingOff = IOOverrides.runZoned(
      () => shareDiagnosticFile(output.document, _origin, output.isCurrent),
      createFile: (path) {
        final file = fileZone.run(() => File(path));
        if (path.endsWith('/agentkib-diagnostics.json')) {
          return _HeldDiagnosticFile(file, entered, release.future);
        }
        return file;
      },
    );
    final file = await Future.any([
      entered.future,
      handingOff.then<File>(
        (_) => throw StateError('Sharing completed before writing a file'),
      ),
    ]);
    expect(file.readAsStringSync(), output.document);
    return PendingDiagnosticShare(() async {
      release.complete();
      await handingOff;
      expect(file.existsSync(), isFalse);
      final payload = _delivered.length == deliveredBefore
          ? null
          : _delivered.removeLast();
      expect(_delivered, hasLength(deliveredBefore));
      return payload;
    });
  }

  void close() {
    _messenger.setMockMethodCallHandler(_pathChannel, null);
    _messenger.setMockMethodCallHandler(_shareChannel, null);
    _directory.deleteSync(recursive: true);
  }
}

class PendingDiagnosticShare {
  PendingDiagnosticShare(this._finish);
  final Future<Map?> Function() _finish;
  Future<Map?>? _result;

  Future<Map?> finish() => _result ??= _finish();
}

class _HeldDiagnosticFile implements File {
  _HeldDiagnosticFile(this._file, this._entered, this._release);

  final File _file;
  final Completer<File> _entered;
  final Future<void> _release;

  @override
  String get path => _file.path;

  @override
  String readAsStringSync({Encoding encoding = utf8}) =>
      _file.readAsStringSync(encoding: encoding);

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    final file = await _file.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    _entered.complete(file);
    await _release;
    return file;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
