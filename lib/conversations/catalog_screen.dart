import 'dart:math' as math;

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../account/computer_names.dart';
import '../core/strings.dart';
import '../core/providers.dart';
import '../core/reason_codes.dart';
import '../hosts/computer_switcher_sheet.dart';
import '../hosts/connection_flow.dart';
import '../hosts/host_repository.dart';
import '../inbox/inbox_controller.dart';
import '../ui/adaptive_layout.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/fold_transition.dart';
import '../ui/session_row.dart';
import '../ui/tokens.dart';
import '../ui/agent_identity.dart';
import 'catalog_folds.dart';
import 'catalog_overflow.dart';
import 'delegation.dart';
import 'new_conversation_screen.dart';
import 'read_state_repository.dart';
import 'session_activity.dart';
import 'session_row_menu.dart';

export 'new_conversation_screen.dart'
    show canCreateConversation, createConversation;

typedef _CatalogSourceNotice = ({String message, ReasonActionKind? action});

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
  final Map<String, GlobalKey<SessionRowMenuState>> _menuKeys = {};
  final GlobalKey _headerActionsKey = GlobalKey();

  GlobalKey<SessionRowMenuState> _menuKey(String sessionId) =>
      _menuKeys.putIfAbsent(sessionId, GlobalKey<SessionRowMenuState>.new);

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
    // Keep the existing entries while HostRepository retries the read.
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

  Widget _catalogReadNotice(HostRepository host) {
    final error = host.catalogReadError!;
    return ErrorNotice(
      error,
      key: const ValueKey('catalog-read-failed'),
      message: error is ApiException && error.code == 'response_too_large'
          ? resolveReasonCode(
              error,
              Localizations.localeOf(context),
              scope: ReasonScope.catalog,
            ).phrase
          : context.strings.catalogNotUpdated,
      retry: host.busy ? null : () => _refreshCatalog(host),
    );
  }

  ({Map<String, _CatalogSourceNotice> byAgent, bool hasCoverageGap})
  _catalogSourceNotices(HostRepository host, ConversationCatalog catalog) {
    if (!_canUseComputer(host) ||
        host.catalogIsCached ||
        host.catalogReadError != null) {
      return (byAgent: const {}, hasCoverageGap: false);
    }
    final disabled = host.access?.disabledProviderIds ?? const <String>{};
    final attributed = <(String, String)>{};
    final reasonsByAgent = <String, Set<String>>{};
    final issues = catalog.sourceIssues;
    for (final issue in issues) {
      if (issue.agent.isEmpty || disabled.contains(issue.agent)) continue;
      attributed.add((issue.workspaceId, issue.agent));
      (reasonsByAgent[issue.agent] ??= {}).addAll(issue.reasons);
    }

    // The host scopes both fields to the pairing. Match the workspace as well
    // as the provider so a known failure cannot hide a separate coverage gap.
    // An empty scope without source issues still reports an unscoped gap.
    final scope = catalog.json['incompleteSources'];
    final hasCoverageGap =
        catalog.complete == false &&
        (scope is! List ||
            (scope.isEmpty && issues.isEmpty) ||
            catalog.incompleteSources.any(
              (source) =>
                  !disabled.contains(source.agent) &&
                  !attributed.contains((source.workspaceId, source.agent)) &&
                  (!source.progressOnly || !host.hasUsableCatalog),
            ));
    final locale = Localizations.localeOf(context);
    final fallback = resolveReasonCode(
      'source-unavailable',
      locale,
      scope: ReasonScope.catalog,
    ).phrase;
    final byAgent = <String, _CatalogSourceNotice>{};
    for (final MapEntry(key: name, value: codes) in reasonsByAgent.entries) {
      final messages = <String>{};
      ReasonActionKind? action;
      for (final code in codes) {
        final reason = resolveReasonCode(
          code,
          locale,
          scope: ReasonScope.catalog,
        );
        messages.add(reason.recognized ? reason.phrase : fallback);
        if (reason.action == ReasonActionKind.retry ||
            reason.action == ReasonActionKind.refresh) {
          action ??= reason.action;
        }
      }
      byAgent[name] = (message: messages.join(' · '), action: action);
    }
    return (byAgent: byAgent, hasCoverageGap: hasCoverageGap);
  }

  Widget _catalogCoverageNotice(HostRepository host) => ErrorNotice(
    'source-partial',
    key: const ValueKey('catalog-source-issues'),
    message: resolveReasonCode(
      'source-partial',
      Localizations.localeOf(context),
      scope: ReasonScope.catalog,
    ).phrase,
    retry: host.busy ? null : () => _refreshCatalog(host),
  );

  Widget _catalogSourceNotice(
    HostRepository host,
    _CatalogSourceNotice notice,
  ) {
    final action = notice.action;
    return ErrorNotice(
      'source-unavailable',
      key: ValueKey('catalog-source-issue:$agent'),
      message: notice.message,
      actionLabel: action == null
          ? null
          : reasonActionLabel(action, context.strings),
      retry: action == null || host.busy ? null : () => _refreshCatalog(host),
    );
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

  Future<void> _switchComputer(HostRepository host) async {
    final choice = await showComputerSwitcher(
      context,
      host: host,
      account: ref.read(accountProvider),
    );
    if (choice != null && mounted) handleComputerChoice(choice);
  }

  Future<void> _pickAgent(
    List<String> agents,
    Map<String, _CatalogSourceNotice> sourceNotices,
  ) async {
    final s = context.strings;
    final chosen = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: _headerActionsKey.currentContext ?? context,
      semanticLabel: s.filterConversations,
      fitContent: true,
      items: [
        for (final name in ['', ...agents])
          LiquidGlassMenuItem<String>(
            value: name,
            label: name.isEmpty ? s.allAgents : agentName(name),
            subtitle: sourceNotices[name]?.message,
            selected: agent == name,
          ),
      ],
    );
    if (chosen != null &&
        mounted &&
        ref.read(hostProvider).access?.disabledProviderIds.contains(chosen) !=
            true) {
      setState(() => agent = chosen);
    }
  }

  Widget _header(
    HostRepository host, {
    required bool live,
    List<String> agents = const [],
    Map<String, _CatalogSourceNotice> sourceNotices = const {},
    LiquidGlassAction? foldAll,
  }) {
    final s = context.strings;
    final current = host.current;
    final hasComputers = current != null || host.saved.isNotEmpty;
    final computerLabel = current != null
        ? context.computerName(current)
        : (hasComputers ? s.noComputer : null);
    final showCached =
        host.catalogReadError == null &&
        (host.catalogIsStale || host.catalogIsCached) &&
        host.catalogFetchedAt != null;
    final String? statusWord = showCached
        ? s.cachedCatalogUpdated(
            displayTime(context, host.catalogFetchedAt!.toIso8601String()),
          )
        // The same state word as Home; the route is on the computer's page.
        : live && current != null
        ? computerConnection(host).label(context)
        : null;
    final agentFilter =
        agents.isEmpty ||
            (agent.isEmpty &&
                sourceNotices.isEmpty &&
                host.access?.disabledProviderIds.isNotEmpty == true &&
                agents.length < 2)
        ? null
        : LiquidGlassAction(
            id: 'catalog-agent',
            icon: agent.isEmpty ? Icons.filter_list : Icons.filter_alt,
            sfSymbol: agent.isEmpty
                ? 'line.3.horizontal.decrease'
                : 'line.3.horizontal.decrease.circle.fill',
            label: agent.isEmpty ? s.allAgents : agentName(agent),
            onPressed: () => _pickAgent(agents, sourceNotices),
          );
    return AppLargeTitle(
      archive == 'archived' ? s.archived : s.sessions,
      subtitle: computerLabel,
      subtitleMeta: statusWord,
      subtitleMetaKey: showCached ? const ValueKey('catalog-cached') : null,
      subtitleKey: hasComputers
          ? const ValueKey('catalog-computer-subtitle')
          : null,
      onSubtitleTap: hasComputers ? () => _switchComputer(host) : null,
      showSidebar: widget.sidebarPath == null,
      actionsKey: _headerActionsKey,
      actions: [
        ?agentFilter,
        ?foldAll,
        if (host.current != null && !allSessionProvidersDisabled(host))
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
    agent: agent.isEmpty ? null : agent,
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
    final reading = ref.watch(readStateProvider);
    final waiting = ref.watch(inboxProvider).waitingSessionIds;
    navigateWhenApproved(host);
    if (host.access?.disabledProviderIds.contains(agent) == true) agent = '';
    if (allSessionProvidersDisabled(host)) {
      return Column(
        children: [
          _header(host, live: _canUseComputer(host)),
          Expanded(
            child: EmptyState(
              icon: Icons.power_settings_new,
              title: s.allAgentsDisabled,
            ),
          ),
        ],
      );
    }
    if (!host.hasCatalogSnapshot) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(host, live: false),
          Expanded(
            child: host.restoringSelection || host.busy
                ? const DelayedSpinner()
                : host.current != null
                ? ListView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.gutter,
                    ),
                    children: [
                      if (host.catalogReadError != null)
                        _catalogReadNotice(host)
                      else
                        currentComputerSection(host),
                    ],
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
    final catalog = host.catalog!;
    final sources = _catalogSourceNotices(host, catalog);
    // 删除成功后行被乐观地排除；刷新前不再出现在目录里。
    final visibleSessions = catalog.sessions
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
    final agents = {
      for (final item in visibleSessions)
        if (item.agent.isNotEmpty) item.agent,
      ...sources.byAgent.keys,
      if (agent.isNotEmpty) agent,
    }.toList()..sort();
    final workspaces = {
      for (final v in catalog.workspaces ?? <WorkspaceSummary>[]) v.id: v,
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
          host: host,
        ),
    };
    // Folded groups are remembered per computer; they start unfolded.
    final folds = ref.watch(catalogFoldsProvider);
    final expansion = ref.watch(catalogProjectExpansionProvider);
    final computer = host.current?.address;
    final expansionScope = computer ?? '';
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
          SliverToBoxAdapter(
            child: _header(
              host,
              live: live,
              agents: agents,
              sourceNotices: sources.byAgent,
              foldAll: foldAll,
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            sliver: SliverList.list(
              children: [
                if (creating)
                  const DelayedSpinner(
                    padding: EdgeInsets.symmetric(vertical: 8),
                  ),
                if (host.catalogReadError != null)
                  _catalogReadNotice(host)
                else if (sources.hasCoverageGap)
                  _catalogCoverageNotice(host),
                _CatalogFilters(
                  archive: archive,
                  onArchive: (value) => setState(() => archive = value),
                ),
                if (sources.byAgent[agent] case final notice?)
                  _catalogSourceNotice(host, notice),
              ],
            ),
          ),
          if (sessions.isEmpty && host.catalogReadError == null)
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
            () {
              final partition = partitionProjectSessions(
                group.sessions,
                retained: {?widget.selectedSessionId},
              );
              final showAll = expansion.isExpanded(expansionScope, group.id);
              final visibleRows = showAll ? group.sessions : partition.visible;
              final hiddenWaiting = showAll
                  ? 0
                  : partition.hidden
                        .where(
                          (item) =>
                              activities[item.id] == SessionActivity.waiting,
                        )
                        .length;
              final hiddenRunning = showAll
                  ? 0
                  : partition.hidden
                        .where((item) => activities[item.id]?.isRunning == true)
                        .length;
              return SliverMainAxisGroup(
                key: ValueKey('catalog-group-section:${group.id}'),
                slivers: [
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
                            .where(
                              (item) => activities[item.id]?.isRunning == true,
                            )
                            .length,
                        waiting: group.sessions
                            .where(
                              (item) =>
                                  activities[item.id] ==
                                  SessionActivity.waiting,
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
                            for (final item in visibleRows)
                              SessionRow(
                                key: ValueKey('session:${item.id}'),
                                selected: widget.selectedSessionId == item.id,
                                unread:
                                    live &&
                                    !host.catalogIsCached &&
                                    reading.state(item.id)?.unread == true,
                                unreadDotKey: ValueKey(
                                  'session-unread:${item.id}',
                                ),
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
                                worktreeDeleted:
                                    item.worktree?.status == 'deleted',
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
                                errorText:
                                    _rowErrorGeneration == host.generation
                                    ? _rowErrors[item.id]?.message
                                    : null,
                                onRetry: _rowErrorGeneration == host.generation
                                    ? _rowErrors[item.id]?.onRetry
                                    : null,
                                trailing: SessionRowMenu(
                                  key: _menuKey(item.id),
                                  session: item,
                                  host: host,
                                  onStatusError: (message, {onRetry}) =>
                                      _setRowError(
                                        item.id,
                                        host.generation,
                                        message,
                                        onRetry: onRetry,
                                      ),
                                ),
                                onLongPress: () =>
                                    _menuKey(item.id).currentState?.open(),
                                onTap: item.readable ? () => _open(item) : null,
                              ),
                            if (partition.hasOverflow)
                              ProjectSessionOverflowRow(
                                key: ValueKey('catalog-show-more:${group.id}'),
                                expanded: showAll,
                                waiting: hiddenWaiting,
                                running: hiddenRunning,
                                onToggle: () =>
                                    expansion.toggle(expansionScope, group.id),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              );
            }(),
          ],
          SliverToBoxAdapter(
            child: SizedBox(
              height: math.max(
                140.0,
                MediaQuery.paddingOf(context).bottom + 104.0,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Workspace folding and the Agent filter live in the top header; the
/// active/archived scope switcher stays cleanly below it.
class _CatalogFilters extends StatelessWidget {
  const _CatalogFilters({required this.archive, required this.onArchive});

  final String archive;
  final ValueChanged<String> onArchive;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return LiquidGlassSegmentedControl<String>(
      key: const ValueKey('catalog-archive'),
      segments: [
        LiquidGlassSegment(value: 'active', label: s.active),
        LiquidGlassSegment(value: 'archived', label: s.archived),
      ],
      selected: archive,
      onChanged: onArchive,
    );
  }
}
