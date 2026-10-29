import 'models.dart';

/// 工具状态里视为失败的取值（忽略大小写与首尾空白）。
const _failedStatuses = {'failed', 'failure', 'error', 'errored'};

/// 判断工具状态是否为失败。null/缺失视为未失败。
bool isFailed(String? status) =>
    _failedStatuses.contains(status?.trim().toLowerCase() ?? '');

/// 包装调用：其内部记录的原生项会替代它自身显示；失败时仍保留可见。
bool isHiddenWrapperTool(ConversationItem item) =>
    item.kind == 'tool-summary' &&
    (item.tool?.children ?? 0) > 0 &&
    !isFailed(item.toolStatus);

/// 取该轮任意一项携带的用时：返回首个有限且 >=0 的 turn_meta.duration_ms。
int? turnDurationOf(Iterable<ConversationItem> items) {
  for (final item in items) {
    final duration = item.turnMeta?.durationMs;
    if (duration != null && duration.isFinite && duration >= 0) return duration;
  }
  return null;
}

/// 一组项中按文件合并后的改动。字段可变，便于按路径累加。
class TurnFileChange {
  TurnFileChange({
    required this.path,
    this.added = 0,
    this.removed = 0,
    List<String>? previews,
    this.truncated = false,
  }) : previews = previews ?? <String>[];
  final String path;
  int added;
  int removed;
  final List<String> previews;
  bool truncated;
}

/// 汇总一组项的文件编辑，按 path 首现顺序合并。跳过非 tool-summary 与失败项；
/// 遍历 tool.content 的 diff 条目：累加 added/removed，有 preview 入 previews，
/// 否则置 truncated；条目自身 truncated 亦置 true。
List<TurnFileChange> turnFileChanges(Iterable<ConversationItem> items) {
  final files = <String, TurnFileChange>{};
  for (final item in items) {
    if (item.kind != 'tool-summary' || isFailed(item.toolStatus)) continue;
    for (final entry in item.tool?.content ?? const <ConversationToolContent>[]) {
      if (entry is! ConversationToolDiffContent) continue;
      final file = files.putIfAbsent(
        entry.path,
        () => TurnFileChange(path: entry.path),
      );
      file.added += entry.added;
      file.removed += entry.removed;
      final preview = entry.preview;
      if (preview != null && preview.isNotEmpty) {
        file.previews.add(preview);
      } else {
        file.truncated = true;
      }
      if (entry.truncated) file.truncated = true;
    }
  }
  return List.unmodifiable(files.values);
}
