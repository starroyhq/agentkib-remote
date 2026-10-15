import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../core/session_visibility.dart';
import '../hosts/host_repository.dart';
import '../hosts/connection_route_label.dart';
import '../hosts/onboarding_strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/pickers.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import '../ui/agent_identity.dart';

class CatalogScreen extends ConsumerStatefulWidget {
  const CatalogScreen({super.key});
  @override
  ConsumerState<CatalogScreen> createState() => _CatalogScreenState();
}

class _CatalogScreenState extends ConsumerState<CatalogScreen> {
  String query = '', agent = '', archive = 'active';
  bool pendingOnly = false,
      creating = false,
      searching = false,
      filtering = false;

  Widget _emptyCatalog(HostRepository host, {required bool hasConversations}) {
    final o = OnboardingStrings.of(context), s = context.strings;
    final canCreate =
        host.access?.experimentalEnabled == true &&
        host.access?.device?.manage == true &&
        host.client?.supportsControl == true;
    final hasQuery = query.trim().isNotEmpty;
    return EmptyState(
      icon: hasQuery ? Icons.search : Icons.chat_bubble_outline,
      message: o(
        !hasConversations
            ? 'noSessions'
            : hasQuery
            ? 'noSearchResults'
            : 'noFilterResults',
      ),
      action: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (hasConversations)
            TextButton.icon(
              key: const ValueKey('catalog-clear-empty'),
              onPressed: () => setState(() {
                query = '';
                searching = false;
                if (!hasQuery) {
                  agent = '';
                  pendingOnly = false;
                  archive = 'all';
                }
              }),
              icon: Icon(
                hasQuery ? Icons.close : Icons.filter_alt_off_outlined,
              ),
              label: Text(o(hasQuery ? 'clearSearch' : 'showAll')),
            )
          else ...[
            if (canCreate)
              TextButton.icon(
                key: const ValueKey('catalog-empty-create'),
                onPressed: creating || host.pending.isNotEmpty || host.busy
                    ? null
                    : _create,
                icon: const Icon(Icons.edit_square),
                label: Text(s('newSession')),
              ),
            TextButton.icon(
              onPressed: host.busy
                  ? null
                  : () => perform(context, host.refresh),
              icon: const Icon(Icons.refresh),
              label: Text(s('refresh')),
            ),
          ],
        ],
      ),
    );
  }

  Widget _header(HostRepository host) {
    final s = context.strings;
    final connected = host.access?.approved == true;
    return AppLargeTitle(
      s('sessions'),
      actions: connected
          ? [
              LiquidGlassAction(
                id: 'catalog-search',
                icon: searching ? Icons.close : Icons.search,
                sfSymbol: searching ? 'xmark' : 'magnifyingglass',
                label: s(searching ? 'close' : 'search'),
                onPressed: () => setState(() {
                  searching = !searching;
                  if (!searching) query = '';
                }),
              ),
              if (host.access?.experimentalEnabled == true &&
                  host.access?.device?.manage == true &&
                  host.client?.supportsControl == true)
                LiquidGlassAction(
                  id: 'catalog-create',
                  icon: Icons.edit_square,
                  sfSymbol: 'square.and.pencil',
                  label: s('newSession'),
                  onPressed: creating || host.pending.isNotEmpty || host.busy
                      ? null
                      : _create,
                ),
            ]
          : const [],
    );
  }

  Future<void> _create() async {
    final host = ref.read(hostProvider), client = ref.read(hostProvider).client;
    if (client == null ||
        host.pending.isNotEmpty ||
        host.access?.approved != true ||
        host.access?.experimentalEnabled != true ||
        host.access?.device?.manage != true ||
        creating) {
      return;
    }
    final epoch = host.generation;
    final chosen = await showLiquidGlassAlert<String>(
      context: context,
      useRootNavigator: true,
      style: LiquidGlassAlertStyle.actionSheet,
      title: Text(context.strings('newSession')),
      actions: [
        for (final name in ['codex', 'claude-code'])
          LiquidGlassAlertAction(label: agentName(name), value: name),
        LiquidGlassAlertAction(
          label: context.strings('cancel'),
          value: 'cancel',
          cancel: true,
        ),
      ],
    );
    if (chosen == null || !mounted || host.generation != epoch) return;
    setState(() => creating = true);
    try {
      final options = await perform(
        context,
        () => client.managedOptions(agent: chosen),
      );
      if (!mounted || host.generation != epoch || options == null) return;
      if (!options.available) {
        await confirmAction(
          context,
          context.strings('newSession'),
          context.strings('unsupported'),
        );
        return;
      }
      final values = await showAppSheet<_NewConversation>(
        context,
        title: context.strings('newSession'),
        builder: (_) => _CreateSheet(options: options),
      );
      if (values == null ||
          !mounted ||
          host.generation != epoch ||
          host.access?.approved != true ||
          host.access?.experimentalEnabled != true ||
          host.access?.device?.manage != true ||
          host.pending.isNotEmpty) {
        return;
      }
      final result = await perform(
        context,
        () => client.managedAction(
          'create',
          agent: chosen,
          workspaceId: values.workspace,
          model: values.model,
          effort: values.effort,
          permissionMode: values.permission,
        ),
      );
      if (!mounted || host.generation != epoch) return;
      await perform(context, host.refresh);
      if (!mounted || host.generation != epoch || result?.sessionId == null) {
        return;
      }
      context.push(
        '/conversation/${Uri.encodeComponent(result!.sessionId!)}',
        extra:
            host.catalog?.sessions
                .where((session) => session.id == result.sessionId)
                .firstOrNull ??
            SessionSummary.fromJson({
              'id': result.sessionId,
              'workspace_id': values.workspace,
              'agent': chosen,
              'title': context.strings('newSession'),
              'availability': 'readable',
            }),
      );
    } finally {
      if (mounted && host.generation == epoch) {
        await perform(context, host.refreshPending);
      }
      if (mounted) setState(() => creating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider), s = context.strings;
    if (host.access?.approved != true) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(host),
          Expanded(
            child: EmptyState(
              icon: Icons.computer,
              message: s('selectComputer'),
              action: LiquidGlassButton(
                prominent: true,
                icon: Icons.computer,
                sfSymbol: 'desktopcomputer',
                onPressed: () => context.go('/computers'),
                label: s('computers'),
              ),
            ),
          ),
        ],
      );
    }
    final catalog = host.catalog;
    final visibleSessions = (catalog?.sessions ?? [])
        .where(isSessionVisible)
        .toList();
    final sessions =
        visibleSessions
            .where(
              (item) =>
                  (query.trim().isEmpty ||
                      item.title.toLowerCase().contains(
                        query.trim().toLowerCase(),
                      )) &&
                  (agent.isEmpty || item.agent == agent) &&
                  (!pendingOnly || item.pendingInteraction) &&
                  (archive == 'all' ||
                      (archive == 'archived') == item.archived),
            )
            .toList()
          ..sort(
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
    final groups = <String, List<SessionSummary>>{};
    for (final item in sessions) {
      groups.putIfAbsent(item.workspaceId, () => []).add(item);
    }
    return RefreshIndicator(
      onRefresh: () async {
        await perform(context, host.refresh);
      },
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(child: _header(host)),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            sliver: SliverList.list(
              children: [
                if (host.error != null)
                  ErrorNotice(
                    host.error!,
                    retry: () => perform(context, host.refresh),
                  ),
                if (host.busy || creating) const LinearProgressIndicator(),
                if (host.pending.isNotEmpty)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(s('pendingRequests')),
                    subtitle: Text(s('pendingHint')),
                    trailing: IconButton(
                      tooltip: s('reconcile'),
                      icon: const Icon(Icons.sync),
                      onPressed: () => perform(context, host.reconcile),
                    ),
                  ),
                Row(
                  children: [
                    Flexible(
                      child: ActionChip(
                        avatar: const Icon(
                          Icons.computer_outlined,
                          size: AppIconSize.tiny,
                        ),
                        label: Text(
                          host.current?.name ?? s('computers'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        side: BorderSide.none,
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.surfaceContainer,
                        onPressed: () => context.go('/computers'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      key: const ValueKey('catalog-filters'),
                      tooltip: _filterLabel(context),
                      isSelected:
                          filtering ||
                          archive != 'active' ||
                          pendingOnly ||
                          agent.isNotEmpty,
                      icon: const Icon(Icons.tune, size: AppIconSize.small),
                      onPressed: () => setState(() => filtering = !filtering),
                    ),
                    if (host.access?.historySearch == true)
                      IconButton(
                        tooltip: s('historySearch'),
                        icon: const Icon(
                          Icons.manage_search,
                          size: AppIconSize.small,
                        ),
                        onPressed: () => context.push('/history'),
                      ),
                    if (host.access?.device?.files == true)
                      IconButton(
                        key: const ValueKey('catalog-files'),
                        tooltip: s('files'),
                        icon: const Icon(
                          Icons.folder_open_outlined,
                          size: AppIconSize.small,
                        ),
                        onPressed: () => context.push('/files'),
                      ),
                  ],
                ),
                ConnectionRouteLabel(host: host),
                if (searching)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: LiquidGlassSearchField(
                      key: const ValueKey('catalog-query'),
                      autofocus: true,
                      hintText: s('search'),
                      onChanged: (v) => setState(() => query = v),
                    ),
                  ),
                if (filtering) ...[
                  const SizedBox(height: 8),
                  LiquidGlassSegmentedControl<String>(
                    segments: [
                      for (final name in ['active', 'archived', 'all'])
                        LiquidGlassSegment(value: name, label: s(name)),
                    ],
                    selected: archive,
                    onChanged: (value) => setState(() => archive = value),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilterChip(
                        label: Text(s('approvals')),
                        selected: pendingOnly,
                        onSelected: (v) => setState(() => pendingOnly = v),
                      ),
                      if (agents.length > 1)
                        for (final name in ['', ...agents])
                          ChoiceChip(
                            avatar: name.isEmpty
                                ? null
                                : AgentMark(agent: name, size: 18),
                            label: Text(
                              name.isEmpty ? s('all') : agentName(name),
                            ),
                            selected: agent == name,
                            onSelected: (_) => setState(() => agent = name),
                          ),
                    ],
                  ),
                  const SizedBox(height: 8),
                ],
              ],
            ),
          ),
          if (catalog == null && host.error == null)
            const SliverFillRemaining(
              child: Center(child: CircularProgressIndicator()),
            )
          else if (catalog != null && sessions.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: _emptyCatalog(
                host,
                hasConversations: visibleSessions.isNotEmpty,
              ),
            ),
          for (final group in groups.entries) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.gutter,
                  18,
                  AppSpace.gutter - 14,
                  0,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        workspaces[group.key]?.name ?? group.key,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (host.access?.device?.files == true)
                      IconButton(
                        tooltip: s('files'),
                        icon: const Icon(
                          Icons.folder_open_outlined,
                          size: AppIconSize.small,
                        ),
                        onPressed: () => context.push(
                          '/workspace/${Uri.encodeComponent(group.key)}/files',
                        ),
                      ),
                  ],
                ),
              ),
            ),
            SliverList.builder(
              itemCount: group.value.length,
              itemBuilder: (context, index) {
                final item = group.value[index];
                return ListTile(
                  leading: AgentMark(agent: item.agent),
                  minLeadingWidth: 24,
                  horizontalTitleGap: 12,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.gutter,
                    vertical: 2,
                  ),
                  title: Text(
                    item.title.isEmpty ? item.id : item.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  subtitle: Text(
                    '${agentName(item.agent)} · ${displayTime(context, item.updatedAt?.toIso8601String())}${item.gitBranch == null ? '' : ' · ${item.gitBranch}'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  trailing: item.pendingInteraction
                      ? Tooltip(
                          message: s('approvals'),
                          child: const Icon(
                            Icons.pending_actions,
                            size: AppIconSize.small,
                          ),
                        )
                      : item.archived
                      ? Tooltip(
                          message: s('archived'),
                          child: const Icon(
                            Icons.archive_outlined,
                            size: AppIconSize.small,
                          ),
                        )
                      : null,
                  onTap: () {
                    if (item.readable) {
                      context.push(
                        '/conversation/${Uri.encodeComponent(item.id)}',
                        extra: item,
                      );
                    } else {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(s('unavailableSession'))),
                      );
                    }
                  },
                );
              },
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 120)),
        ],
      ),
    );
  }
}

String _filterLabel(BuildContext context) =>
    switch (Localizations.localeOf(context).languageCode) {
      'zh' =>
        Localizations.localeOf(context).scriptCode == 'Hant' ? '篩選會話' : '筛选会话',
      'ja' => '会話を絞り込む',
      _ => 'Filter conversations',
    };

class _NewConversation {
  const _NewConversation(
    this.workspace,
    this.model,
    this.effort,
    this.permission,
  );
  final String workspace;
  final String? model, effort, permission;
}

class _CreateSheet extends StatefulWidget {
  const _CreateSheet({required this.options});
  final ManagedOptions options;
  @override
  State<_CreateSheet> createState() => _CreateSheetState();
}

class _CreateSheetState extends State<_CreateSheet> {
  String? workspace, model, effort, permission;
  @override
  void initState() {
    super.initState();
    if (widget.options.workspaces.length == 1) {
      workspace = widget.options.workspaces.first.id;
    }
  }

  Widget _field(Widget child) =>
      Padding(padding: const EdgeInsets.only(bottom: 12), child: child);

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final efforts =
        widget.options.models
            .where((v) => v.id == model)
            .firstOrNull
            ?.efforts ??
        <String>[];
    return AppSheetPage(
      title: s('newSession'),
      actions: [
        LiquidGlassAction(
          id: 'create-cancel',
          label: s('cancel'),
          onPressed: () => Navigator.pop(context),
        ),
        LiquidGlassAction(
          id: 'create-submit',
          label: s('newSession'),
          onPressed: workspace == null
              ? null
              : () => Navigator.pop(
                  context,
                  _NewConversation(workspace!, model, effort, permission),
                ),
        ),
      ],
      children: [
        _field(
          AppPickerField<String>(
            label: s('workspace'),
            value: workspace,
            choices: {for (final v in widget.options.workspaces) v.id: v.name},
            onChanged: (v) => setState(() => workspace = v),
          ),
        ),
        _field(
          AppPickerField<String>(
            label: s('model'),
            value: model ?? '',
            choices: {
              '': s('inherit'),
              for (final v in widget.options.models) v.id: v.name,
            },
            onChanged: (v) => setState(() {
              model = v == '' ? null : v;
              effort = null;
            }),
          ),
        ),
        if (efforts.isNotEmpty)
          _field(
            AppPickerField<String>(
              key: ValueKey(model),
              label: s('effort'),
              value: effort,
              choices: {for (final v in efforts) v: v},
              onChanged: (v) => setState(() => effort = v),
            ),
          ),
        if (widget.options.permissionModes.isNotEmpty)
          _field(
            AppPickerField<String>(
              label: s('permission'),
              value: permission ?? '',
              choices: {
                '': s('inherit'),
                for (final v in widget.options.permissionModes.where(
                  (v) => {'default', 'plan', 'acceptEdits'}.contains(v.id),
                ))
                  v.id: v.name,
              },
              onChanged: (v) => setState(() => permission = v == '' ? null : v),
            ),
          ),
      ],
    );
  }
}
