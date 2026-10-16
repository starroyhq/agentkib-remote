import 'package:agentkib_remote/files/diff.dart';
import 'package:flutter_test/flutter_test.dart';

const _patch = '''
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
diff --git a/lib/new.dart b/lib/new.dart
new file mode 100644
index 0000000..3333333
--- /dev/null
+++ b/lib/new.dart
@@ -0,0 +1,2 @@
+void main() {}\r
+// end
\\ No newline at end of file
diff --git a/old.txt b/old.txt
deleted file mode 100644
index 4444444..0000000
--- a/old.txt
+++ /dev/null
@@ -1 +0,0 @@
-gone
diff --git a/docs/a b.md b/docs/c d.md
similarity index 100%
rename from docs/a b.md
rename to docs/c d.md
diff --git a/assets/logo.png b/assets/logo.png
index 5555555..6666666 100644
Binary files a/assets/logo.png and b/assets/logo.png differ
diff --git "a/\\346\\226\\207\\346\\241\\243.txt" "b/\\346\\226\\207\\346\\241\\243.txt"
index 7777777..8888888 100644
--- "a/\\346\\226\\207\\346\\241\\243.txt"
+++ "b/\\346\\226\\207\\346\\241\\243.txt"
@@ -1 +1 @@
-old
+new
diff --git a/with space.txt b/with space.txt
index 9999999..aaaaaaa 100644
--- a/with space.txt\t
+++ b/with space.txt\t
@@ -1 +1,2 @@
 same
+added
''';

void main() {
  final files = parseUnifiedDiff(_patch);

  test('every file of the patch is found with its path', () {
    expect(files.map((v) => v.path), [
      'lib/ui/chrome.dart',
      'lib/new.dart',
      'old.txt',
      'docs/c d.md',
      'assets/logo.png',
      '文档.txt',
      'with space.txt',
    ]);
    expect(files.first.name, 'chrome.dart');
    expect(files.first.directory, 'lib/ui');
    expect(files[2].directory, '');
  });

  test('statuses and counts follow the headers and lines', () {
    expect(files.map((v) => v.status), [
      DiffFileStatus.modified,
      DiffFileStatus.added,
      DiffFileStatus.deleted,
      DiffFileStatus.renamed,
      DiffFileStatus.modified,
      DiffFileStatus.modified,
      DiffFileStatus.modified,
    ]);
    expect(
      [for (final v in files) (v.additions, v.deletions)],
      [(3, 2), (2, 0), (0, 1), (0, 0), (0, 0), (1, 1), (1, 0)],
    );
    expect(files[3].oldPath, 'docs/a b.md');
    expect(files[4].binary, isTrue);
    expect(files.where((v) => v.binary), hasLength(1));
  });

  test('hunks carry line numbers on both sides', () {
    final hunks = files.first.hunks;
    expect(hunks, hasLength(2));
    expect(hunks[1].section, 'class AppChrome');
    final first = hunks.first.lines;
    expect(
      [for (final v in first) (v.kind, v.oldLine, v.newLine)],
      [
        (DiffLineKind.context, 1, 1),
        (DiffLineKind.removed, 2, null),
        (DiffLineKind.added, null, 2),
        (DiffLineKind.added, null, 3),
        (DiffLineKind.context, 3, 4),
      ],
    );
    expect(hunks[1].lines.first.oldLine, 24);
    expect(hunks[1].lines.first.newLine, 25);
  });

  test('carriage returns and the missing newline note are handled', () {
    final lines = files[1].hunks.single.lines;
    expect(lines.first.text, 'void main() {}');
    expect(lines.last.kind, DiffLineKind.note);
    expect(lines.last.text, 'No newline at end of file');
  });

  test("each file keeps its own part of the patch", () {
    expect(files[2].patch, startsWith('diff --git a/old.txt b/old.txt'));
    expect(files[2].patch, endsWith('-gone'));
  });

  test('text before the first file and an empty patch are ignored', () {
    expect(parseUnifiedDiff(''), isEmpty);
    expect(
      parseUnifiedDiff('commit message\n\n$_patch').map((v) => v.path).first,
      'lib/ui/chrome.dart',
    );
  });
}
