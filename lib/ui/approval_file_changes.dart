import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../files/diff.dart';
import '../files/diff_view.dart';
import 'app_theme.dart';
import 'sheets.dart';
import 'tokens.dart';

/// A file change supplied with the approval, including its patch when the
/// computer published one.
class ApprovalFileChange {
  const ApprovalFileChange(this.path, this.kind, {this.patch, this.movePath});

  final String path;
  final String? kind, patch, movePath;

  DiffFile toDiff() {
    final text = patch ?? '';
    // Codex can send the hunks without the git file header. Keep the supplied
    // path and kind authoritative and use the header only to parse its lines.
    final source = text.startsWith('diff --git ')
        ? text
        : 'diff --git a/file b/file\n$text';
    DiffFile? parsed;
    if (text.isNotEmpty) {
      try {
        final files = parseUnifiedDiff(source);
        if (files.length == 1) parsed = files.single;
      } on FormatException {
        // The full patch remains readable even if its hunks cannot be parsed.
      }
    }
    return DiffFile(
      path: movePath ?? path,
      oldPath: movePath == null ? null : path,
      status: switch (kind) {
        'add' || 'added' || 'create' => DiffFileStatus.added,
        'delete' || 'deleted' || 'remove' => DiffFileStatus.deleted,
        _ =>
          movePath != null
              ? DiffFileStatus.renamed
              : parsed?.status ?? DiffFileStatus.modified,
      },
      binary: parsed?.binary ?? false,
      hunks: parsed?.hunks ?? const [],
      patch: text,
    );
  }
}

/// New hosts send a list with `path`, `kind` and `diff`. Older hosts may
/// use a map keyed by path.
List<ApprovalFileChange> approvalFileChanges(Approval approval) {
  String? string(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  ApprovalFileChange file(String path, Object? change) {
    final details = change is Map ? change : const {};
    final kind = details['kind'];
    return ApprovalFileChange(
      path,
      string(kind is Map ? kind['type'] : details['type'] ?? kind),
      patch: string(details['diff'] ?? details['unified_diff']),
      movePath: string(
        kind is Map
            ? kind['movePath'] ?? kind['move_path']
            : details['movePath'] ?? details['move_path'],
      ),
    );
  }

  final changes = approval.changes;
  return switch (changes) {
    Map() => [
      for (final entry in changes.entries)
        if (string(entry.key) case final path?) file(path, entry.value),
    ],
    List() => [
      for (final change in changes)
        if (change is Map)
          if (string(change['path']) case final path?) file(path, change),
    ],
    _ => const [],
  };
}

/// Lists the files on the card; the details sheet also previews the actual
/// patch. No content is fetched from the phone or a working tree.
class ApprovalFileChanges extends StatefulWidget {
  const ApprovalFileChanges({
    super.key,
    required this.files,
    this.expanded = false,
  });

  final List<ApprovalFileChange> files;
  final bool expanded;

  @override
  State<ApprovalFileChanges> createState() => _ApprovalFileChangesState();
}

class _ApprovalFileChangesState extends State<ApprovalFileChanges> {
  late int? _open = _firstPatch();
  List<DiffFile>? _diffs;

  int? _firstPatch() {
    final index = widget.files.indexWhere((file) => file.patch != null);
    return index < 0 ? null : index;
  }

  List<DiffFile> _parse() => [for (final file in widget.files) file.toDiff()];

  @override
  void didUpdateWidget(covariant ApprovalFileChanges oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.files, after = widget.files;
    if (before.length == after.length &&
        before.indexed.every((entry) {
          final file = after[entry.$1], previous = entry.$2;
          return file.path == previous.path &&
              file.kind == previous.kind &&
              file.patch == previous.patch &&
              file.movePath == previous.movePath;
        })) {
      return;
    }
    _open = _firstPatch();
    _diffs = null;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final count = s.filesCount(widget.files.length);
    if (!widget.expanded) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: colors.surface2,
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              count,
              style: AppText.meta.copyWith(color: colors.textSecondary),
            ),
            for (final file in widget.files.take(3))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  file.movePath == null
                      ? file.path
                      : '${file.path} → ${file.movePath}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: appMono.copyWith(
                    fontSize: 13,
                    color: colors.textPrimary,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final diffs = _diffs ??= _parse();
    final totalAdd = diffs.fold(0, (sum, file) => sum + file.additions);
    final totalRemove = diffs.fold(0, (sum, file) => sum + file.deletions);
    return Material(
      color: colors.surface,
      borderRadius: BorderRadius.circular(AppRadius.md),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              runSpacing: 4,
              children: [
                Text(
                  count,
                  style: AppText.meta.copyWith(color: colors.textSecondary),
                ),
                if (totalAdd > 0 || totalRemove > 0)
                  DiffCounts(additions: totalAdd, deletions: totalRemove),
              ],
            ),
          ),
          for (final (index, file) in diffs.indexed) ...[
            if (index > 0)
              const Divider(height: 1, indent: FileChangeRow.textInset),
            FileChangeRow(
              file: file,
              showCounts: file.hunks.isNotEmpty,
              onTap: file.patch.isEmpty
                  ? null
                  : () => setState(() => _open = _open == index ? null : index),
            ),
            if (file.oldPath case final path?)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 16, bottom: 8),
                child: Text(
                  s.renamedFrom(path),
                  style: AppText.meta.copyWith(color: colors.textSecondary),
                ),
              ),
            if (_open == index && file.patch.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (file.hunks.isNotEmpty)
                      ClipRRect(
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        child: SizedBox(
                          height: 122,
                          child: DiffBody(
                            file: file,
                            wrap: true,
                            previewLines: 5,
                          ),
                        ),
                      ),
                    TextButton(
                      onPressed: () => _showDiff(context, file),
                      child: Text(s.showDiff),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

Future<void> _showDiff(BuildContext context, DiffFile file) =>
    showAppSheet<void>(
      context,
      title: file.name,
      builder: (context) => AppSheetPage(
        title: file.name,
        actions: [
          LiquidGlassAction(
            id: 'approval-diff-close',
            label: context.strings.close,
            onPressed: () => Navigator.pop(context),
          ),
        ],
        children: [
          SizedBox(
            height: 320,
            child: file.hunks.isEmpty
                ? DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.of(context).surface2,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                    ),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: SelectableText(
                        file.patch,
                        style: appMono.copyWith(fontSize: 13),
                      ),
                    ),
                  )
                : DiffBody(file: file, wrap: true),
          ),
        ],
      ),
    );
