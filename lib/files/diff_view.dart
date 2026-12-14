import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:share_plus/share_plus.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/inspector_header.dart';
import '../ui/toast.dart';
import '../ui/tokens.dart';
import 'content_strings.dart';
import 'diff.dart';
import 'files_controller.dart';

extension DiffStatusText on AppLocalizations {
  String diffStatus(DiffFileStatus status) => switch (status) {
    DiffFileStatus.modified => fileModified,
    DiffFileStatus.added => fileAdded,
    DiffFileStatus.deleted => fileDeleted,
    DiffFileStatus.renamed => fileRenamed,
    DiffFileStatus.copied => fileCopied,
  };
}

/// The letter git uses for a change, on its status colour: M modified,
/// A added, D deleted, R renamed, C copied. Read out as the status name.
class DiffStatusBadge extends StatelessWidget {
  const DiffStatusBadge(this.status, {super.key});
  final DiffFileStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final tone = switch (status) {
      DiffFileStatus.added => colors.completed,
      DiffFileStatus.deleted => colors.failed,
      DiffFileStatus.renamed || DiffFileStatus.copied => colors.running,
      DiffFileStatus.modified => colors.neutral,
    };
    return Semantics(
      label: context.strings.diffStatus(status),
      excludeSemantics: true,
      child: Container(
        width: 28,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tone.soft,
          borderRadius: BorderRadius.circular(AppRadius.sm),
        ),
        child: Text(
          switch (status) {
            DiffFileStatus.modified => 'M',
            DiffFileStatus.added => 'A',
            DiffFileStatus.deleted => 'D',
            DiffFileStatus.renamed => 'R',
            DiffFileStatus.copied => 'C',
          },
          style: appMono.copyWith(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: tone.text,
          ),
        ),
      ),
    );
  }
}

/// Added and removed line counts, such as "+38 -12"; a zero is quiet.
class DiffCounts extends StatelessWidget {
  const DiffCounts({
    super.key,
    required this.additions,
    required this.deletions,
    this.fontSize = 14,
  });
  final int additions, deletions;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final style = appMono.copyWith(
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
    );
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '+$additions',
            style: TextStyle(
              color: additions == 0
                  ? colors.textTertiary
                  : colors.completed.text,
            ),
          ),
          const TextSpan(text: '  '),
          TextSpan(
            text: '-$deletions',
            style: TextStyle(
              color: deletions == 0 ? colors.textTertiary : colors.failed.text,
            ),
          ),
        ],
      ),
      style: style,
    );
  }
}

/// One changed file in a list: its status, name and folder, the lines it
/// added and removed, and a chevron to its changes.
class FileChangeRow extends StatelessWidget {
  const FileChangeRow({
    super.key,
    required this.file,
    this.onTap,
    this.showCounts = true,
  });
  final DiffFile file;
  final VoidCallback? onTap;
  final bool showCounts;

  /// Separator indent of an `AppGroup` of these rows: the text's start.
  static const double textInset = 16 + 28 + 12;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return MergeSemantics(
      child: Semantics(
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final roomy = roomyRow(context, constraints);
                final counts = file.binary || !showCounts
                    ? null
                    : DiffCounts(
                        additions: file.additions,
                        deletions: file.deletions,
                      );
                return Row(
                  children: [
                    DiffStatusBadge(file.status),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            file.name,
                            maxLines: roomy ? 1 : 2,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.rowTitle.copyWith(
                              fontSize: 16,
                              color: colors.textPrimary,
                            ),
                          ),
                          if (file.directory.isNotEmpty)
                            Text(
                              file.directory,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.rowSubtitle.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          if (!roomy && counts != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: counts,
                            ),
                        ],
                      ),
                    ),
                    if (roomy && counts != null) ...[
                      const SizedBox(width: 8),
                      counts,
                    ],
                    if (onTap != null) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.chevron_right,
                        size: AppIconSize.small,
                        color: colors.textTertiary,
                      ),
                    ],
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The changes of one file of a diff, line by line with old and new line
/// numbers, added and removed lines on their status colours and hunk
/// headers between them. The toolbar steps to the other files of the diff
/// and copies or shares this file's patch. [model] keeps the content bound
/// to the computer it came from.
class DiffScreen extends StatefulWidget {
  const DiffScreen({
    super.key,
    required this.model,
    required this.files,
    required this.index,
    required this.source,
    this.contextLines = const {},
    this.contextTruncated = false,
  });
  final FilesController model;
  final List<DiffFile> files;
  final int index;
  final Map<String, List<DiffLine>> contextLines;
  final bool contextTruncated;

  /// Where the changes come from, such as "Working tree".
  final String source;

  @override
  State<DiffScreen> createState() => _DiffScreenState();
}

class _DiffScreenState extends State<DiffScreen> {
  late int index = widget.index;
  bool wrap = false;

  @override
  void initState() {
    super.initState();
    widget.model.addListener(_changed);
  }

  @override
  void dispose() {
    widget.model.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _share(BuildContext anchor, DiffFile file) async {
    if (!await widget.model.verifyAccess() || !anchor.mounted) return;
    final box = anchor.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        text: file.patch,
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final file = widget.files[index];
    final current = widget.model.current;
    final actions = [
      if (current && !file.binary && file.hunks.isNotEmpty)
        LiquidGlassAction(
          id: 'diff-wrap',
          label: wrap ? s.noWrap : s.wrapLines,
          icon: wrap ? Icons.notes : Icons.wrap_text,
          sfSymbol: wrap ? 'text.alignleft' : 'arrow.turn.down.left',
          onPressed: () => setState(() => wrap = !wrap),
        ),
    ];
    // Keep navigation and both export actions visible on compact screens.
    final showFileLabels =
        MediaQuery.sizeOf(context).width >= 480 &&
        MediaQuery.textScalerOf(context).scale(17) <= 20;
    final bottomBarClearance = MediaQuery.paddingOf(context).bottom + 72.0;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            InspectorHeaderScope.maybeBuild(
                  context,
                  title: current ? file.name : null,
                  actions: (_) => actions,
                  showBack: true,
                ) ??
                AppPageHeader(
                  title: current ? file.name : s.files,
                  detail: current && file.directory.isNotEmpty
                      ? file.directory
                      : null,
                  actions: (_) => actions,
                ),
            if (!current)
              Expanded(child: fileAccessState(context, widget.model))
            else ...[
              _DiffMeta(
                file: file,
                position: s.filePosition(index + 1, widget.files.length),
                source: widget.source,
              ),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ClipRRect(
                      borderRadius: const BorderRadius.vertical(
                        top: Radius.circular(AppRadius.lg),
                      ),
                      child: DiffBody(
                        key: ValueKey(index),
                        file: file,
                        contextLines: widget.contextLines[file.path] ?? const [],
                        contextTruncated: widget.contextTruncated,
                        wrap: wrap,
                        bottomPadding: bottomBarClearance + 16,
                        bottomEdgeExtent: bottomBarClearance + 12,
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: SafeArea(
                        top: false,
                        minimum: const EdgeInsets.only(top: 8, bottom: 8),
                        child: AppBottomBar(
                          leading: LiquidGlassButtonGroup(
                            key: const ValueKey('diff-files'),
                            actions: [
                              LiquidGlassAction(
                                id: 'diff-previous',
                                label: s.previousFile,
                                icon: Icons.chevron_left,
                                sfSymbol: 'chevron.left',
                                showLabel: showFileLabels,
                                onPressed: index > 0
                                    ? () => setState(() => index--)
                                    : null,
                              ),
                              LiquidGlassAction(
                                id: 'diff-next',
                                label: s.nextFile,
                                icon: Icons.chevron_right,
                                sfSymbol: 'chevron.right',
                                showLabel: showFileLabels,
                                onPressed: index + 1 < widget.files.length
                                    ? () => setState(() => index++)
                                    : null,
                              ),
                            ],
                          ),
                          trailing: Builder(
                            builder: (anchor) => LiquidGlassButtonGroup(
                              key: const ValueKey('diff-export'),
                              actions: [
                                LiquidGlassAction(
                                  id: 'diff-copy',
                                  label: s.copy,
                                  icon: Icons.copy,
                                  sfSymbol: 'doc.on.doc',
                                  onPressed: () async {
                                    if (!await widget.model.verifyAccess() ||
                                        !context.mounted) {
                                      return;
                                    }
                                    await Clipboard.setData(
                                      ClipboardData(text: file.patch),
                                    );
                                    if (context.mounted) {
                                      showAppToast(context, s.copied);
                                    }
                                  },
                                ),
                                LiquidGlassAction(
                                  id: 'diff-share',
                                  label: s.share,
                                  icon: Icons.ios_share,
                                  sfSymbol: 'square.and.arrow.up',
                                  onPressed: () => _share(anchor, file),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _DiffMeta extends StatelessWidget {
  const _DiffMeta({
    required this.file,
    required this.position,
    required this.source,
  });
  final DiffFile file;
  final String position, source;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final style = AppText.rowSubtitle.copyWith(
      fontSize: 14,
      color: colors.textSecondary,
    );
    final counts = file.binary
        ? null
        : DiffCounts(
            additions: file.additions,
            deletions: file.deletions,
            fontSize: 15,
          );
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.gutter,
        0,
        AppSpace.gutter,
        10,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          // With room, the counts end the row; otherwise they go below.
          final roomy = roomyRow(context, constraints);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  DiffStatusBadge(file.status),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      [s.diffStatus(file.status), position, source].join(' · '),
                      style: style,
                    ),
                  ),
                  if (roomy && counts != null) ...[
                    const SizedBox(width: 8),
                    counts,
                  ],
                ],
              ),
              if (!roomy && counts != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 38, top: 4),
                  child: counts,
                ),
              if (file.oldPath case final from?)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    s.renamedFrom(from),
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

/// Whether a row of [constraints] has room for a trailing value beside its
/// text: not on a narrow screen or with large text.
bool roomyRow(BuildContext context, BoxConstraints constraints) =>
    constraints.maxWidth >= 300 &&
    MediaQuery.textScalerOf(context).scale(1) <= 1.3;

sealed class _Row {
  const _Row();
}

class _HunkRow extends _Row {
  const _HunkRow(this.hunk);
  final DiffHunk hunk;
}

class _GapRow extends _Row {
  const _GapRow(this.index, this.count, this.lines);
  final int index;
  final int? count;
  final List<DiffLine> lines;
}

class _OmittedContextRow extends _Row {
  const _OmittedContextRow(this.count);
  final int count;
}

class _LineRow extends _Row {
  const _LineRow(this.line);
  final DiffLine line;
}

class DiffBody extends StatefulWidget {
  const DiffBody({
    super.key,
    required this.file,
    required this.wrap,
    this.previewLines,
    this.contextLines = const [],
    this.contextTruncated = false,
    this.bottomPadding = 12,
    this.bottomEdgeExtent = 0,
  });
  final DiffFile file;
  final bool wrap;
  final List<DiffLine> contextLines;
  final bool contextTruncated;
  final double bottomPadding;
  final double bottomEdgeExtent;

  /// Limits an inline preview to the first lines of the supplied patch.
  final int? previewLines;

  @override
  State<DiffBody> createState() => _DiffBodyState();
}

class _DiffBodyState extends State<DiffBody> {
  final _expanded = <int>{};
  DiffFile get file => widget.file;
  bool get wrap => widget.wrap;

  static const _textStyle = TextStyle(fontSize: 13, height: 1.6);

  List<_Row> _rows() {
    if (widget.previewLines case final limit?) {
      return file.hunks
          .expand((hunk) => hunk.lines)
          .take(limit)
          .map(_LineRow.new)
          .toList();
    }
    final rows = <_Row>[];
    var oldFrom = 1, newFrom = 1;
    for (final (index, hunk) in file.hunks.indexed) {
      final gap = hunk.firstOldLine - oldFrom;
      if (gap > 0) {
        final lines = gap == hunk.firstNewLine - newFrom
            ? _gapLines(oldFrom, newFrom, count: gap)
            : const <DiffLine>[];
        _addGap(rows, index, gap, oldFrom, lines);
      }
      rows.add(_HunkRow(hunk));
      for (final line in hunk.lines) {
        rows.add(_LineRow(line));
      }
      oldFrom = hunk.firstOldLine + hunk.oldCount;
      newFrom = hunk.firstNewLine + hunk.newCount;
    }
    final tail = _gapLines(oldFrom, newFrom);
    if (tail.isNotEmpty) {
      _addGap(rows, file.hunks.length, null, oldFrom, tail);
    }
    return rows;
  }

  List<DiffLine> _gapLines(int oldFrom, int newFrom, {int? count}) {
    final lines = <int, DiffLine>{};
    for (final line in widget.contextLines) {
      if (line.kind != DiffLineKind.hostContext || line.oldLine == null) {
        continue;
      }
      final index = line.oldLine! - oldFrom;
      if (index >= 0 &&
          (count == null || index < count) &&
          line.newLine == newFrom + index) {
        if (lines.containsKey(index)) return const [];
        lines[index] = line;
      }
    }
    final positions = lines.keys.toList()..sort();
    return [for (final position in positions) lines[position]!];
  }

  void _addGap(
    List<_Row> rows,
    int index,
    int? count,
    int oldFrom,
    List<DiffLine> lines,
  ) {
    rows.add(_GapRow(index, count, lines));
    if (!_expanded.contains(index) || lines.isEmpty) return;
    var nextLine = oldFrom;
    for (final line in lines) {
      final number = line.oldLine!;
      if (number > nextLine) rows.add(_OmittedContextRow(number - nextLine));
      rows.add(_LineRow(line));
      nextLine = number + 1;
    }
    if (count != null && nextLine < oldFrom + count) {
      rows.add(_OmittedContextRow(oldFrom + count - nextLine));
    }
  }

  Widget _gap(BuildContext context, _GapRow row) {
    final colors = AppColors.of(context), s = context.strings;
    final expanded = _expanded.contains(row.index);
    final enabled = row.lines.isNotEmpty;
    final label = expanded || row.count == null
        ? s.diffContextFromHost
        : s.unchangedLines(row.count!);
    void toggle() => setState(() {
      if (!_expanded.remove(row.index)) _expanded.add(row.index);
    });
    return Semantics(
      button: true,
      enabled: enabled,
      label: expanded ? s.collapseDiffContext : s.expandDiffContext,
      child: InkWell(
        key: ValueKey('diff-context:${row.index}'),
        onTap: enabled ? toggle : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                expanded ? Icons.unfold_less : Icons.unfold_more,
                size: AppIconSize.tiny,
                color: enabled ? colors.textSecondary : colors.textTertiary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  expanded && widget.contextTruncated
                      ? '$label · ${s.truncated}'
                      : label,
                  style: AppText.rowSubtitle.copyWith(
                    color: enabled ? colors.textSecondary : colors.textTertiary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    if (file.binary || file.hunks.isEmpty) {
      return ColoredBox(
        color: colors.surface,
        child: EmptyState(
          icon: file.binary
              ? Icons.insert_drive_file_outlined
              : Icons.drive_file_rename_outline,
          message: file.binary ? s.binaryDiff : s.noTextChanges,
        ),
      );
    }
    final rows = _rows();
    final scaler = MediaQuery.textScalerOf(context);
    final mono = appMono.merge(_textStyle).copyWith(color: colors.textPrimary);
    final numbers = mono.copyWith(color: colors.textTertiary);
    final addedNumbers = mono.copyWith(color: colors.completed.text);
    final removedNumbers = mono.copyWith(color: colors.failed.text);
    final last = file.hunks.last;
    final digits = rows
        .whereType<_LineRow>()
        .fold(
          math.max(
            last.oldStart + last.oldCount,
            last.newStart + last.newCount,
          ),
          (value, row) => math.max(
            value,
            math.max(row.line.oldLine ?? 0, row.line.newLine ?? 0),
          ),
        )
        .toString()
        .length;
    double measure(String text) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: mono),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    final numberWidth = measure('0' * digits) + 12;
    final signWidth = measure('+') + 16;
    final gutter = numberWidth * 2 + signWidth;
    Widget line(_Row row, double? textWidth) {
      final text = textWidth == null
          ? (Widget child) => Expanded(child: child)
          : (Widget child) => SizedBox(width: textWidth, child: child);
      final numberStyle = switch (row) {
        _LineRow(line: DiffLine(kind: DiffLineKind.added)) => addedNumbers,
        _LineRow(line: DiffLine(kind: DiffLineKind.removed)) => removedNumbers,
        _ => numbers,
      };
      return switch (row) {
        _HunkRow(:final hunk) => Container(
          color: colors.surface2,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Text(
            hunk.header,
            softWrap: wrap,
            style: mono.copyWith(color: colors.textSecondary),
          ),
        ),
        _GapRow() => _gap(context, row),
        _OmittedContextRow(:final count) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Text(
            s.diffContextOmitted(count),
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          ),
        ),
        _LineRow(:final line) => ColoredBox(
          color: switch (line.kind) {
            DiffLineKind.added => colors.completed.soft,
            DiffLineKind.removed => colors.failed.soft,
            DiffLineKind.hostContext => colors.surface2,
            _ => colors.surface,
          },
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: numberWidth,
                child: Text(
                  '${line.oldLine ?? ''}',
                  textAlign: TextAlign.right,
                  style: numberStyle,
                ),
              ),
              SizedBox(
                width: numberWidth,
                child: Text(
                  '${line.newLine ?? ''}',
                  textAlign: TextAlign.right,
                  style: numberStyle,
                ),
              ),
              SizedBox(
                width: signWidth,
                child: Text(
                  switch (line.kind) {
                    DiffLineKind.added => '+',
                    DiffLineKind.removed => '-',
                    _ => '',
                  },
                  textAlign: TextAlign.center,
                  style: numberStyle,
                ),
              ),
              text(
                Text(
                  line.text,
                  softWrap: wrap,
                  style: line.kind == DiffLineKind.note
                      ? mono.copyWith(
                          fontStyle: FontStyle.italic,
                          color: colors.textTertiary,
                        )
                      : mono,
                ),
              ),
            ],
          ),
        ),
      };
    }

    Widget withBottomEdge(Widget list) => widget.bottomEdgeExtent > 0
        ? LiquidGlassScrollEdgeEffect(
            bottom: widget.bottomEdgeExtent,
            color: colors.surface,
            child: list,
          )
        : list;

    return ColoredBox(
      color: colors.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (wrap) {
            return withBottomEdge(
              ListView.builder(
                key: const ValueKey('diff-lines'),
                primary: false,
                padding: EdgeInsets.only(bottom: widget.bottomPadding),
                itemCount: rows.length,
                itemBuilder: (_, i) => line(rows[i], null),
              ),
            );
          }
          // Unwrapped, the lines scroll sideways together. Measure the
          // longest lines to size the content.
          final longest = [
            for (final row in rows)
              switch (row) {
                _LineRow(:final line) => line.text,
                _HunkRow(:final hunk) => hunk.header,
                _GapRow() || _OmittedContextRow() => '',
              },
          ]..sort((a, b) => b.length.compareTo(a.length));
          final textWidth = longest
              .take(20)
              .map(measure)
              .fold<double>(0, math.max);
          final width = math.max(constraints.maxWidth, gutter + textWidth + 24);
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(
              width: width,
              child: withBottomEdge(
                ListView.builder(
                  key: const ValueKey('diff-lines'),
                  primary: false,
                  padding: EdgeInsets.only(bottom: widget.bottomPadding),
                  itemCount: rows.length,
                  itemBuilder: (_, i) => line(rows[i], width - gutter - 12),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
