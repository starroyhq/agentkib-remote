import 'dart:convert';
import 'dart:io';

/// Public package identity recorded by pub in the committed lockfile.
final class HostedGlassIdentity {
  const HostedGlassIdentity({required this.version, required this.sha256});

  final String version;
  final String sha256;
}

/// Accepts the simple exact/caret release constraints used by this App.
///
/// This intentionally reads only pub's generated lockfile shape. Build identity
/// must not silently accept a Git checkout, path override or alternate registry.
HostedGlassIdentity parseHostedGlassIdentity(String pubspec, String lock) {
  const packageName = 'flutter_adaptive_liquid_glass';
  if (RegExp(r'^dependency_overrides:', multiLine: true).hasMatch(pubspec)) {
    throw StateError('Build verification does not allow dependency overrides');
  }
  final dependencies = _section(pubspec, 'dependencies', 0);
  final constraint = _field(dependencies, packageName, 2);
  final constraintVersion = constraint == null
      ? null
      : _releaseVersion(
          constraint.startsWith('^') ? constraint.substring(1) : constraint,
        );
  final component = _section(lock, packageName, 2);
  final source = _field(component, 'source', 4);
  final name = _field(component, 'name', 6);
  final url = _field(component, 'url', 6);
  final sha256 = _field(component, 'sha256', 6);
  final version = _field(component, 'version', 4);
  final lockedVersion = version == null ? null : _releaseVersion(version);
  if (constraintVersion == null ||
      source != 'hosted' ||
      name != packageName ||
      url != 'https://pub.dev' ||
      sha256 == null ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(sha256) ||
      lockedVersion == null ||
      !_matchesConstraint(constraint!, constraintVersion, lockedVersion)) {
    throw StateError(
      'Cannot determine matching pub.dev component version and SHA256',
    );
  }
  return HostedGlassIdentity(version: version!, sha256: sha256);
}

String? _section(String text, String name, int indent) {
  final padding = ' ' * indent;
  final matches = RegExp(
    '^$padding$name:[ \\t]*\\r?\\n([\\s\\S]*?)'
    '(?=^$padding\\S|^\\S|(?![\\s\\S]))',
    multiLine: true,
  ).allMatches(text).toList();
  return matches.length == 1 ? matches.single.group(1) : null;
}

String? _field(String? block, String name, int indent) {
  if (block == null) return null;
  final padding = ' ' * indent;
  final matches = RegExp(
    '^$padding$name: (?:"([^"\\r\\n]*)"|\'([^\'\\r\\n]*)\'|([^\\s]+))[ \\t]*\\r?\$',
    multiLine: true,
  ).allMatches(block).toList();
  if (matches.length != 1) return null;
  final match = matches.single;
  return match.group(1) ?? match.group(2) ?? match.group(3);
}

List<int>? _releaseVersion(String version) {
  if (!RegExp(
    r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$',
  ).hasMatch(version)) {
    return null;
  }
  return version.split('.').map(int.parse).toList();
}

bool _matchesConstraint(
  String constraint,
  List<int> minimum,
  List<int> actual,
) {
  if (!constraint.startsWith('^')) {
    return _compareVersions(actual, minimum) == 0;
  }
  // Dart caret bounds stop at the next nonzero major/minor/patch component.
  final upper = [...minimum];
  final index = minimum[0] != 0 ? 0 : (minimum[1] != 0 ? 1 : 2);
  upper[index]++;
  for (var i = index + 1; i < upper.length; i++) {
    upper[i] = 0;
  }
  return _compareVersions(actual, minimum) >= 0 &&
      _compareVersions(actual, upper) < 0;
}

int _compareVersions(List<int> left, List<int> right) {
  for (var i = 0; i < left.length; i++) {
    final comparison = left[i].compareTo(right[i]);
    if (comparison != 0) return comparison;
  }
  return 0;
}

/// Run from the App checkout. The output contains public build identity only.
Future<void> main(List<String> arguments) async {
  final options = <String, String>{};
  for (var i = 0; i < arguments.length; i++) {
    if (arguments[i] == '--device-debug') {
      options['--device-debug'] = 'true';
      continue;
    }
    if (i + 1 >= arguments.length ||
        !{
          '--environment',
          '--output',
          '--extra-defines',
        }.contains(arguments[i])) {
      throw ArgumentError(
        'Expected --environment dev|prod --output FILE '
        '[--extra-defines FILE] [--device-debug]',
      );
    }
    options[arguments[i]] = arguments[++i];
  }
  final environment = options['--environment'];
  final output = options['--output'];
  final deviceDebug = options['--device-debug'] == 'true';
  if (!{'dev', 'prod'}.contains(environment) || output == null) {
    throw ArgumentError('An explicit environment and output file are required');
  }
  if (deviceDebug &&
      (environment != 'dev' || options.containsKey('--extra-defines'))) {
    throw StateError(
      'Device debugging requires dev identity and fixed production services',
    );
  }
  if (File('pubspec_overrides.yaml').existsSync()) {
    throw StateError(
      'Build verification requires the locked pub.dev dependency',
    );
  }
  final status = await Process.run('git', ['status', '--porcelain']);
  if (status.exitCode != 0 ||
      !deviceDebug && '${status.stdout}'.trim().isNotEmpty) {
    throw StateError('Reproducible build identity requires a clean checkout');
  }
  final pubspec = File('pubspec.yaml').readAsStringSync();
  final lock = File('pubspec.lock').readAsStringSync();
  final version = RegExp(
    r'^version: (\d+\.\d+\.\d+)\+(\d+)$',
    multiLine: true,
  ).firstMatch(pubspec);
  final component = parseHostedGlassIdentity(pubspec, lock);
  final commit = await Process.run('git', ['rev-parse', 'HEAD']);
  final appSha = '${commit.stdout}'.trim();
  if (commit.exitCode != 0 ||
      !RegExp(r'^[a-f0-9]{40}$').hasMatch(appSha) ||
      version == null) {
    throw StateError(
      'Cannot determine matching App/component/version identity',
    );
  }
  final defines = <String, Object>{
    'AGENTKIB_DEV': environment == 'dev',
    'AGENTKIB_APP_VERSION': version.group(1)!,
    'AGENTKIB_BUILD_NUMBER': version.group(2)!,
    // A live session changes after launch. Never report HEAD as the identity
    // of the running, hot-reloaded working tree or a reproducible release.
    'AGENTKIB_APP_SHA': deviceDebug ? 'unknown' : appSha,
    if (deviceDebug) ...{
      'AGENTKIB_DEVICE_DEBUG': true,
      'AGENTKIB_WORKTREE_BASE_SHA': appSha,
      'AGENTKIB_SOURCE_DIRTY': '${status.stdout}'.trim().isNotEmpty,
    },
    // Preserve the diagnostic key; hosted packages use their archive SHA256.
    'AGENTKIB_GLASS_SHA': component.sha256,
  };
  final extraPath = options['--extra-defines'];
  if (environment == 'dev' && extraPath == null && !deviceDebug) {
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
    'Build identity written: $environment${deviceDebug ? ' live device debug (unverified working tree)' : ''}, base $appSha, '
    'component ${component.version}, SHA256 ${component.sha256}',
  );
}
