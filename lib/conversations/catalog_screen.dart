import 'package:agentkib_remote/ui/toast.dart';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../core/providers.dart';
import '../hosts/computer_switcher_sheet.dart';
import '../hosts/connection_flow.dart';
import '../hosts/host_repository.dart';
import '../hosts/connection_route_label.dart';
import '../inbox/inbox_controller.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/fold_transition.dart';
import '../ui/group.dart';
import '../ui/pickers.dart';
import '../ui/popover_menu.dart';
import '../ui/session_row.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import '../ui/agent_identity.dart';
import '../ui/verify_card.dart';
import 'catalog_folds.dart';
import 'conversation_screen.dart' show ConversationLaunch;
import 'delegation.dart';
import 'photo_picking.dart';
import 'session_activity.dart';
import 'session_row_menu.dart';

/// The conversations of the current computer: active or archived, by
/// agent, grouped by workspace with a way into each workspace's files.
/// Searching lives on the tab bar.
class CatalogScreen extends ConsumerStatefulWidget {
  const CatalogScreen({
    super.key,
    this.createRequest,
    this.createAgent,
    this.createWorkspace,
    this.sidebar = false,
    this.selectedSessionId,
    this.leading,
    this.scrollController,
  });

  /// A request from Home to start a conversation, distinct per request, with
  /// the Agent and workspace to start in, if chosen there.
  final String? createRequest;
  final String? createAgent, createWorkspace;

  /// Shown in the sidebar beside a page: a conversation then replaces the
  /// page instead of opening above it, and [selectedSessionId] is marked.
  final bool sidebar;
  final String? selectedSessionId;

  /// Rows the sidebar adds below the computer, such as Home.
  final Widget? leading;
  final ScrollController? scrollController;
  @override
  ConsumerState<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends ConsumerState<CatalogScreen>
    with WidgetsBindingObserver, ComputerConnectionFlow<CatalogScreen> {
  @override
  String get flowPath => '/sessions';

  String agent = '', archive = 'active';
  bool creating = false;
  String? _handledCreateRequest;

  /// The sidebar's filters, which every page's sidebar shares.
  static String _sidebarAgent = '', _sidebarArchive = 'active';

  @override
  void initState() {
    super.initState();
    if (widget.sidebar) {
      agent = _sidebarAgent;
      archive = _sidebarArchive;
    }
    _createWhenRequested();
  }

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    if (widget.sidebar) {
      _sidebarAgent = agent;
      _sidebarArchive = archive;
    }
  }

  @override
  void didUpdateWidget(covariant CatalogScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _createWhenRequested();
  }

  /// Opens the new conversation sheet once for each request from Home.
  void _createWhenRequested() {
    final request = widget.createRequest;
    if (request == null || request == _handledCreateRequest) return;
    _handledCreateRequest = request;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _create(agent: widget.createAgent, workspace: widget.createWorkspace);
      }
    });
  }

  bool _canUseComputer(HostRepository host) =>
      host.client != null &&
      host.access?.approved == true &&
      !host.catalogIsStale &&
      host.routeState != ConnectionRouteState.recovering;

  Future<void> _refreshCatalog(HostRepository host) async {
    // Cached conversations remain useful when the background refresh fails.
    // The connection state and an explicit retry cover computers with no cache.
    try {
      if (_canUseComputer(host)) {
        await host.refresh();
      } else {
        await host.ensureConnected();
      }
    } catch (_) {
      // Keep the last catalog visible without interrupting browsing.
    }
  }

  Widget _emptyCatalog(
    HostRepository host, {
    required bool hasConversations,
    required bool otherArchive,
  }) {
    final s = context.strings;
    // One way on: show everything when a filter hides the conversations,
    // otherwise refresh. Creating stays in the header.
    return EmptyState(
      icon: Icons.chat_bubble_outline,
      title: hasConversations ? null : s.noSessionsTitle,
      message: hasConversations ? s.noFilterResults : s.noSessionsHint,
      action: hasConversations
          ? LiquidGlassButton(
              key: const ValueKey('catalog-clear-empty'),
              id: 'catalog-clear-empty',
              icon: Icons.filter_alt_off_outlined,
              sfSymbol: 'line.3.horizontal.decrease.circle',
              label: s.showAll,
              // Clears the agent filter and, when only the other tab has
              // conversations, opens that tab.
              onPressed: () => setState(() {
                agent = '';
                if (otherArchive) {
                  archive = archive == 'active' ? 'archived' : 'active';
                }
              }),
            )
          : LiquidGlassButton(
              key: const ValueKey('catalog-empty-refresh'),
              id: 'catalog-empty-refresh',
              icon: Icons.refresh,
              sfSymbol: 'arrow.clockwise',
              label: s.refresh,
              onPressed: host.busy ? null : () => _refreshCatalog(host),
            ),
    );
  }

  /// The page title with its actions. [withArchive] adds the switch between
  /// the conversations and the archived ones, beside creating one; the title
  /// then says which of the two the list shows.
  Widget _header(HostRepository host, {bool withArchive = false}) {
    final s = context.strings;
    final archived = withArchive && archive == 'archived';
    final canCreate =
        _canUseComputer(host) &&
        host.access?.experimentalEnabled == true &&
        host.access?.device?.manage == true &&
        host.client?.supportsControl == true;
    return AppLargeTitle(
      archived ? s.archived : s.sessions,
      actions: [
        if (withArchive)
          LiquidGlassAction(
            id: 'catalog-archive',
            icon: archived ? Icons.archive : Icons.archive_outlined,
            sfSymbol: archived ? 'archivebox.fill' : 'archivebox',
            label: archived ? s.showActive : s.showArchived,
            onPressed: () =>
                setState(() => archive = archived ? 'active' : 'archived'),
          ),
        if (canCreate)
          LiquidGlassAction(
            id: 'catalog-create',
            icon: Icons.add,
            sfSymbol: 'plus',
            label: s.newSession,
            onPressed: creating || host.pending.isNotEmpty || host.busy
                ? null
                : _create,
          ),
      ],
    );
  }

  /// Creates a conversation from the sheet, then opens it. A first message
  /// is sent by the conversation once it can send; if that does not happen,
  /// the message stays there as the draft.
  Future<void> _create({String? agent, String? workspace}) async {
    final host = ref.read(hostProvider), client = host.client;
    bool allowed() =>
        client != null &&
        _canUseComputer(host) &&
        host.pending.isEmpty &&
        host.access?.approved == true &&
        host.access?.experimentalEnabled == true &&
        host.access?.device?.manage == true;
    if (!allowed() || creating) return;
    final epoch = host.generation;
    final values = await showAppSheet<_NewConversation>(
      context,
      title: context.strings.newSession,
      builder: (_) => _CreateSheet(
        client: client!,
        computer: host.current,
        host: host,
        initialAgent: agent,
        initialWorkspace: workspace,
      ),
    );
    if (values == null || !mounted || host.generation != epoch || !allowed()) {
      return;
    }
    setState(() => creating = true);
    try {
      final result = await perform(
        context,
        () => client!.managedAction(
          'create',
          agent: values.agent,
          workspaceId: values.workspace,
          model: values.model,
          effort: values.effort,
          permissionMode: values.permission,
          agentPreset: values.preset,
          // Devin and Antigravity start a session with its first message; it is
          // not sent again.
          prompt: _promptAtCreate(values.agent) ? values.message.trim() : null,
        ),
      );
      if (!mounted || host.generation != epoch) return;
      await perform(context, host.refresh);
      if (!mounted || host.generation != epoch || result?.sessionId == null) {
        return;
      }
      final session =
          host.catalog?.sessions
              .where((session) => session.id == result!.sessionId)
              .firstOrNull ??
          SessionSummary.fromJson({
            'id': result!.sessionId,
            'workspace_id': values.workspace,
            'agent': values.agent,
            'title': context.strings.newSession,
            'availability': 'readable',
          });
      final message = values.message.trim();
      context.push(
        '/conversation/${Uri.encodeComponent(session.id)}',
        extra:
            _promptAtCreate(values.agent) ||
                message.isEmpty && values.images.isEmpty
            ? session
            : ConversationLaunch(
                session,
                firstMessage: message,
                firstImages: values.images,
              ),
      );
    } finally {
      if (mounted && host.generation == epoch) {
        await perform(context, host.refreshPending);
      }
      if (mounted) setState(() => creating = false);
    }
  }

  void _open(SessionSummary item) {
    if (item.readable) {
      final location = '/conversation/${Uri.encodeComponent(item.id)}';
      // Beside the sidebar a conversation replaces the page, as a split
      // view's detail does; there is nothing to go back to.
      if (widget.sidebar) {
        context.go(location, extra: item);
      } else {
        context.push(location, extra: item);
      }
    } else {
      showAppToast(context, context.strings.unavailableSession);
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider), s = context.strings;
    final waiting = ref.watch(inboxProvider).waitingSessionIds;
    navigateWhenApproved(host);
    if (!host.hasCatalogSnapshot) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(host),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpace.gutter),
            child: CurrentComputerSwitcher(
              host: host,
              account: ref.watch(accountProvider),
              onChoice: handleComputerChoice,
            ),
          ),
          if (widget.leading != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.gutter,
                8,
                AppSpace.gutter,
                0,
              ),
              child: widget.leading,
            ),
          Expanded(
            child: host.restoringSelection || host.busy
                ? const Center(child: CircularProgressIndicator.adaptive())
                : host.current != null
                ? ListView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.gutter,
                    ),
                    children: [currentComputerSection(host, compact: true)],
                  )
                : EmptyState(
                    icon: Icons.computer,
                    message: s.selectComputer,
                    action: LiquidGlassButton(
                      prominent: true,
                      icon: Icons.computer,
                      sfSymbol: 'desktopcomputer',
                      onPressed: () => context.go('/inbox'),
                      label: s.inbox,
                    ),
                  ),
          ),
        ],
      );
    }
    final catalog = host.catalog;
    // 删除成功后行被乐观地排除；刷新前不再出现在目录里。
    final visibleSessions = (catalog?.sessions ?? [])
        .where(
          (item) => isSessionVisible(item) && !host.isSessionExcluded(item.id),
        )
        .toList();
    bool matches(SessionSummary item, String archive) =>
        (agent.isEmpty || item.agent == agent) &&
        (archive == 'archived') == item.archived;
    final sessions =
        visibleSessions.where((item) => matches(item, archive)).toList()..sort(
          (a, b) => (b.updatedAt ?? DateTime(1970)).compareTo(
            a.updatedAt ?? DateTime(1970),
          ),
        );
    final agents =
        visibleSessions
            .map((v) => v.agent)
            .where((v) => v.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final workspaces = {
      for (final v in catalog?.workspaces ?? <WorkspaceSummary>[]) v.id: v,
    };
    // 为 workspace_id 不在目录里的会话合成占位工作区（不丢会话）；旧 host 无
    // workspaces 时整体退化为按 id 平铺。groupSessions 据此做 worktree 感知归组。
    final ws = <WorkspaceSummary>[
      ...workspaces.values,
      for (final id in {for (final item in sessions) item.workspaceId})
        if (!workspaces.containsKey(id))
          WorkspaceSummary.fromJson({'id': id, 'name': id, 'path': ''}),
    ];
    final groups = groupSessions(sessions, ws);
    final live = _canUseComputer(host);
    // What each conversation is doing, as the computer reports it. A cached
    // catalog's states wait for the catalog read next.
    final activities = {
      for (final item in sessions)
        item.id: live && !host.catalogIsCached
            ? sessionActivity(item, waiting: waiting)
            : null,
    };
    // Project Agents and the Workers they direct; a Worker names its Project
    // Agent as this catalog titles it.
    final marks = {
      for (final item in sessions)
        item.id: delegationMark(
          item.orchestration,
          context.strings,
          catalog: host.catalog,
        ),
    };
    // Folded groups are remembered per computer; they start unfolded.
    final folds = ref.watch(catalogFoldsProvider);
    final computer = host.current?.address;
    bool unfolded(SessionGroup group) =>
        computer == null || !folds.isFolded(computer, group.id);
    return RefreshIndicator.adaptive(
      onRefresh: () => _refreshCatalog(host),
      child: CustomScrollView(
        controller: widget.scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _header(host, withArchive: true)),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            sliver: SliverList.list(
              children: [
                if (creating) const LinearProgressIndicator(),
                if (live && host.pending.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: VerifyCard(
                      key: const ValueKey('catalog-verify'),
                      onVerify: () => perform(context, host.reconcile),
                    ),
                  ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: CurrentComputerSwitcher(
                    host: host,
                    account: ref.watch(accountProvider),
                    onChoice: handleComputerChoice,
                  ),
                ),
                if (live) ConnectionRouteLabel(host: host),
                if (widget.leading != null) ...[
                  const SizedBox(height: 8),
                  widget.leading!,
                ],
                const SizedBox(height: 12),
                Builder(
                  builder: (context) {
                    if (groups.isEmpty && agents.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    // Collapses every group while one is open, else expands
                    // them all.
                    final anyOpen = groups.any(unfolded);
                    final foldAll = LiquidGlassButton.icon(
                      key: const ValueKey('catalog-fold-all'),
                      id: 'catalog-fold-all',
                      icon: anyOpen ? Icons.unfold_less : Icons.unfold_more,
                      sfSymbol: anyOpen
                          ? 'rectangle.compress.vertical'
                          : 'rectangle.expand.vertical',
                      semanticLabel: anyOpen ? s.collapseAll : s.expandAll,
                      onPressed: computer == null
                          ? null
                          : () => folds.setFoldedAll(computer, [
                              for (final group in groups) group.id,
                            ], anyOpen),
                    );
                    final menu = agents.isEmpty
                        ? null
                        : LiquidGlassMenuButton<String>(
                            key: const ValueKey('catalog-agent'),
                            // Unfiltered, the filter icon says enough.
                            label: agent.isEmpty ? null : agentName(agent),
                            icon: Icons.filter_list,
                            sfSymbol: 'line.3.horizontal.decrease',
                            semanticLabel: s.filterConversations,
                            menuIndicator: true,
                            onSelected: (value) =>
                                setState(() => agent = value),
                            items: [
                              for (final name in ['', ...agents])
                                LiquidGlassMenuItem<String>(
                                  value: name,
                                  label: name.isEmpty
                                      ? s.allAgents
                                      : agentName(name),
                                  selected: agent == name,
                                ),
                            ],
                          );
                    // On one line when both fit, the menu at the end; with large
                    // text or on a narrow screen the menu moves below.
                    return Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      alignment: groups.isEmpty
                          ? WrapAlignment.end
                          : WrapAlignment.spaceBetween,
                      children: [if (groups.isNotEmpty) foldAll, ?menu],
                    );
                  },
                ),
              ],
            ),
          ),
          if (sessions.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _emptyCatalog(
                host,
                hasConversations: visibleSessions.isNotEmpty,
                otherArchive: visibleSessions.any(
                  (item) => matches(
                    item,
                    archive == 'active' ? 'archived' : 'active',
                  ),
                ),
              ),
            ),
          for (final group in groups) ...[
            // Keyed so that a group keeps its own fold animation when the
            // groups change order.
            SliverToBoxAdapter(
              key: ValueKey('catalog-heading:${group.id}'),
              child: Padding(
                // The folder lines up with the page; the rounded highlight
                // reaches into the margin.
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.gutter - WorkspaceGroupHeader.headingInset,
                  6,
                  AppSpace.gutter - 8,
                  0,
                ),
                child: WorkspaceGroupHeader(
                  name: group.label,
                  count: group.sessions.length,
                  // Shown while the group is folded too.
                  running: group.sessions
                      .where((item) => activities[item.id]?.isRunning == true)
                      .length,
                  waiting: group.sessions
                      .where(
                        (item) =>
                            activities[item.id] == SessionActivity.waiting,
                      )
                      .length,
                  worktreeCount: group.worktrees.length,
                  isWorktreeGroup: group.worktree,
                  toggleKey: ValueKey('catalog-group:${group.id}'),
                  expanded: unfolded(group),
                  onToggle: computer == null
                      ? null
                      : () => folds.setFolded(
                          computer,
                          group.id,
                          unfolded(group),
                        ),
                ),
              ),
            ),
            SliverPadding(
              key: ValueKey('catalog-body:${group.id}'),
              padding: const EdgeInsets.fromLTRB(
                AppSpace.gutter - WorkspaceGroupHeader.headingInset,
                0,
                AppSpace.gutter - 8,
                0,
              ),
              sliver: SliverToBoxAdapter(
                child: FoldTransition(
                  open: unfolded(group),
                  child: WorkspaceGroupBody(
                    children: [
                      for (final item in group.sessions)
                        SessionRow(
                          key: ValueKey('session:${item.id}'),
                          title: displaySessionTitle(
                            item.title,
                            s.untitledSession,
                          ),
                          agent: item.agent,
                          // Needs you, running here, in a terminal or in
                          // the Codex app: only what the computer reports,
                          // with what the inbox read live.
                          status: activities[item.id]?.status,
                          statusLabel: activities[item.id]?.label(s),
                          worktreeName: item.worktree?.name,
                          worktreeDeleted: item.worktree?.status == 'deleted',
                          worktreeLabel: item.worktree == null
                              ? null
                              : worktreeLabel(item.worktree!, s),
                          delegation: marks[item.id]?.text,
                          delegationLabel: marks[item.id]?.label,
                          delegationLead: marks[item.id]?.lead ?? false,
                          meta: [
                            ?activities[item.id]?.place(s, item),
                            if (item.gitBranch?.isNotEmpty == true)
                              item.gitBranch!,
                            displayTime(
                              context,
                              item.updatedAt?.toIso8601String(),
                            ),
                          ].join(' · '),
                          trailing: SessionRowMenu(session: item, host: host),
                          selected: widget.selectedSessionId == item.id,
                          onTap: () => _open(item),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          // The tab bar floats over the end of the list; the sidebar has none.
          SliverToBoxAdapter(
            child: SizedBox(height: widget.sidebar ? 24 : 120),
          ),
        ],
      ),
    );
  }
}

class _NewConversation {
  const _NewConversation({
    required this.agent,
    required this.workspace,
    required this.message,
    this.model,
    this.effort,
    this.permission,
    this.preset,
    this.images = const [],
  });
  final String agent, workspace, message;
  final String? model, effort, permission;

  /// Sent with [message] once the conversation exists.
  final List<XFile> images;

  /// A DeepSeek Harness Agent preset other than DSH's default.
  final String? preset;
}

/// A new conversation: the computer, the workspace, the agent and an
/// optional first message, with the model, effort and permission under
/// "Advanced settings". The agent's options are read when it is chosen.
class _CreateSheet extends StatefulWidget {
  const _CreateSheet({
    required this.client,
    required this.computer,
    required this.host,
    this.initialAgent,
    this.initialWorkspace,
  });
  final AgentKibClient client;
  final SavedHost? computer;

  /// The Agent and workspace a quick start on Home chose.
  final String? initialAgent, initialWorkspace;

  /// Holds the options read last time, shown while they are read again.
  final HostRepository host;
  @override
  State<_CreateSheet> createState() => _CreateSheetState();
}

/// Why [agent] cannot start a conversation now, in words where the
/// computer's reason has them.
String _createUnavailable(AppLocalizations s, String agent, String? reason) {
  final name = agentName(agent);
  return switch (reason) {
    'dsh-runtime-offline' =>
      '${s.agentNotConnected(name)}\n${s.openAgentOnComputer(name)}',
    'dsh-create-ambiguous' =>
      '${s.agentAmbiguous(name)}\n${s.startInOneOfThem}',
    // AgentKib tried to start DeepSeek Harness in the background.
    'dsh-start-failed' => s.dshStartFailed,
    'dsh-version-unsupported' => s.dshVersionUnsupported,
    'dsh-launcher-unavailable' => s.dshLauncherUnavailable,
    'dsh-exited' => s.dshExited,
    null || 'unsupported_host' => s.unsupported,
    final other => other,
  };
}

/// Agents that start a session with its first message, sent once with it.
bool _promptAtCreate(String agent) =>
    agent == 'devin' || agent == 'antigravity';

class _CreateSheetState extends State<_CreateSheet> {
  static const _agents = [
    'codex',
    'claude-code',
    'deepseek-harness',
    'devin',
    'antigravity',
  ];
  // Antigravity's own session modes (the CLI's `agy acp`).
  static const _antigravityPermissions = [
    'default',
    'accept-edits',
    'auto',
    'plan',
  ];
  // Devin CLI's own modes, each for a whole turn: it cannot ask mid-turn.
  static const _devinPermissions = [
    'accept-edits',
    'auto',
    'smart',
    'dangerous',
  ];
  late String agent = widget.initialAgent ?? 'codex';
  late String? workspace = widget.initialWorkspace;
  String? model, effort, permission, preset;
  bool advanced = false;
  final message = TextEditingController();
  final _options = <String, Future<ManagedOptions>>{};

  Future<ManagedOptions> _load(String agent) => _options.putIfAbsent(
    agent,
    () => widget.client.managedOptions(agent: agent).then((value) {
      widget.host.rememberManagedOptions(agent, value);
      return value;
    }),
  );

  @override
  void dispose() {
    message.dispose();
    super.dispose();
  }

  /// Images to send with the first message, as the composer takes them.
  final images = <XFile>[];

  /// The [images] the phone scaled down because they were large.
  final compressed = <XFile>{};
  static const _maxImages = photoPickLimit;

  Future<void> _addImages(BuildContext anchor) async {
    final s = context.strings;
    final choice = await showPopoverMenu<String>(
      context,
      anchorContext: anchor,
      semanticLabel: s.addImages,
      sections: [
        [
          PopoverMenuItem(
            id: 'create-photo',
            value: 'photo',
            label: s.photo,
            icon: Icons.image_outlined,
          ),
          PopoverMenuItem(
            id: 'create-camera',
            value: 'camera',
            label: s.takePhoto,
            icon: Icons.photo_camera_outlined,
          ),
        ],
      ],
    );
    if (!mounted || choice == null) return;
    final picked = await perform(context, () async {
      final photos = await pickPhotos(
        ImagePicker(),
        camera: choice == 'camera',
        limit: _maxImages - images.length,
      );
      return [
        for (final photo in photos) (photo, await photoWasCompressed(photo)),
      ];
    });
    if (!mounted || picked == null || picked.isEmpty) return;
    setState(() {
      for (final (photo, scaled) in picked.take(_maxImages - images.length)) {
        images.add(photo);
        if (scaled) compressed.add(photo);
      }
    });
  }

  void _choose(String value) => setState(() {
    agent = value;
    workspace = model = effort = permission = preset = null;
  });

  @override
  Widget build(BuildContext context) => FutureBuilder<ManagedOptions>(
    // One builder per agent: a switch never shows the other agent's options.
    key: ValueKey(agent),
    future: _load(agent),
    builder: (context, snapshot) {
      final s = context.strings, colors = AppColors.of(context);
      // The options read last time show at once and stay if this read fails.
      final cached = widget.host.cachedManagedOptions(agent);
      final options = snapshot.data ?? cached;
      final reading =
          snapshot.connectionState != ConnectionState.done && options == null;
      // AgentKib on a computer older than the agent does not know it.
      final unknownAgent =
          snapshot.error is ApiException &&
          (snapshot.error! as ApiException).code == 'invalid_agent';
      final failed = snapshot.hasError && options == null && !unknownAgent;
      final available = options?.available == true;
      final workspaces = options?.workspaces ?? const <WorkspaceSummary>[];
      final chosenWorkspace =
          workspace ?? (workspaces.length == 1 ? workspaces.first.id : null);
      final efforts =
          options?.models.where((v) => v.id == model).firstOrNull?.efforts ??
          const <String>[];
      final devin = agent == 'devin';
      final antigravity = agent == 'antigravity';
      final permissions = (options?.permissionModes ?? const <NamedOption>[])
          .where(
            (v) =>
                (devin
                        ? _devinPermissions
                        : antigravity
                        ? _antigravityPermissions
                        : const ['default', 'plan', 'acceptEdits'])
                    .contains(v.id),
          )
          .toList();
      String permissionName(NamedOption v) => devin
          ? s.devinPermissionName(v.id)
          : antigravity
          ? s.antigravityPermissionName(v.id)
          : v.name;
      // A preset DSH could not load cannot be chosen.
      final presets = (options?.agentPresets ?? const <AgentPreset>[])
          .where((v) => v.broken == null)
          .toList();
      final defaultPreset = presets.where((v) => v.isDefault).firstOrNull?.id;
      final summary = [
        if (model != null)
          options?.models.where((v) => v.id == model).firstOrNull?.name ??
              model!,
        if (effort != null) s.effortLabel(effort!),
        if (permission != null)
          permissions
                  .where((v) => v.id == permission)
                  .map(permissionName)
                  .firstOrNull ??
              permission!,
      ];
      return AppSheetPage(
        title: s.newSession,
        actions: [
          LiquidGlassAction(
            id: 'create-cancel',
            label: s.cancel,
            onPressed: () => Navigator.pop(context),
          ),
          LiquidGlassAction(
            id: 'create-submit',
            label: s.start,
            onPressed: !available || chosenWorkspace == null
                ? null
                : () => Navigator.pop(
                    context,
                    _NewConversation(
                      agent: agent,
                      workspace: chosenWorkspace,
                      message: message.text,
                      model: model,
                      effort: effort,
                      permission: permission,
                      preset: preset == defaultPreset ? null : preset,
                      images: List.unmodifiable(images),
                    ),
                  ),
          ),
        ],
        children: [
          AppGroup(
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 52),
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 14, 8),
                  child: Row(
                    children: [
                      Text(
                        s.computer,
                        style: AppText.rowTitle.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          widget.computer?.name ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: AppText.rowTitle.copyWith(
                            fontWeight: FontWeight.w400,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        Icons.lock_outline,
                        size: AppIconSize.tiny,
                        color: colors.textTertiary,
                      ),
                    ],
                  ),
                ),
              ),
              AppPickerRow<String>(
                key: ValueKey('create-workspace:$agent'),
                label: s.workspace,
                value: chosenWorkspace,
                choices: {for (final v in workspaces) v.id: v.name},
                onChanged: available
                    ? (v) => setState(() => workspace = v)
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            s.agent,
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: 8),
          LiquidGlassSegmentedControl<String>(
            key: const ValueKey('create-agent'),
            segments: [
              for (final name in _agents)
                LiquidGlassSegment(value: name, label: agentName(name)),
            ],
            selected: agent,
            onChanged: _choose,
          ),
          // As on DSH's new-session screen, the preset is chosen with the
          // session; it cannot change once the session starts.
          if (agent == 'deepseek-harness' &&
              available &&
              presets.isNotEmpty) ...[
            const SizedBox(height: 14),
            AppGroup(
              children: [
                AppPickerRow<String>(
                  key: const ValueKey('create-agent-preset'),
                  label: s.agentPreset,
                  value: preset ?? defaultPreset ?? presets.first.id,
                  choices: {
                    for (final v in presets) v.id: s.agentPresetName(v),
                  },
                  onChanged: (v) => setState(() => preset = v),
                ),
              ],
            ),
          ],
          if (reading)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            )
          else if (failed)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: ErrorNotice(
                snapshot.error!,
                retry: () => setState(() => _options.remove(agent)),
              ),
            )
          else if (!available)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _createUnavailable(
                  s,
                  agent,
                  unknownAgent ? null : options?.reason,
                ),
                style: AppText.rowSubtitle.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
          const SizedBox(height: 14),
          Text(
            s.firstMessage,
            style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
          ),
          const SizedBox(height: 8),
          Material(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const ValueKey('create-message'),
                    controller: message,
                    minLines: 3,
                    maxLines: 6,
                    maxLength: 16000,
                    decoration: InputDecoration(
                      hintText: s.firstMessageHint,
                      counterText: '',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                  // Devin and Antigravity take text only here; no attachments.
                  if (widget.host.access?.device?.attachments == true &&
                      !_promptAtCreate(agent))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: _ChosenImages(
                        images: images,
                        compressed: images.any(compressed.contains),
                        onAdd: images.length < _maxImages ? _addImages : null,
                        onRemove: (image) => setState(() {
                          images.remove(image);
                          compressed.remove(image);
                        }),
                      ),
                    ),
                  if (summary.isNotEmpty)
                    Text(
                      summary.join(' · '),
                      textAlign: TextAlign.end,
                      style: AppText.meta.copyWith(color: colors.textTertiary),
                    ),
                ],
              ),
            ),
          ),
          // Codex always takes a model; another agent only shows what the
          // computer offers to choose (DeepSeek Harness offers nothing here).
          if (agent == 'codex' ||
              (options?.models.isNotEmpty ?? false) ||
              permissions.isNotEmpty) ...[
            const SizedBox(height: 14),
            AppGroup(
              children: [
                SettingsRow(
                  key: const ValueKey('create-advanced'),
                  icon: Icons.tune,
                  label: s.advancedSettings,
                  value: summary.isEmpty ? s.inherit : summary.join(' · '),
                  chevron: true,
                  onTap: available
                      ? () => setState(() => advanced = !advanced)
                      : null,
                ),
                if (advanced && available) ...[
                  AppPickerRow<String>(
                    label: s.model,
                    value: model ?? '',
                    choices: {
                      '': s.inherit,
                      for (final v in options!.models) v.id: v.name,
                    },
                    onChanged: (v) => setState(() {
                      model = v.isEmpty ? null : v;
                      effort = null;
                    }),
                  ),
                  if (efforts.isNotEmpty)
                    AppPickerRow<String>(
                      key: ValueKey('create-effort:$model'),
                      label: s.effort,
                      value: effort ?? '',
                      choices: {
                        '': s.inherit,
                        for (final v in efforts) v: s.effortLabel(v),
                      },
                      onChanged: (v) =>
                          setState(() => effort = v.isEmpty ? null : v),
                    ),
                  if (permissions.isNotEmpty)
                    AppPickerRow<String>(
                      label: s.permission,
                      value: permission ?? '',
                      choices: {
                        '': s.inherit,
                        for (final v in permissions) v.id: permissionName(v),
                      },
                      onChanged: (v) =>
                          setState(() => permission = v.isEmpty ? null : v),
                    ),
                ],
              ],
            ),
          ],
          const SizedBox(height: 8),
        ],
      );
    },
  );
}

/// The images chosen for a new conversation's first message, each removable,
/// and the button that adds more.
class _ChosenImages extends StatelessWidget {
  const _ChosenImages({
    required this.images,
    required this.compressed,
    required this.onAdd,
    required this.onRemove,
  });

  final List<XFile> images;

  /// Some of [images] were large and are sent scaled down.
  final bool compressed;
  final void Function(BuildContext anchor)? onAdd;
  final ValueChanged<XFile> onRemove;

  static const _size = 56.0;

  @override
  Widget build(BuildContext context) {
    if (!compressed) return _strip(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _strip(context),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            context.strings.largePhotosCompressed,
            key: const ValueKey('create-images-compressed'),
            style: AppText.meta.copyWith(
              color: AppColors.of(context).textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _strip(BuildContext context) {
    final s = context.strings;
    final colors = AppColors.of(context);
    final radius = BorderRadius.circular(AppRadius.sm + 4);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final image in images)
          SizedBox.square(
            dimension: _size,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ClipRRect(
                    borderRadius: radius,
                    child: FutureBuilder(
                      future: image.readAsBytes(),
                      builder: (context, snapshot) => snapshot.data == null
                          ? ColoredBox(color: colors.surface2)
                          : Image.memory(
                              snapshot.data!,
                              fit: BoxFit.cover,
                              cacheWidth:
                                  (_size *
                                          MediaQuery.devicePixelRatioOf(
                                            context,
                                          ))
                                      .round(),
                              errorBuilder: (_, _, _) =>
                                  const Icon(Icons.broken_image_outlined),
                            ),
                    ),
                  ),
                ),
                Positioned(
                  top: 2,
                  right: 2,
                  child: Semantics(
                    button: true,
                    label: s.removeImage(image.name),
                    excludeSemantics: true,
                    child: GestureDetector(
                      key: ValueKey('create-remove-${image.name}'),
                      onTap: () => onRemove(image),
                      child: Container(
                        decoration: const BoxDecoration(
                          color: Colors.black54,
                          shape: BoxShape.circle,
                        ),
                        padding: const EdgeInsets.all(3),
                        child: const Icon(
                          Icons.close,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        Builder(
          builder: (anchor) => Semantics(
            button: true,
            label: s.addImages,
            excludeSemantics: true,
            child: Material(
              color: colors.surface2,
              borderRadius: radius,
              child: InkWell(
                key: const ValueKey('create-add-images'),
                borderRadius: radius,
                onTap: onAdd == null ? null : () => onAdd!(anchor),
                child: SizedBox.square(
                  dimension: _size,
                  child: Icon(
                    Icons.add_photo_alternate_outlined,
                    color: onAdd == null
                        ? colors.textTertiary
                        : colors.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
