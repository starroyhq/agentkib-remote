import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../tool/ios_archive_symbols.dart';

const _armUuid = 'F0A986A6-70F3-34DE-B4DD-EFCA39B9EA0C';
const _otherUuid = 'A1000000-0000-0000-0000-000000000001';
const _x64Uuid = 'B2000000-0000-0000-0000-000000000002';

Map<String, Object> _macho({
  Map<String, String> uuids = const {'arm64': _armUuid},
  int infoSize = 128,
  int lineSize = 64,
}) => {
  'uuids': uuids,
  'debug': {
    for (final arch in uuids.keys)
      arch: {'__debug_info': infoSize, '__debug_line': lineSize},
  },
};

Matcher _failure(String category) => isA<ArchiveSymbolsException>().having(
  (error) => error.category,
  'category',
  category,
);

class _Fixture {
  _Fixture(this.root);

  final Directory root;
  final calls = <(String, List<String>)>[];
  final messages = <String>[];
  String generatedWarning = '';
  bool corruptDwarf = false;
  bool missingCompileUnit = false;

  Directory get native => Directory('${root.path}/native assets/ios');
  Directory get app => Directory('${root.path}/Application.app');
  Directory get output => Directory('${root.path}/symbols');
  Directory get archive => Directory('${root.path}/Application.xcarchive');
  Directory get archivedApp =>
      Directory('${archive.path}/Products/Applications/Application.app');
  Directory get archivedSymbols => Directory('${archive.path}/dSYMs');

  IOSArchiveSymbols get tool =>
      IOSArchiveSymbols(runner: run, log: messages.add);

  Future<void> bundle(
    Directory directory,
    String executable, {
    Map<String, Object>? metadata,
  }) async {
    await directory.create(recursive: true);
    await File('${directory.path}/Info.plist').writeAsString(executable);
    await File(
      '${directory.path}/$executable',
    ).writeAsString(jsonEncode(metadata ?? _macho()));
  }

  Future<void> nativeFramework({Map<String, Object>? metadata}) async {
    await bundle(
      Directory('${native.path}/objective_c.framework'),
      'objective_c',
      metadata: metadata,
    );
    await bundle(
      Directory('${app.path}/Frameworks/objective_c.framework'),
      'objective_c',
    );
    await manifest(['objective_c']);
  }

  Future<Directory> symbols(
    Directory parent,
    String name, {
    Map<String, Object>? metadata,
    String dwarfName = 'Symbols',
  }) async {
    final directory = Directory('${parent.path}/$name.dSYM');
    final dwarf = Directory('${directory.path}/Contents/Resources/DWARF');
    await dwarf.create(recursive: true);
    await File(
      '${dwarf.path}/$dwarfName',
    ).writeAsString(jsonEncode(metadata ?? _macho()));
    return directory;
  }

  Future<void> manifest(List<String> names) async {
    final file = File(
      '${app.path}/Frameworks/App.framework/flutter_assets/NativeAssetsManifest.json',
    );
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'format-version': [1, 0, 0],
        'native-assets': {
          'ios_arm64': {
            for (final name in names)
              'package:$name/$name.dylib': [
                'absolute',
                '$name.framework/$name',
              ],
          },
        },
      }),
    );
  }

  Future<void> collect() =>
      tool.collect(nativeAssets: native, app: app, symbolsDirectory: output);

  Future<SymbolsCommandResult> run(
    String executable,
    List<String> arguments,
  ) async {
    calls.add((executable, List.of(arguments)));
    if (executable == '/usr/bin/plutil') {
      return SymbolsCommandResult(
        0,
        await File(arguments.last).readAsString(),
        '',
      );
    }
    if (executable == '/usr/bin/ditto') {
      await _copyDirectory(Directory(arguments[0]), Directory(arguments[1]));
      return const SymbolsCommandResult(0, '', '');
    }
    if (executable == 'xcrun' && arguments.first == 'dsymutil') {
      final metadata = jsonDecode(await File(arguments[1]).readAsString());
      final destination = Directory(arguments.last);
      await symbols(
        destination.parent,
        destination.uri.pathSegments.reversed
            .firstWhere((segment) => segment.isNotEmpty)
            .replaceFirst(RegExp(r'\.dSYM$'), ''),
        metadata: (metadata as Map).cast<String, Object>(),
        dwarfName: File(arguments[1]).uri.pathSegments.last,
      );
      return SymbolsCommandResult(0, '', generatedWarning);
    }
    final metadata =
        jsonDecode(await File(arguments.last).readAsString())
            as Map<String, dynamic>;
    if (executable == 'xcrun' && arguments.first == 'dwarfdump') {
      if (arguments.contains('--verify')) {
        return SymbolsCommandResult(corruptDwarf ? 1 : 0, '', '');
      }
      if (arguments.contains('--debug-info')) {
        return SymbolsCommandResult(
          0,
          missingCompileUnit
              ? ''
              : 'DW_TAG_compile_unit\n DW_AT_stmt_list (0x0)',
          '',
        );
      }
      final uuids = metadata['uuids'] as Map;
      return SymbolsCommandResult(
        0,
        uuids.entries
            .map((entry) => 'UUID: ${entry.value} (${entry.key}) synthetic')
            .join('\n'),
        '',
      );
    }
    if (executable == 'xcrun' && arguments.first == 'otool') {
      final sections = (metadata['debug'] as Map)[arguments[2]] as Map? ?? {};
      return SymbolsCommandResult(
        0,
        sections.entries
            .map(
              (entry) =>
                  'Section\n  sectname ${entry.key}\n  segname __DWARF\n'
                  '  addr 0x00000000\n'
                  '  size 0x${(entry.value as int).toRadixString(16)}\n',
            )
            .join(),
        '',
      );
    }
    if (executable == 'xcrun' && arguments.first == 'nm') {
      return SymbolsCommandResult(
        0,
        metadata['aot'] == true
            ? [
                for (final snapshot in ['Isolate', 'Vm']) ...[
                  '000000000010 S _kDart${snapshot}SnapshotData',
                  '000000000020 T _kDart${snapshot}SnapshotInstructions',
                ],
              ].join('\n')
            : '000000000010 T _unrelated_symbol',
        '',
      );
    }
    throw StateError('Unexpected synthetic command');
  }

  int get generations =>
      calls.where((call) => call.$2.first == 'dsymutil').length;
}

Future<void> _copyDirectory(Directory source, Directory destination) async {
  await destination.create(recursive: true);
  await for (final entity in source.list(followLinks: false)) {
    final name = entity.uri.pathSegments.reversed.firstWhere(
      (segment) => segment.isNotEmpty,
    );
    final path = '${destination.path}/$name';
    if (entity is Directory) {
      await _copyDirectory(entity, Directory(path));
    } else if (entity is File) {
      await entity.copy(path);
    }
  }
}

void main() {
  late _Fixture fixture;

  setUp(() async {
    fixture = _Fixture(
      await Directory.systemTemp.createTemp('ios-symbols-test-'),
    );
  });

  tearDown(() async {
    await fixture.root.delete(recursive: true);
  });

  test(
    'CLI accepts only the two explicit modes and required path arguments',
    () {
      final parsed = ArchiveSymbolsOptions.parse([
        'collect',
        '--native-assets',
        'native',
        '--app',
        'App.app',
        '--symbols-dir',
        'symbols',
      ]);
      expect(parsed.command, 'collect');
      expect(parsed.values['--app'], 'App.app');
      expect(
        ArchiveSymbolsOptions.parse([
          'verify',
          '--archive',
          'App.xcarchive',
        ]).command,
        'verify',
      );
      for (final args in <List<String>>[
        [],
        ['other'],
        ['collect', '--app', 'App.app'],
        ['verify', '--archive'],
        ['verify', '--archive', 'a', '--archive', 'b'],
        ['verify', '--archive', 'a', '--native-assets', 'native'],
      ]) {
        expect(
          () => ArchiveSymbolsOptions.parse(args),
          throwsA(_failure('invalid_arguments')),
        );
      }
    },
  );

  test(
    'collect generates real per-slice symbols and leaves app binary intact',
    () async {
      await fixture.nativeFramework();
      final binary = File(
        '${fixture.app.path}/Frameworks/objective_c.framework/objective_c',
      );
      final before = await binary.readAsBytes();
      await fixture.collect();
      expect(
        await Directory(
          '${fixture.output.path}/objective_c.framework.dSYM',
        ).exists(),
        isTrue,
      );
      expect(fixture.generations, 1);
      expect(await binary.readAsBytes(), before);
      expect(
        await fixture.output.list().map((entity) => entity.path).toList(),
        hasLength(1),
      );
      await fixture.collect();
      expect(
        fixture.generations,
        1,
        reason: 'An already validated dSYM is reused',
      );
    },
  );

  test(
    'collect reuses matching native dSYM without replacing unrelated symbols',
    () async {
      await fixture.nativeFramework();
      await fixture.symbols(fixture.native, 'prebuilt');
      final unrelated = await fixture.symbols(
        fixture.output,
        'unrelated',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
      );
      final before = await File(
        '${unrelated.path}/Contents/Resources/DWARF/Symbols',
      ).readAsString();
      await fixture.collect();
      expect(fixture.generations, 0);
      expect(
        await Directory(
          '${fixture.output.path}/objective_c.framework.dSYM',
        ).exists(),
        isTrue,
      );
      expect(
        await File(
          '${unrelated.path}/Contents/Resources/DWARF/Symbols',
        ).readAsString(),
        before,
      );
    },
  );

  for (final ids in [
    const {'arm64': _otherUuid},
    const {'x86_64': _armUuid},
    const {'arm64': _armUuid, 'x86_64': _x64Uuid},
  ]) {
    test(
      'collect rejects native versus embedded UUID or architecture mismatch $ids',
      () async {
        await fixture.nativeFramework(metadata: _macho(uuids: ids));
        await expectLater(
          fixture.collect(),
          throwsA(_failure('native_uuid_mismatch')),
        );
        expect(fixture.generations, 0);
      },
    );
  }

  for (final missing in ['info', 'line']) {
    test(
      'collect rejects an empty $missing DWARF section even with matching UUID',
      () async {
        await fixture.nativeFramework(
          metadata: _macho(
            infoSize: missing == 'info' ? 0 : 8,
            lineSize: missing == 'line' ? 0 : 8,
          ),
        );
        await expectLater(
          fixture.collect(),
          throwsA(_failure('empty_debug_info')),
        );
        expect(await fixture.output.list().toList(), isEmpty);
      },
    );
  }

  test(
    'missing-object warning fails even when dsymutil exits zero and emits data',
    () async {
      await fixture.nativeFramework();
      fixture.generatedWarning =
          'warning: unable to open object file: /private/sensitive/object.o';
      await expectLater(
        fixture.collect(),
        throwsA(_failure('incomplete_generated_symbols')),
      );
      expect(await fixture.output.list().toList(), isEmpty);
      expect(fixture.messages.join(), isNot(contains('sensitive')));
    },
  );

  test('collect never overwrites an unknown same-name dSYM', () async {
    await fixture.nativeFramework();
    final existing = await fixture.symbols(
      fixture.output,
      'objective_c.framework',
      metadata: _macho(uuids: const {'arm64': _otherUuid}),
    );
    final dwarf = File('${existing.path}/Contents/Resources/DWARF/Symbols');
    final before = await dwarf.readAsBytes();
    await expectLater(
      fixture.collect(),
      throwsA(_failure('unsafe_symbol_destination')),
    );
    expect(await dwarf.readAsBytes(), before);
    expect(fixture.generations, 1);
  });

  test(
    'no native directory is valid when the app declares no native assets',
    () async {
      await fixture.collect();
      expect(fixture.calls, isEmpty);
      expect(fixture.messages, ['iOS symbols: no native assets']);
    },
  );

  test(
    'a declared current asset cannot silently disappear with its source directory',
    () async {
      await fixture.manifest(['objective_c']);
      await expectLater(
        fixture.collect(),
        throwsA(_failure('missing_native_assets')),
      );
    },
  );

  test(
    'manifest excludes stale framework directories from earlier builds',
    () async {
      await fixture.nativeFramework();
      await fixture.bundle(
        Directory('${fixture.native.path}/stale.framework'),
        'stale',
      );
      await fixture.manifest(['objective_c']);
      await fixture.collect();
      expect(fixture.generations, 1);
      expect(
        await Directory('${fixture.output.path}/stale.framework.dSYM').exists(),
        isFalse,
      );
    },
  );

  test(
    'only immediate native framework children are generation inputs',
    () async {
      await fixture.bundle(
        Directory('${fixture.native.path}/nested/stale.framework'),
        'stale',
      );
      await fixture.collect();
      expect(fixture.calls, isEmpty);
    },
  );

  test('verify fails when archive application symbols are absent', () async {
    await fixture.bundle(fixture.archivedApp, 'Runner');
    await expectLater(
      fixture.tool.verify(archive: fixture.archive),
      throwsA(_failure('missing_matching_symbols')),
    );
  });

  test('verify checks main app and every embedded framework', () async {
    await fixture.bundle(
      fixture.archivedApp,
      'Runner',
      metadata: _macho(uuids: const {'arm64': _otherUuid}),
    );
    await fixture.bundle(
      Directory('${fixture.archivedApp.path}/Frameworks/objective_c.framework'),
      'objective_c',
    );
    await fixture.symbols(
      fixture.archivedSymbols,
      'Runner.app',
      metadata: _macho(uuids: const {'arm64': _otherUuid}),
    );
    await fixture.symbols(fixture.archivedSymbols, 'objective_c.framework');
    await fixture.tool.verify(archive: fixture.archive);
    expect(fixture.messages, hasLength(3));
    expect(fixture.generations, 0);
  });

  test(
    'verify copies only complete matching symbols from additional directory',
    () async {
      await fixture.bundle(fixture.archivedApp, 'Runner');
      await fixture.symbols(
        fixture.output,
        'wrong',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
      );
      await fixture.symbols(
        fixture.output,
        'empty',
        metadata: _macho(infoSize: 0),
      );
      await fixture.symbols(fixture.output, 'right');
      final binary = File('${fixture.archivedApp.path}/Runner');
      final before = await binary.readAsBytes();
      await fixture.tool.verify(
        archive: fixture.archive,
        symbolsDirectory: fixture.output,
      );
      final names = await fixture.archivedSymbols
          .list()
          .map(
            (entry) => entry.uri.pathSegments
                .where((segment) => segment.isNotEmpty)
                .last,
          )
          .toList();
      expect(names, ['right.dSYM']);
      expect(await binary.readAsBytes(), before);
    },
  );

  test(
    'verify will not overwrite an unrelated same-name archive dSYM',
    () async {
      await fixture.bundle(fixture.archivedApp, 'Runner');
      final existing = await fixture.symbols(
        fixture.archivedSymbols,
        'Runner.app',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
      );
      await fixture.symbols(fixture.output, 'Runner.app');
      final dwarf = File('${existing.path}/Contents/Resources/DWARF/Symbols');
      final before = await dwarf.readAsBytes();
      await expectLater(
        fixture.tool.verify(
          archive: fixture.archive,
          symbolsDirectory: fixture.output,
        ),
        throwsA(_failure('symbol_uuid_mismatch')),
      );
      expect(await dwarf.readAsBytes(), before);
    },
  );

  for (final ids in [
    const {'arm64': _otherUuid},
    const {'x86_64': _armUuid},
  ]) {
    test(
      'verify rejects matching-looking bundle with mismatched slice $ids',
      () async {
        await fixture.bundle(fixture.archivedApp, 'Runner');
        await fixture.symbols(
          fixture.archivedSymbols,
          'Runner.app',
          metadata: _macho(uuids: ids),
        );
        await expectLater(
          fixture.tool.verify(archive: fixture.archive),
          throwsA(_failure('missing_matching_symbols')),
        );
      },
    );
  }

  test('verify requires nonempty debug data for every architecture', () async {
    final metadata = _macho(
      uuids: const {'arm64': _armUuid, 'x86_64': _x64Uuid},
    );
    await fixture.bundle(fixture.archivedApp, 'Runner', metadata: metadata);
    ((metadata['debug']! as Map)['x86_64'] as Map)['__debug_line'] = 0;
    await fixture.symbols(
      fixture.archivedSymbols,
      'Runner.app',
      metadata: metadata,
    );
    await expectLater(
      fixture.tool.verify(archive: fixture.archive),
      throwsA(_failure('missing_matching_symbols')),
    );
  });

  test('UUID case differences do not make a matching dSYM invalid', () async {
    await fixture.bundle(fixture.archivedApp, 'Runner');
    await fixture.symbols(
      fixture.archivedSymbols,
      'Runner.app',
      metadata: _macho(uuids: {'arm64': _armUuid.toLowerCase()}),
    );
    await fixture.tool.verify(archive: fixture.archive);
  });

  test(
    'missing manifest ignores stale native source framework directories',
    () async {
      await fixture.bundle(
        Directory('${fixture.native.path}/stale.framework'),
        'stale',
      );
      await fixture.collect();
      expect(fixture.calls, isEmpty);
      expect(await fixture.output.exists(), isFalse);
    },
  );

  test(
    'collect rejects structurally corrupt DWARF despite nonzero sections',
    () async {
      await fixture.nativeFramework();
      fixture.corruptDwarf = true;
      await expectLater(fixture.collect(), throwsA(_failure('command_failed')));
      expect(await fixture.output.list().toList(), isEmpty);
    },
  );

  test(
    'collect rejects nonempty DWARF without compilation units and line references',
    () async {
      await fixture.nativeFramework();
      fixture.missingCompileUnit = true;
      await expectLater(
        fixture.collect(),
        throwsA(_failure('missing_dwarf_compile_units')),
      );
      expect(await fixture.output.list().toList(), isEmpty);
    },
  );

  test(
    'collect safely replaces its older same-executable build output',
    () async {
      await fixture.nativeFramework();
      final previous = await fixture.symbols(
        fixture.output,
        'objective_c.framework',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
        dwarfName: 'objective_c',
      );
      final relocation = File(
        '${previous.path}/Contents/Resources/Relocations/aarch64/objective_c.yml',
      );
      await relocation.parent.create(recursive: true);
      await relocation.writeAsString('synthetic standard relocation data');
      await fixture.collect();
      final current =
          jsonDecode(
                await File(
                  '${previous.path}/Contents/Resources/DWARF/objective_c',
                ).readAsString(),
              )
              as Map;
      expect(current['uuids'], {'arm64': _armUuid});
      expect(
        fixture.messages,
        contains('iOS symbols: updated objective_c.framework'),
      );
      expect(await fixture.output.list().toList(), hasLength(1));
    },
  );

  test(
    'failed symbol generation preserves all previous build symbols',
    () async {
      await fixture.nativeFramework();
      final previous = await fixture.symbols(
        fixture.output,
        'objective_c.framework',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
        dwarfName: 'objective_c',
      );
      final dwarf = File(
        '${previous.path}/Contents/Resources/DWARF/objective_c',
      );
      final bytes = await dwarf.readAsBytes();
      fixture.generatedWarning = 'warning: missing object file';
      await expectLater(
        fixture.collect(),
        throwsA(_failure('incomplete_generated_symbols')),
      );
      expect(await dwarf.readAsBytes(), bytes);
      expect(await fixture.output.list().toList(), hasLength(1));
    },
  );

  test(
    'collect refuses to replace unknown files in a same-executable bundle',
    () async {
      await fixture.nativeFramework();
      final previous = await fixture.symbols(
        fixture.output,
        'objective_c.framework',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
        dwarfName: 'objective_c',
      );
      final unknown = File('${previous.path}/notes.txt');
      await unknown.writeAsString('user data');
      await expectLater(
        fixture.collect(),
        throwsA(_failure('unsafe_symbol_destination')),
      );
      expect(await unknown.readAsString(), 'user data');
    },
  );

  test('collect refuses to discard unknown empty directories', () async {
    await fixture.nativeFramework();
    final previous = await fixture.symbols(
      fixture.output,
      'objective_c.framework',
      metadata: _macho(uuids: const {'arm64': _otherUuid}),
      dwarfName: 'objective_c',
    );
    final unknown = Directory('${previous.path}/User Notes');
    await unknown.create();
    await expectLater(
      fixture.collect(),
      throwsA(_failure('unsafe_symbol_destination')),
    );
    expect(await unknown.exists(), isTrue);
  });

  test('collect refuses a symlink at its symbol destination', () async {
    await fixture.nativeFramework();
    final unrelated = await fixture.symbols(fixture.root, 'unrelated');
    await fixture.output.create(recursive: true);
    await Link(
      '${fixture.output.path}/objective_c.framework.dSYM',
    ).create(unrelated.path);
    await expectLater(
      fixture.collect(),
      throwsA(_failure('unsafe_symbol_destination')),
    );
    expect(fixture.generations, 0);
    expect(await unrelated.exists(), isTrue);
  });

  for (final allowAot in [true, false]) {
    test(
      'only Flutter App.framework accepts valid AOT snapshot symbols: $allowAot',
      () async {
        await fixture.bundle(
          fixture.archivedApp,
          'Runner',
          metadata: _macho(uuids: const {'arm64': _otherUuid}),
        );
        await fixture.symbols(
          fixture.archivedSymbols,
          'Runner.app',
          metadata: _macho(uuids: const {'arm64': _otherUuid}),
        );
        final name = allowAot ? 'App' : 'Other';
        final metadata = _macho(infoSize: 0, lineSize: 0)..['aot'] = true;
        await fixture.bundle(
          Directory('${fixture.archivedApp.path}/Frameworks/$name.framework'),
          name,
          metadata: metadata,
        );
        await fixture.symbols(
          fixture.archivedSymbols,
          '$name.framework',
          metadata: metadata,
        );
        if (allowAot) {
          await fixture.tool.verify(archive: fixture.archive);
        } else {
          await expectLater(
            fixture.tool.verify(archive: fixture.archive),
            throwsA(_failure('missing_matching_symbols')),
          );
        }
      },
    );
  }

  test(
    'Flutter App.framework requires all four actual snapshot symbols',
    () async {
      await fixture.bundle(
        fixture.archivedApp,
        'Runner',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
      );
      await fixture.symbols(
        fixture.archivedSymbols,
        'Runner.app',
        metadata: _macho(uuids: const {'arm64': _otherUuid}),
      );
      final metadata = _macho(infoSize: 0, lineSize: 0);
      await fixture.bundle(
        Directory('${fixture.archivedApp.path}/Frameworks/App.framework'),
        'App',
        metadata: metadata,
      );
      await fixture.symbols(
        fixture.archivedSymbols,
        'App.framework',
        metadata: metadata,
      );
      await expectLater(
        fixture.tool.verify(archive: fixture.archive),
        throwsA(_failure('missing_matching_symbols')),
      );
    },
  );
}
