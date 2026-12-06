import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/files/files_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_test/flutter_test.dart';

import 'files_history_screen_test.dart' show shell;
import 'files_test_support.dart';

const _twoFiles = '''
diff --git a/lib/ui/chrome.dart b/lib/ui/chrome.dart
index 1111111..2222222 100644
--- a/lib/ui/chrome.dart
+++ b/lib/ui/chrome.dart
@@ -1,3 +1,4 @@
 import 'a.dart';
-import 'b.dart';
+import 'c.dart';
+import 'd.dart';

@@ -24,3 +25,3 @@ class AppChrome
 class AppChrome {
-  final int count = 0;
+  final int count;
 }
diff --git a/assets/logo.png b/assets/logo.png
new file mode 100644
index 0000000..3333333
Binary files /dev/null and b/assets/logo.png differ
''';

const _contextPatch = '''diff --git a/lib/chrome.dart b/lib/chrome.dart
--- a/lib/chrome.dart
+++ b/lib/chrome.dart
@@ -1 +1 @@
-old
+new
@@ -4 +4 @@
-old tail
+new tail
''';

Map<String, Object?> _contextLine(int line, String text, {String? path}) => {
  'path': path ?? 'lib/chrome.dart',
  'oldLine': line,
  'newLine': line,
  'text': text,
  'source': 'host',
};

LiquidGlassAction _action(WidgetTester tester, String id) => tester
    .widgetList<LiquidGlassButtonGroup>(find.byType(LiquidGlassButtonGroup))
    .expand((group) => group.actions)
    .singleWhere((action) => action.id == id);

Future<HostRepositoryAndClient> _mount(
  WidgetTester tester, {
  Future<GitDiff?> Function(String, String?)? diff,
  double scale = 1,
}) async {
  final client = ContentClient()..readDiff = diff;
  final host = contentHost(client);
  await tester.pumpWidget(
    shell(
      FilesScreen(
        host: host,
        workspaceId: 'workspace-a',
        sessionId: 'session-a',
      ),
      scale: scale,
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    host.dispose();
  });
  return (client: client, host: host);
}

typedef HostRepositoryAndClient = ({ContentClient client, dynamic host});

void main() {
  testWidgets(
    'conversation changes read on demand, hide partial totals, and open file details',
    (tester) async {
      final requested = <String>[];
      final client = ContentClient()
        ..readDiff = (kind, _) async {
          requested.add(kind);
          return GitDiff.fromJson({'patch': _twoFiles, 'truncated': true});
        };
      final host = contentHost(client);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        host.dispose();
      });
      await tester.pumpWidget(
        shell(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showConversationChanges(
                  context,
                  host: host,
                  workspaceId: 'workspace-a',
                  sessionId: 'session-a',
                ),
                child: const Text('Open changes'),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(requested, isEmpty);

      await tester.tap(find.text('Open changes'));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const ValueKey('conversation-changes-sheet'));
      expect(sheet, findsOneWidget);
      expect(requested, ['worktree']);
      expect(find.text('Modified'), findsOneWidget);
      expect(find.text('Unstaged'), findsOneWidget);
      expect(find.byKey(const ValueKey('diff-summary')), findsNothing);
      expect(find.text("import 'c.dart';"), findsNothing);

      await tester.tap(find.byKey(const ValueKey('diff-file:0')));
      await tester.pumpAndSettle();
      expect(find.text('chrome.dart'), findsOneWidget);
      expect(find.text("import 'c.dart';"), findsWidgets);
      Navigator.of(tester.element(find.text('chrome.dart'))).pop();
      await tester.pumpAndSettle();

      await tester.tap(find.text('All files'));
      await tester.pumpAndSettle();
      expect(find.text('report.txt'), findsOneWidget);
      expect(requested, ['worktree']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the file entry opens the directory with no initial diff', (
    tester,
  ) async {
    final requested = <String>[];
    final client = ContentClient()
      ..readDiff = (kind, _) async {
        requested.add(kind);
        return GitDiff.fromJson({'patch': _twoFiles});
      };
    final host = contentHost(client);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      host.dispose();
    });
    await tester.pumpWidget(
      shell(
        FilesScreen(
          host: host,
          workspaceId: 'workspace-a',
          sessionId: 'session-a',
          openDirectory: true,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('report.txt'), findsOneWidget);
    expect(find.text('Artifacts'), findsOneWidget);
    expect(requested, isEmpty);
  });

  testWidgets('changes come first with counts per file and in total', (
    tester,
  ) async {
    final kinds = <String>[];
    await _mount(
      tester,
      diff: (kind, oid) async {
        kinds.add(kind);
        return GitDiff.fromJson({'patch': _twoFiles, 'truncated': true});
      },
    );
    expect(kinds, ['worktree']);
    expect(find.text('Working tree'), findsOneWidget);
    expect(find.text('2 files'), findsOneWidget);
    expect(find.text('chrome.dart'), findsOneWidget);
    expect(find.text('lib/ui'), findsOneWidget);
    expect(find.text('logo.png'), findsOneWidget);
    // The new image is marked as added.
    expect(find.text('A'), findsOneWidget);
    expect(
      find.text('The changes are too large; only the first part is shown'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Synthetic computer · '),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the source menu reloads staged changes and a commit', (
    tester,
  ) async {
    final requests = <(String, String?)>[];
    await _mount(
      tester,
      diff: (kind, oid) async {
        requests.add((kind, oid));
        return GitDiff.fromJson({'patch': _twoFiles});
      },
    );
    await tester.tap(find.byKey(const ValueKey('diff-source')));
    await tester.pumpAndSettle();
    // File source menu shows names and selection state only, with no U68 captions.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('source-worktree')),
        matching: find.byIcon(Icons.check),
      ),
      findsOneWidget,
    );
    expect(find.text('Changes not yet staged'), findsNothing);
    expect(find.textContaining('git add'), findsNothing);
    expect(
      find.text('Enter a full commit SHA to see its changes'),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('source-staged')));
    await tester.pumpAndSettle();
    expect(requests.last, ('staged', null));
    expect(find.text('Staged'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('diff-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-commit')));
    await tester.pumpAndSettle();
    // The commit SHA input dialog keeps its own input hint.
    expect(
      find.text('Enter a full commit SHA to see its changes'),
      findsOneWidget,
    );
    final sha = 'a' * 40;
    await tester.enterText(find.byType(TextFormField), sha);
    await tester.tap(find.text('Confirm'));
    await tester.pumpAndSettle();
    expect(requests.last, ('commit', sha));
    expect(find.text('Commit aaaaaaa'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a workspace outside Git and a clean one say so', (tester) async {
    GitDiff? result;
    await _mount(tester, diff: (_, _) async => result);
    expect(find.text('This workspace is not a Git repository'), findsOneWidget);
    result = GitDiff.fromJson({'patch': ''});
    await tester.fling(find.byType(ListView).first, const Offset(0, 300), 1000);
    await tester.pumpAndSettle();
    expect(find.text('No changes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a file shows numbered lines and steps to the next file', (
    tester,
  ) async {
    final mounted = await _mount(
      tester,
      diff: (_, _) async => GitDiff.fromJson({'patch': _twoFiles}),
    );
    await tester.tap(find.byKey(const ValueKey('diff-file:0')));
    await tester.pumpAndSettle();
    expect(find.text('chrome.dart'), findsOneWidget);
    expect(find.text('Modified · File 1 of 2 · Working tree'), findsOneWidget);
    expect(find.text('@@ -1,3 +1,4 @@'), findsOneWidget);
    expect(find.text("import 'c.dart';"), findsOneWidget);
    // 20 lines lie between the hunks and are not part of the patch.
    expect(find.text('20 unchanged lines'), findsOneWidget);
    final gap = find.byKey(const ValueKey('diff-context:1'));
    expect(tester.widget<InkWell>(gap).onTap, isNull);
    expect(find.text('25'), findsWidgets);
    expect(_action(tester, 'diff-previous').onPressed, isNull);

    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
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
    _action(tester, 'diff-copy').onPressed!();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(copied.single, startsWith('diff --git a/lib/ui/chrome.dart'));
    expect(find.text('Copied'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    _action(tester, 'diff-next').onPressed!();
    await tester.pumpAndSettle();
    expect(find.text('logo.png'), findsOneWidget);
    expect(
      find.text('Binary file; there are no text changes to show'),
      findsOneWidget,
    );
    expect(_action(tester, 'diff-next').onPressed, isNull);

    // Revoked access hides the content.
    mounted.client.identity = contentAccess(approved: false);
    mounted.host.synchronizeAccess();
    await tester.pumpAndSettle();
    expect(find.text('logo.png'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('verified context expands without changing the exported patch', (
    tester,
  ) async {
    await _mount(
      tester,
      diff: (_, _) async => GitDiff.fromJson({
        'patch': _contextPatch,
        'context': {
          'lines': [
            _contextLine(3, 'Supplemental second'),
            _contextLine(2, 'Supplemental first'),
            _contextLine(2, 'Another file', path: 'not-this-file.dart'),
          ],
        },
      }),
    );
    await tester.tap(find.byKey(const ValueKey('diff-file:0')));
    await tester.pumpAndSettle();
    final gap = find.byKey(const ValueKey('diff-context:1'));
    expect(find.text('Supplemental first'), findsNothing);
    await tester.tap(gap);
    await tester.pumpAndSettle();
    expect(find.text('Read-only context'), findsOneWidget);
    expect(find.text('Supplemental first'), findsOneWidget);
    expect(find.text('Supplemental second'), findsOneWidget);
    expect(find.text('Another file'), findsNothing);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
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
    _action(tester, 'diff-copy').onPressed!();
    await tester.pump();
    expect(copied, _contextPatch.trimRight());
    await tester.pump(const Duration(seconds: 3));
    await tester.tap(gap);
    await tester.pumpAndSettle();
    expect(find.text('Supplemental first'), findsNothing);
  });

  testWidgets('missing, mismatched or duplicate lines keep context disabled', (
    tester,
  ) async {
    await _mount(
      tester,
      diff: (_, _) async => GitDiff.fromJson({
        'patch': _contextPatch,
        'context': {
          'truncated': true,
          'lines': [
            _contextLine(2, 'Allowed'),
            _contextLine(2, 'Duplicate'),
            {..._contextLine(3, 'Misaligned'), 'newLine': 9},
            _contextLine(3, 'Another file', path: 'not-this-file.dart'),
          ],
        },
      }),
    );
    await tester.tap(find.byKey(const ValueKey('diff-file:0')));
    await tester.pumpAndSettle();
    final gap = find.byKey(const ValueKey('diff-context:1'));
    expect(find.text('2 unchanged lines'), findsOneWidget);
    expect(tester.widget<InkWell>(gap).onTap, isNull);
    expect(
      find.textContaining('Content was truncated by the computer'),
      findsNothing,
    );
  });

  testWidgets('bounded context shows known omissions and the supplied tail', (
    tester,
  ) async {
    await _mount(
      tester,
      diff: (_, _) async => GitDiff.fromJson({
        'patch': _contextPatch,
        'context': {
          'truncated': true,
          'lines': [_contextLine(2, 'Bounded start'), _contextLine(6, 'Tail')],
        },
      }),
    );
    await tester.tap(find.byKey(const ValueKey('diff-file:0')));
    await tester.pumpAndSettle();
    final truncated = find.textContaining('Content was truncated by the computer');
    expect(truncated, findsNothing);
    await tester.tap(find.byKey(const ValueKey('diff-context:1')));
    await tester.pumpAndSettle();
    expect(find.text('Bounded start'), findsOneWidget);
    expect(find.text('1 unchanged line omitted'), findsOneWidget);
    expect(truncated, findsOneWidget);
    final tail = find.byKey(const ValueKey('diff-context:2'));
    await tester.ensureVisible(tail);
    await tester.tap(tail);
    await tester.pumpAndSettle();
    expect(find.text('Tail'), findsOneWidget);
    expect(find.text('1 unchanged line omitted'), findsNWidgets(2));
    expect(truncated, findsNWidgets(2));
  });

  testWidgets('changes and a file fit a narrow screen with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _mount(
      tester,
      scale: 1.8,
      diff: (_, _) async => GitDiff.fromJson({'patch': _twoFiles}),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('diff-file:0')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    _action(tester, 'diff-wrap').onPressed!();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
