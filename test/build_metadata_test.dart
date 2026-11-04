import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/build_metadata.dart';

const _sha256 =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

String _pubspec([String constraint = '^0.1.1']) =>
    '''
name: sample_app
version: 0.2.1+3
dependencies:
  flutter:
    sdk: flutter
  flutter_adaptive_liquid_glass: $constraint
dev_dependencies:
  flutter_test:
    sdk: flutter
''';

String _lock({
  String source = 'hosted',
  String name = 'flutter_adaptive_liquid_glass',
  String url = 'https://pub.dev',
  String hash = _sha256,
  String version = '0.1.1',
}) =>
    '''
packages:
  flutter_adaptive_liquid_glass:
    dependency: "direct main"
    description:
      name: $name
      sha256: "$hash"
      url: "$url"
    source: $source
    version: "$version"
  flutter_test:
    dependency: "direct dev"
    description: flutter
    source: sdk
    version: "0.0.0"
sdks:
  dart: ">=3.11.0 <4.0.0"
''';

void main() {
  test(
    'CI command emits hosted identity and still refuses dirty/override builds',
    () async {
      final temporary = await Directory.systemTemp.createTemp(
        'build-identity-',
      );
      addTearDown(() => temporary.delete(recursive: true));
      final script = File('tool/build_metadata.dart').absolute.path;
      await File('${temporary.path}/pubspec.yaml').writeAsString(_pubspec());
      await File('${temporary.path}/pubspec.lock').writeAsString(_lock());
      await File('${temporary.path}/.gitignore').writeAsString('build/\n');
      Future<ProcessResult> git(List<String> arguments) => Process.run('git', [
        '-c',
        'commit.gpgsign=false',
        '-c',
        'core.hooksPath=/dev/null',
        ...arguments,
      ], workingDirectory: temporary.path);
      for (final arguments in [
        ['init', '-q', '--template='],
        ['add', '.'],
        [
          '-c',
          'user.name=Fixture',
          '-c',
          'user.email=fixture@example.test',
          'commit',
          '-qm',
          'Synthetic build identity',
        ],
      ]) {
        final result = await git(arguments);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      }
      Future<ProcessResult> build() => Process.run('dart', [
        script,
        '--environment',
        'prod',
        '--output',
        'build/defines.json',
      ], workingDirectory: temporary.path);
      final result = await build();
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final defines =
          jsonDecode(
                await File(
                  '${temporary.path}/build/defines.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      expect(defines['AGENTKIB_GLASS_SHA'], _sha256);
      expect(defines['AGENTKIB_APP_VERSION'], '0.2.1');
      expect(defines['AGENTKIB_BUILD_NUMBER'], '3');
      expect(defines['AGENTKIB_DEV'], false);
      expect(defines['AGENTKIB_APP_SHA'], matches(r'^[a-f0-9]{40}$'));

      final override = File('${temporary.path}/pubspec_overrides.yaml');
      await override.writeAsString('dependency_overrides: {}\n');
      final overridden = await build();
      expect(overridden.exitCode, isNot(0));
      expect('${overridden.stderr}', contains('locked pub.dev dependency'));
      await override.delete();
      await File(
        '${temporary.path}/pubspec.yaml',
      ).writeAsString('${_pubspec()}# Uncommitted change\n');
      final dirty = await build();
      expect(dirty.exitCode, isNot(0));
      expect('${dirty.stderr}', contains('requires a clean checkout'));

      Future<ProcessResult> deviceDebug({
        String environment = 'dev',
        List<String> extra = const [],
      }) => Process.run('dart', [
        script,
        '--environment',
        environment,
        '--device-debug',
        '--output',
        'build/device-debug.json',
        ...extra,
      ], workingDirectory: temporary.path);
      final liveDebug = await deviceDebug();
      expect(liveDebug.exitCode, 0, reason: '${liveDebug.stderr}');
      final liveDefines =
          jsonDecode(
                await File(
                  '${temporary.path}/build/device-debug.json',
                ).readAsString(),
              )
              as Map<String, dynamic>;
      expect(liveDefines['AGENTKIB_DEV'], true);
      expect(liveDefines['AGENTKIB_DEVICE_DEBUG'], true);
      expect(liveDefines['AGENTKIB_SOURCE_DIRTY'], true);
      expect(liveDefines['AGENTKIB_APP_SHA'], 'unknown');
      expect(
        liveDefines['AGENTKIB_WORKTREE_BASE_SHA'],
        defines['AGENTKIB_APP_SHA'],
      );
      expect(liveDefines.containsKey('AGENTKIB_API_ORIGIN'), false);
      expect(liveDefines.containsKey('AGENTKIB_TEST_CA_PEM_BASE64'), false);
      expect((await deviceDebug(environment: 'prod')).exitCode, isNot(0));
      expect(
        (await deviceDebug(extra: ['--extra-defines', 'test.json'])).exitCode,
        isNot(0),
      );
      await override.writeAsString('dependency_overrides: {}\n');
      expect((await deviceDebug()).exitCode, isNot(0));
    },
  );

  test('reads the hosted version and archive SHA256', () {
    final identity = parseHostedGlassIdentity(_pubspec(), _lock());
    expect(identity.version, '0.1.1');
    expect(identity.sha256, _sha256);
  });

  test('accepts exact and compatible caret release versions', () {
    for (final versions in [
      ['0.1.1', '0.1.1'],
      ['"^0.1.1"', '0.1.2'],
      ["'^0.1.1'", '0.1.20'],
      ['^1.2.3', '1.3.0'],
      ['^0.0.1', '0.0.1'],
    ]) {
      expect(
        parseHostedGlassIdentity(
          _pubspec(versions[0]),
          _lock(version: versions[1]),
        ).version,
        versions[1],
      );
    }
  });

  test('rejects versions outside the declared constraint', () {
    for (final versions in [
      ['0.1.1', '0.1.2'],
      ['^0.1.1', '0.1.0'],
      ['^0.1.1', '0.2.0'],
      ['^1.2.3', '2.0.0'],
      ['^0.0.1', '0.0.2'],
      ['^0.1.1', '0.1.2-beta'],
      ['any', '0.1.1'],
      ['>=0.1.1', '0.1.1'],
    ]) {
      expect(
        () => parseHostedGlassIdentity(
          _pubspec(versions[0]),
          _lock(version: versions[1]),
        ),
        throwsStateError,
      );
    }
  });

  test('rejects Git, path, alternate hosts and mismatched package names', () {
    for (final lock in [
      _lock(source: 'git'),
      _lock(source: 'path'),
      _lock(url: 'https://packages.example'),
      _lock(url: 'http://pub.dev'),
      _lock(name: 'different_package'),
    ]) {
      expect(
        () => parseHostedGlassIdentity(_pubspec(), lock),
        throwsStateError,
      );
    }
  });

  test('rejects missing, malformed or old Git-length hashes', () {
    for (final hash in ['', 'a' * 40, 'a' * 63, 'a' * 65, 'g' * 64]) {
      expect(
        () => parseHostedGlassIdentity(_pubspec(), _lock(hash: hash)),
        throwsStateError,
      );
    }
    expect(
      () => parseHostedGlassIdentity(
        _pubspec(),
        _lock().replaceFirst('      sha256: "$_sha256"\n', ''),
      ),
      throwsStateError,
    );
  });

  test('rejects nested Git/path declarations and dependency overrides', () {
    for (final pubspec in [
      _pubspec('\n    path: ../component'),
      _pubspec('\n    git: https://example.com/component.git'),
      '${_pubspec()}dependency_overrides:\n'
          '  flutter_adaptive_liquid_glass: 0.1.2\n',
      _pubspec().replaceFirst('dependencies:', 'dev_dependencies:'),
    ]) {
      expect(
        () => parseHostedGlassIdentity(pubspec, _lock()),
        throwsStateError,
      );
    }
  });

  test('rejects ambiguous duplicate identity fields', () {
    expect(
      () => parseHostedGlassIdentity(
        _pubspec().replaceFirst(
          '  flutter_adaptive_liquid_glass: ^0.1.1',
          '  flutter_adaptive_liquid_glass: ^0.1.1\n'
              '  flutter_adaptive_liquid_glass: ^0.1.2',
        ),
        _lock(),
      ),
      throwsStateError,
    );
    expect(
      () => parseHostedGlassIdentity(
        _pubspec(),
        _lock().replaceFirst(
          '    source: hosted',
          '    source: hosted\n    source: git',
        ),
      ),
      throwsStateError,
    );
  });
}
