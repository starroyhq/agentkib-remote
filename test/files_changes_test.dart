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

// A header action sits in the navigation bar, and in its Flutter rendering
// in a button group when there are several.
LiquidGlassAction _action(WidgetTester tester, String id) => [
  for (final group in tester.widgetList<LiquidGlassButtonGroup>(
    find.byType(LiquidGlassButtonGroup),
  ))
    ...group.actions,
  for (final bar in tester.widgetList<LiquidGlassNavigationBar>(
    find.byType(LiquidGlassNavigationBar),
  ))
    ...bar.actions,
].firstWhere((action) => action.id == id);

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
      find.textContaining('From Synthetic computer, refreshed'),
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
    expect(find.text('Changes not yet staged'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('source-staged')));
    await tester.pumpAndSettle();
    expect(requests.last, ('staged', null));
    expect(find.text('Staged'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('diff-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('source-commit')));
    await tester.pumpAndSettle();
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
    // Pull to refresh reloads; the bar has no refresh button.
    await tester.fling(
      find.byType(Scrollable).first,
      const Offset(0, 400),
      1000,
    );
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
