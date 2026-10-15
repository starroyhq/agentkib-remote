import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/pickers.dart';
import 'artifact_preview_screen.dart';
import 'content_strings.dart';
import 'files_controller.dart';
import '../ui/tokens.dart';

class FilesScreen extends StatelessWidget {
  const FilesScreen({
    super.key,
    required this.host,
    this.workspaceId,
    this.sessionId,
  });
  final HostRepository host;
  final String? workspaceId;
  final String? sessionId;
  @override
  Widget build(BuildContext context) => workspaceId == null
      ? _FileWorkspacesScreen(host: host)
      : _WorkspaceFilesBrowser(
          key: ValueKey('$workspaceId:$sessionId'),
          host: host,
          workspaceId: workspaceId!,
          sessionId: sessionId,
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
      return Scaffold(
        appBar: appNavigationBar(
          context,
          title: s('files'),
          actions: [
            LiquidGlassAction(
              id: 'files-refresh',
              onPressed: model.busy || !model.current ? null : model.load,
              label: s('refresh'),
              icon: Icons.refresh,
              sfSymbol: 'arrow.clockwise',
            ),
          ],
        ),
        body: !model.current
            ? EmptyState(icon: Icons.lock_outline, message: s('hostChanged'))
            : RefreshIndicator(
                onRefresh: model.load,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  children: [
                    if (model.busy) const LinearProgressIndicator(),
                    if (model.error != null)
                      ErrorNotice(model.error!, retry: model.load),
                    for (final workspace in model.workspaces)
                      ListTile(
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(workspace.name),
                        trailing: const Icon(
                          Icons.chevron_right,
                          size: AppIconSize.small,
                        ),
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
                    if (!model.busy &&
                        model.error == null &&
                        model.workspaces.isEmpty)
                      Padding(
                        padding: const EdgeInsets.all(32),
                        child: Center(child: Text(s('empty'))),
                      ),
                  ],
                ),
              ),
      );
    },
  );
}

class _WorkspaceFilesBrowser extends StatefulWidget {
  const _WorkspaceFilesBrowser({
    super.key,
    required this.host,
    required this.workspaceId,
    this.sessionId,
  });
  final HostRepository host;
  final String workspaceId;
  final String? sessionId;
  @override
  State<_WorkspaceFilesBrowser> createState() => _WorkspaceFilesBrowserState();
}

class _WorkspaceFilesBrowserState extends State<_WorkspaceFilesBrowser> {
  late final FilesController model;
  final commit = TextEditingController();
  String tab = 'directory', kind = 'worktree';
  @override
  void initState() {
    super.initState();
    model = FilesController(
      widget.host,
      workspaceId: widget.workspaceId,
      sessionId: widget.sessionId,
    );
    model.list();
  }

  @override
  void dispose() {
    model.dispose();
    commit.dispose();
    super.dispose();
  }

  void _load() {
    if (tab == 'directory') {
      model.list(directoryId: model.listing?.directoryId);
    } else if (tab == 'artifacts') {
      model.loadArtifacts();
    } else {
      model.loadDiff(
        kind: kind,
        oid: kind == 'commit' ? commit.text.trim() : null,
      );
    }
  }

  void _open(ArtifactEntry entry) {
    if (!model.current) return;
    if (entry.kind == 'directory') {
      model.list(directoryId: entry.id);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ArtifactPreviewScreen(
          host: widget.host,
          workspaceId: widget.workspaceId,
          entry: entry,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: model,
    builder: (context, _) {
      final s = context.strings;
      String c(String key) => contentString(context, key);
      final items = tab == 'directory'
          ? model.listing?.entries ?? <ArtifactEntry>[]
          : model.artifacts;
      return Scaffold(
        appBar: appNavigationBar(
          context,
          title: s('files'),
          actions: [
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
              label: s('workspace'),
              icon: Icons.drive_file_move_outline,
              sfSymbol: 'folder',
            ),
            LiquidGlassAction(
              id: 'files-refresh',
              onPressed: model.busy || !model.current ? null : _load,
              label: s('refresh'),
              icon: Icons.refresh,
              sfSymbol: 'arrow.clockwise',
            ),
          ],
        ),
        body: !model.current
            ? EmptyState(icon: Icons.lock_outline, message: s('hostChanged'))
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      AppSpace.gutter,
                      8,
                      AppSpace.gutter,
                      12,
                    ),
                    child: LiquidGlassSegmentedControl<String>(
                      segments: [
                        LiquidGlassSegment(
                          value: 'directory',
                          label: c('directory'),
                        ),
                        if (widget.sessionId != null)
                          LiquidGlassSegment(
                            value: 'artifacts',
                            label: c('artifacts'),
                          ),
                        LiquidGlassSegment(
                          value: 'changes',
                          label: c('changes'),
                        ),
                      ],
                      selected: tab,
                      onChanged: (value) {
                        setState(() => tab = value);
                        _load();
                      },
                    ),
                  ),
                  if (model.busy) const LinearProgressIndicator(),
                  if (model.error != null)
                    ErrorNotice(model.error!, retry: _load),
                  if (tab == 'changes')
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.all(AppSpace.gutter),
                        children: [
                          Text(c('diffNote')),
                          AppPickerField<String>(
                            label: c('changes'),
                            value: kind,
                            choices: {
                              for (final value in [
                                'worktree',
                                'staged',
                                'commit',
                              ])
                                value: c(value),
                            },
                            onChanged: (value) {
                              setState(() => kind = value);
                              if (kind != 'commit') _load();
                            },
                          ),
                          if (kind == 'commit')
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: commit,
                                    decoration: InputDecoration(
                                      labelText: c('commitId'),
                                    ),
                                    maxLength: 64,
                                    autocorrect: false,
                                    onSubmitted: (_) => _load(),
                                  ),
                                ),
                                IconButton(
                                  onPressed: _load,
                                  tooltip: s('open'),
                                  icon: const Icon(Icons.arrow_forward),
                                ),
                              ],
                            ),
                          const SizedBox(height: 16),
                          if (model.patch case final patch?) ...[
                            if (patch.binary ||
                                patch.submodule ||
                                patch.encodingLossy ||
                                patch.truncated)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Text(
                                  c('diffLimited'),
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ),
                            if (patch.patch.isNotEmpty)
                              SelectableText.rich(
                                TextSpan(
                                  children: [
                                    for (final line in patch.patch.split('\n'))
                                      TextSpan(
                                        text: '$line\n',
                                        style: TextStyle(
                                          color: line.startsWith('+')
                                              ? AppColors.of(
                                                  context,
                                                ).completed.text
                                              : line.startsWith('-')
                                              ? AppColors.of(
                                                  context,
                                                ).failed.text
                                              : line.startsWith('@@')
                                              ? Theme.of(
                                                  context,
                                                ).colorScheme.primary
                                              : null,
                                        ),
                                      ),
                                  ],
                                ),
                                style: appMono.copyWith(fontSize: 12),
                              )
                            else
                              Text(s('empty')),
                          ] else if (!model.busy && model.error == null)
                            Text(s('empty')),
                        ],
                      ),
                    )
                  else
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: () async {
                          if (tab == 'directory') {
                            await model.list(
                              directoryId: model.listing?.directoryId,
                            );
                          } else {
                            await model.loadArtifacts();
                          }
                        },
                        child: ListView(
                          children: [
                            if (tab == 'directory' &&
                                model.listing?.parentId != null)
                              ListTile(
                                leading: const Icon(
                                  Icons.drive_folder_upload_outlined,
                                ),
                                title: Text(c('parent')),
                                onTap: model.busy
                                    ? null
                                    : () => model.list(
                                        directoryId: model.listing!.parentId,
                                      ),
                              ),
                            for (final entry in items)
                              ListTile(
                                key: ValueKey(entry.id),
                                leading: Icon(
                                  entry.kind == 'directory'
                                      ? Icons.folder_outlined
                                      : _icon(entry.previewKind),
                                ),
                                title: Text(
                                  entry.name,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Text(
                                  entry.kind == 'directory'
                                      ? c('directory')
                                      : '${formatBytes(entry.size)} · ${displayTime(context, entry.modifiedAt)}',
                                ),
                                trailing: const Icon(
                                  Icons.chevron_right,
                                  size: AppIconSize.small,
                                ),
                                onTap: model.busy ? null : () => _open(entry),
                              ),
                            if (items.isEmpty &&
                                !model.busy &&
                                model.error == null)
                              Padding(
                                padding: const EdgeInsets.all(32),
                                child: Center(child: Text(s('empty'))),
                              ),
                            if (tab == 'artifacts' && model.cursor != null)
                              Padding(
                                padding: const EdgeInsets.all(AppSpace.gutter),
                                child: OutlinedButton(
                                  onPressed: model.busy
                                      ? null
                                      : () => model.loadArtifacts(more: true),
                                  child: Text(c('more')),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      );
    },
  );
  IconData _icon(String kind) => switch (kind) {
    'image' => Icons.image_outlined,
    'video' => Icons.movie_outlined,
    'audio' => Icons.audiotrack_outlined,
    'html' => Icons.web,
    'pdf' => Icons.picture_as_pdf_outlined,
    _ => Icons.description_outlined,
  };
}

String formatBytes(int size) => size < 1024
    ? '$size B'
    : size < 1024 * 1024
    ? '${(size / 1024).toStringAsFixed(1)} KiB'
    : '${(size / (1024 * 1024)).toStringAsFixed(1)} MiB';
