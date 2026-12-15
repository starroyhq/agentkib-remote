import 'dart:convert' show jsonEncode;

import 'models.dart';

/// 浏览器安全的展示规则：桌面端与 Web 共享。移植自 TS
/// packages/session-catalog/src/index.ts，把其泛型 `<S, W>` 具化为
/// [SessionSummary] / [WorkspaceSummary]，行为逐一对齐。

/// 某个工作区的 git 检出；同一仓库的所有工作树共享 repository_group_id。
class CatalogCheckout extends WireModel {
  CatalogCheckout.fromJson(super.value);
  String get repositoryGroupId => string('repository_group_id');

  /// `primary` 为主检出，`worktree` 为链接工作树。
  String get kind => string('kind');
  String? get primaryPath => optionalString('primary_path');
  String? get name => optionalString('name');
  String? get branch => optionalString('branch');

  /// present | deleted | unknown，缺省视为 unknown。
  String get status => string('status', 'unknown');
}

/// 会话运行所在的链接 git 工作树；主检出里的会话不带该字段。
class CatalogWorktree extends WireModel {
  CatalogWorktree.fromJson(super.value);
  String? get repositoryGroupId => optionalString('repository_group_id');
  String get name => string('name');
  String get path => string('path');
  String? get branch => optionalString('branch');

  /// present | deleted | unknown，缺省视为 unknown。
  String get status => string('status', 'unknown');
}

/// 内部包装标题的前缀集合，照搬 TS internalTitlePrefixes。
const _internalTitlePrefixes = [
  '<path>',
  '<content>',
  '<recommended_plugins>',
  '<available_skills>',
  '<app-context>',
  '<skills_instructions>',
  '<environment_context>',
  '# AGENTS.md instructions',
  '# Files mentioned by the user',
  '# Applications mentioned by the user',
];

final _requestMarker = RegExp(r'(?:^|\s)## My request:\s*');
final _imageBoundary = RegExp(r'<image(?:\s|>)');

/// 会话列表的展示标题：空/空白回退 [untitled]；仅当识别到内部包装且带明确的
/// 「## My request:」边界时才解包，解包后仍以内部前缀开头或为空则回退 [untitled]。
/// Worker 可传入跨端统一的 [trimTitle]，普通会话仍沿用 Dart 的裁剪规则。
String displaySessionTitle(
  String? title,
  String untitled, {
  String Function(String)? trimTitle,
}) {
  if (title == null) return untitled;
  String trim(String text) => trimTitle?.call(text) ?? text.trim();
  // 即使展示时保留 NEL 等前导字符，也不能让其绕过内部包装识别。
  bool isInternal(String text) =>
      _internalTitlePrefixes.any(text.trimLeft().startsWith);

  final value = trim(title);
  if (value.isEmpty) return untitled;
  if (!isInternal(value)) return value;
  // 只有带明确请求边界的已知包装才可安全解包。
  final marker = _requestMarker.firstMatch(value);
  if (marker == null) return untitled;
  final request = trim(value.substring(marker.end).split(_imageBoundary).first);
  return request.isNotEmpty && !isInternal(request) ? request : untitled;
}

/// 辅助记录（origin == 'auxiliary'）。
bool isAuxiliarySession(SessionSummary session) =>
    session.origin == 'auxiliary';

/// 执行记录（origin == 'execution'）。
bool isExecutionSession(SessionSummary session) =>
    session.origin == 'execution';

/// 既非辅助也非执行记录才可见。
bool isSessionVisible(SessionSummary session) =>
    session.origin != 'auxiliary' && session.origin != 'execution';

/// 辅助记录永不入列；程序发起的执行记录仅在目录显式要求时入列。
bool isSessionListed(SessionSummary session, {bool execution = false}) =>
    isSessionVisible(session) ||
    (session.origin == 'execution' && execution);

/// 会话时间戳：优先 updated_at，再 created_at，都缺失/无效返回 0。
int _timestamp(SessionSummary session) {
  for (final source in [session.updatedAt, session.createdAt]) {
    if (source != null) return source.millisecondsSinceEpoch;
  }
  return 0;
}

/// 按时间戳降序排序；用原始索引做并列的稳定次序（Dart 的 List.sort 本身不稳定）。
List<SessionSummary> sortSessions(List<SessionSummary> sessions) {
  final indexed = [
    for (var i = 0; i < sessions.length; i++) (i, sessions[i]),
  ];
  indexed.sort((left, right) {
    final diff = _timestamp(right.$2) - _timestamp(left.$2);
    if (diff != 0) return diff;
    return left.$1 - right.$1;
  });
  return [for (final entry in indexed) entry.$2];
}

/// 分组身份（内部用），对齐 TS GroupIdentity。
class _GroupIdentity {
  _GroupIdentity({
    required this.id,
    required this.name,
    required this.path,
    required this.host,
  });
  final String id;
  final String name;
  final String path;
  final String host;
}

/// 单仓库的检出集合（内部用），对齐 TS Repository。
class _Repository {
  _Repository({
    required this.identity,
    required this.workspace,
    required this.members,
    required this.worktree,
  });
  _GroupIdentity identity;
  WorkspaceSummary workspace;
  final List<WorkspaceSummary> members;
  bool worktree;
}

/// 单主机单仓库：host 恒为 ''（TS 的 workspace.remote?.host_id ?? ''，
/// Flutter 侧 WorkspaceSummary 不带 remote 时取 ''）。
String _host(WorkspaceSummary workspace) {
  final remote = workspace.json['remote'];
  if (remote is Map) {
    final hostId = remote['host_id'];
    if (hostId is String) return hostId;
  }
  return '';
}

String _repositoryKey(String host, String group) => jsonEncode([host, group]);

/// 把路径标准化为非空片段列表（反斜杠转正斜杠、去空段）。
List<String> _pathParts(String path) =>
    path.replaceAll(r'\', '/').split('/').where((s) => s.isNotEmpty).toList();

/// 取 [parts] 的末 [count] 段（不足则取全部），对齐 JS 的 slice(-count)。
String _suffix(List<String> parts, int count) {
  final start = parts.length - count;
  return parts.sublist(start < 0 ? 0 : start).join('/');
}

/// 同名同 host 的分组用最短可区分的路径后缀消歧：`名称 · 后缀`。
String _groupLabel(_GroupIdentity group, List<_GroupIdentity> groups) {
  final peers = groups
      .where((c) => c.name == group.name && c.host == group.host)
      .toList();
  if (peers.length < 2) return group.name;
  final own = _pathParts(group.path);
  for (var count = 2; count <= own.length; count++) {
    final suffix = _suffix(own, count);
    final unique = peers.every(
      (c) => c.id == group.id || _suffix(_pathParts(c.path), count) != suffix,
    );
    if (unique) return '${group.name} · $suffix';
  }
  return group.path.isNotEmpty ? '${group.name} · ${group.path}' : group.name;
}

/// 取路径的最后一段（去尾部斜杠），对齐 TS basename。
String _basename(String value) {
  final normalized =
      value.replaceAll(r'\', '/').replaceAll(RegExp(r'/+$'), '');
  final parts = normalized.split('/');
  return parts.isEmpty ? '' : parts.last;
}

/// 一个会话目录分组。
class SessionGroup {
  SessionGroup({
    required this.id,
    required this.workspace,
    required this.name,
    required this.path,
    required this.label,
    required this.sessions,
    required this.workspaceIds,
    required this.worktrees,
    required this.worktree,
  });

  /// 折叠与排序用的稳定键：主检出已注册时即其 workspace id。
  final String id;

  /// 给分组命名的工作区；仓库情形下为其已注册的主检出。
  final WorkspaceSummary workspace;
  final String name;
  final String path;
  final String label;
  final List<SessionSummary> sessions;

  /// 因同属一个仓库而并入该组的工作区 id。
  final List<String> workspaceIds;

  /// 该组会话运行过的不同工作树名（去重、按名排序）。
  final List<String> worktrees;

  /// 该组本身是主检出未知的链接工作树。
  final bool worktree;
}

/// 同一仓库的各检出并为一组，由主检出命名。某会话若运行在工作树里，当该仓库有已
/// 注册检出时并入其所属仓库组。严格对齐 TS groupSessions 的两趟算法。
List<SessionGroup> groupSessions(
  List<SessionSummary> sessions,
  List<WorkspaceSummary> workspaces, {
  bool execution = false,
}) {
  final repositories = <String, _Repository>{};
  for (final workspace in workspaces) {
    final group = workspace.checkout?.repositoryGroupId;
    if (group == null || group.isEmpty) continue;
    final key = _repositoryKey(_host(workspace), group);
    final repository = repositories[key];
    if (repository != null) {
      repository.members.add(workspace);
    } else {
      repositories[key] = _Repository(
        identity: _GroupIdentity(
          id: '',
          name: '',
          path: '',
          host: _host(workspace),
        ),
        workspace: workspace,
        members: [workspace],
        worktree: false,
      );
    }
  }
  repositories.forEach((key, repository) {
    // 主检出取路径最短者；并列时保留成员顺序中的第一个。
    WorkspaceSummary? primary;
    for (final member in repository.members) {
      if (member.checkout?.kind != 'primary') continue;
      if (primary == null || member.path.length < primary.path.length) {
        primary = member;
      }
    }
    String? known;
    for (final member in repository.members) {
      final primaryPath = member.checkout?.primaryPath;
      if (primaryPath != null && primaryPath.isNotEmpty) {
        known = primaryPath;
        break;
      }
    }
    repository.workspace = primary ?? repository.members.first;
    repository.worktree = primary == null && known == null;
    repository.identity = primary != null
        ? _GroupIdentity(
            id: primary.id,
            name: primary.name,
            path: primary.path,
            host: _host(primary),
          )
        : _GroupIdentity(
            id: 'repository:$key',
            name: (known != null && _basename(known).isNotEmpty)
                ? _basename(known)
                : repository.workspace.name,
            path: known ?? repository.workspace.path,
            host: _host(repository.workspace),
          );
  });
  final identities = <String, _GroupIdentity>{};
  final ownGroup = <String, _GroupIdentity>{};
  for (final workspace in workspaces) {
    final group = workspace.checkout?.repositoryGroupId;
    final identity = (group != null && group.isNotEmpty)
        ? repositories[_repositoryKey(_host(workspace), group)]!.identity
        : _GroupIdentity(
            id: workspace.id,
            name: workspace.name,
            path: workspace.path,
            host: _host(workspace),
          );
    ownGroup[workspace.id] = identity;
    identities[identity.id] = identity;
  }
  final byId = {for (final w in workspaces) w.id: w};
  final buckets = <String, List<SessionSummary>>{};
  for (final session in sortSessions(
    sessions.where((s) => isSessionListed(s, execution: execution)).toList(),
  )) {
    final owner = byId[session.workspaceId];
    if (owner == null) continue;
    final worktreeGroup = session.worktree?.repositoryGroupId;
    _GroupIdentity? identity;
    if (worktreeGroup != null && worktreeGroup.isNotEmpty) {
      identity =
          repositories[_repositoryKey(_host(owner), worktreeGroup)]?.identity;
    }
    identity ??= ownGroup[owner.id]!;
    (buckets[identity.id] ??= []).add(session);
  }
  final all = identities.values.toList();
  final repositoryById = {
    for (final repository in repositories.values)
      repository.identity.id: repository,
  };
  final groups = <SessionGroup>[];
  for (final identity in all) {
    final rows = buckets[identity.id];
    if (rows == null || rows.isEmpty) continue;
    final repository = repositoryById[identity.id];
    final worktrees = <String, String>{};
    for (final session in rows) {
      final worktree = session.worktree;
      if (worktree != null) worktrees[worktree.path] = worktree.name;
    }
    final worktreeNames = worktrees.values.toSet().toList()
      ..sort((left, right) => left.compareTo(right));
    groups.add(
      SessionGroup(
        id: identity.id,
        workspace: repository?.workspace ?? byId[identity.id]!,
        name: identity.name,
        path: identity.path,
        label: _groupLabel(identity, all),
        sessions: rows,
        workspaceIds: repository != null
            ? repository.members.map((m) => m.id).toList()
            : [identity.id],
        worktrees: worktreeNames,
        worktree: repository?.worktree ?? false,
      ),
    );
  }
  // 组排序：先按 host，再按组内最新会话时间降序；并列保留原始次序。
  final indexed = [for (var i = 0; i < groups.length; i++) (i, groups[i])];
  indexed.sort((left, right) {
    final hostCmp =
        _host(left.$2.workspace).compareTo(_host(right.$2.workspace));
    if (hostCmp != 0) return hostCmp;
    final tsCmp = _timestamp(right.$2.sessions.first) -
        _timestamp(left.$2.sessions.first);
    if (tsCmp != 0) return tsCmp;
    return left.$1 - right.$1;
  });
  // Partition each group once its recency order is set. A pin does not make
  // the workspace itself newer, and rows keep their order within each part.
  for (final group in groups) {
    final rows = group.sessions;
    if (!rows.any((session) => session.pinned == true)) continue;
    rows.setAll(0, [
      for (final session in rows)
        if (session.pinned == true) session,
      for (final session in rows)
        if (session.pinned != true) session,
    ]);
  }
  return [for (final entry in indexed) entry.$2];
}

/// 每个入列会话的目录分组标签，便于最近会话列表按仓库（而非更宽的工作区）命名。
Map<String, String> sessionGroupLabels(
  List<SessionSummary> sessions,
  List<WorkspaceSummary> workspaces, {
  bool execution = false,
}) {
  final result = <String, String>{};
  for (final group in groupSessions(
    sessions,
    workspaces,
    execution: execution,
  )) {
    for (final session in group.sessions) {
      result[session.id] = group.label;
    }
  }
  return result;
}
