import 'dart:math' as math;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../account/computer_names.dart';
import '../conversations/session_activity.dart';
import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/page_refresh.dart';
import '../ui/file_rows.dart';
import '../ui/group.dart';
import '../ui/inspector_header.dart';
import '../ui/session_row.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import 'artifact_preview_screen.dart';
import 'content_strings.dart';
import 'diff_view.dart';
import 'files_controller.dart';
import '../ui/tokens.dart';

/// A file's path from the workspace's folder on the computer ([root]) and
/// the names of the folders and the file below it ([parts]), with the
/// separator [root] uses. Without a root it is the path below the workspace.
@visibleForTesting
String workspaceFilePath(String? root, List<String> parts) {
  final base = root?.trim() ?? '';
  if (base.isEmpty) return parts.join('/');
  final separator = base.contains('\\') && !base.contains('/') ? '\\' : '/';
  final trimmed = base.endsWith(separator)
      ? base.substring(0, base.length - 1)
      : base;
  return trimmed.isEmpty
      ? '$separator${parts.join(separator)}'
      : [trimmed, ...parts].join(separator);
}

class FilesScreen extends StatelessWidget {
  const FilesScreen({
    super.key,
    required this.host,
    this.workspaceId,
    this.sessionId,
    this.openDirectory = false,
  });
  final HostRepository host;
  final String? workspaceId;
  final String? sessionId;
  final bool openDirectory;
  @override
  Widget build(BuildContext context) => workspaceId == null
      ? _FileWorkspacesScreen(host: host)
      : _WorkspaceFilesBrowser(
          key: ValueKey('$workspaceId:$sessionId'),
          host: host,
          workspaceId: workspaceId!,
          sessionId: sessionId,
          openDirectory: openDirectory,
        );
}

/// Opens the existing workspace diff projection on demand, inside the
/// conversation. The file and artifact browser remains available separately.
Future<void> showConversationChanges(
  BuildContext context, {
  required HostRepository host,
  required String workspaceId,
  required String sessionId,
}) async {
  if (workspaceId.isEmpty || host.access?.device?.files != true) return;
  var selectedId = workspaceId;
  await showAppSheet<void>(
    context,
    title: context.strings.changes,
    builder: (_) => StatefulBuilder(
      builder: (context, setState) => _WorkspaceFilesBrowser(
        key: ValueKey(selectedId),
        host: host,
        workspaceId: selectedId,
        sessionId: selectedId == workspaceId ? sessionId : null,
        onChooseWorkspace: (id) => setState(() => selectedId = id),
      ),
    ),
  );
}

class _FileWorkspacesScreen extends StatefulWidget {
  const _FileWorkspacesScreen({required this.host});
  final HostRepository host;
  @override
  State<_FileWorkspacesScreen> createState() => _FileWorkspacesScreenState();
}

class _FileWorkspacesScreenState extends State<_FileWorkspacesScreen> {
  late final model = FileWorkspacesController(widget.host);
  @override
  void initState() {
    super.initState();
    model.load();
  }

  @override
  void dispose() {
    model.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: model,
    builder: (context, _) {
      final s = context.strings;
      const actions = <LiquidGlassAction>[];
      return Scaffold(
        appBar:
            InspectorHeaderScope.maybeBuild(
              context,
              title: s.switchWorkspace,
              showBack: true,
              actions: (_) => actions,
            ) ??
            appNavigationBar(context, title: s.files, actions: actions),
        body: !model.current
            ? fileAccessState(context, model)
            : PageRefresh(
                onRefresh: model.load,
                initialLoading: model.busy && !model.loaded,
                builder: (context, loading) => ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    AppSpace.gutter,
                    8,
                    AppSpace.gutter,
                    24,
                  ),
                  children: [
                    loading,
                    if (model.error case final error?)
                      _fileReadError(
                        context,
                        error,
                        model.busy ? null : model.load,
                      ),
                    if (model.workspaces.isNotEmpty)
                      AppGroup(
                        separatorIndent: SettingsRow.textInset,
                        children: [
                          for (final workspace in model.workspaces)
                            SettingsRow(
                              key: ValueKey('workspace:${workspace.id}'),
                              icon: Icons.folder_outlined,
                              label: workspace.name,
                              onTap: model.busy
                                  ? null
                                  : () => Navigator.push<void>(
                                      context,
                                      MaterialPageRoute(
                                        builder: (_) => FilesScreen(
                                          host: widget.host,
                                          workspaceId: workspace.id,
                                        ),
                                      ),
                                    ),
                            ),
                        ],
                      ),
                    if ((!model.busy || model.loaded) &&
                        model.error == null &&
                        model.workspaces.isEmpty)
                      EmptyState(
                        icon: Icons.folder_off_outlined,
                        message: s.empty,
                      ),
                  ],
                ),
              ),
      );
    },
  );
}

/// Where the changes come from: unstaged changes, staged changes or one
/// commit.
enum _Source { worktree, staged, commit }

Widget _fileReadError(
  BuildContext context,
  Object error,
  VoidCallback? refresh,
) => ErrorNotice(
  error,
  message: fileReadUnknown(error) ? context.strings.previewReadUnknown : null,
  retry: refresh,
);

/// The files of one workspace: the changes Git reports, first; the
/// conversation's artifacts; and the workspace's files. All read only.
class _WorkspaceFilesBrowser extends StatefulWidget {
  const _WorkspaceFilesBrowser({
    super.key,
    required this.host,
    required this.workspaceId,
    this.sessionId,
    this.openDirectory = false,
    this.onChooseWorkspace,
  });
  final HostRepository host;
  final String workspaceId;
  final String? sessionId;
  final bool openDirectory;
  final ValueChanged<String>? onChooseWorkspace;
  @override
  State<_WorkspaceFilesBrowser> createState() => _WorkspaceFilesBrowserState();
}

class _WorkspaceFilesBrowserState extends State<_WorkspaceFilesBrowser> {
  late final FilesController model;
  late String tab = widget.openDirectory ? 'directory' : 'changes';
  bool get _inChangesSheet => widget.onChooseWorkspace != null;
  _Source source = _Source.worktree;
  String? oid;

  /// The folders entered from the workspace root, for the path; the host
  /// lists one folder at a time without names for the folders above it.
  final _path = <({String id, String name})>[];
  @override
  void initState() {
    super.initState();
    model = FilesController(
      widget.host,
      workspaceId: widget.workspaceId,
      sessionId: widget.sessionId,
    );
    _load();
  }

  @override
  void dispose() {
    model.dispose();
    super.dispose();
  }

  Future<void> _load() => switch (tab) {
    'directory' => model.list(directoryId: _path.lastOrNull?.id),
    'artifacts' => model.loadArtifacts(),
    _ => model.loadDiff(kind: source.name, oid: oid),
  };

  void _open(ArtifactEntry entry) {
    if (!model.current) return;
    if (entry.kind == 'directory') {
      setState(() => _path.add((id: entry.id, name: entry.name)));
      model.list(directoryId: entry.id);
      return;
    }
    final s = context.strings;
    final detail = tab == 'directory'
        ? _folderDetail(s)
        : _currentSession?.title.trim();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtifactPreviewScreen(
          host: widget.host,
          workspaceId: widget.workspaceId,
          entry: entry,
          detail: detail == null || detail.isEmpty ? null : detail,
          path: tab == 'directory' ? _filePath(entry) : null,
        ),
      ),
    );
  }

  /// Where a workspace file is on the computer. The computer refers to files
  /// by ID only, so this is the path the app walked; artifacts have none.
  String _filePath(ArtifactEntry entry) => workspaceFilePath(
    widget.host.catalog?.workspaces
        ?.where((workspace) => workspace.id == widget.workspaceId)
        .firstOrNull
        ?.path,
    [for (final part in _path) part.name, entry.name],
  );

  String _sourceLabel(AppLocalizations s) => switch (source) {
    _Source.worktree => _inChangesSheet ? s.changesUnstaged : s.worktree,
    _Source.staged => s.staged,
    _Source.commit => s.commitLabel(
      (oid ?? '').length > 7 ? oid!.substring(0, 7) : oid ?? '',
    ),
  };

  Future<void> _chooseSource(BuildContext anchor) async {
    final s = context.strings;
    final choice = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: s.changeSource,
      fitContent: true,
      items: [
        LiquidGlassMenuItem(
          value: 'source-worktree',
          label: _inChangesSheet ? s.changesUnstaged : s.worktree,
          icon: Icons.folder_open_outlined,
          sfSymbol: 'folder',
          selected: source == _Source.worktree,
        ),
        LiquidGlassMenuItem(
          value: 'source-staged',
          label: s.staged,
          icon: Icons.layers_outlined,
          sfSymbol: 'square.stack',
          selected: source == _Source.staged,
        ),
        LiquidGlassMenuItem(
          value: 'source-commit',
          label: s.chooseCommit,
          icon: Icons.commit,
          sfSymbol: 'point.3.connected.trianglepath.dotted',
          selected: source == _Source.commit,
        ),
      ],
    );
    if (choice == null || !mounted || !model.current) return;
    if (choice == 'source-commit') {
      final value = await inputDialog(context, s.commit, [
        InputField('oid', s.commitId, required: true, maxLength: 64),
      ], message: s.commitHint);
      final next = value?['oid']?.trim();
      if (next == null || next.isEmpty || !mounted || !model.current) return;
      setState(() {
        source = _Source.commit;
        oid = next;
      });
    } else {
      setState(() {
        source = choice == 'source-staged' ? _Source.staged : _Source.worktree;
        oid = null;
      });
    }
    await _load();
  }

  /// The workspace's name and, when opened from a conversation, that
  /// conversation's branch as the catalog reports it.
  String? _detail() {
    final name = widget.host.catalog?.workspaces
        ?.where((workspace) => workspace.id == widget.workspaceId)
        .firstOrNull
        ?.name;
    final branch = _currentSession?.gitBranch;
    final parts = [?name, if (branch != null && branch.isNotEmpty) branch];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  SessionSummary? get _currentSession => widget.host.catalog?.sessions
      .where(
        (session) =>
            session.id == widget.sessionId &&
            session.workspaceId == widget.workspaceId,
      )
      .firstOrNull;

  Future<void> _chooseChangesWorkspace(BuildContext anchor) async {
    final workspaces = widget.host.catalog?.workspaces ?? const [];
    final selected = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: context.strings.switchWorkspace,
      fitContent: true,
      items: [
        for (final workspace in workspaces)
          LiquidGlassMenuItem(
            value: workspace.id,
            label: workspace.name,
            selected: workspace.id == widget.workspaceId,
          ),
      ],
    );
    if (mounted && model.current && selected != null) {
      widget.onChooseWorkspace?.call(selected);
    }
  }

  Widget _tabs(BuildContext context) {
    final s = context.strings;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpace.gutter,
        4,
        AppSpace.gutter,
        8,
      ),
      child: LiquidGlassSegmentedControl<String>(
        key: const ValueKey('files-tabs'),
        segments: [
          LiquidGlassSegment(
            value: 'changes',
            label: _inChangesSheet ? s.changesTabModified : s.changes,
          ),
          if (!_inChangesSheet && widget.sessionId != null)
            LiquidGlassSegment(value: 'artifacts', label: s.artifacts),
          LiquidGlassSegment(
            value: 'directory',
            label: _inChangesSheet ? s.changesTabAllFiles : s.directory,
          ),
        ],
        selected: tab,
        onChanged: (value) {
          if (tab == value) return;
          setState(() => tab = value);
          _load();
        },
      ),
    );
  }

  Widget _changesSheet(BuildContext context) {
    final s = context.strings;
    final canChoose =
        model.current && (widget.host.catalog?.workspaces?.length ?? 0) > 1;
    return LayoutBuilder(
      builder: (context, constraints) => SizedBox(
        height: math.min(
          constraints.maxHeight,
          MediaQuery.sizeOf(context).height * .79,
        ),
        child: Column(
          key: const ValueKey('conversation-changes-sheet'),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  const SizedBox(width: 44),
                  Expanded(
                    child: Center(
                      child: Builder(
                        builder: (anchor) => canChoose
                            ? LiquidGlassButton(
                                label: _workspaceName(s),
                                semanticLabel: s.switchWorkspace,
                                menuIndicator: true,
                                onPressed: () =>
                                    _chooseChangesWorkspace(anchor),
                              )
                            : Text(
                                model.current ? _workspaceName(s) : s.changes,
                                style: AppText.sectionTitle,
                                textAlign: TextAlign.center,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                      ),
                    ),
                  ),
                  LiquidGlassButton.icon(
                    semanticLabel: s.close,
                    sfSymbol: 'xmark',
                    icon: Icons.close,
                    onPressed: () => Navigator.pop(context),
                  ),
                ],
              ),
            ),
            if (model.current && tab == 'changes')
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.gutter,
                ),
                child: _diffControls(context),
              ),
            if (model.current) _tabs(context),
            Expanded(
              child: !model.current
                  ? fileAccessState(context, model)
                  : tab == 'changes'
                  ? _changes(context)
                  : _entries(context),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: model,
    builder: (context, _) {
      final s = context.strings;
      if (_inChangesSheet) return _changesSheet(context);
      final canPop = Navigator.canPop(context);
      final detail = model.current ? _detail() : null;
      final actions = [
        LiquidGlassAction(
          id: 'files-workspaces',
          onPressed: !model.current
              ? null
              : () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => FilesScreen(host: widget.host),
                  ),
                ),
          label: s.switchWorkspace,
          icon: Icons.drive_file_move_outline,
          sfSymbol: 'folder',
        ),
      ];
      return Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              InspectorHeaderScope.maybeBuild(
                    context,
                    title: canPop ? detail : null,
                    showBack: canPop,
                    actions: (_) => actions,
                  ) ??
                  AppPageHeader(
                    title: s.files,
                    detail: detail,
                    actions: (_) => actions,
                  ),
              if (!model.current)
                Expanded(child: fileAccessState(context, model))
              else ...[
                _tabs(context),
                Expanded(
                  child: tab == 'changes'
                      ? _changes(context)
                      : _entries(context),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );

  Widget _diffControls(BuildContext context) {
    final s = context.strings;
    final patch = model.patch, files = model.diffFiles;
    final complete =
        patch != null &&
        !patch.truncated &&
        !patch.binary &&
        !patch.submodule &&
        !patch.encodingLossy;
    final showCounts =
        patch != null && files.isNotEmpty && (!_inChangesSheet || complete);
    return Wrap(
      alignment: _inChangesSheet
          ? WrapAlignment.center
          : WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 12,
      runSpacing: 8,
      children: [
        Builder(
          builder: (anchor) => LiquidGlassButton(
            key: const ValueKey('diff-source'),
            id: 'diff-source',
            label: _sourceLabel(s),
            semanticLabel: '${s.changeSource}, ${_sourceLabel(s)}',
            icon: _inChangesSheet ? null : Icons.compare_arrows,
            sfSymbol: _inChangesSheet ? null : 'arrow.triangle.branch',
            menuIndicator: true,
            onPressed: model.busy ? null : () => _chooseSource(anchor),
          ),
        ),
        if (showCounts)
          Wrap(
            key: const ValueKey('diff-summary'),
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!_inChangesSheet)
                Text(
                  s.filesCount(files.length),
                  style: AppText.rowSubtitle.copyWith(
                    color: AppColors.of(context).textSecondary,
                    fontSize: 15,
                  ),
                ),
              DiffCounts(
                additions: files.fold(0, (sum, file) => sum + file.additions),
                deletions: files.fold(0, (sum, file) => sum + file.deletions),
                fontSize: 15,
              ),
            ],
          ),
      ],
    );
  }

  Widget _changes(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final patch = model.patch, files = model.diffFiles, loaded = model.diffAt;
    final note = AppText.rowSubtitle.copyWith(color: colors.textSecondary);
    return PageRefresh(
      onRefresh: _load,
      initialLoading: model.busy && loaded == null,
      builder: (context, loading) => ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(
          AppSpace.gutter,
          4,
          AppSpace.gutter,
          24,
        ),
        children: [
          loading,
          if (!_inChangesSheet) ...[
            _diffControls(context),
            const SizedBox(height: 12),
          ],
          if (model.error case final error?)
            _fileReadError(context, error, model.busy ? null : _load),
          if (patch != null)
            for (final (flag, text) in [
              (patch.truncated, s.diffTruncated),
              (patch.encodingLossy, s.diffLossy),
              (patch.submodule, s.diffSubmodule),
            ])
              if (flag)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        Icons.info_outline,
                        size: AppIconSize.tiny,
                        color: colors.waiting.main,
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(text, style: note)),
                    ],
                  ),
                ),
          if (loaded != null && patch == null)
            EmptyState(
              icon: Icons.folder_off_outlined,
              message: s.notGitRepository,
            )
          else if (loaded != null && files.isEmpty)
            EmptyState(icon: Icons.check_circle_outline, message: s.noChanges)
          else if (files.isNotEmpty)
            AppGroup(
              separatorIndent: FileChangeRow.textInset,
              children: [
                for (final (index, file) in files.indexed)
                  FileChangeRow(
                    key: ValueKey('diff-file:$index'),
                    file: file,
                    onTap: () => Navigator.push<void>(
                      context,
                      MaterialPageRoute(
                        builder: (_) => DiffScreen(
                          model: model,
                          files: files,
                          index: index,
                          source: _sourceLabel(s),
                          contextLines: model.diffContext,
                          contextTruncated: model.diffContextTruncated,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          if (loaded != null && patch != null && !_inChangesSheet) ...[
            const SizedBox(height: 16),
            _readOnlyNote(context, loaded),
            if (_currentSession case final session? when files.isNotEmpty) ...[
              const SizedBox(height: AppSpace.section),
              _sessionContext(context, session),
            ],
          ],
        ],
      ),
    );
  }

  /// Where the file list came from and that it is read only.
  Widget _readOnlyNote(BuildContext context, DateTime loaded) {
    final s = context.strings, colors = AppColors.of(context);
    final note = AppText.rowSubtitle.copyWith(color: colors.textSecondary);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(
            Icons.visibility_outlined,
            size: AppIconSize.tiny,
            color: colors.textSecondary,
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            key: const ValueKey('diff-read-only'),
            s.diffReadOnly(
              widget.host.current == null
                  ? ''
                  : context.computerName(widget.host.current!),
              displayTime(context, loaded.toIso8601String()),
            ),
            style: note,
          ),
        ),
      ],
    );
  }

  Widget _sessionContext(BuildContext context, SessionSummary session) {
    final s = context.strings;
    final activity = widget.host.catalogIsCached || widget.host.catalogIsStale
        ? null
        : sessionActivity(session);
    final branch = session.gitBranch?.trim();
    final details = [
      if (branch != null && branch.isNotEmpty) branch,
      if (session.updatedAt case final updated?) displayTime(context, updated),
    ];
    return AppGroup(
      header: s.sessions,
      children: [
        SessionRow(
          key: const ValueKey('diff-session-context'),
          title: displaySessionTitle(session.title, s.untitledSession),
          agent: session.agent,
          status: activity?.status,
          statusLabel: activity?.label(s),
          meta: details.isEmpty ? null : details.join(' · '),
        ),
      ],
    );
  }

  /// The workspace's name, the root of the file path.
  String _workspaceName(AppLocalizations s) =>
      widget.host.catalog?.workspaces
          ?.where((workspace) => workspace.id == widget.workspaceId)
          .firstOrNull
          ?.name ??
      s.directory;

  /// The open folder: the path below the workspace, or the workspace.
  String _folderDetail(AppLocalizations s) => _path.isEmpty
      ? _workspaceName(s)
      : _path.map((part) => part.name).join('/');

  Widget _entries(BuildContext context) {
    final s = context.strings;
    final directory = tab == 'directory';
    final loaded = directory ? model.entriesAt : model.artifactsAt;
    final items = directory
        ? model.listing?.entries ?? <ArtifactEntry>[]
        : model.artifacts;
    final parent = directory ? model.listing?.parentId : null;
    final session = _currentSession;
    String detail(ArtifactEntry entry) => [
      formatBytes(entry.size),
      if (entry.modifiedAt case final time?) displayTime(context, time),
    ].join(' · ');
    final rows = [
      if (parent != null)
        FileEntryRow(
          key: const ValueKey('files-parent'),
          icon: Icons.subdirectory_arrow_left,
          name: s.parent,
          detail: _path.length > 1
              ? _path[_path.length - 2].name
              : _workspaceName(s),
          onTap: model.busy
              ? null
              : () {
                  setState(() {
                    if (_path.isNotEmpty) _path.removeLast();
                  });
                  model.list(directoryId: parent);
                },
        ),
      for (final entry in items)
        entry.kind == 'directory'
            ? FileEntryRow(
                key: ValueKey(entry.id),
                icon: Icons.folder_outlined,
                name: entry.name,
                detail: s.folder,
                chevron: true,
                onTap: model.busy ? null : () => _open(entry),
              )
            : FileEntryRow(
                key: ValueKey(entry.id),
                icon: fileIcon(entry.name, kind: entry.previewKind),
                name: entry.name,
                detail: detail(entry),
                tile: !directory,
                chevron: true,
                onTap: model.busy ? null : () => _open(entry),
              ),
    ];
    return PageRefresh(
      onRefresh: _load,
      initialLoading: model.busy && loaded == null,
      builder: (context, loading) => ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(
          AppSpace.gutter,
          4,
          AppSpace.gutter,
          24,
        ),
        children: [
          loading,
          if (model.error case final error?)
            _fileReadError(context, error, model.busy ? null : _load),
          if (directory) ...[
            Breadcrumb(
              key: const ValueKey('files-path'),
              parts: [_workspaceName(s), for (final part in _path) part.name],
              onSelect: model.busy
                  ? null
                  : (index) {
                      final target = index == 0 ? null : _path[index - 1].id;
                      setState(() => _path.removeRange(index, _path.length));
                      model.list(directoryId: target);
                    },
            ),
            const SizedBox(height: 8),
          ] else if (items.isNotEmpty)
            ArtifactGroupHeader(
              title: session?.title.trim().isNotEmpty == true
                  ? session!.title.trim()
                  : s.artifacts,
              agent: session?.agent,
              count: items.length,
            ),
          if (rows.isNotEmpty)
            AppGroup(
              separatorIndent: directory
                  ? FileEntryRow.textInset
                  : FileEntryRow.textInset + 20,
              children: rows,
            ),
          if (items.isEmpty &&
              (!model.busy || loaded != null) &&
              model.error == null)
            EmptyState(icon: Icons.folder_open_outlined, message: s.empty),
          if (tab == 'artifacts' && model.cursor != null)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Center(
                child: LiquidGlassButton(
                  key: const ValueKey('artifacts-more'),
                  id: 'artifacts-more',
                  label: s.artifactsLoadMore,
                  onPressed: model.busy
                      ? null
                      : () => model.loadArtifacts(more: true),
                ),
              ),
            ),
          if (loaded != null && items.isNotEmpty) ...[
            const SizedBox(height: 16),
            _readOnlyNote(context, loaded),
          ],
        ],
      ),
    );
  }
}

String formatBytes(int size) => size < 1024
    ? '$size B'
    : size < 1024 * 1024
    ? '${(size / 1024).toStringAsFixed(1)} KiB'
    : '${(size / (1024 * 1024)).toStringAsFixed(1)} MiB';
