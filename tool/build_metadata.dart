import 'dart:convert';
import 'dart:io';

/// Run from the App checkout. The output contains public build identity only.
Future<void> main(List<String> arguments) async {
  final options = <String, String>{};
  for (var i = 0; i < arguments.length; i += 2) {
    if (i + 1 >= arguments.length ||
        !{
          '--environment',
          '--output',
          '--extra-defines',
        }.contains(arguments[i])) {
      throw ArgumentError(
        'Expected --environment dev|prod --output FILE '
        '[--extra-defines FILE]',
      );
    }
    options[arguments[i]] = arguments[i + 1];
  }
  final environment = options['--environment'];
  final output = options['--output'];
  if (!{'dev', 'prod'}.contains(environment) || output == null) {
    throw ArgumentError('An explicit environment and output file are required');
  }
  if (File('pubspec_overrides.yaml').existsSync()) {
    throw StateError('Build verification requires the locked Git dependency');
  }
  final status = await Process.run('git', ['status', '--porcelain']);
  if (status.exitCode != 0 || '${status.stdout}'.trim().isNotEmpty) {
    throw StateError('Reproducible build identity requires a clean checkout');
  }
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final lock = File('pubspec.lock').readAsStringSync();
  final version = RegExp(
    r'^version: (\d+\.\d+\.\d+)\+(\d+)$',
    multiLine: true,
  ).firstMatch(pubspec);
  final component = RegExp(
    r'^  flutter_adaptive_liquid_glass:\n([\s\S]*?)(?=^  \w|^sdks:)',
    multiLine: true,
  ).firstMatch(lock)?.group(1);
  final componentSha = RegExp(
    r'resolved-ref: "?([a-f0-9]{40})"?',
  ).firstMatch(component ?? '')?.group(1);
  final commit = await Process.run('git', ['rev-parse', 'HEAD']);
  final appSha = '${commit.stdout}'.trim();
  if (commit.exitCode != 0 ||
      !RegExp(r'^[a-f0-9]{40}$').hasMatch(appSha) ||
      version == null ||
      componentSha == null ||
      !pubspec.contains('ref: $componentSha')) {
    throw StateError(
      'Cannot determine matching App/component/version identity',
    );
  }
  final defines = <String, Object>{
    'AGENTKIB_DEV': environment == 'dev',
    'AGENTKIB_APP_VERSION': version.group(1)!,
    'AGENTKIB_BUILD_NUMBER': version.group(2)!,
    'AGENTKIB_APP_SHA': appSha,
    'AGENTKIB_GLASS_SHA': componentSha,
  };
  final extraPath = options['--extra-defines'];
  if (environment == 'dev' && extraPath == null) {
    throw StateError(
      'Development builds require explicit test API/account origins',
    );
  }
  if (extraPath != null) {
    if (environment != 'dev') {
      throw StateError('Local test definitions are limited to development');
    }
    final extra =
        jsonDecode(File(extraPath).readAsStringSync()) as Map<String, dynamic>;
    const allowed = {
      'AGENTKIB_DEV',
      'AGENTKIB_API_ORIGIN',
      'AGENTKIB_ACCOUNT_ORIGIN',
      'AGENTKIB_TEST_CA_PEM_BASE64',
    };
    if (extra.keys.any((key) => !allowed.contains(key)) ||
        '${extra['AGENTKIB_DEV']}' != 'true' ||
        !extra.containsKey('AGENTKIB_API_ORIGIN') ||
        !extra.containsKey('AGENTKIB_ACCOUNT_ORIGIN')) {
      throw StateError(
        'Expected explicit development API/account test definitions',
      );
    }
    defines.addAll(extra.cast<String, Object>());
  }
  final file = File(output);
  file.parent.createSync(recursive: true);
  file.writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert(defines)}\n',
  );
  stdout.writeln(
    'Build identity written: $environment, App $appSha, component $componentSha',
  );
}
