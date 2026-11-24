import 'dart:convert';

/// How a file changed in a diff.
enum DiffFileStatus { modified, added, deleted, renamed, copied }

enum DiffLineKind { context, hostContext, added, removed, note }

/// One line of a hunk with its numbers in the old and new file. A note is
/// git's "\ No newline at end of file" and has neither number.
class DiffLine {
  const DiffLine(this.kind, this.text, {this.oldLine, this.newLine});
  final DiffLineKind kind;
  final String text;
  final int? oldLine, newLine;
}

/// Supplemental lines carried alongside the exact workspace diff response.
/// They are separate from the Git patch and never become additions, removals,
/// or part of the text exported for copying and sharing.
Map<String, List<DiffLine>> parseDiffContext(Object? context) {
  if (context case {'lines': final List<Object?> lines}) {
    final result = <String, List<DiffLine>>{};
    for (final value in lines) {
      if (value
          case {
            'path': final String path,
            'oldLine': final int oldLine,
            'newLine': final int newLine,
            'text': final String text,
            'source': 'host',
          }
          when path.isNotEmpty &&
              oldLine > 0 &&
              newLine > 0 &&
              !text.contains('\n')) {
        (result[path] ??= []).add(
          DiffLine(
            DiffLineKind.hostContext,
            _withoutCr(text),
            oldLine: oldLine,
            newLine: newLine,
          ),
        );
      }
    }
    return result;
  }
  return const {};
}

/// One "@@ -a,b +c,d @@" block. [section] is the text git prints after the
/// header, such as the enclosing function.
class DiffHunk {
  DiffHunk({
    required this.oldStart,
    required this.oldCount,
    required this.newStart,
    required this.newCount,
    required this.header,
    required this.section,
  });
  final int oldStart, oldCount, newStart, newCount;
  final String header, section;
  final List<DiffLine> lines = [];

  // A zero-length side of a hunk starts after the numbered line.
  int get firstOldLine => oldStart + (oldCount == 0 ? 1 : 0);
  int get firstNewLine => newStart + (newCount == 0 ? 1 : 0);
}

/// One file of a unified diff, as `git diff` prints it.
class DiffFile {
  DiffFile({
    required this.path,
    required this.oldPath,
    required this.status,
    required this.binary,
    required this.hunks,
    required this.patch,
  });

  /// The file's path after the change, or before it for a deletion.
  final String path;

  /// The path before a rename or copy.
  final String? oldPath;
  final DiffFileStatus status;

  /// Git reported the file as binary, so it has no text hunks.
  final bool binary;
  final List<DiffHunk> hunks;

  /// This file's part of the patch, for copying and sharing.
  final String patch;

  late final int additions = _count(DiffLineKind.added);
  late final int deletions = _count(DiffLineKind.removed);

  int _count(DiffLineKind kind) => hunks.fold(
    0,
    (sum, hunk) => sum + hunk.lines.where((v) => v.kind == kind).length,
  );

  String get name {
    final index = path.lastIndexOf('/');
    return index < 0 ? path : path.substring(index + 1);
  }

  /// The folder holding the file, empty at the repository root.
  String get directory {
    final index = path.lastIndexOf('/');
    return index < 0 ? '' : path.substring(0, index);
  }
}

final _hunkHeader = RegExp(
  r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@ ?(.*)$',
);

/// Splits a `git diff` patch into files. Lines that do not belong to a file,
/// such as a commit message, are skipped; a patch cut short ends with the
/// lines it has.
List<DiffFile> parseUnifiedDiff(String patch) {
  final files = <DiffFile>[];
  // Git ends lines with "\n" only; a "\r" belongs to the file's own line
  // ending and is dropped from what is shown.
  final lines = patch.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  var index = 0;
  while (index < lines.length) {
    if (!lines[index].startsWith('diff --git ')) {
      index++;
      continue;
    }
    final start = index;
    final header = lines[index++];
    String? oldPath, newPath, renameFrom, renameTo;
    var status = DiffFileStatus.modified;
    var binary = false;
    final hunks = <DiffHunk>[];
    DiffHunk? hunk;
    var oldLine = 0, newLine = 0;
    while (index < lines.length && !lines[index].startsWith('diff --git ')) {
      final line = lines[index++];
      final match = line.startsWith('@@ ')
          ? _hunkHeader.firstMatch(line)
          : null;
      if (match != null) {
        hunk = DiffHunk(
          oldStart: int.parse(match[1]!),
          oldCount: int.parse(match[2] ?? '1'),
          newStart: int.parse(match[3]!),
          newCount: int.parse(match[4] ?? '1'),
          header: line,
          section: match[5]!.trim(),
        );
        hunks.add(hunk);
        oldLine = hunk.oldStart;
        newLine = hunk.newStart;
        continue;
      }
      if (hunk == null) {
        // Extended headers before the first hunk.
        if (line.startsWith('new file mode')) {
          status = DiffFileStatus.added;
        } else if (line.startsWith('deleted file mode')) {
          status = DiffFileStatus.deleted;
        } else if (line.startsWith('rename from ')) {
          status = DiffFileStatus.renamed;
          renameFrom = _unquote(line.substring(12));
        } else if (line.startsWith('rename to ')) {
          renameTo = _unquote(line.substring(10));
        } else if (line.startsWith('copy from ')) {
          status = DiffFileStatus.copied;
          renameFrom = _unquote(line.substring(10));
        } else if (line.startsWith('copy to ')) {
          renameTo = _unquote(line.substring(8));
        } else if (line.startsWith('--- ')) {
          oldPath = _stripPrefix(_unquote(line.substring(4)));
        } else if (line.startsWith('+++ ')) {
          newPath = _stripPrefix(_unquote(line.substring(4)));
        } else if (line.startsWith('Binary files ') ||
            line == 'GIT binary patch') {
          binary = true;
        }
        continue;
      }
      final text = line.isEmpty ? '' : _withoutCr(line.substring(1));
      if (line.startsWith('+')) {
        hunk.lines.add(DiffLine(DiffLineKind.added, text, newLine: newLine++));
      } else if (line.startsWith('-')) {
        hunk.lines.add(
          DiffLine(DiffLineKind.removed, text, oldLine: oldLine++),
        );
      } else if (line.startsWith(r'\')) {
        hunk.lines.add(DiffLine(DiffLineKind.note, text.trim()));
      } else if (line.startsWith(' ') || line.isEmpty) {
        hunk.lines.add(
          DiffLine(
            DiffLineKind.context,
            text,
            oldLine: oldLine++,
            newLine: newLine++,
          ),
        );
      }
    }
    final (headerOld, headerNew) = _headerPaths(header.substring(11));
    final before = renameFrom ?? oldPath ?? headerOld;
    final after = renameTo ?? newPath ?? headerNew;
    final path = status == DiffFileStatus.deleted ? before : after;
    files.add(
      DiffFile(
        path: path ?? before ?? '',
        oldPath:
            status == DiffFileStatus.renamed || status == DiffFileStatus.copied
            ? before
            : null,
        status: status,
        binary: binary,
        hunks: hunks,
        patch: lines.sublist(start, index).join('\n'),
      ),
    );
  }
  return files;
}

String _withoutCr(String text) =>
    text.endsWith('\r') ? text.substring(0, text.length - 1) : text;

/// Removes git's "a/" or "b/" prefix, or the mnemonic one ("i/", "w/", "c/",
/// "o/"). "/dev/null" stands for a missing side.
String? _stripPrefix(String path) {
  if (path == '/dev/null') return null;
  return RegExp(r'^[abciow]/').hasMatch(path) ? path.substring(2) : path;
}

/// The two paths of a "diff --git" line, after its "diff --git ".
(String?, String?) _headerPaths(String rest) {
  if (rest.startsWith('"')) {
    final end = _quotedEnd(rest);
    final first = _unquote(rest.substring(0, end));
    final second = _unquote(rest.substring(end).trim());
    return (_stripPrefix(first), _stripPrefix(second));
  }
  final quoted = rest.indexOf(' "');
  if (quoted > 0) {
    return (
      _stripPrefix(rest.substring(0, quoted)),
      _stripPrefix(_unquote(rest.substring(quoted + 1))),
    );
  }
  // "a/<path> b/<path>": both halves are the same when the file kept its
  // name, which also settles paths containing " b/".
  if (rest.length.isOdd) {
    final half = (rest.length - 1) ~/ 2;
    final first = rest.substring(0, half), second = rest.substring(half + 1);
    if (first.length > 2 && first.substring(2) == second.substring(2)) {
      return (_stripPrefix(first), _stripPrefix(second));
    }
  }
  final split = rest.indexOf(' b/');
  if (split < 0) return (null, null);
  return (
    _stripPrefix(rest.substring(0, split)),
    _stripPrefix(rest.substring(split + 1)),
  );
}

int _quotedEnd(String text) {
  for (var i = 1; i < text.length; i++) {
    if (text[i] == r'\') {
      i++;
    } else if (text[i] == '"') {
      return i + 1;
    }
  }
  return text.length;
}

/// Decodes a path git quoted because it holds special or non-ASCII
/// characters: C escapes and octal bytes of UTF-8.
String _unquote(String text) {
  final value = text.trimRight();
  if (value.length < 2 || !value.startsWith('"') || !value.endsWith('"')) {
    return value;
  }
  final bytes = <int>[];
  final body = value.substring(1, value.length - 1);
  for (var i = 0; i < body.length; i++) {
    final char = body[i];
    if (char != r'\' || i + 1 >= body.length) {
      bytes.addAll(utf8.encode(char));
      continue;
    }
    final next = body[++i];
    final octal = RegExp(r'^[0-7]{3}').firstMatch(body.substring(i));
    if (octal != null) {
      bytes.add(int.parse(octal[0]!, radix: 8) & 0xff);
      i += 2;
      continue;
    }
    bytes.addAll(
      utf8.encode(switch (next) {
        'n' => '\n',
        't' => '\t',
        'r' => '\r',
        'a' => '\x07',
        'b' => '\b',
        'f' => '\f',
        'v' => '\v',
        _ => next,
      }),
    );
  }
  return utf8.decode(bytes, allowMalformed: true);
}
