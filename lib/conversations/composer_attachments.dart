import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/activity_indicator.dart';
import '../ui/app_theme.dart';
import '../ui/tokens.dart';

/// Maximum file prefix bytes read for composer attachment content previews
/// (matches desktop PR #428: 32 KiB).
const int kComposerAttachmentPreviewMaxBytes = 32 * 1024;

/// Maximum decoded pixel edge for composer attachment image thumbnails
/// (84pt card × 3x Retina = 252px; capped at 256px so thumbnail memory is
/// independent of original photo resolution).
const int kComposerAttachmentThumbnailMaxPx = 256;

const int _kMaxTableRows = 6;
const int _kMaxTableCols = 4;
const int _kMaxTextLines = 8;
const int _kMaxLineChars = 64;

enum AttachmentPreviewMode { table, text, icon }

enum AttachmentIconKind {
  table,
  code,
  json,
  text,
  pdf,
  word,
  presentation,
  archive,
  audio,
  video,
  image,
  reference,
  resource,
  file,
}

class AttachmentFileClassification {
  const AttachmentFileClassification({
    required this.previewMode,
    required this.icon,
    this.delimiter,
    this.mono = false,
    this.badge,
  });

  final AttachmentPreviewMode previewMode;
  final AttachmentIconKind icon;
  final String? delimiter;
  final bool mono;
  final String? badge;
}

sealed class AttachmentContentPreview {
  const AttachmentContentPreview();
}

class AttachmentTablePreview extends AttachmentContentPreview {
  const AttachmentTablePreview(this.rows);
  final List<List<String>> rows;
}

class AttachmentTextPreview extends AttachmentContentPreview {
  const AttachmentTextPreview(this.lines);
  final List<String> lines;
}

/// Splits [name] into `(stem, ext)` so narrow filename bars truncate the middle
/// of the stem while preserving the extension (matches desktop PR #428).
({String stem, String ext}) splitAttachmentFilename(String name) {
  final base = name.split(RegExp(r'[/\\]')).last.toLowerCase();
  if (base == '.env' || base.startsWith('.env.')) {
    return (stem: name, ext: '');
  }
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1 || name.length - dot > 8) {
    return (stem: name, ext: '');
  }
  return (stem: name.substring(0, dot), ext: name.substring(dot));
}

/// Files named `.env`, ending with `.env`, starting with `.env.`, or
/// containing `.env.` (such as `secrets.env.yaml`, `app.env.json`,
/// `config.env.txt`) must never display content previews (matches desktop #438).
bool isEnvAttachmentFile(String name) {
  final base = name.split(RegExp(r'[/\\]')).last.toLowerCase();
  return base == '.env' ||
      base.endsWith('.env') ||
      base.startsWith('.env.') ||
      base.contains('.env.');
}

const _codeExtensions = <String>{
  'js', 'jsx', 'mjs', 'cjs', 'ts', 'tsx', 'mts', 'cts', 'py', 'rb', 'go', 'rs',
  'java', 'kt', 'kts', 'swift', 'c', 'cc', 'cpp', 'cxx', 'h', 'hpp', 'cs',
  'php', 'sh', 'bash', 'zsh', 'fish', 'ps1', 'sql', 'graphql', 'gql', 'html',
  'htm', 'xml', 'css', 'scss', 'sass', 'less', 'vue', 'svelte', 'astro', 'dart',
  'lua', 'r', 'ex', 'exs', 'prisma', 'proto', 'tf', 'hcl', 'yaml', 'yml',
  'toml', 'ini', 'cfg', 'conf', 'properties', 'diff', 'patch', 'dockerfile',
  'makefile', 'gitignore', 'editorconfig',
};
const _jsonExtensions = <String>{'json', 'jsonl', 'ndjson', 'jsonc'};
const _textExtensions = <String>{
  'txt', 'md', 'markdown', 'mdx', 'log', 'tex', 'rst', 'adoc',
};
const _textBasenames = <String>{
  'readme', 'license', 'makefile', 'dockerfile', 'procfile', 'gemfile',
  'rakefile',
};
const _wordExtensions = <String>{'doc', 'docx', 'odt', 'rtf', 'pages'};
const _sheetExtensions = <String>{'xls', 'xlsx', 'ods', 'numbers'};
const _slideExtensions = <String>{'ppt', 'pptx', 'odp', 'key'};
const _archiveExtensions = <String>{
  'zip', 'tar', 'gz', 'tgz', 'bz2', 'xz', '7z', 'rar',
};
const _audioExtensions = <String>{'mp3', 'wav', 'm4a', 'flac', 'ogg', 'aac'};
const _videoExtensions = <String>{'mp4', 'mov', 'webm', 'mkv', 'avi', 'm4v'};
const _imageExtensions = <String>{
  'png', 'jpg', 'jpeg', 'webp', 'gif', 'bmp', 'ico', 'svg', 'heic',
};

AttachmentFileClassification classifyAttachmentFile(
  String name, [
  String mime = '',
]) {
  final lowerMime = mime.toLowerCase();
  final baseName = name.split(RegExp(r'[/\\]')).last.toLowerCase();
  final dot = baseName.lastIndexOf('.');
  final ext = dot > 0 && dot < baseName.length - 1
      ? baseName.substring(dot + 1)
      : '';
  final badge = ext.isNotEmpty && RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext)
      ? ext.toUpperCase()
      : null;

  // Sensitive `.env` files always render icon-only without content preview.
  if (isEnvAttachmentFile(baseName)) {
    return const AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.code,
      badge: 'ENV',
    );
  }
  if (ext == 'csv' || lowerMime == 'text/csv') {
    return const AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.table,
      delimiter: ',',
      icon: AttachmentIconKind.table,
      badge: 'CSV',
    );
  }
  if (ext == 'tsv' || lowerMime == 'text/tab-separated-values') {
    return const AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.table,
      delimiter: '\t',
      icon: AttachmentIconKind.table,
      badge: 'TSV',
    );
  }
  if (ext == 'pdf' || lowerMime == 'application/pdf') {
    return const AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.pdf,
      badge: 'PDF',
    );
  }
  if (_sheetExtensions.contains(ext)) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.table,
      badge: badge ?? 'XLS',
    );
  }
  if (_wordExtensions.contains(ext)) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.word,
      badge: badge ?? 'DOC',
    );
  }
  if (_slideExtensions.contains(ext)) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.presentation,
      badge: badge ?? 'PPT',
    );
  }
  if (_archiveExtensions.contains(ext)) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.archive,
      badge: badge ?? 'ZIP',
    );
  }
  if (_audioExtensions.contains(ext) || lowerMime.startsWith('audio/')) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.audio,
      badge: badge ?? 'AUDIO',
    );
  }
  if (_videoExtensions.contains(ext) || lowerMime.startsWith('video/')) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.video,
      badge: badge ?? 'VIDEO',
    );
  }
  if (_imageExtensions.contains(ext) || lowerMime.startsWith('image/')) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.icon,
      icon: AttachmentIconKind.image,
      badge: badge ?? 'IMG',
    );
  }
  if (_jsonExtensions.contains(ext) || lowerMime == 'application/json') {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.text,
      mono: true,
      icon: AttachmentIconKind.json,
      badge: badge ?? 'JSON',
    );
  }
  if (_codeExtensions.contains(ext) ||
      lowerMime == 'application/javascript' ||
      lowerMime == 'application/typescript' ||
      lowerMime == 'application/xml' ||
      lowerMime == 'application/x-yaml') {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.text,
      mono: true,
      icon: AttachmentIconKind.code,
      badge: badge,
    );
  }
  if (_textExtensions.contains(ext) ||
      _textBasenames.contains(baseName) ||
      lowerMime.startsWith('text/')) {
    return AttachmentFileClassification(
      previewMode: AttachmentPreviewMode.text,
      mono: ext == 'log',
      icon: AttachmentIconKind.text,
      badge: badge ?? 'TXT',
    );
  }
  return AttachmentFileClassification(
    previewMode: AttachmentPreviewMode.icon,
    icon: AttachmentIconKind.file,
    badge: badge,
  );
}

bool _hasBinaryBytes(String text) => text.codeUnits.contains(0);

List<List<String>>? parseDelimitedPreview(
  String text,
  String delimiter, {
  int maxRows = _kMaxTableRows,
  int maxCols = _kMaxTableCols,
}) {
  if (text.isEmpty || _hasBinaryBytes(text)) return null;
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;

  void pushCell() {
    if (row.length < maxCols) {
      final value = field.toString().trim();
      row.add(value.length > 32 ? value.substring(0, 32) : value);
    }
    field.clear();
  }

  void pushRow() {
    pushCell();
    if (row.any((cell) => cell.isNotEmpty)) rows.add(row);
    row = <String>[];
  }

  for (var i = 0; i < text.length && rows.length < maxRows; i++) {
    final ch = text[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          field.write('"');
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        field.write(ch);
      }
      continue;
    }
    if (ch == '"' && field.isEmpty) {
      inQuotes = true;
    } else if (ch == delimiter) {
      pushCell();
    } else if (ch == '\n') {
      pushRow();
    } else if (ch == '\r') {
      if (i + 1 < text.length && text[i + 1] == '\n') i++;
      pushRow();
    } else {
      field.write(ch);
    }
  }
  if (rows.length < maxRows && (field.isNotEmpty || row.isNotEmpty)) {
    pushRow();
  }
  if (rows.isEmpty) return null;
  final colCount = math.min(
    maxCols,
    rows.fold<int>(1, (best, cells) => math.max(best, cells.length)),
  );
  return [
    for (final cells in rows)
      List<String>.generate(
        colCount,
        (col) => col < cells.length ? cells[col] : '',
      ),
  ];
}

List<String>? parseTextPreview(
  String text, {
  int maxLines = _kMaxTextLines,
  int maxLineChars = _kMaxLineChars,
}) {
  if (text.isEmpty || _hasBinaryBytes(text)) return null;
  final rawLines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
  final lines = <String>[];
  for (final line in rawLines) {
    if (lines.isEmpty && line.trim().isEmpty) continue;
    lines.add(
      line.length > maxLineChars ? line.substring(0, maxLineChars) : line,
    );
    if (lines.length >= maxLines) break;
  }
  while (lines.isNotEmpty && lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  return lines.isEmpty ? null : lines;
}

/// Builds a content preview from at most [kComposerAttachmentPreviewMaxBytes]
/// bytes; returns null for binary, icon-only, or `.env` files.
AttachmentContentPreview? buildAttachmentContentPreviewFromBytes(
  Uint8List bytes, {
  required String name,
  String mime = '',
}) {
  final classification = classifyAttachmentFile(name, mime);
  if (classification.previewMode == AttachmentPreviewMode.icon) return null;
  final limit = math.min(bytes.length, kComposerAttachmentPreviewMaxBytes);
  final slice = bytes.sublist(0, limit);
  if (slice.contains(0)) return null;
  final text = utf8.decode(slice, allowMalformed: true);
  if (classification.previewMode == AttachmentPreviewMode.table) {
    final rows = parseDelimitedPreview(text, classification.delimiter ?? ',');
    return rows == null ? null : AttachmentTablePreview(rows);
  }
  final lines = parseTextPreview(text);
  return lines == null ? null : AttachmentTextPreview(lines);
}

/// Reads at most [kComposerAttachmentPreviewMaxBytes] from a local file path
/// to produce a table/text preview without loading large files into memory.
Future<AttachmentContentPreview?> loadAttachmentContentPreviewFromPath(
  String path, {
  required String name,
  String mime = '',
}) async {
  final classification = classifyAttachmentFile(name, mime);
  if (classification.previewMode == AttachmentPreviewMode.icon) return null;
  try {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in File(path).openRead(
      0,
      kComposerAttachmentPreviewMaxBytes,
    )) {
      builder.add(chunk);
      if (builder.length >= kComposerAttachmentPreviewMaxBytes) break;
    }
    return buildAttachmentContentPreviewFromBytes(
      builder.takeBytes(),
      name: name,
      mime: mime,
    );
  } catch (_) {
    return null;
  }
}

/// Decodes [sourceBytes] at thumbnail scale (at most [maxDimension] px on the
/// longer edge) using [ui.ImageDescriptor] so full-resolution bitmaps are never
/// allocated, and re-encodes to a compact PNG for in-memory-only sources.
Future<Uint8List?> buildAttachmentImageThumbnailBytes(
  Uint8List sourceBytes, {
  int maxDimension = kComposerAttachmentThumbnailMaxPx,
}) async {
  if (sourceBytes.isEmpty) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  ui.Image? image;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(sourceBytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    final width = descriptor.width;
    final height = descriptor.height;
    if (width <= 0 || height <= 0) return null;
    if (width <= maxDimension && height <= maxDimension) {
      return sourceBytes;
    }
    final resizeByWidth = width >= height;
    codec = await descriptor.instantiateCodec(
      targetWidth: resizeByWidth ? maxDimension : null,
      targetHeight: resizeByWidth ? null : maxDimension,
    );
    final frame = await codec.getNextFrame();
    image = frame.image;
    final data = await image
        .toByteData(format: ui.ImageByteFormat.png)
        .timeout(const Duration(seconds: 2));
    return data?.buffer.asUint8List();
  } catch (_) {
    return null;
  } finally {
    image?.dispose();
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}

/// Computes the physical pixel decode extent for a composer attachment card.
int attachmentThumbnailDecodeExtent(double devicePixelRatio) {
  final logical = (ComposerAttachmentStrip.cardSize * devicePixelRatio).round();
  return logical.clamp(1, kComposerAttachmentThumbnailMaxPx);
}

/// One visual attachment item rendered in [ComposerAttachmentStrip].
class ComposerAttachmentItem {
  const ComposerAttachmentItem({
    required this.label,
    required this.icon,
    this.keyId,
    this.mime,
    this.detail,
    this.previewFilePath,
    this.previewBytes,
    this.contentPreview,
    this.uploading = false,
    this.progress,
    this.failed = false,
    this.showRetry = false,
    this.onRetry,
    this.onRemove,
    this.removeKey,
    this.iconKind,
  });

  final String label;
  final IconData icon;
  final String? keyId;
  final String? mime;
  final String? detail;
  final String? previewFilePath;
  final Uint8List? previewBytes;
  final AttachmentContentPreview? contentPreview;
  final bool uploading;
  final double? progress;
  final bool failed, showRetry;
  final VoidCallback? onRetry;
  final VoidCallback? onRemove;
  final Key? removeKey;
  final AttachmentIconKind? iconKind;
}

/// Horizontal Codex-style strip of rounded-square attachment cards above the
/// composer field. Always stays one row tall and scrolls horizontally.
class ComposerAttachmentStrip extends StatelessWidget {
  const ComposerAttachmentStrip({
    super.key,
    required this.items,
    this.padding = const EdgeInsets.fromLTRB(4, 2, 4, 8),
  });

  final List<ComposerAttachmentItem> items;
  final EdgeInsetsGeometry padding;

  static const double cardSize = 84;
  static const double stripHeight = 100;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      key: const ValueKey('composer-attachment-strip'),
      height: stripHeight,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: padding,
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 10),
        itemBuilder: (context, index) => _AttachmentTile(items[index]),
      ),
    );
  }
}

class _AttachmentTile extends StatelessWidget {
  const _AttachmentTile(this.item);
  final ComposerAttachmentItem item;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final classification = classifyAttachmentFile(item.label, item.mime ?? '');
    final kind = item.iconKind ?? classification.icon;
    final hasImageSource =
        item.previewFilePath != null || item.previewBytes != null;
    final showImage = hasImageSource && !item.failed;
    final decodeExtent = attachmentThumbnailDecodeExtent(
      MediaQuery.devicePixelRatioOf(context),
    );
    final ImageProvider? imageProvider = !showImage
        ? null
        : ResizeImage(
            item.previewFilePath != null
                ? FileImage(File(item.previewFilePath!))
                : MemoryImage(item.previewBytes!),
            width: decodeExtent,
            height: decodeExtent,
            policy: ResizeImagePolicy.fit,
          );
    final radius = BorderRadius.circular(AppRadius.md);
    final borderColor = item.failed
        ? scheme.error.withValues(alpha: 0.65)
        : colors.separator;

    return Padding(
      padding: const EdgeInsets.only(top: 6, right: 6),
      child: SizedBox.square(
        dimension: ComposerAttachmentStrip.cardSize,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: Container(
                key: item.keyId == null
                    ? null
                    : ValueKey('composer-attachment-card:${item.keyId}'),
                decoration: BoxDecoration(
                  color: colors.surface,
                  borderRadius: radius,
                  border: Border.all(color: borderColor),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(
                        alpha: Theme.of(context).brightness == Brightness.dark
                            ? 0.25
                            : 0.05,
                      ),
                      blurRadius: 3,
                      offset: const Offset(0, 1),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (imageProvider != null)
                      Image(
                        image: imageProvider,
                        key: const ValueKey('attachment-preview-image'),
                        fit: BoxFit.cover,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => _IconBody(
                          kind: AttachmentIconKind.image,
                          badge: classification.badge ?? 'IMG',
                          fallbackIcon: item.icon,
                        ),
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: item.failed
                                ? _FailedOverlayBody(
                                    showRetry:
                                        item.showRetry || item.onRetry != null,
                                    onRetry: item.onRetry,
                                  )
                                : _PreviewBody(
                                    item: item,
                                    classification: classification,
                                    kind: kind,
                                  ),
                          ),
                          Container(
                            height: 22,
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            decoration: BoxDecoration(
                              color: colors.surface,
                              border: Border(
                                top: BorderSide(
                                  color: colors.separator.withValues(alpha: 0.7),
                                ),
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  attachmentIconForKind(kind, item.icon),
                                  size: 12,
                                  color: attachmentAccentColor(context, kind),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: MiddleTruncatedFilename(
                                    name: item.label,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    if (item.uploading && !item.failed)
                      _DelayedUploadOverlay(progress: item.progress),
                  ],
                ),
              ),
            ),
            Positioned(
              top: -6,
              right: -6,
              child: _RemoveBadge(
                key: item.removeKey,
                tooltip: '${s.remove} ${item.label}',
                onRemove: item.onRemove,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PreviewBody extends StatelessWidget {
  const _PreviewBody({
    required this.item,
    required this.classification,
    required this.kind,
  });

  final ComposerAttachmentItem item;
  final AttachmentFileClassification classification;
  final AttachmentIconKind kind;

  @override
  Widget build(BuildContext context) {
    final preview = item.contentPreview;
    if (preview is AttachmentTablePreview && preview.rows.isNotEmpty) {
      return _TablePreview(rows: preview.rows);
    }
    if (preview is AttachmentTextPreview && preview.lines.isNotEmpty) {
      return _TextPreview(lines: preview.lines, mono: classification.mono);
    }
    return _IconBody(
      kind: kind,
      badge: classification.badge ?? item.detail,
      fallbackIcon: item.icon,
    );
  }
}

class _TablePreview extends StatelessWidget {
  const _TablePreview({required this.rows});
  final List<List<String>> rows;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final border = BorderSide(
      color: colors.separator.withValues(alpha: 0.65),
      width: 0.5,
    );
    return Stack(
      key: const ValueKey('attachment-preview-table'),
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.all(4),
          child: ClipRect(
            child: Table(
              border: TableBorder.all(
                color: border.color,
                width: border.width,
              ),
              children: [
                for (final (rIndex, row) in rows.indexed)
                  TableRow(
                    decoration: rIndex == 0
                        ? BoxDecoration(color: colors.surface2)
                        : null,
                    children: [
                      for (final cell in row)
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 2,
                            vertical: 1,
                          ),
                          child: Text(
                            cell,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 6,
                              height: 1.3,
                              fontWeight: rIndex == 0
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                              color: rIndex == 0
                                  ? colors.textPrimary
                                  : colors.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        _BottomFade(color: colors.surface),
      ],
    );
  }
}

class _TextPreview extends StatelessWidget {
  const _TextPreview({required this.lines, required this.mono});
  final List<String> lines;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final style = (mono ? appMono : const TextStyle()).copyWith(
      fontSize: 6,
      height: 1.35,
      color: colors.textSecondary,
    );
    return Stack(
      key: const ValueKey('attachment-preview-text'),
      fit: StackFit.expand,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(5, 5, 5, 0),
          child: ClipRect(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final line in lines)
                  Text(
                    line.isEmpty ? ' ' : line,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: style,
                  ),
              ],
            ),
          ),
        ),
        _BottomFade(color: colors.surface),
      ],
    );
  }
}

class _BottomFade extends StatelessWidget {
  const _BottomFade({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Positioned(
    left: 0,
    right: 0,
    bottom: 0,
    height: 14,
    child: IgnorePointer(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withValues(alpha: 0), color],
          ),
        ),
      ),
    ),
  );
}

class _IconBody extends StatelessWidget {
  const _IconBody({
    required this.kind,
    required this.fallbackIcon,
    this.badge,
  });

  final AttachmentIconKind kind;
  final IconData fallbackIcon;
  final String? badge;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return ColoredBox(
      key: const ValueKey('attachment-preview-icon'),
      color: colors.surface2.withValues(alpha: 0.5),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            attachmentIconForKind(kind, fallbackIcon),
            size: 22,
            color: attachmentAccentColor(context, kind),
          ),
          if (badge != null && badge!.isNotEmpty) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: colors.textPrimary.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(AppRadius.sm / 2),
              ),
              child: Text(
                badge!,
                style: TextStyle(
                  fontSize: 8.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.3,
                  color: colors.textSecondary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _FailedOverlayBody extends StatelessWidget {
  const _FailedOverlayBody({required this.showRetry, this.onRetry});
  final bool showRetry;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final retryColor = onRetry == null
        ? colors.textTertiary
        : colors.textPrimary;
    return ColoredBox(
      key: const ValueKey('attachment-upload-failed'),
      color: scheme.error.withValues(alpha: isDark ? 0.16 : 0.08),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, size: 11, color: colors.failed.text),
                const SizedBox(width: 2),
                Flexible(
                  child: Text(
                    s.uploadFailed,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w600,
                      color: colors.failed.text,
                    ),
                  ),
                ),
              ],
            ),
            if (showRetry) ...[
              const SizedBox(height: 4),
              Material(
                color: onRetry == null ? colors.surface2 : colors.surface,
                shape: StadiumBorder(side: BorderSide(color: colors.separator)),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const ValueKey('attachment-retry'),
                  onTap: onRetry,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.refresh, size: 10, color: retryColor),
                        const SizedBox(width: 2),
                        Flexible(
                          child: Text(
                            s.retry,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 9.5,
                              fontWeight: FontWeight.w500,
                              color: retryColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DelayedUploadOverlay extends StatefulWidget {
  const _DelayedUploadOverlay({this.progress});
  final double? progress;

  @override
  State<_DelayedUploadOverlay> createState() => _DelayedUploadOverlayState();
}

class _DelayedUploadOverlayState extends State<_DelayedUploadOverlay> {
  static const _delay = Duration(milliseconds: 300);
  Timer? _timer;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_delay, () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final colors = AppColors.of(context);
    final value = widget.progress;
    return ColoredBox(
      key: const ValueKey('attachment-uploading-overlay'),
      color: colors.surface.withValues(alpha: 0.65),
      child: Center(
        child: Container(
          width: 30,
          height: 30,
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: colors.surface,
            shape: BoxShape.circle,
            border: Border.all(color: colors.separator),
          ),
          child: value != null && value > 0 && value < 1
              ? CustomPaint(
                  painter: _UploadRingPainter(
                    progress: value,
                    color: colors.textPrimary,
                    trackColor: colors.separator,
                  ),
                )
              : AppActivityIndicator(
                  size: 18,
                  color: colors.textPrimary,
                ),
        ),
      ),
    );
  }
}

class _UploadRingPainter extends CustomPainter {
  const _UploadRingPainter({
    required this.progress,
    required this.color,
    required this.trackColor,
  });

  final double progress;
  final Color color;
  final Color trackColor;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 2.2;
    final rect = (Offset.zero & size).deflate(strokeWidth / 2);
    final track = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    final active = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawOval(rect, track);
    canvas.drawArc(
      rect,
      -math.pi / 2,
      math.pi * 2 * progress.clamp(0.0, 1.0),
      false,
      active,
    );
  }

  @override
  bool shouldRepaint(_UploadRingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.color != color ||
      oldDelegate.trackColor != trackColor;
}

class MiddleTruncatedFilename extends StatelessWidget {
  const MiddleTruncatedFilename({
    super.key,
    required this.name,
    this.color,
  });
  final String name;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final style = TextStyle(
      fontSize: 9.5,
      fontWeight: FontWeight.w500,
      height: 1.1,
      color: color ?? colors.textPrimary,
    );
    final parts = splitAttachmentFilename(name);
    if (parts.ext.isEmpty) {
      return Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    return Semantics(
      label: name,
      excludeSemantics: true,
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            Flexible(
              child: Text(
                parts.stem,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: constraints.hasBoundedWidth
                    ? constraints.maxWidth * 0.65
                    : double.infinity,
              ),
              child: Text(
                parts.ext,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: style,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RemoveBadge extends StatelessWidget {
  const _RemoveBadge({
    super.key,
    required this.tooltip,
    required this.onRemove,
  });

  final String tooltip;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onRemove != null;
    final badge = Container(
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        color: enabled ? colors.prominent : colors.surface2,
        shape: BoxShape.circle,
        border: Border.all(color: colors.background, width: 1.5),
      ),
      child: Icon(
        Icons.close,
        size: 12,
        color: enabled ? colors.onProminent : colors.textTertiary,
      ),
    );
    return Semantics(
      button: true,
      enabled: enabled,
      label: tooltip,
      child: Tooltip(
        message: tooltip,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onRemove,
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: enabled ? badge : Opacity(opacity: 0.55, child: badge),
          ),
        ),
      ),
    );
  }
}

IconData attachmentIconForKind(AttachmentIconKind kind, IconData fallback) =>
    switch (kind) {
      AttachmentIconKind.table => Icons.table_chart_outlined,
      AttachmentIconKind.code => Icons.code,
      AttachmentIconKind.json => Icons.data_object,
      AttachmentIconKind.text => Icons.description_outlined,
      AttachmentIconKind.pdf => Icons.picture_as_pdf_outlined,
      AttachmentIconKind.word => Icons.article_outlined,
      AttachmentIconKind.presentation => Icons.slideshow_outlined,
      AttachmentIconKind.archive => Icons.folder_zip_outlined,
      AttachmentIconKind.audio => Icons.audio_file_outlined,
      AttachmentIconKind.video => Icons.video_file_outlined,
      AttachmentIconKind.image => Icons.image_outlined,
      AttachmentIconKind.reference => Icons.format_quote_outlined,
      AttachmentIconKind.resource => Icons.account_tree_outlined,
      AttachmentIconKind.file => fallback,
    };

Color attachmentAccentColor(BuildContext context, AttachmentIconKind kind) {
  final colors = AppColors.of(context);
  return switch (kind) {
    AttachmentIconKind.table => colors.completed.main,
    AttachmentIconKind.json => colors.waiting.main,
    AttachmentIconKind.code || AttachmentIconKind.word => colors.running.main,
    AttachmentIconKind.pdf => colors.failed.main,
    AttachmentIconKind.archive || AttachmentIconKind.presentation =>
      colors.waiting.text,
    AttachmentIconKind.audio || AttachmentIconKind.video => colors.verify.main,
    AttachmentIconKind.image => colors.running.text,
    _ => colors.textSecondary,
  };
}
