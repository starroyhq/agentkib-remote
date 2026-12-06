import 'package:agentkib_remote/conversations/conversation_screen.dart'
    show SafeMarkdown;
import 'package:agentkib_remote/conversations/file_references.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;

Iterable<md.Element> _elements(Iterable<md.Node> nodes) sync* {
  for (final node in nodes) {
    if (node is! md.Element) continue;
    yield node;
    yield* _elements(node.children ?? const []);
  }
}

List<md.Element> _links(String text) => _elements(
  md.Document(
    inlineSyntaxes: [FileCodeSyntax()],
    encodeHtml: false,
    extensionSet: md.ExtensionSet.gitHubFlavored,
  ).parseLines(text.split('\n')),
).where((node) => node.tag == 'a').toList();

void main() {
  testWidgets('local image alt text opens a file only when tapped', (
    tester,
  ) async {
    final opened = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: SafeMarkdown(
            '![Design screenshot](images/Phone%20header.png "Details")\n\n'
            '![](file:///repo/other.png)\n\n'
            '![External](//example.test/elsewhere.png)',
            onOpenFile: opened.add,
          ),
        ),
      ),
    );

    expect(opened, isEmpty);
    await tester.tap(find.text('Design screenshot'));
    await tester.tap(find.text('Photo'));
    await tester.tap(find.text('External'));
    expect(opened, ['images/Phone header.png', 'file:///repo/other.png']);
  });

  testWidgets('local image alt text is plain without file access', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(
          body: SafeMarkdown('![Design screenshot](images/header.png)'),
        ),
      ),
    );

    expect(find.text('Design screenshot'), findsOneWidget);
    expect(find.byType(InkWell), findsNothing);
  });

  test('file code spans recognize editor locations and platform paths', () {
    for (final path in [
      'src/app.dart:12:3',
      './src/app.dart#L12C3-L20C1',
      '/Users/synthetic/project/Makefile',
      'C:/repo/app.py:12-20',
      'README',
      'pubspec.yaml',
    ]) {
      expect(looksLikeFilePath(path), isTrue, reason: path);
    }
    for (final text in [
      'v0.3.1',
      'example.com',
      'console.log',
      'res.json',
      'https://example.test/app.py',
      'node_modules/package/index.js',
      'src/.private/config.json',
      'src/app?.dart',
      'src//app.dart',
      'src/no-extension',
      '${'a' * 1025}.dart',
    ]) {
      expect(looksLikeFilePath(text), isFalse, reason: text);
    }
  });

  test(
    'local markdown references decode without treating web links as files',
    () {
      expect(fileReference('src/My%20File.dart#L12'), 'src/My File.dart#L12');
      expect(fileReference('C:/repo/app.py:12'), 'C:/repo/app.py:12');
      expect(
        fileReference('file:///repo/My%20File.md'),
        'file:///repo/My File.md',
      );
      const original = 'src/文件.dart:12:3';
      expect(
        fileReference('$fileLinkScheme:${Uri.encodeComponent(original)}'),
        original,
      );
      expect(
        fileReference('$fileLinkScheme:src/%broken.dart'),
        'src/%broken.dart',
      );
      for (final href in [
        null,
        '',
        '#section',
        '?view=source',
        'https://example.test/app.dart',
        'mailto:person@example.test',
        'javascript:alert(1)',
      ]) {
        expect(fileReference(href), isNull, reason: href);
      }
    },
  );

  test(
    'a path code span opens its exact file location while a code block stays text',
    () {
      final links = _links('Open ` src/app.dart:12 ` and `console.log`');
      expect(links, hasLength(1));
      expect(links.single.textContent, 'src/app.dart:12');
      expect(fileReference(links.single.attributes['href']), 'src/app.dart:12');
      expect(_links('```text\nsrc/app.dart:12\n```'), isEmpty);
    },
  );

  test('an explicit link wins over the file-looking code in its label', () {
    for (final source in [
      '[`src/app.dart:12`](https://example.test/help)',
      '[See `src/app.dart:12` here](https://example.test/help)',
      '[`src/app.dart:12`][help]\n\n[help]: https://example.test/help',
    ]) {
      final links = _links(source);
      expect(links, hasLength(1), reason: source);
      expect(links.single.attributes['href'], 'https://example.test/help');
      expect(
        _elements(
          links.single.children ?? const [],
        ).where((node) => node.tag == 'a'),
        isEmpty,
      );
    }
    final local = _links('[`src/app.dart`](other/actual.dart)').single;
    expect(fileReference(local.attributes['href']), 'other/actual.dart');
  });

  test(
    'workspace boundaries respect directory segments and editor locations',
    () {
      expect(referenceOutside('/repo/src/app.dart:12:3', '/repo'), isFalse);
      expect(referenceOutside('/repo-copy/src/app.dart', '/repo'), isTrue);
      expect(referenceOutside('/Repo/src/app.dart#L12', '/repo/'), isFalse);
      expect(referenceOutside('src/app.dart', '/repo'), isFalse);
      expect(referenceOutside('../outside/app.dart', '/repo'), isFalse);
      expect(referenceOutside('/outside/app.dart', ''), isFalse);
      expect(
        referenceOutside('file:///repo/My%20File.md#L12', '/repo'),
        isFalse,
      );
      expect(referenceOutside(r'C:\repo\src\app.dart:12', r'C:\repo'), isFalse);
      expect(
        referenceOutside('file:///C:/repo-copy/app.dart', r'C:\repo'),
        isTrue,
      );
    },
  );

  test(
    'absolute dot segments are resolved before workspace-boundary hints',
    () {
      expect(referenceOutside('/repo/../outside/app.dart', '/repo'), isTrue);
      expect(referenceOutside('/outside/../repo/app.dart', '/repo'), isFalse);
      expect(
        referenceOutside('C:/repo/../outside/app.dart', 'C:/repo'),
        isTrue,
      );
      expect(referenceOutside('/repo/src/app.dart', '/repo/./'), isFalse);
      expect(referenceOutside('/repo/../../app.dart', '/'), isFalse);
      expect(referenceOutside('C:/repo/../app.dart', 'C:/'), isFalse);
      expect(referenceOutside('D:/app.dart', 'C:/'), isTrue);
      expect(referenceOutside('/repo/src/app.dart', 'repo'), isFalse);
    },
  );
}
