import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:markdown/markdown.dart' as md;
import '../core/strings.dart';
import '../files/artifact_preview_screen.dart';
import '../ui/toast.dart';
import 'conversation_controller.dart';

/// The scheme of the links [FileCodeSyntax] makes; the rest is the code
/// span's text, URI-component encoded.
const fileLinkScheme = 'agentkib-file';

/// Whether a code span's text, such as `src/app.py:12`, looks like a path
/// to a file. It only decides what becomes a link: a wrong guess costs one
/// lookup or one missing link, and the computer checks every path against
/// what this device may read. The computer applies the same rules when it
/// lists a conversation's files.
///
/// A path with `/` needs an extension or a well-known name such as
/// `Makefile`; a bare name needs a common file extension, so that versions,
/// domains and model names stay text. The computer never shows files in
/// hidden folders or `node_modules`, so those stay text too.
bool looksLikeFilePath(String text) {
  if (text.toLowerCase().startsWith('file://')) return true;
  final path = _withoutLocation(text).replaceFirst(_leadingDot, '');
  if (path.isEmpty ||
      path.length > 1024 ||
      _notInPaths.hasMatch(path) ||
      _notFirst.hasMatch(path) ||
      _scheme.hasMatch(path)) {
    return false;
  }
  final parts = path.split('/');
  final name = parts.last;
  if (name.isEmpty) return false;
  for (var index = 0; index < parts.length; index++) {
    final part = parts[index];
    if ((part.isEmpty && index > 0) ||
        (part.startsWith('.') && part != '.' && part != '..') ||
        part == 'node_modules') {
      return false;
    }
  }
  if (_fileNames.contains(name)) return true;
  final dot = name.lastIndexOf('.');
  if (dot <= 0) return false;
  final extension = name.substring(dot + 1).toLowerCase();
  if (parts.length > 1) {
    return RegExp(r'^[a-z0-9]{1,10}$').hasMatch(extension) &&
        RegExp('[a-z]').hasMatch(extension);
  }
  // `console.log` and `res.json` are code, not files.
  return _fileExtensions.contains(extension) &&
      !_codeReceivers.contains(name.substring(0, dot).toLowerCase());
}

/// The file a tapped link refers to, as written in the reply, or null for
/// web pages, mail and other links. Markdown links to local paths and the
/// code spans [FileCodeSyntax] makes into links both count.
String? fileReference(String? href) {
  if (href == null || href.isEmpty) return null;
  if (href.startsWith('$fileLinkScheme:')) {
    return _decoded(
      href.substring(fileLinkScheme.length + 1),
      Uri.decodeComponent,
    );
  }
  if (href.startsWith('#') || href.startsWith('?')) return null;
  final scheme = RegExp(
    r'^([a-z][a-z0-9+.-]*):',
    caseSensitive: false,
  ).firstMatch(href)?.group(1)?.toLowerCase();
  // A one-letter scheme is a Windows drive, as in `C:/repo/app.py`.
  if (scheme != null && scheme.length > 1 && scheme != 'file') return null;
  // Markdown percent-encodes link destinations; the computer wants the path.
  return _decoded(href, Uri.decodeFull);
}

String _decoded(String value, String Function(String) decode) {
  try {
    return decode(value);
  } on ArgumentError {
    return value;
  } on FormatException {
    return value;
  }
}

/// Code spans that look like file paths become links to [fileLinkScheme],
/// so a reply's `src/app.py:12` opens like a Markdown link to the file.
/// A code span inside a link's text stays code: the link decides.
class FileCodeSyntax extends md.CodeSyntax {
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    var code = match[2]!.replaceAll('\n', ' ');
    // As CommonMark: one space is stripped from each side when both have one.
    if (code.trim().isNotEmpty && code.startsWith(' ') && code.endsWith(' ')) {
      code = code.substring(1, code.length - 1);
    }
    if (parser.encodeHtml ||
        !looksLikeFilePath(code) ||
        _inLinkText(parser, match)) {
      return super.onMatch(parser, match);
    }
    parser.addNode(
      md.Element('a', [md.Element.text('code', code)])
        ..attributes['href'] = '$fileLinkScheme:${Uri.encodeComponent(code)}',
    );
    return true;
  }

  /// Whether the span sits in the text of a link, as in `[`a.md`](b.md)`.
  static bool _inLinkText(md.InlineParser parser, Match match) {
    final source = parser.source;
    final end = parser.pos + match[0]!.length;
    return _openLabel.hasMatch(source.substring(0, parser.pos)) &&
        _closeLabel.hasMatch(source.substring(end));
  }

  static final _openLabel = RegExp(r'\[[^\[\]]*$');
  static final _closeLabel = RegExp(r'^[^\[\]]*\][(\[]');
}

bool _opening = false;

/// Opens the file [reference] names in the preview, after the computer
/// finds it for [controller]'s conversation. A toast explains when the
/// device may not read files, the file is not there, or the computer
/// predates file links.
Future<void> openFileReference(
  BuildContext context,
  ConversationController controller,
  String reference,
) async {
  if (_opening || !controller.valid) return;
  final s = context.strings;
  void tell(String message) =>
      showAppToast(context, message, icon: Icons.error_outline, success: false);
  if (controller.host.access?.device?.files != true) {
    tell(s.filesNotAllowed);
    return;
  }
  final session = controller.session;
  _opening = true;
  final ArtifactEntry? entry;
  try {
    entry = await controller.client.resolveArtifact(
      session.workspaceId,
      session.id,
      reference,
    );
  } on ApiException catch (error) {
    if (context.mounted) {
      tell(
        error.statusCode == 404 && error.code == 'not_found'
            ? s.fileLinksHostUpdate
            : s.errorText(error),
      );
    }
    return;
  } catch (error) {
    if (context.mounted) tell(s.errorText(error));
    return;
  } finally {
    _opening = false;
  }
  if (!context.mounted || !controller.valid) return;
  final found = entry;
  if (found == null) {
    // The computer does not say why; a path outside the workspace explains
    // itself, since the computer shares only files inside it.
    final workspace =
        (controller.host.catalog?.workspaces ?? const <WorkspaceSummary>[])
            .where((value) => value.id == session.workspaceId)
            .firstOrNull;
    tell(
      workspace != null && referenceOutside(reference, workspace.path)
          ? s.fileOutsideWorkspace(workspace.name)
          : s.fileNotFoundOnComputer,
    );
    return;
  }
  final title = session.title.trim();
  await Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => ArtifactPreviewScreen(
        host: controller.host,
        workspaceId: session.workspaceId,
        entry: found,
        detail: title.isEmpty ? null : title,
      ),
    ),
  );
}

/// Whether [reference] is an absolute path outside [root], the workspace
/// folder of the conversation. Such a file is never shared, whatever it is.
/// Relative paths and an unknown root give false. Letter case is ignored, as
/// on the macOS and Windows file systems.
bool referenceOutside(String reference, String root) {
  var path = reference;
  if (path.toLowerCase().startsWith('file://')) {
    path = _decoded(Uri.tryParse(path)?.path ?? path, Uri.decodeFull);
    // `file:///C:/repo` names a Windows drive.
    if (RegExp(r'^/[A-Za-z]:/').hasMatch(path)) path = path.substring(1);
  }
  path = _withoutLocation(path).replaceAll(r'\', '/').toLowerCase();
  var base = root.replaceAll(r'\', '/').toLowerCase();
  bool absolute(String value) =>
      value.startsWith('/') || RegExp(r'^[a-z]:/').hasMatch(value);
  if (!absolute(path) || !absolute(base)) {
    return false;
  }
  path = _normalizedAbsolutePath(path);
  base = _normalizedAbsolutePath(base);
  return path != base && !path.startsWith(base.endsWith('/') ? base : '$base/');
}

/// Normalize only for the explanatory hint, without reading the computer's
/// filesystem. The computer still decides whether the file may be shared.
String _normalizedAbsolutePath(String path) {
  final driveLength = RegExp(r'^[a-z]:/').hasMatch(path) ? 2 : 0;
  final parts = <String>[];
  for (final part in path.substring(driveLength).split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else {
      parts.add(part);
    }
  }
  return '${path.substring(0, driveLength)}/${parts.join('/')}';
}

/// Editor-style positions after a path: `:12`, `:12:3`, `:12-20`, `#L12`,
/// `#L12C3-L20C1`.
String _withoutLocation(String path) => path
    .replaceFirst(RegExp(r'#L\d+(?:C\d+)?(?:-L?\d+(?:C\d+)?)?$'), '')
    .replaceFirst(RegExp(r':\d+(?::\d+)?(?:-\d+(?::\d+)?)?$'), '');

final _leadingDot = RegExp(r'^(?:\./)+');
final _notInPaths = RegExp(r'''[\s*?<>|"'(){}$=;,`\\]''');
final _notFirst = RegExp(r'^[-~@]');
// Two characters at least: a Windows drive (`C:`) is no scheme.
final _scheme = RegExp(r'^[a-z][a-z0-9+.-]+:', caseSensitive: false);
const _fileNames = {
  'Makefile',
  'Dockerfile',
  'Containerfile',
  'Justfile',
  'Procfile',
  'Gemfile',
  'Rakefile',
  'Podfile',
  'Brewfile',
  'Vagrantfile',
  'LICENSE',
  'LICENCE',
  'README',
  'CHANGELOG',
  'NOTICE',
  'AUTHORS',
};
final _fileExtensions = [
  // Documents and data.
  'md markdown mdx txt log rst adoc json jsonl ndjson csv tsv xml yaml yml',
  'toml ini cfg conf sql graphql proto lock patch diff plist arb',
  // Web pages and code.
  'html htm css scss sass less svg vue svelte astro js mjs cjs jsx ts mts cts',
  'tsx py ipynb rb go rs java kt kts swift m mm c h cc cpp hpp cs php lua',
  'dart scala ex exs erl hs clj r jl pl sh bash zsh fish ps1 bat gradle',
  // Images, audio and video.
  'png jpg jpeg gif webp avif bmp ico heic tif tiff',
  'mp4 m4v mov webm mkv avi mp3 m4a aac wav ogg flac opus',
  // Office documents.
  'pdf doc docx xls xlsx ppt pptx numbers pages rtf odt ods odp epub',
].join(' ').split(' ').toSet();
const _codeReceivers = {
  'console',
  'res',
  'req',
  'response',
  'request',
  'this',
  'self',
  'window',
  'document',
  'process',
  'logger',
  'json',
  'math',
  'object',
  'array',
  'promise',
};
