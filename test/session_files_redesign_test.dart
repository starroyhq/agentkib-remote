import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/files/artifact_preview_screen.dart';
import 'package:agentkib_remote/files/files_screen.dart';
import 'package:agentkib_remote/l10n/app_localizations.dart';
import 'package:agentkib_remote/ui/preview_parts.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';

import 'files_history_screen_test.dart' show shell;
import 'files_test_support.dart';

final _en = lookupAppLocalizations(const Locale('en'));

ArtifactEntry _entry(
  String id,
  String name, {
  String kind = 'file',
  String previewKind = 'text',
  int size = 4096,
}) => ArtifactEntry.fromJson({
  'id': id,
  'name': name,
  'kind': kind,
  'mime': 'text/plain',
  'size': size,
  'revision': 'revision-a',
  'previewKind': previewKind,
  'modifiedAt': DateTime.now().toIso8601String(),
});

List<String> _toolbarIds(WidgetTester tester) => [
  for (final bar in tester.widgetList<LiquidGlassToolbar>(
    find.byType(LiquidGlassToolbar),
  ))
    for (final group in bar.groups)
      for (final action in group) action.id,
];

Future<ContentClient> _preview(
  WidgetTester tester,
  ArtifactEntry entry, {
  Future<ArtifactTicket> Function(bool)? ticket,
  Future<String> Function()? text,
  Access? identity,
  String? path,
}) async {
  final client = ContentClient()
    ..identity = identity ?? contentAccess()
    ..readTicket = ticket
    ..readText = text;
  final host = contentHost(client);
  await tester.pumpWidget(
    shell(
      ArtifactPreviewScreen(
        host: host,
        workspaceId: 'workspace-a',
        entry: entry,
        detail: 'docs',
        path: path,
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });
  return client;
}

void main() {
  testWidgets('a text file shows numbered lines and save and share', (
    tester,
  ) async {
    await _preview(tester, _entry('file-a', 'notes.dart'));
    expect(find.byType(CodeView), findsOneWidget);
    expect(find.text('Synthetic file content'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(_toolbarIds(tester), ['preview-save', 'preview-share']);
    // Each action shows its icon and its label.
    final actions = [
      for (final bar in tester.widgetList<LiquidGlassToolbar>(
        find.byType(LiquidGlassToolbar),
      ))
        for (final group in bar.groups) ...group,
    ];
    expect(
      actions.every(
        (action) =>
            action.showLabel && action.icon != null && action.sfSymbol != null,
      ),
      isTrue,
    );
    expect(find.text('docs · 4.0 KiB'), findsOneWidget);
  });

  for (final (code, key, message) in [
    ('artifact_expired', 'preview-expired', _en.previewExpired),
    ('artifact_changed', 'preview-changed', _en.fileChanged),
    ('artifact_too_large', 'preview-large', _en.largeFile),
  ]) {
    testWidgets('$code explains itself on a card without save and share', (
      tester,
    ) async {
      var reads = 0;
      await _preview(
        tester,
        _entry('file-b', 'demo.mov', previewKind: 'video'),
        ticket: (_) async {
          reads++;
          throw ApiException(code);
        },
      );
      expect(find.byKey(ValueKey(key)), findsOneWidget);
      expect(find.text(message), findsOneWidget);
      expect(find.text('MOV · 4.0 KiB'), findsOneWidget);
      expect(_toolbarIds(tester), isEmpty);
      if (code == 'artifact_expired') {
        tester
            .widget<LiquidGlassButton>(
              find.byKey(const ValueKey('preview-refresh')),
            )
            .onPressed!();
        await tester.pumpAndSettle();
        expect(reads, 2);
      }
      if (code == 'artifact_changed') {
        expect(find.byKey(const ValueKey('preview-back')), findsOneWidget);
        expect(find.text(_en.backToList), findsOneWidget);
      }
      // Without a known path there is nothing to copy.
      expect(find.byKey(const ValueKey('preview-copy-path')), findsNothing);
    });
  }

  testWidgets('a file too large to download copies its path', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _preview(
      tester,
      _entry('file-d', 'demo-full.mov', previewKind: 'video'),
      ticket: (_) async => throw ApiException('artifact_too_large'),
      path: '/Users/dev/app/build/demo-full.mov',
    );
    expect(find.text(_en.copyPath), findsOneWidget);
    tester
        .widget<LiquidGlassButton>(
          find.byKey(const ValueKey('preview-copy-path')),
        )
        .onPressed!();
    // The toast follows the clipboard reply.
    await tester.pump();
    await tester.pump();
    expect(copied, '/Users/dev/app/build/demo-full.mov');
    expect(find.text(_en.copied), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('listed oversized text does not request its content', (
    tester,
  ) async {
    var reads = 0;
    await _preview(
      tester,
      _entry('huge', 'large.log', size: 65 * 1024 * 1024),
      text: () async {
        reads++;
        return 'File contents';
      },
    );
    expect(reads, 0);
    expect(find.byKey(const ValueKey('preview-large')), findsOneWidget);
    expect(find.textContaining('64 MiB'), findsOneWidget);
    expect(_toolbarIds(tester), isEmpty);
  });

  for (final (code, key) in [
    ('preview_unavailable', 'preview-failed'),
    ('outcome_unknown', 'preview-unknown'),
  ]) {
    testWidgets('$code refreshes only when requested and does not export', (
      tester,
    ) async {
      final requests = <bool>[];
      await _preview(
        tester,
        _entry('artifact', 'report.pdf', previewKind: 'pdf'),
        ticket: (download) async {
          requests.add(download);
          if (requests.length == 1) throw ApiException(code);
          return contentTicket(kind: 'download');
        },
      );
      expect(find.byKey(ValueKey(key)), findsOneWidget);
      expect(find.text(code), findsNothing);
      expect(_toolbarIds(tester), isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(requests, [false]);
      await tester.tap(find.byKey(const ValueKey('preview-refresh')));
      await tester.pumpAndSettle();
      expect(requests, [false, false]);
      expect(find.byKey(const ValueKey('preview-limited')), findsOneWidget);
    });
  }

  testWidgets('file denial hides the filename and any export controls', (
    tester,
  ) async {
    await _preview(
      tester,
      _entry('denied', 'contract.md', previewKind: 'pdf'),
      ticket: (_) async =>
          throw const ApiException('workspace_not_authorized', statusCode: 403),
    );
    expect(find.byKey(const ValueKey('file-read-denied')), findsOneWidget);
    expect(find.text('contract.md'), findsNothing);
    expect(find.byKey(const ValueKey('preview-refresh')), findsNothing);
    expect(_toolbarIds(tester), isEmpty);
  });

  testWidgets('known missing file permission prevents content requests', (
    tester,
  ) async {
    var reads = 0;
    await _preview(
      tester,
      _entry('denied', 'contract.md'),
      identity: contentAccess(files: false),
      text: () async {
        reads++;
        return 'Private';
      },
    );
    expect(reads, 0);
    expect(find.byKey(const ValueKey('file-read-denied')), findsOneWidget);
    expect(find.text('contract.md'), findsNothing);
  });

  testWidgets('Markdown links confirm the destination and block local links', (
    tester,
  ) async {
    await _preview(
      tester,
      _entry('markdown', 'report.md'),
      text: () async => '[Read](https://example.test/report)',
    );
    final onTap = tester.widget<Markdown>(find.byType(Markdown)).onTapLink!;
    onTap('Read', 'https://example.test/report', '');
    await tester.pumpAndSettle();
    expect(find.text('example.test'), findsOneWidget);
    await tester.tap(find.text(_en.cancel));
    await tester.pumpAndSettle();
    expect(find.text('example.test'), findsNothing);

    for (final link in [
      'http://localhost:3000/report',
      'https://token@example.test/report',
      'file:///private/notes.md',
      'javascript:alert(1)',
    ]) {
      onTap('Read', link, '');
      await tester.pump();
      expect(find.text(_en.webPageUnavailable), findsOneWidget);
      expect(find.text(_en.openInBrowser), findsNothing);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    }
  });

  test('a workspace file path uses the folder and separator of its root', () {
    expect(
      workspaceFilePath('/Users/dev/app', ['lib', 'ui', 'chrome.dart']),
      '/Users/dev/app/lib/ui/chrome.dart',
    );
    expect(
      workspaceFilePath('/Users/dev/app/', ['README.md']),
      '/Users/dev/app/README.md',
    );
    expect(
      workspaceFilePath(r'C:\Users\dev\app', ['lib', 'main.dart']),
      r'C:\Users\dev\app\lib\main.dart',
    );
    expect(workspaceFilePath(r'C:\', ['main.dart']), r'C:\main.dart');
    expect(workspaceFilePath('/', ['etc', 'hosts']), '/etc/hosts');
    expect(workspaceFilePath(null, ['lib', 'main.dart']), 'lib/main.dart');
    expect(workspaceFilePath('  ', ['main.dart']), 'main.dart');
  });

  testWidgets('a file without an inline preview offers open, save and share', (
    tester,
  ) async {
    await _preview(
      tester,
      _entry('file-c', 'report.pdf', previewKind: 'pdf'),
      ticket: (_) async => contentTicket(kind: 'download'),
    );
    expect(find.byKey(const ValueKey('preview-limited')), findsOneWidget);
    expect(find.text(_en.previewLimited), findsOneWidget);
    expect(find.text('PDF · 4.0 KiB'), findsOneWidget);
    expect(_toolbarIds(tester), [
      'preview-open',
      'preview-save',
      'preview-share',
    ]);
  });

  testWidgets('folders show their path and the parent folder', (tester) async {
    final client = ContentClient()
      ..readFiles = (directory) async {
        final root = directory == null || directory == 'root';
        return ArtifactListing.fromJson({
          'directoryId': directory ?? 'root',
          if (!root) 'parentId': 'root',
          'entries': [
            if (root)
              _entry('dir-lib', 'lib', kind: 'directory').json
            else
              _entry('file-ui', 'chrome.dart').json,
          ],
        });
      };
    final host = contentHost(client);
    await tester.pumpWidget(
      shell(
        FilesScreen(
          host: host,
          workspaceId: 'workspace-a',
          sessionId: 'session-a',
        ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    });
    await tester.tap(find.text(_en.directory));
    await tester.pumpAndSettle();
    final path = find.byKey(const ValueKey('files-path'));
    expect(
      find.descendant(of: path, matching: find.text('Workspace')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('files-parent')), findsNothing);
    await tester.tap(find.text('lib'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: path, matching: find.text('lib')),
      findsOneWidget,
    );
    expect(find.text('chrome.dart'), findsOneWidget);
    final parent = find.byKey(const ValueKey('files-parent'));
    expect(
      find.descendant(of: parent, matching: find.text('Workspace')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('diff-read-only')), findsOneWidget);
    await tester.tap(find.text('chrome.dart'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ArtifactPreviewScreen>(find.byType(ArtifactPreviewScreen))
          .path,
      'lib/chrome.dart',
    );
    Navigator.of(tester.element(find.byType(ArtifactPreviewScreen))).pop();
    await tester.pumpAndSettle();
    await tester.tap(parent);
    await tester.pumpAndSettle();
    expect(find.text('chrome.dart'), findsNothing);
    expect(find.descendant(of: path, matching: find.text('lib')), findsNothing);
  });

  testWidgets('retrying a failed directory read keeps the selected folder', (
    tester,
  ) async {
    final requests = <String?>[];
    final client = ContentClient()
      ..readFiles = (directory) async {
        requests.add(directory);
        if (requests.length == 2) {
          throw const ApiException('outcome_unknown');
        }
        return ArtifactListing.fromJson({
          'directoryId': directory ?? 'root',
          if (directory != null) 'parentId': 'root',
          'entries': [
            if (directory == null)
              _entry('reports', 'Reports', kind: 'directory').json
            else
              _entry('yesterday', 'yesterday.md').json,
          ],
        });
      };
    final host = contentHost(client);
    await tester.pumpWidget(
      shell(FilesScreen(host: host, workspaceId: 'workspace-a')),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    });

    await tester.tap(find.text(_en.directory));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reports'));
    await tester.pumpAndSettle();
    expect(find.text(_en.previewReadUnknown), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('error-refresh')));
    await tester.pumpAndSettle();
    expect(requests, [null, 'reports', 'reports']);
    expect(find.text('Reports'), findsOneWidget);
    expect(find.text('yesterday.md'), findsOneWidget);
  });

  testWidgets('artifacts are grouped under their conversation', (tester) async {
    final client = ContentClient()
      ..readArtifacts = (cursor) async => ArtifactPage.fromJson({
        'artifacts': [
          _entry('a-1', 'coverage.html', previewKind: 'html').json,
          _entry('a-2', 'report.json').json,
        ],
        'next_cursor': cursor == null ? 'page-2' : null,
      });
    final host = contentHost(client);
    await tester.pumpWidget(
      shell(
        FilesScreen(
          host: host,
          workspaceId: 'workspace-a',
          sessionId: 'session-a',
        ),
      ),
    );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    });
    await tester.tap(find.text(_en.artifacts));
    await tester.pumpAndSettle();
    // The synthetic conversation has no title.
    expect(find.text('${_en.artifacts}  2'), findsOneWidget);
    expect(find.text('coverage.html'), findsOneWidget);
    expect(find.byKey(const ValueKey('artifacts-more')), findsOneWidget);
  });

  group('tool output', () {
    Future<void> open(WidgetTester tester, ConversationItem item) async {
      await tester.pumpWidget(
        shell(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showMessageDetails(context, item),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets('a projected tool without legacy text can be copied', (
      tester,
    ) async {
      await open(
        tester,
        ConversationItem.fromJson({
          'id': 'structured',
          'kind': 'tool-summary',
          'content': '',
          'tool': {
            'kind': 'execute',
            'content': [
              {
                'type': 'terminal',
                'command': 'flutter test',
                'output': 'Passed',
              },
            ],
          },
        }),
      );
      expect(find.byKey(const ValueKey('details-tool')), findsOneWidget);
      expect(find.byIcon(Icons.copy_outlined), findsOneWidget);
    });

    testWidgets('missing output is said, not drawn as an empty box', (
      tester,
    ) async {
      await open(
        tester,
        ConversationItem.fromJson({
          'id': 'tool-1',
          'kind': 'tool-summary',
          'tool_name': 'exec_command',
          'tool_status': 'completed',
          'duration_ms': 192000,
          'content': '',
        }),
      );
      expect(find.text(_en.toolOutput), findsOneWidget);
      expect(find.text('exec_command'), findsOneWidget);
      expect(find.byKey(const ValueKey('details-empty')), findsOneWidget);
      expect(find.text(_en.noToolOutput), findsOneWidget);
      expect(find.byKey(const ValueKey('details-content')), findsNothing);
      expect(find.byIcon(Icons.copy_outlined), findsNothing);
    });

    testWidgets('truncated output says so and can be copied', (tester) async {
      await open(
        tester,
        ConversationItem.fromJson({
          'id': 'tool-2',
          'kind': 'tool-summary',
          'tool_name': 'exec_command',
          'tool_status': 'failed',
          'content': 'flutter test\nSome tests failed',
          'truncated': true,
        }),
      );
      expect(find.byKey(const ValueKey('details-truncated')), findsOneWidget);
      expect(find.text(_en.truncated), findsOneWidget);
      expect(find.text('flutter test\nSome tests failed'), findsOneWidget);
      expect(find.byIcon(Icons.copy_outlined), findsOneWidget);
    });
  });

  for (final locale in const [
    Locale('en'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    Locale('ja'),
  ]) {
    testWidgets(
      'previews and tool output fit 320 wide at 1.8x in ${locale.toLanguageTag()}',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final client = ContentClient()
          ..readTicket = (_) async =>
              throw const ApiException('artifact_changed');
        final host = contentHost(client);
        addTearDown(host.dispose);
        await tester.pumpWidget(
          shell(
            ArtifactPreviewScreen(
              host: host,
              workspaceId: 'workspace-a',
              entry: _entry(
                'file-d',
                'tab-bar-demo-full.mov',
                previewKind: 'video',
                size: 1 << 22,
              ),
              detail: 'docs',
            ),
            locale: locale,
            scale: 1.8,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('preview-changed')), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(
          shell(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showMessageDetails(
                  context,
                  ConversationItem.fromJson({
                    'id': 'tool-3',
                    'kind': 'tool-summary',
                    'tool_name': 'exec_command',
                    'tool_status': 'completed',
                    'duration_ms': 192000,
                    'content': 'x' * 400,
                    'truncated': true,
                  }),
                ),
                child: const Text('Open'),
              ),
            ),
            locale: locale,
            scale: 1.8,
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
