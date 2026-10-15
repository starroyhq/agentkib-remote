import 'dart:async';
import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import '../core/strings.dart';
import '../files/content_strings.dart';
import '../hosts/host_repository.dart';
import '../hosts/onboarding_strings.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/agent_identity.dart';
import 'history_controller.dart';
import '../ui/tokens.dart';

class HistorySearchScreen extends StatefulWidget {
  const HistorySearchScreen({
    super.key,
    required this.host,
    this.selectReference = false,
    this.initialQuery,
  });
  final HostRepository host;
  final bool selectReference;

  /// Searched for as soon as the computer reports that search is available.
  final String? initialQuery;
  @override
  State<HistorySearchScreen> createState() => _HistorySearchScreenState();
}

class _HistorySearchScreenState extends State<HistorySearchScreen>
    with WidgetsBindingObserver {
  late final HistoryController model;
  final query = TextEditingController();
  String workspace = '', agent = '', kind = '';
  bool archived = false;
  bool _hasSearched = false;
  @override
  void initState() {
    super.initState();
    model = HistoryController(widget.host);
    model.addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    final initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty) query.text = initial;
    model.refreshStatus().then((_) {
      if (mounted && initial.isNotEmpty && !_hasSearched) _search();
    });
  }

  void _changed() {
    if (!model.current) {
      query.clear();
      workspace = agent = kind = '';
      archived = false;
      _hasSearched = false;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    model.removeListener(_changed);
    model.dispose();
    query.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(model.refreshStatus());
  }

  void _search({bool more = false}) {
    if (query.text.trim().isEmpty ||
        !model.current ||
        model.status?.enabled != true) {
      return;
    }
    setState(() => _hasSearched = true);
    model.search(
      HistorySearchQuery(
        query: query.text,
        workspaceIds: workspace.isEmpty ? null : [workspace],
        agents: agent.isEmpty ? null : [agent],
        kinds: kind.isEmpty ? null : [kind],
        archived: archived ? null : false,
      ),
      more: more,
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: model,
    builder: (context, _) {
      final s = context.strings;
      final o = OnboardingStrings.of(context);
      String c(String key) => contentString(context, key);
      final workspaces =
          widget.host.catalog?.workspaces ?? <WorkspaceSummary>[];
      final agents =
          (widget.host.catalog?.sessions ?? <SessionSummary>[])
              .map((v) => v.agent)
              .toSet()
              .toList()
            ..sort();
      return Scaffold(
        appBar: appNavigationBar(
          context,
          title: s('historySearch'),
          actions: [
            LiquidGlassAction(
              id: 'history-refresh',
              onPressed: model.current ? model.refreshStatus : null,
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
                  if (model.busy) const LinearProgressIndicator(),
                  if (model.error != null)
                    model.error is ApiException &&
                            (model.error as ApiException).code ==
                                'invalid_history_reference'
                        ? Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(c('invalidReference')),
                          )
                        : ErrorNotice(model.error!),
                  if (model.located case final record?)
                    Expanded(
                      child: _LocatedRecord(
                        key: ValueKey(
                          '${record.location.sourceRevision}:${record.location.chunkId}:${record.location.recordId}',
                        ),
                        record: record,
                        busy: model.busy,
                        canReference:
                            widget.selectReference &&
                            widget.host.access?.device?.send == true,
                        back: model.backToResults,
                        locate: model.locate,
                        reference: (start, end) async {
                          final value = await model.reference(start, end);
                          if (value != null &&
                              context.mounted &&
                              model.current) {
                            Navigator.pop<HistoryReference>(context, value);
                          }
                        },
                      ),
                    )
                  else
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.all(AppSpace.gutter),
                        children: [
                          LiquidGlassSearchField(
                            key: const ValueKey('history-query'),
                            controller: query,
                            hintText: s('historySearch'),
                            onChanged: (_) => setState(() {}),
                            onSubmitted: (_) => _search(),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _Filter(
                                label: s('workspace'),
                                value: workspace,
                                values: {
                                  '': s('all'),
                                  for (final v in workspaces) v.id: v.name,
                                },
                                changed: (value) {
                                  if (mounted && model.current) {
                                    setState(() => workspace = value);
                                  }
                                },
                              ),
                              _Filter(
                                label: s('agent'),
                                value: agent,
                                values: {
                                  '': s('all'),
                                  for (final v in agents) v: agentName(v),
                                },
                                changed: (value) {
                                  if (mounted && model.current) {
                                    setState(() => agent = value);
                                  }
                                },
                              ),
                              _Filter(
                                label: s('message'),
                                value: kind,
                                values: {
                                  '': s('all'),
                                  for (final v in [
                                    'user',
                                    'assistant',
                                    'tool-input',
                                    'tool-output',
                                  ])
                                    v: c(v),
                                },
                                changed: (value) {
                                  if (mounted && model.current) {
                                    setState(() => kind = value);
                                  }
                                },
                              ),
                              Semantics(
                                toggled: archived,
                                child: LiquidGlassButton(
                                  label: c('includeArchived'),
                                  prominent: archived,
                                  onPressed: () =>
                                      setState(() => archived = !archived),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          if (model.status case final status?) ...[
                            if (!status.enabled) Text(c('indexOff')),
                            ExpansionTile(
                              tilePadding: EdgeInsets.zero,
                              title: Text(
                                '${c('coverage')}: ${status.coverage.ready}/${status.coverage.total}',
                                style: Theme.of(context).textTheme.bodySmall,
                              ),
                              children: [
                                Wrap(
                                  spacing: 12,
                                  children: [
                                    for (final pair in [
                                      ('ready', status.coverage.ready),
                                      ('building', status.coverage.building),
                                      ('partial', status.coverage.partial),
                                      ('stale', status.coverage.stale),
                                      (
                                        'unavailable',
                                        status.coverage.unavailable,
                                      ),
                                    ])
                                      Text('${c(pair.$1)} ${pair.$2}'),
                                  ],
                                ),
                                if (status.coverage.limitations.isNotEmpty)
                                  Text(status.coverage.limitations.join(' · ')),
                                if (status.budgetExceeded)
                                  Text(c('indexBudget')),
                              ],
                            ),
                          ],
                          if (model.limited)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(c('limited')),
                            ),
                          for (final hit in model.hits)
                            Card(
                              child: InkWell(
                                onTap: model.busy
                                    ? null
                                    : () => model.locate(hit.location),
                                child: Padding(
                                  padding: const EdgeInsets.all(16),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          AgentMark(agent: hit.agent, size: 20),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              hit.title.isEmpty
                                                  ? agentName(hit.agent)
                                                  : hit.title,
                                              style: Theme.of(
                                                context,
                                              ).textTheme.titleSmall,
                                            ),
                                          ),
                                        ],
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        '${agentName(hit.agent)} · ${c(hit.kind)}${hit.toolName == null ? '' : ' · ${hit.toolName}'}${hit.stale ? ' · ${c('stale')}' : ''}',
                                        style: Theme.of(
                                          context,
                                        ).textTheme.labelSmall,
                                      ),
                                      const SizedBox(height: 10),
                                      HighlightedHistoryText(
                                        text: hit.snippet,
                                        ranges: hit.matchRanges,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          if (model.hits.isEmpty &&
                              !model.busy &&
                              model.error == null &&
                              model.status?.enabled == true)
                            EmptyState(
                              icon: Icons.manage_search,
                              message: o(
                                _hasSearched
                                    ? 'noHistoryResults'
                                    : 'historyStart',
                              ),
                              action: !_hasSearched
                                  ? null
                                  : TextButton(
                                      onPressed: () {
                                        final filtered =
                                            workspace.isNotEmpty ||
                                            agent.isNotEmpty ||
                                            kind.isNotEmpty ||
                                            !archived;
                                        setState(() {
                                          workspace = agent = kind = '';
                                          archived = true;
                                          if (!filtered) {
                                            query.clear();
                                            _hasSearched = false;
                                          }
                                        });
                                        if (filtered) _search();
                                      },
                                      child: Text(
                                        o(
                                          workspace.isNotEmpty ||
                                                  agent.isNotEmpty ||
                                                  kind.isNotEmpty ||
                                                  !archived
                                              ? 'clearFilters'
                                              : 'clearSearch',
                                        ),
                                      ),
                                    ),
                            ),
                          if (model.cursor != null)
                            OutlinedButton(
                              onPressed: model.busy
                                  ? null
                                  : () => _search(more: true),
                              child: Text(c('more')),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
      );
    },
  );
}

class _Filter extends StatelessWidget {
  const _Filter({
    required this.label,
    required this.value,
    required this.values,
    required this.changed,
  });
  final String label, value;
  final Map<String, String> values;
  final ValueChanged<String> changed;
  @override
  Widget build(BuildContext context) => LiquidGlassMenuButton<String>(
    label: '$label: ${values[value] ?? value}',
    icon: Icons.expand_more,
    sfSymbol: 'chevron.down',
    useRootNavigator: true,
    onSelected: changed,
    items: [
      for (final entry in values.entries)
        LiquidGlassMenuItem(
          value: entry.key,
          label: entry.value,
          selected: entry.key == value,
        ),
    ],
  );
}

class HighlightedHistoryText extends StatelessWidget {
  const HighlightedHistoryText({
    super.key,
    required this.text,
    required this.ranges,
  });
  final String text;
  final List<(int, int)> ranges;
  @override
  Widget build(BuildContext context) {
    final spans = <TextSpan>[];
    var offset = 0;
    for (final (start, end) in ranges) {
      if (start < offset || end <= start || end > text.length) continue;
      spans.add(TextSpan(text: text.substring(offset, start)));
      spans.add(
        TextSpan(
          text: text.substring(start, end),
          style: TextStyle(
            backgroundColor: Theme.of(context).colorScheme.tertiaryContainer,
            color: Theme.of(context).colorScheme.onTertiaryContainer,
          ),
        ),
      );
      offset = end;
    }
    spans.add(TextSpan(text: text.substring(offset)));
    return Text.rich(TextSpan(children: spans));
  }
}

class _LocatedRecord extends StatefulWidget {
  const _LocatedRecord({
    super.key,
    required this.record,
    required this.busy,
    required this.canReference,
    required this.back,
    required this.locate,
    required this.reference,
  });
  final HistoryLocatedRecord record;
  final bool busy, canReference;
  final VoidCallback back;
  final Future<void> Function(HistoryLocation) locate;
  final Future<void> Function(int, int) reference;
  @override
  State<_LocatedRecord> createState() => _LocatedRecordState();
}

class _LocatedRecordState extends State<_LocatedRecord> {
  TextSelection selection = const TextSelection.collapsed(offset: 0);
  bool all = false;
  @override
  Widget build(BuildContext context) {
    final record = widget.record, s = context.strings;
    String c(String key) => contentString(context, key);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              TextButton.icon(
                onPressed: widget.back,
                icon: const Icon(Icons.arrow_back),
                label: Text(c('backResults')),
              ),
              const Spacer(),
              IconButton(
                onPressed: widget.busy || record.before == null
                    ? null
                    : () => widget.locate(record.before!),
                tooltip: c('before'),
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                onPressed: widget.busy || record.after == null
                    ? null
                    : () => widget.locate(record.after!),
                tooltip: c('after'),
                icon: const Icon(Icons.chevron_right, size: AppIconSize.small),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(AppSpace.gutter),
          child: Row(
            children: [
              AgentMark(agent: record.agent, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${record.title} · ${agentName(record.agent)} · ${c(record.kind)}',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
            ],
          ),
        ),
        if (widget.canReference)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              c('selectText'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpace.gutter),
            child: SizedBox(
              width: double.infinity,
              child: SelectableText(
                record.content,
                onSelectionChanged: (next, _) => setState(() {
                  selection = next;
                  all = false;
                }),
                style: appMono.copyWith(fontSize: 14),
              ),
            ),
          ),
        ),
        if (widget.canReference)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  TextButton(
                    onPressed: widget.busy
                        ? null
                        : () => setState(() {
                            all = true;
                            selection = TextSelection(
                              baseOffset: 0,
                              extentOffset: record.content.length,
                            );
                          }),
                    child: Text(c('selectAll')),
                  ),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed:
                        widget.busy ||
                            selection.isCollapsed ||
                            !selection.isValid
                        ? null
                        : () =>
                              widget.reference(selection.start, selection.end),
                    icon: const Icon(Icons.format_quote),
                    label: Text(
                      all
                          ? '${s('reference')} · ${record.content.length}'
                          : s('reference'),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
