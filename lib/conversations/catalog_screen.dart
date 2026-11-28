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
import '../ui/adaptive_layout.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/fold_transition.dart';
import '../ui/form_fields.dart' show InlineNotice;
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
import 'policy_labels.dart';
import 'session_activity.dart';
import 'session_row_menu.dart';

/// The conversations of the current computer: active or archived, by
/// agent, grouped by workspace with a way into each workspace's files.
/// Searching lives on the tab bar.
class CatalogScreen extends ConsumerStatefulWidget {
  const CatalogScreen({super.key, this.sidebarPath, this.selectedSessionId});

  final String? sidebarPath;
  final String? selectedSessionId;
  @override
  ConsumerState<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends ConsumerState<CatalogScreen>
    with WidgetsBindingObserver, ComputerConnectionFlow<CatalogScreen> {
  @override
  String get flowPath => widget.sidebarPath ?? '/sessions';

  String agent = '', archive = 'active';
  bool creating = false;
  int _rowErrorGeneration = -1;
  final Map<String, ({String message, VoidCallback? onRetry})> _rowErrors = {};

  void _setRowError(
    String sessionId,
    int generation,
    String? message, {
    VoidCallback? onRetry,
  }) {
    if (!mounted) return;
    setState(() {
      _rowErrorGeneration = generation;
      if (message == null) {
        _rowErrors.remove(sessionId);
      } else {
        _rowErrors[sessionId] = (message: message, onRetry: onRetry);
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
    // Show everything when a filter hides the conversations. Healthy empty
    // catalogs have no manual refresh button (U49); pull-to-refresh remains.
    return EmptyState(
      icon: Icons.chat_bubble_outline,
      title: hasConversations ? null : s.noSessionsTitle,
      message: hasConversations ? s.noFilterResults : null,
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
          : null,
    );
  }

  Widget _header(HostRepository host, {LiquidGlassAction? foldAll}) {
    final s = context.strings;
    return AppLargeTitle(
      archive == 'archived' ? s.archived : s.sessions,
      showSidebar: widget.sidebarPath == null,
      actions: [
        ?foldAll,
        if (host.current != null)
          LiquidGlassAction(
            id: 'catalog-create',
            icon: Icons.add,
            sfSymbol: 'plus',
            label: s.newSession,
            onPressed: !creating && canCreateConversation(host)
                ? _create
                : null,
          ),
      ],
    );
  }

  Future<void> _create() => createConversation(
    context,
    ref.read(hostProvider),
    onCreating: (value) {
      if (mounted) setState(() => creating = value);
    },
  );

  void _open(SessionSummary item) {
    final location = '/conversation/${Uri.encodeComponent(item.id)}';
    if (widget.sidebarPath != null) {
      SidebarScope.of(context)?.dismissOverlay();
      if (widget.selectedSessionId == item.id) return;
      if (widget.selectedSessionId != null && context.canPop()) {
        context.pushReplacement(location, extra: item);
        return;
      }
    }
    context.push(location, extra: item);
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
          Expanded(
            child: host.restoringSelection || host.busy
                ? const DelayedSpinner()
                : host.current != null
                ? ListView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.gutter,
                    ),
                    children: [currentComputerSection(host)],
                  )
                : EmptyState(
                    icon: Icons.computer,
                    message: s.selectComputer,
                    action: LiquidGlassButton(
                      prominent: true,
                      icon: Icons.computer,
                      sfSymbol: 'desktopcomputer',
                      onPressed: () => context.go('/inbox'),
                      label: s.home,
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
    final anyOpen = groups.any(unfolded);
    final foldAll = groups.isEmpty
        ? null
        : LiquidGlassAction(
            id: 'catalog-fold-all',
            icon: anyOpen ? Icons.unfold_less : Icons.unfold_more,
            sfSymbol: anyOpen
                ? 'rectangle.compress.vertical'
                : 'rectangle.expand.vertical',
            label: anyOpen ? s.collapseAll : s.expandAll,
            onPressed: computer == null
                ? null
                : () => folds.setFoldedAll(computer, [
                    for (final group in groups) group.id,
                  ], anyOpen),
          );
    return RefreshIndicator(
      onRefresh: () => _refreshCatalog(host),
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _header(host, foldAll: foldAll)),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            sliver: SliverList.list(
              children: [
                if (creating)
                  const DelayedSpinner(
                    padding: EdgeInsets.symmetric(vertical: 8),
                  ),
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
                // 缓存目录在新读到的目录替换它之前，照旧注明更新时间。
                if ((host.catalogIsStale || host.catalogIsCached) &&
                    host.catalogFetchedAt != null)
                  Text(
                    s.cachedCatalogUpdated(
                      displayTime(
                        context,
                        host.catalogFetchedAt!.toIso8601String(),
                      ),
                    ),
                    key: const ValueKey('catalog-cached'),
                    style: AppText.meta.copyWith(
                      color: AppColors.of(context).textSecondary,
                    ),
                  )
                else if (live)
                  ConnectionRouteLabel(host: host),
                const SizedBox(height: 12),
                _CatalogFilters(
                  archive: archive,
                  onArchive: (value) => setState(() => archive = value),
                  agent: agent,
                  onAgent: (value) => setState(() => agent = value),
                  agents: agents,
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
                          selected: widget.selectedSessionId == item.id,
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
                          pinnedLabel: item.pinned == true
                              ? s.pinnedSession
                              : null,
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
                          errorText: _rowErrorGeneration == host.generation
                              ? _rowErrors[item.id]?.message
                              : null,
                          onRetry: _rowErrorGeneration == host.generation
                              ? _rowErrors[item.id]?.onRetry
                              : null,
                          trailing: SessionRowMenu(
                            session: item,
                            host: host,
                            onStatusError: (message, {onRetry}) => _setRowError(
                              item.id,
                              host.generation,
                              message,
                              onRetry: onRetry,
                            ),
                          ),
                          onTap: item.readable ? () => _open(item) : null,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 120)),
        ],
      ),
    );
  }
}

/// Workspace folding stays on the header; the active and archived scopes
/// remain at the top of the directory alongside the Agent filter.
class _CatalogFilters extends StatelessWidget {
  const _CatalogFilters({
    required this.archive,
    required this.onArchive,
    required this.agent,
    required this.onAgent,
    required this.agents,
  });

  final String archive, agent;
  final ValueChanged<String> onArchive, onAgent;
  final List<String> agents;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final scopes = LiquidGlassSegmentedControl<String>(
      key: const ValueKey('catalog-archive'),
      segments: [
        LiquidGlassSegment(value: 'active', label: s.active),
        LiquidGlassSegment(value: 'archived', label: s.archived),
      ],
      selected: archive,
      onChanged: onArchive,
    );
    if (agents.isEmpty) return scopes;
    final filter = LiquidGlassMenuButton<String>(
      key: const ValueKey('catalog-agent'),
      id: 'catalog-agent',
      label: agent.isEmpty ? s.allAgents : agentName(agent),
      icon: Icons.filter_list,
      sfSymbol: 'line.3.horizontal.decrease',
      semanticLabel: s.filterConversations,
      menuIndicator: true,
      onSelected: onAgent,
      items: [
        for (final name in ['', ...agents])
          LiquidGlassMenuItem<String>(
            value: name,
            label: name.isEmpty ? s.allAgents : agentName(name),
            selected: agent == name,
          ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final roomy =
            constraints.maxWidth >= 330 &&
            MediaQuery.textScalerOf(context).scale(1) <= 1.3;
        return roomy
            ? Row(
                children: [
                  Expanded(child: scopes),
                  const SizedBox(width: 8),
                  filter,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  scopes,
                  const SizedBox(height: 8),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: filter,
                  ),
                ],
              );
      },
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
    this.policyId,
    required this.withFirstMessage,
    this.preset,
    this.images = const [],
  });
  final String agent, workspace, message;
  final String? model, effort, permission, policyId;
  final bool withFirstMessage;

  /// Sent with [message] once the conversation exists.
  final List<XFile> images;

  /// A DeepSeek Harness Agent preset other than DSH's default.
  final String? preset;
}

/// A new conversation: the computer, the workspace, the agent and an
/// optional first message, with the model, effort and permission under
/// "Advanced settings". The agent's options are read when it is chosen.
/// The normal Create action, shared by the catalog and the home quick starts.
bool canCreateConversation(HostRepository host) =>
    host.client?.supportsControl == true &&
    host.access?.approved == true &&
    host.access?.experimentalEnabled == true &&
    host.access?.device?.manage == true &&
    !host.catalogIsStale &&
    !host.catalogIsCached &&
    host.routeState != ConnectionRouteState.recovering &&
    !host.busy &&
    host.pending.isEmpty;

/// Opens the same form from either page. The Agent and workspace are defaults
/// and are checked against the options read from the selected computer.
Future<void> createConversation(
  BuildContext context,
  HostRepository host, {
  String? agent,
  String? workspaceId,
  ValueChanged<bool>? onCreating,
}) async {
  final client = host.client;
  if (client == null || !canCreateConversation(host)) return;
  final epoch = host.generation;
  final boot = host.access?.bootId, device = host.access?.device?.id;
  bool owns() =>
      context.mounted &&
      host.generation == epoch &&
      identical(client, host.client) &&
      host.access?.bootId == boot &&
      host.access?.device?.id == device;
  final created = await showAppSheet<(_NewConversation, String)>(
    context,
    title: context.strings.newSession,
    dismissible: false,
    builder: (_) => _CreateSheet(
      client: client,
      computer: host.current,
      host: host,
      initialAgent: agent,
      initialWorkspace: workspaceId,
      create: (values) async {
        if (!owns() || !canCreateConversation(host)) {
          throw const ApiException('operation_unavailable');
        }
        final full = host.access?.device?.accessMode == 'full';
        if (!full &&
            _requiresFullAccess(
              values.agent,
              values.policyId,
              values.permission,
            )) {
          throw const ApiException('permission_denied');
        }
        final result = await client.managedAction(
          'create',
          agent: values.agent,
          workspaceId: values.workspace,
          model: values.model,
          effort: values.effort,
          permissionMode: values.permission,
          policyId: values.policyId,
          agentPreset: values.preset,
          prompt: values.withFirstMessage ? values.message.trim() : null,
        );
        if (!owns()) throw const ApiException('connection_closed');
        if (!result.accepted || result.sessionId == null) {
          throw const ApiException(
            'outcome_unconfirmed',
            controlOutcome: 'unknown',
          );
        }
        if (values.agent != 'codex' &&
            values.policyId != null &&
            result.policyId != values.policyId) {
          throw const ApiException('create-permission-unconfirmed');
        }
        return result.sessionId!;
      },
    ),
  );
  if (!context.mounted || created == null || !owns()) return;
  final (values, sessionId) = created;
  onCreating?.call(true);
  try {
    await perform(context, host.refresh);
    if (!context.mounted || !owns()) return;
    final session =
        host.catalog?.sessions
            .where((session) => session.id == sessionId)
            .firstOrNull ??
        SessionSummary.fromJson({
          'id': sessionId,
          'workspace_id': values.workspace,
          'agent': values.agent,
          'title': context.strings.newSession,
          'availability': 'readable',
        });
    final message = values.message.trim();
    context.push(
      '/conversation/${Uri.encodeComponent(session.id)}',
      extra: values.withFirstMessage || message.isEmpty && values.images.isEmpty
          ? session
          : ConversationLaunch(
              session,
              firstMessage: message,
              firstImages: values.images,
            ),
    );
  } finally {
    if (context.mounted && owns()) {
      await perform(context, host.refreshPending);
    }
    if (context.mounted) onCreating?.call(false);
  }
}

class _CreateSheet extends StatefulWidget {
  const _CreateSheet({
    required this.client,
    required this.computer,
    required this.host,
    this.initialAgent,
    this.initialWorkspace,
    required this.create,
  });
  final AgentKibClient client;
  final SavedHost? computer;
  final Future<String> Function(_NewConversation) create;
  final String? initialAgent, initialWorkspace;

  /// Holds the options read last time, shown while they are read again.
  final HostRepository host;
  @override
  State<_CreateSheet> createState() => _CreateSheetState();
}

/// Agents that start a session with its first message, sent once with it.
bool _promptAtCreate(String agent) =>
    agent == 'devin' || agent == 'antigravity';

bool _requiresFullAccess(String agent, String? policy, String? mode) =>
    policy != null &&
        (agent != 'codex' || policy != 'workspace-write-on-request') ||
    agent == 'devin' && const {'smart', 'dangerous'}.contains(mode) ||
    agent == 'antigravity' && mode == 'auto';

const _permissionFailures = {
  'create-permission-unconfirmed',
  'dsh-create-permission-selection-unsupported',
  'dsh-create-permission-not-applied',
  'invalid-policy',
  'unsupported_policy',
  'unsupported_permission_mode',
};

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
  late String agent = _agents.contains(widget.initialAgent)
      ? widget.initialAgent!
      : _agents.first;
  late String? workspace = widget.initialWorkspace;
  String? model, effort, permission, preset;
  bool advanced = false, submitting = false, outcomeUnknown = false;
  Object? submitError;
  final message = TextEditingController();
  final _options = <(String, String?), Future<ManagedOptions>>{};

  Future<ManagedOptions> _load(String agent, [String? workspaceId]) =>
      _options.putIfAbsent((agent, workspaceId), () async {
        final value = await widget.client.managedOptions(
          agent: agent,
          workspaceId: workspaceId,
        );
        if (workspaceId == null &&
            identical(widget.host.client, widget.client)) {
          widget.host.rememberManagedOptions(agent, value);
        }
        return value;
      });

  Future<void> _submit(_NewConversation values) async {
    if (submitting || outcomeUnknown) return;
    setState(() {
      submitting = true;
      submitError = null;
    });
    try {
      final id = await widget.create(values);
      if (mounted) Navigator.pop(context, (values, id));
    } catch (error) {
      if (!mounted) return;
      if (error case ApiException e) {
        outcomeUnknown = e.outcomeUnknown;
        if (_permissionFailures.contains(e.code)) {
          _options.remove((values.agent, null));
          _options.remove((values.agent, values.workspace));
        }
      }
      setState(() => submitError = error);
    } finally {
      if (mounted) setState(() => submitting = false);
      if (identical(widget.client, widget.host.client)) {
        widget.host.refreshPending().ignore();
      }
    }
  }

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
    final selectedAgent = agent;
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
    if (!mounted || selectedAgent != agent || choice == null) return;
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
    if (!mounted ||
        selectedAgent != agent ||
        picked == null ||
        picked.isEmpty) {
      return;
    }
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
    submitError = null;
  });

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.host,
    builder: (context, _) => _agentOptions(context),
  );

  Widget _agentOptions(BuildContext context) => FutureBuilder<ManagedOptions>(
    // One builder per agent: a switch never shows the other agent's options.
    key: ValueKey(agent),
    future: _load(agent),
    builder: (context, snapshot) {
      final bootstrap =
          snapshot.data ?? widget.host.cachedManagedOptions(agent);
      final workspaces = bootstrap?.workspaces ?? const <WorkspaceSummary>[];
      final chosenWorkspace = workspaces.any((item) => item.id == workspace)
          ? workspace
          : workspaces.length == 1
          ? workspaces.first.id
          : null;
      if (bootstrap?.create?.workspaceScoped == true &&
          chosenWorkspace != null) {
        return FutureBuilder<ManagedOptions>(
          key: ValueKey((agent, chosenWorkspace)),
          future: _load(agent, chosenWorkspace),
          builder: (context, scoped) => _form(
            context,
            scoped,
            workspaces,
            chosenWorkspace,
            optionsWorkspace: chosenWorkspace,
          ),
        );
      }
      return _form(
        context,
        snapshot,
        workspaces,
        chosenWorkspace,
        fallback: bootstrap?.create?.workspaceScoped == true ? null : bootstrap,
        chooseWorkspaceFirst: bootstrap?.create?.workspaceScoped == true,
      );
    },
  );

  Widget _form(
    BuildContext context,
    AsyncSnapshot<ManagedOptions> snapshot,
    List<WorkspaceSummary> workspaces,
    String? chosenWorkspace, {
    ManagedOptions? fallback,
    String? optionsWorkspace,
    bool chooseWorkspaceFirst = false,
  }) {
    final s = context.strings, colors = AppColors.of(context);
    final options = snapshot.data ?? fallback;
    final reading = snapshot.connectionState != ConnectionState.done;
    final failed =
        snapshot.hasError &&
        !(snapshot.error is ApiException &&
            (snapshot.error! as ApiException).code == 'invalid_agent');
    final canChoose =
        !submitting &&
        !outcomeUnknown &&
        identical(widget.client, widget.host.client) &&
        canCreateConversation(widget.host);
    final available =
        canChoose &&
        !reading &&
        !failed &&
        !chooseWorkspaceFirst &&
        options?.available == true;
    final withFirstMessage =
        options?.create?.withFirstMessage ?? _promptAtCreate(agent);
    final canAttachImages =
        widget.host.access?.device?.attachments == true &&
        options?.create?.attachments == true &&
        !withFirstMessage;
    final efforts =
        options?.models.where((v) => v.id == model).firstOrNull?.efforts ??
        const <String>[];
    final devin = agent == 'devin';
    final antigravity = agent == 'antigravity';
    final policy = options?.policies.isNotEmpty == true;
    final fullAccess = widget.host.access?.device?.accessMode == 'full';
    final permissions = options?.create?.permissionPicker == false
        ? const <NamedOption>[]
        : (policy
                  ? options!.policies
                  : options?.permissionModes ?? const <NamedOption>[])
              .where((v) {
                if (policy) {
                  return agent != 'codex' ||
                      const {
                        'workspace-write-on-request',
                        'workspace-write-auto-review',
                        'full-access-on-request',
                      }.contains(v.id);
                }
                return (devin
                        ? _devinPermissions
                        : antigravity
                        ? _antigravityPermissions
                        : const ['default', 'plan', 'acceptEdits'])
                    .contains(v.id);
              })
              .where(
                (v) =>
                    fullAccess ||
                    !_requiresFullAccess(
                      agent,
                      policy ? v.id : null,
                      policy ? null : v.id,
                    ),
              )
              .toList();
    final permissionValid =
        permission == null || permissions.any((v) => v.id == permission);
    String permissionName(NamedOption v) => policy
        ? policyLabel(v.id, Localizations.localeOf(context))?.name ?? v.name
        : devin
        ? s.devinPermissionName(v.id)
        : antigravity
        ? s.antigravityPermissionName(v.id)
        : v.name;
    final canChooseModel =
        available &&
        options?.create?.modelPicker != false &&
        options?.models.isNotEmpty == true;
    // A preset DSH could not load cannot be chosen.
    final presets = (options?.agentPresets ?? const <AgentPreset>[])
        .where((v) => v.broken == null)
        .toList();
    final defaultPreset = presets.where((v) => v.isDefault).firstOrNull?.id;
    final summary = [
      if (model != null)
        options?.models.where((v) => v.id == model).firstOrNull?.name ?? model!,
      if (effort != null) s.effortLabel(effort!),
      if (permission != null)
        permissions
                .where((v) => v.id == permission)
                .map(permissionName)
                .firstOrNull ??
            permission!,
    ];
    return PopScope(
      canPop: !submitting,
      child: AppSheetPage(
        title: s.newSession,
        actions: [
          LiquidGlassAction(
            id: 'create-cancel',
            label: s.cancel,
            onPressed: submitting ? null : () => Navigator.pop(context),
          ),
          LiquidGlassAction(
            id: 'create-submit',
            label: s.start,
            onPressed:
                !available ||
                    chosenWorkspace == null ||
                    !permissionValid ||
                    (!canAttachImages && images.isNotEmpty) ||
                    (withFirstMessage && message.text.trim().isEmpty)
                ? null
                : () => _submit(
                    _NewConversation(
                      agent: agent,
                      workspace: chosenWorkspace,
                      message: message.text,
                      model: model,
                      effort: effort,
                      permission: policy ? null : permission,
                      policyId: policy ? permission : null,
                      withFirstMessage: withFirstMessage,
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
                onChanged: canChoose && workspaces.isNotEmpty
                    ? (v) => setState(() {
                        workspace = v;
                        model = effort = preset = null;
                        submitError = null;
                      })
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
          Wrap(
            key: const ValueKey('create-agent'),
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final name in _agents)
                LiquidGlassButton(
                  key: ValueKey('create-agent:$name'),
                  id: 'create-agent:$name',
                  label: agentName(name),
                  prominent: name == agent,
                  onPressed: canChoose
                      ? () {
                          if (name != agent) _choose(name);
                        }
                      : null,
                ),
            ],
          ),
          const SizedBox(height: 12),
          AppGroup(
            children: [
              AppPickerRow<String>(
                key: const ValueKey('create-permission'),
                icon: Icons.shield_outlined,
                label: s.permission,
                value: permission ?? '',
                choices: {
                  '': s.inherit,
                  for (final v in permissions) v.id: permissionName(v),
                },
                onChanged:
                    available && (permissions.isNotEmpty || permission != null)
                    ? (value) => setState(() {
                        permission = value.isEmpty ? null : value;
                        submitError = null;
                      })
                    : null,
              ),
            ],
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
            const DelayedSpinner(padding: EdgeInsets.only(top: 12))
          else if (failed)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: ErrorNotice(
                snapshot.error!,
                retry: () =>
                    setState(() => _options.remove((agent, optionsWorkspace))),
              ),
            ),
          if (outcomeUnknown)
            VerifyCard(
              key: const ValueKey('create-verify'),
              onVerify: identical(widget.host.client, widget.client)
                  ? () => perform(context, widget.host.reconcile)
                  : null,
            )
          else if (submitError case final error?)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: InlineNotice(
                icon: Icons.error_outline,
                text: s.errorText(error),
              ),
            ),
          if (submitting)
            const DelayedSpinner(padding: EdgeInsets.only(top: 12)),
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
                    enabled: canChoose,
                    onChanged: (_) => setState(() {}),
                    minLines: 3,
                    maxLines: 6,
                    maxLength: 16000,
                    decoration: InputDecoration(
                      hintText: withFirstMessage ? null : s.firstMessageHint,
                      counterText: '',
                      filled: false,
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: _ChosenImages(
                      images: images,
                      compressed: images.any(compressed.contains),
                      onAdd:
                          available &&
                              canAttachImages &&
                              images.length < _maxImages
                          ? _addImages
                          : null,
                      onRemove: submitting
                          ? null
                          : (image) => setState(() {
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
              options?.create?.modelPicker == true ||
              (options?.models.isNotEmpty ?? false)) ...[
            const SizedBox(height: 14),
            AppGroup(
              children: [
                SettingsRow(
                  key: const ValueKey('create-advanced'),
                  icon: Icons.tune,
                  label: s.advancedSettings,
                  value: summary.isEmpty ? s.inherit : summary.join(' · '),
                  chevron: true,
                  onTap: canChooseModel
                      ? () => setState(() => advanced = !advanced)
                      : null,
                ),
                if (advanced && canChooseModel) ...[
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
                ],
              ],
            ),
          ],
          const SizedBox(height: 8),
        ],
      ),
    );
  }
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
  final ValueChanged<XFile>? onRemove;

  static const _size = 56.0;

  @override
  Widget build(BuildContext context) => _strip(context);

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
                      onTap: onRemove == null ? null : () => onRemove!(image),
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
