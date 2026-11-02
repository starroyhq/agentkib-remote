import 'dart:convert';
import 'dart:io';

/// Collects native-asset symbols without changing signed application binaries.
///
/// This deliberately uses the system tools with argument lists, not a shell.
typedef SymbolsCommandRunner =
    Future<SymbolsCommandResult> Function(
      String executable,
      List<String> arguments,
    );

class SymbolsCommandResult {
  const SymbolsCommandResult(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final String stdout;
  final String stderr;
}

class ArchiveSymbolsException implements Exception {
  ArchiveSymbolsException(this.category, [String? target])
    : target = target == null ? null : _safeLabel(target);

  final String category;
  final String? target;

  @override
  String toString() =>
      'iOS symbols: $category${target == null ? '' : ' ($target)'}';
}

class ArchiveSymbolsOptions {
  ArchiveSymbolsOptions._(this.command, this.values);

  factory ArchiveSymbolsOptions.parse(List<String> arguments) {
    if (arguments.isEmpty || !{'collect', 'verify'}.contains(arguments.first)) {
      throw ArchiveSymbolsException('invalid_arguments');
    }
    final command = arguments.first;
    final allowed = command == 'collect'
        ? {'--native-assets', '--app', '--symbols-dir'}
        : {'--archive', '--symbols-dir'};
    final values = <String, String>{};
    for (var i = 1; i < arguments.length; i += 2) {
      if (i + 1 >= arguments.length ||
          !allowed.contains(arguments[i]) ||
          values.containsKey(arguments[i]) ||
          arguments[i + 1].isEmpty ||
          arguments[i + 1].startsWith('--')) {
        throw ArchiveSymbolsException('invalid_arguments');
      }
      values[arguments[i]] = arguments[i + 1];
    }
    final required = command == 'collect'
        ? {'--native-assets', '--app', '--symbols-dir'}
        : {'--archive'};
    if (!values.keys.toSet().containsAll(required)) {
      throw ArchiveSymbolsException('invalid_arguments');
    }
    return ArchiveSymbolsOptions._(command, values);
  }

  final String command;
  final Map<String, String> values;
}

Future<SymbolsCommandResult> _systemRunner(
  String executable,
  List<String> arguments,
) async {
  final result = await Process.run(executable, arguments);
  return SymbolsCommandResult(
    result.exitCode,
    result.stdout.toString(),
    result.stderr.toString(),
  );
}

String _baseName(String path) =>
    path.replaceAll(RegExp(r'[/\\]+$'), '').split(RegExp(r'[/\\]')).last;

String _safeLabel(String value) {
  final label = _baseName(value).replaceAll(RegExp(r'[^A-Za-z0-9_. -]'), '_');
  return label.length > 100 ? label.substring(0, 100) : label;
}

class IOSArchiveSymbols {
  IOSArchiveSymbols({SymbolsCommandRunner? runner, void Function(String)? log})
    : _runner = runner ?? _systemRunner,
      _log = log ?? stdout.writeln;

  final SymbolsCommandRunner _runner;
  final void Function(String) _log;
  final _verifiedDwarf = <String>{};

  Future<Set<String>?> _manifestFrameworks(Directory app) async {
    final manifest = File(
      '${app.path}/Frameworks/App.framework/flutter_assets/NativeAssetsManifest.json',
    );
    if (!await manifest.exists()) return null;
    try {
      final decoded = jsonDecode(await manifest.readAsString());
      if (decoded is! Map || decoded['native-assets'] is! Map) {
        throw const FormatException();
      }
      final frameworks = <String>{};
      for (final platform in (decoded['native-assets'] as Map).entries) {
        if (platform.key is! String ||
            !(platform.key as String).startsWith('ios_')) {
          continue;
        }
        if (platform.value is! Map) throw const FormatException();
        for (final asset in (platform.value as Map).values) {
          if (asset is! List || asset.isEmpty) throw const FormatException();
          if (asset.first != 'absolute') continue;
          if (asset.length != 2 || asset[1] is! String) {
            throw const FormatException();
          }
          final components = (asset[1] as String).split('/');
          if (components.length != 2 ||
              !components.first.endsWith('.framework') ||
              components.first.contains('\\') ||
              components.first == '.framework' ||
              components.last.isEmpty ||
              components.last == '..' ||
              components.last.contains('\\')) {
            throw const FormatException();
          }
          frameworks.add(components.first);
        }
      }
      return frameworks;
    } on FormatException {
      throw ArchiveSymbolsException('invalid_native_assets_manifest');
    }
  }

  Future<SymbolsCommandResult> _run(
    String executable,
    List<String> arguments,
    String target,
  ) async {
    try {
      final result = await _runner(executable, arguments);
      if (result.exitCode != 0) {
        throw ArchiveSymbolsException('command_failed', target);
      }
      return result;
    } on ArchiveSymbolsException {
      rethrow;
    } catch (_) {
      // Tool output can contain private paths. Only expose a fixed category.
      throw ArchiveSymbolsException('command_unavailable', target);
    }
  }

  Future<String> _bundleBinary(Directory bundle) async {
    final target = _baseName(bundle.path);
    final result = await _run('/usr/bin/plutil', [
      '-extract',
      'CFBundleExecutable',
      'raw',
      '-o',
      '-',
      '${bundle.path}/Info.plist',
    ], target);
    final executable = result.stdout.trim();
    if (executable.isEmpty ||
        executable == '.' ||
        executable == '..' ||
        executable.contains(RegExp(r'[/\\\r\n]'))) {
      throw ArchiveSymbolsException('invalid_bundle_executable', target);
    }
    final path = '${bundle.path}/$executable';
    if (!await File(path).exists()) {
      throw ArchiveSymbolsException('missing_bundle_binary', target);
    }
    return path;
  }

  Future<Map<String, String>> _uuids(String path, String target) async {
    final result = await _run('xcrun', ['dwarfdump', '--uuid', path], target);
    final slices = <String, String>{};
    final pattern = RegExp(
      r'^UUID: ([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}) \(([^)]+)\)',
      multiLine: true,
    );
    for (final match in pattern.allMatches(result.stdout)) {
      final architecture = match.group(2)!;
      final uuid = match.group(1)!.toUpperCase();
      if (slices.containsKey(architecture)) {
        throw ArchiveSymbolsException('ambiguous_binary_architecture', target);
      }
      slices[architecture] = uuid;
    }
    if (slices.isEmpty) {
      throw ArchiveSymbolsException('missing_binary_uuid', target);
    }
    return slices;
  }

  bool _sameSlices(Map<String, String> left, Map<String, String> right) =>
      left.length == right.length &&
      left.entries.every((entry) => right[entry.key] == entry.value);

  Future<String> _dwarfBinary(Directory symbols) async {
    final directory = Directory('${symbols.path}/Contents/Resources/DWARF');
    if (!await directory.exists()) {
      throw ArchiveSymbolsException('missing_dwarf', _baseName(symbols.path));
    }
    final files = await directory
        .list(followLinks: false)
        .where((entity) => entity is File)
        .toList();
    if (files.length != 1) {
      throw ArchiveSymbolsException(
        'invalid_dwarf_bundle',
        _baseName(symbols.path),
      );
    }
    return files.single.path;
  }

  Future<void> _validateSymbols(
    Directory symbols,
    Map<String, String> required,
    String target, {
    bool allowFlutterAot = false,
    bool verifyDwarf = false,
  }) async {
    final dwarf = await _dwarfBinary(symbols);
    if (!_sameSlices(await _uuids(dwarf, target), required)) {
      throw ArchiveSymbolsException('symbol_uuid_mismatch', target);
    }
    for (final architecture in required.keys) {
      final result = await _run('xcrun', [
        'otool',
        '-arch',
        architecture,
        '-l',
        dwarf,
      ], target);
      // A dSYM can carry the correct LC_UUID while having no debug data.
      // Inspect each slice's section table rather than dumping large DWARF data.
      final sections = result.stdout.split(
        RegExp(r'^\s*Section\s*$', multiLine: true),
      );
      bool hasSection(String name) => sections.skip(1).any((section) {
        if (!RegExp(
              '^\\s*sectname\\s+$name\\s*\$',
              multiLine: true,
            ).hasMatch(section) ||
            !RegExp(
              r'^\s*segname\s+__DWARF\s*$',
              multiLine: true,
            ).hasMatch(section)) {
          return false;
        }
        final size = RegExp(
          r'^\s*size\s+0x([0-9a-fA-F]+)\s*$',
          multiLine: true,
        ).firstMatch(section);
        return size != null &&
            BigInt.parse(size.group(1)!, radix: 16) > BigInt.zero;
      });
      if (!hasSection('__debug_info') || !hasSection('__debug_line')) {
        if (!allowFlutterAot) {
          throw ArchiveSymbolsException('empty_debug_info', target);
        }
        final markers = await _run('xcrun', [
          'nm',
          '-arch',
          architecture,
          '-gU',
          dwarf,
        ], target);
        for (final snapshot in ['Isolate', 'Vm']) {
          for (final kind in ['Data', 'Instructions']) {
            final symbol = '_kDart${snapshot}Snapshot$kind';
            final symbolType = kind == 'Instructions' ? 'T' : '[SDR]';
            if (!RegExp(
              '^[0-9a-fA-F]+\\s+$symbolType\\s+$symbol\$',
              multiLine: true,
            ).hasMatch(markers.stdout)) {
              throw ArchiveSymbolsException(
                'missing_flutter_aot_symbols',
                target,
              );
            }
          }
        }
      } else if (verifyDwarf) {
        final stat = await File(dwarf).stat();
        final verificationKey =
            '$dwarf:$architecture:${stat.size}:${stat.modified.microsecondsSinceEpoch}';
        if (_verifiedDwarf.contains(verificationKey)) continue;
        await _run('xcrun', [
          'dwarfdump',
          '--arch=$architecture',
          '--verify',
          '--quiet',
          dwarf,
        ], target);
        final units = await _run('xcrun', [
          'dwarfdump',
          '--arch=$architecture',
          '--debug-info',
          '--recurse-depth=0',
          dwarf,
        ], target);
        if (!units.stdout.contains('DW_TAG_compile_unit') ||
            !units.stdout.contains('DW_AT_stmt_list')) {
          throw ArchiveSymbolsException('missing_dwarf_compile_units', target);
        }
        _verifiedDwarf.add(verificationKey);
      }
    }
  }

  Future<List<Directory>> _findBundles(
    Directory root,
    String suffix, {
    int maximumDepth = 6,
    int maximumDirectories = 4096,
  }) async {
    if (!await root.exists()) return [];
    final found = <Directory>[];
    var visited = 0;
    Future<void> walk(Directory current, int depth) async {
      if (++visited > maximumDirectories) {
        throw ArchiveSymbolsException('symbol_search_limit');
      }
      await for (final entity in current.list(followLinks: false)) {
        if (entity is! Directory) continue;
        if (entity.path.endsWith(suffix)) {
          found.add(entity);
        } else if (depth < maximumDepth) {
          await walk(entity, depth + 1);
        }
      }
    }

    await walk(root, 0);
    found.sort((a, b) => a.path.compareTo(b.path));
    return found;
  }

  Future<Directory?> _matchingSymbols(
    Iterable<Directory> candidates,
    Map<String, String> required,
    String target, {
    bool allowFlutterAot = false,
    bool verifyDwarf = false,
  }) async {
    for (final candidate in candidates) {
      try {
        await _validateSymbols(
          candidate,
          required,
          target,
          allowFlutterAot: allowFlutterAot,
          verifyDwarf: verifyDwarf,
        );
        return candidate;
      } on ArchiveSymbolsException catch (error) {
        // A search directory can contain symbols for another build. Never use
        // them, and never replace them merely because their name looks right.
        if (!{
          'symbol_uuid_mismatch',
          'missing_binary_uuid',
          'missing_dwarf',
          'invalid_dwarf_bundle',
          'empty_debug_info',
          'ambiguous_binary_architecture',
          'missing_flutter_aot_symbols',
          'missing_dwarf_compile_units',
        }.contains(error.category)) {
          rethrow;
        }
      }
    }
    return null;
  }

  Future<void> _publishSymbols(
    Directory source,
    Directory symbolsDirectory,
    String name,
    Map<String, String> required,
    String target, {
    bool allowFlutterAot = false,
    bool verifyDwarf = false,
    String? replaceNativeExecutable,
  }) async {
    await symbolsDirectory.create(recursive: true);
    final destination = Directory('${symbolsDirectory.path}/$name');
    Future<bool> existingMatches() async {
      final type = await FileSystemEntity.type(
        destination.path,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) return false;
      if (type != FileSystemEntityType.directory) {
        throw ArchiveSymbolsException('unsafe_symbol_destination', target);
      }
      try {
        await _validateSymbols(
          destination,
          required,
          target,
          allowFlutterAot: allowFlutterAot,
          verifyDwarf: verifyDwarf,
        );
        return true;
      } on ArchiveSymbolsException {
        if (replaceNativeExecutable == null) rethrow;
        // Only standard same-executable native dSYMs in our build output may
        // be replaced. Archive symbols and unknown directory contents are kept.
        final dwarf = await _dwarfBinary(destination);
        if (_baseName(dwarf) != replaceNativeExecutable) {
          throw ArchiveSymbolsException('unsafe_symbol_destination', target);
        }
        final contents = '${destination.path}/Contents';
        final resources = '$contents/Resources';
        final relocations = '$resources/Relocations';
        final relocationArchitectures = {
          'aarch64',
          'arm64',
          'arm64e',
          'x86_64',
          'i386',
          'armv7',
          'armv7s',
        };
        final allowedDirectories = {
          contents,
          resources,
          '$resources/DWARF',
          relocations,
          for (final arch in relocationArchitectures) '$relocations/$arch',
        };
        final allowedFiles = {
          dwarf,
          '$contents/Info.plist',
          for (final arch in relocationArchitectures)
            '$relocations/$arch/$replaceNativeExecutable.yml',
        };
        await for (final entity in destination.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is Link ||
              (entity is File && !allowedFiles.contains(entity.path)) ||
              (entity is Directory &&
                  !allowedDirectories.contains(entity.path))) {
            throw ArchiveSymbolsException('unsafe_symbol_destination', target);
          }
        }
        return false;
      }
    }

    if (await existingMatches()) return;
    final temporary = await symbolsDirectory.createTemp('.ios-symbols-copy-');
    var preserveRollback = false;
    try {
      final staged = Directory('${temporary.path}/$name');
      await _run('/usr/bin/ditto', [source.path, staged.path], target);
      await _validateSymbols(
        staged,
        required,
        target,
        allowFlutterAot: allowFlutterAot,
        verifyDwarf: verifyDwarf,
      );
      if (await existingMatches()) return;
      if (await destination.exists()) {
        final previous = await destination.rename(
          '${temporary.path}/previous.dSYM',
        );
        try {
          await staged.rename(destination.path);
        } catch (_) {
          try {
            await previous.rename(destination.path);
          } catch (_) {
            preserveRollback = true;
            throw ArchiveSymbolsException(
              'symbol_publish_rollback_failed',
              target,
            );
          }
          rethrow;
        }
        _log('iOS symbols: updated ${_safeLabel(target)}');
      } else {
        await staged.rename(destination.path);
      }
    } finally {
      if (!preserveRollback) await temporary.delete(recursive: true);
    }
  }

  Future<void> collect({
    required Directory nativeAssets,
    required Directory app,
    required Directory symbolsDirectory,
  }) async {
    final manifestFrameworks = await _manifestFrameworks(app);
    if (manifestFrameworks == null || manifestFrameworks.isEmpty) {
      _log('iOS symbols: no native assets');
      return;
    }
    if (!await nativeAssets.exists()) {
      throw ArchiveSymbolsException('missing_native_assets');
    }
    final frameworks = await nativeAssets
        .list(followLinks: false)
        .where(
          (entity) =>
              entity is Directory &&
              entity.path.endsWith('.framework') &&
              manifestFrameworks.contains(_baseName(entity.path)),
        )
        .cast<Directory>()
        .toList();
    frameworks.sort((a, b) => a.path.compareTo(b.path));
    if (frameworks.length != manifestFrameworks.length) {
      throw ArchiveSymbolsException('missing_native_assets');
    }
    if (frameworks.isEmpty) return;
    final candidates = await _findBundles(nativeAssets, '.dSYM');
    for (final framework in frameworks) {
      final target = _baseName(framework.path);
      final embedded = Directory('${app.path}/Frameworks/$target');
      if (!await embedded.exists()) {
        throw ArchiveSymbolsException('missing_embedded_framework', target);
      }
      final original = await _bundleBinary(framework);
      final required = await _uuids(await _bundleBinary(embedded), target);
      if (!_sameSlices(await _uuids(original, target), required)) {
        throw ArchiveSymbolsException('native_uuid_mismatch', target);
      }
      final name = '$target.dSYM';
      final destination = Directory('${symbolsDirectory.path}/$name');
      final destinationType = await FileSystemEntity.type(
        destination.path,
        followLinks: false,
      );
      if (destinationType != FileSystemEntityType.notFound &&
          destinationType != FileSystemEntityType.directory) {
        throw ArchiveSymbolsException('unsafe_symbol_destination', target);
      }
      if (await destination.exists()) {
        try {
          await _validateSymbols(
            destination,
            required,
            target,
            verifyDwarf: true,
          );
          _log('iOS symbols: verified ${_safeLabel(target)}');
          continue;
        } on ArchiveSymbolsException {
          // Keep symbols from the previous build until a replacement is valid.
        }
      }
      final existing = await _matchingSymbols(
        candidates,
        required,
        target,
        verifyDwarf: true,
      );
      if (existing != null) {
        await _publishSymbols(
          existing,
          symbolsDirectory,
          name,
          required,
          target,
          verifyDwarf: true,
          replaceNativeExecutable: _baseName(original),
        );
      } else {
        await symbolsDirectory.create(recursive: true);
        final temporary = await symbolsDirectory.createTemp(
          '.ios-symbols-generate-',
        );
        try {
          final generated = Directory('${temporary.path}/$name');
          final result = await _run('xcrun', [
            'dsymutil',
            original,
            '-o',
            generated.path,
          ], target);
          if (RegExp(
            r'warning:|no debug symbols|no debug information',
            caseSensitive: false,
          ).hasMatch('${result.stdout}\n${result.stderr}')) {
            throw ArchiveSymbolsException(
              'incomplete_generated_symbols',
              target,
            );
          }
          await _validateSymbols(
            generated,
            required,
            target,
            verifyDwarf: true,
          );
          await _publishSymbols(
            generated,
            symbolsDirectory,
            name,
            required,
            target,
            verifyDwarf: true,
            replaceNativeExecutable: _baseName(original),
          );
        } finally {
          await temporary.delete(recursive: true);
        }
      }
      _log('iOS symbols: collected ${_safeLabel(target)}');
    }
  }

  Future<void> verify({
    required Directory archive,
    Directory? symbolsDirectory,
  }) async {
    final applications = Directory('${archive.path}/Products/Applications');
    final apps = await _findBundles(applications, '.app', maximumDepth: 0);
    if (apps.length != 1) {
      throw ArchiveSymbolsException('invalid_archive_application');
    }
    final app = apps.single;
    final nativeFrameworks = await _manifestFrameworks(app) ?? <String>{};
    final bundles = [
      app,
      ...await _findBundles(app, '.framework', maximumDepth: 12),
    ];
    final archiveSymbols = Directory('${archive.path}/dSYMs');
    final available = await _findBundles(archiveSymbols, '.dSYM');
    final additional = symbolsDirectory == null
        ? <Directory>[]
        : await _findBundles(symbolsDirectory, '.dSYM');
    for (final bundle in bundles) {
      final target = _baseName(bundle.path);
      final binary = await _bundleBinary(bundle);
      final required = await _uuids(binary, target);
      // Flutter's AOT App dSYM intentionally has snapshot symbols, not DWARF.
      // No other framework may use that exception.
      final allowFlutterAot =
          target == 'App.framework' && _baseName(binary) == 'App';
      final verifyDwarf = nativeFrameworks.contains(target);
      if (await _matchingSymbols(
            available,
            required,
            target,
            allowFlutterAot: allowFlutterAot,
            verifyDwarf: verifyDwarf,
          ) ==
          null) {
        final source = await _matchingSymbols(
          additional,
          required,
          target,
          allowFlutterAot: allowFlutterAot,
          verifyDwarf: verifyDwarf,
        );
        if (source == null) {
          throw ArchiveSymbolsException('missing_matching_symbols', target);
        }
        final destinationName = _baseName(source.path);
        await _publishSymbols(
          source,
          archiveSymbols,
          destinationName,
          required,
          target,
          allowFlutterAot: allowFlutterAot,
          verifyDwarf: verifyDwarf,
        );
        available.add(Directory('${archiveSymbols.path}/$destinationName'));
      }
      _log('iOS symbols: verified ${_safeLabel(target)}');
    }
    _log('iOS symbols: verified ${bundles.length} binaries');
  }
}

Future<void> main(List<String> arguments) async {
  try {
    final options = ArchiveSymbolsOptions.parse(arguments);
    final tool = IOSArchiveSymbols();
    if (options.command == 'collect') {
      await tool.collect(
        nativeAssets: Directory(options.values['--native-assets']!),
        app: Directory(options.values['--app']!),
        symbolsDirectory: Directory(options.values['--symbols-dir']!),
      );
    } else {
      await tool.verify(
        archive: Directory(options.values['--archive']!),
        symbolsDirectory: options.values['--symbols-dir'] == null
            ? null
            : Directory(options.values['--symbols-dir']!),
      );
    }
  } on ArchiveSymbolsException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  } on FileSystemException {
    stderr.writeln('iOS symbols: filesystem_error');
    exitCode = 1;
  }
}
