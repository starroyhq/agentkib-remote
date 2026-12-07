import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../account/computer_names.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/compaction_boundary.dart';
import '../ui/duo_layout.dart';
import '../ui/form_fields.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'conversation_controller.dart';
import 'conversation_scroll.dart';
import 'conversation_screen.dart' show MessageCard, SafeMarkdown;
import 'tool_details.dart';

/// A read-only child history, never a controllable conversation or a draft.
class SubagentHistory {
  List<ConversationItem> items = const [];
  String? nextCursor;
  String? sourceEpoch;
  List<String> warnings = const [];
  bool truncated = false, windowed = false;
  Object? error;
  bool loaded = false, loading = false, loadingMore = false;
  bool followLatest = true;
}

class _CatalogFlight {
  final patches = <String, SubagentSummary>{};
  bool published = false, replaced = false, truncated = false;

  void publish(SubagentCatalog value) {
    published = true;
    if (!value.partial) {
      replaced = true;
      return;
    }
    patches.addAll({for (final child in value.agents) child.id: child});
    truncated = truncated || value.truncated || patches.length > 256;
    while (patches.length > 256) {
      patches.remove(patches.keys.first);
    }
  }
}

/// Observes only the visible parent's children. HTTP reads do not consume a
/// third SSE slot or replace the parent's controller/stream. Every late result
/// is fenced by the parent authorization and the current visible selection.
class SubagentWatch extends ChangeNotifier with WidgetsBindingObserver {
  SubagentWatch(this.parent, {this.interval = const Duration(seconds: 3)}) {
    WidgetsBinding.instance.addObserver(this);
    parent.addListener(_parentChanged);
    _parentChanged();
  }

  final ConversationController parent;
  final Duration interval;
  List<SubagentSummary> agents = const [];
  final _histories = <String, SubagentHistory>{};
  bool stale = false, truncated = false, unsupported = false;
  bool _disposed = false, _foreground = true, _enabled = false;
  bool sheetVisible = false;
  bool Function()? detailIsCurrent;
  String? selectedId;
  Timer? _timer;
  int _generation = 0;
  JsonMap? _lastEmbedded;
  Object? _lastActivities;
  Map<String, SubagentSummary> _observations = const {};
  _CatalogFlight? _catalogFlight;
  Object? _historyFlight;

  bool get valid => !_disposed && parent.valid;
  bool get _canRead =>
      valid && _foreground && parent.connected && !parent.suspended;

  /// The catalog owns history and hierarchy. Live observations supplement it
  /// with current status or activity-only rows that never open child history.
  List<SubagentSummary> get displayAgents {
    final observed = {..._observations};
    return [
      for (final child in agents)
        if (observed.remove(child.id) case final observation?
            when observation.status != child.status)
          SubagentSummary.fromJson({
            ...child.json,
            'status': observation.status,
          })
        else
          child,
      ...observed.values.where((value) => value.active),
    ];
  }

  bool isStatusStale(SubagentSummary value) =>
      !_canRead || stale && !_observations.containsKey(value.id);

  int get activeCount => displayAgents
      .where((value) => value.active && !isStatusStale(value))
      .length;
  int get waitingCount => displayAgents
      .where(
        (value) => value.status.startsWith('waiting-') && !isStatusStale(value),
      )
      .length;
  SubagentSummary? get selected {
    for (final agent in agents) {
      if (agent.id == selectedId) return agent;
    }
    return null;
  }

  SubagentHistory history(String id) =>
      _histories.putIfAbsent(id, SubagentHistory.new);

  void _updateActivities() {
    final raw = parent.live?.json['activities'];
    if (identical(raw, _lastActivities)) return;
    _lastActivities = raw;
    final previous = _observations;
    final next = <String, SubagentSummary>{};
    if (raw is List) {
      for (final row in raw.take(256)) {
        if (row is! Map ||
            row['id'] is! String ||
            row['title'] is! String ||
            row['kind'] != 'subagent') {
          continue;
        }
        final id = switch (row['childId']) {
          final String child when child.isNotEmpty => child,
          _ => row['id'] as String,
        };
        final title = (row['title'] as String).trim();
        if (title.isEmpty) continue;
        try {
          next[id] = SubagentSummary.fromJson({
            'id': id,
            'name': title,
            'agent': parent.session.agent,
            'status': row['status'],
            'readable': false,
          });
        } on FormatException {
          // An unrecognized optional row does not hide other child activity.
        }
      }
    }
    _observations = next;
    if (!sameJson(
      {'agents': previous.values.map((value) => value.json).toList()},
      {'agents': next.values.map((value) => value.json).toList()},
    )) {
      notifyListeners();
    }
  }

  void _parentChanged() {
    if (_disposed) return;
    if (!parent.valid) {
      _cancel();
      agents = const [];
      _observations = const {};
      _lastActivities = null;
      _histories.clear();
      selectedId = null;
      notifyListeners();
      return;
    }
    if (_canRead) _updateActivities();
    final embedded = parent.live?.json['subagents'];
    if (_canRead && embedded is Map) {
      try {
        final next = jsonObject(embedded);
        if (_lastEmbedded == null || !sameJson(_lastEmbedded!, next)) {
          final catalog = SubagentCatalog.fromJson(next);
          _apply(catalog);
          _catalogFlight?.publish(catalog);
          _lastEmbedded = next;
        }
      } on FormatException {
        // A newer optional projection must not break the parent conversation.
      }
    }
    if (_enabled == _canRead) return;
    _enabled = _canRead;
    if (!_enabled) {
      _cancel();
      if (agents.isNotEmpty || _observations.isNotEmpty) {
        stale = true;
        notifyListeners();
      }
      return;
    }
    unawaited(refresh());
    if (sheetVisible && selectedId != null) {
      unawaited(refreshHistory());
    }
    _timer = Timer.periodic(interval, (_) {
      unawaited(refresh());
      if (sheetVisible && selectedId != null) {
        unawaited(refreshHistory());
      }
    });
  }

  void _cancel() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _catalogFlight = null;
    _historyFlight = null;
    for (final value in _histories.values) {
      value.loading = value.loadingMore = false;
    }
  }

  void _apply(SubagentCatalog value) {
    if (value.sessionId != parent.session.id) {
      throw const FormatException('Subagent parent changed');
    }
    if (value.json['available'] == false) {
      stale = true;
      notifyListeners();
      return;
    }
    final incoming = {for (final child in value.agents) child.id: child};
    final combined = [
      ...incoming.values,
      if (value.partial)
        ...agents.where((child) => !incoming.containsKey(child.id)),
    ];
    final next = combined.take(256).toList();
    final nextTruncated =
        value.truncated ||
        (value.partial && truncated) ||
        combined.length > 256;
    final ids = next.map((value) => value.id).toSet();
    final readableIds = next
        .where((value) => value.readable)
        .map((value) => value.id)
        .toSet();
    _histories.removeWhere((id, _) => !readableIds.contains(id));
    if (selectedId != null && !readableIds.contains(selectedId)) {
      _historyFlight = null;
    }
    if (selectedId != null && !ids.contains(selectedId)) {
      selectedId = null;
      _historyFlight = null;
    }
    // Worker publications cover current observations, not the native archive.
    // Only a full catalog may remove an absent child and its verified history.
    final byId = {for (final value in next) value.id: value};
    final ordered = [
      for (final previous in agents) ?byId.remove(previous.id),
      ...byId.values,
    ];
    final same = sameJson(
      {'agents': agents.map((v) => v.json).toList()},
      {'agents': ordered.map((v) => v.json).toList()},
    );
    final changed = !same || stale || truncated != nextTruncated;
    agents = ordered;
    stale = false;
    truncated = nextTruncated;
    if (changed) notifyListeners();
  }

  Future<void> refresh() async {
    if (!_canRead || unsupported || _catalogFlight != null) return;
    final flight = _CatalogFlight(), generation = _generation;
    _catalogFlight = flight;
    try {
      var value = await parent.client.subagents(parent.session.id);
      if (!valid || generation != _generation || flight.replaced) {
        return;
      }
      if (flight.published && value.json['available'] == false) return;
      if (flight.patches.isNotEmpty) {
        // Keep the full HTTP archive while overlaying newer worker states.
        // Discarding every in-flight full read would starve historical rows
        // during a busy child stream.
        final merged = {for (final child in value.agents) child.id: child}
          ..addAll(flight.patches);
        value = SubagentCatalog.fromJson({
          ...value.json,
          'agents': merged.values.take(256).map((v) => v.json).toList(),
          'truncated':
              value.truncated || flight.truncated || merged.length > 256,
        });
      }
      _apply(value);
    } catch (error) {
      if (!valid || generation != _generation || flight.published) {
        return;
      }
      if (error is ApiException &&
          (error.statusCode == 404 ||
              {
                'unsupported',
                'unsupported_host',
                'not_found',
              }.contains(error.code))) {
        unsupported = true;
        agents = const [];
        _histories.clear();
        selectedId = null;
        _historyFlight = null;
        _timer?.cancel();
        _timer = null;
      } else {
        stale = true;
      }
      notifyListeners();
    } finally {
      if (identical(_catalogFlight, flight)) _catalogFlight = null;
    }
  }

  void openSheet() {
    sheetVisible = true;
    selectedId = null;
    notifyListeners();
  }

  void closeSheet() {
    sheetVisible = false;
    select(null);
  }

  void select(String? id) {
    _historyFlight = null;
    selectedId = id;
    if (_histories.length > 8) {
      _histories.removeWhere((key, _) => key != id);
    }
    notifyListeners();
    if (id != null) unawaited(refreshHistory());
  }

  /// Re-enter the latest native window rather than merging it into a bounded
  /// older window whose newest records may have been evicted while paging up.
  Future<void> jumpToLatest() async {
    final id = selectedId;
    if (id == null) return;
    _historyFlight = null;
    history(id).followLatest = true;
    await refreshHistory(latest: true);
  }

  Future<void> refreshHistory({bool older = false, bool latest = false}) async {
    final agent = selected;
    if (!_canRead ||
        !sheetVisible ||
        detailIsCurrent?.call() == false ||
        agent == null ||
        !agent.readable ||
        _historyFlight != null) {
      return;
    }
    final value = history(agent.id);
    if (older && value.nextCursor == null) return;
    if (older) value.followLatest = false;
    final flight = Object(), generation = _generation;
    _historyFlight = flight;
    if (older) {
      value.loadingMore = true;
    } else if (!value.loaded) {
      value.loading = true;
    }
    notifyListeners();
    try {
      final page = await parent.client.subagentEvents(
        parent.session.id,
        agent.id,
        cursor: older ? value.nextCursor : null,
      );
      if (!valid ||
          generation != _generation ||
          !sheetVisible ||
          selectedId != agent.id ||
          !identical(_historyFlight, flight)) {
        return;
      }
      if (page.sessionId != parent.session.id || page.subagentId != agent.id) {
        throw const FormatException('Subagent history changed');
      }
      final rawEpoch = page.json['epoch'];
      final epoch = rawEpoch is String ? rawEpoch : null;
      // A memory-only child may not have an epoch until its native transcript
      // appears. That first epoch also changes the cursor's source.
      final sourceChanged = value.loaded && value.sourceEpoch != epoch;
      if (sourceChanged || latest) {
        value.items = const [];
        value.nextCursor = null;
        value.loaded = false;
        value.followLatest = true;
        value.windowed = false;
      }
      value.sourceEpoch = epoch;
      final ids = page.events.map((item) => item.id).toSet();
      final previous = older
          ? value.items
          : value.items
                .where((item) => !item.ephemeral || ids.contains(item.id))
                .toList();
      // While reading an older full window, revalidate its source and update
      // records already in it, but do not displace the page being read with an
      // unseen latest tail. Latest explicitly changes that reading window.
      final retainedIds = previous.map((item) => item.id).toSet();
      final incoming = !older && !value.followLatest && previous.length >= 1000
          ? page.events.where((item) => retainedIds.contains(item.id)).toList()
          : page.events;
      value.items = mergeOrderedHistory(previous, incoming, older: older);
      if (value.items.length > 1000) {
        value.windowed = true;
        if (older) {
          // The page the person just requested is at the beginning. Evict the
          // opposite end, never the older page while advancing its cursor.
          value.items = value.items.take(1000).toList();
        } else if (value.followLatest) {
          // This reader follows the bottom, so evicting old pages is safe.
          // Keep the cursor from this exact latest page to avoid history gaps.
          value.items = page.events;
          value.nextCursor = page.nextCursor;
        } else {
          value.items = value.items.take(1000).toList();
        }
      }
      if (older || !value.loaded) value.nextCursor = page.nextCursor;
      value.warnings = page.warnings;
      value.truncated = page.json['truncated'] == true;
      value.loaded = true;
      value.error = null;
    } catch (error) {
      if (!valid ||
          generation != _generation ||
          selectedId != agent.id ||
          !identical(_historyFlight, flight)) {
        return;
      }
      value.error = error;
    } finally {
      if (identical(_historyFlight, flight)) {
        _historyFlight = null;
        value.loading = value.loadingMore = false;
        if (!_disposed) notifyListeners();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final foreground = state == AppLifecycleState.resumed;
    if (_foreground == foreground) return;
    _foreground = foreground;
    _parentChanged();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancel();
    parent.removeListener(_parentChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// A compact entry to child-agent details, centered with any sibling capsules.
class SubagentPanel extends StatefulWidget {
  const SubagentPanel({
    super.key,
    required this.parent,
    this.companions = const [],
  });
  final ConversationController parent;

  /// Sibling capsules share one centered group; absent capsules reserve no space.
  final List<Widget> companions;
  @override
  State<SubagentPanel> createState() => _SubagentPanelState();
}

class _SubagentPanelState extends State<SubagentPanel> {
  late final watch = SubagentWatch(widget.parent);

  Future<void> _open(BuildContext anchor) async {
    final id = await showPaneAwarePopover<String>(
      context: context,
      anchorContext: anchor,
      width: MediaQuery.sizeOf(context).width.clamp(200.0, 360.0) - 32,
      fitContent: false,
      semanticLabel: watch.activeCount > 0
          ? context.strings.inProgress
          : context.strings.subagents,
      builder: (popover) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(popover).height * .32,
        ),
        child: ListenableBuilder(
          listenable: watch,
          builder: (_, _) => _SubagentList(
            watch: watch,
            onSelect: (id) => Navigator.pop(popover, id),
          ),
        ),
      ),
    );
    if (!mounted || !watch.valid || id == null) return;
    FocusManager.instance.primaryFocus?.unfocus();
    watch.openSheet();
    watch.select(id);
    try {
      await showAppSheet<void>(
        context,
        title: context.strings.subagents,
        allowGlassControls: true,
        builder: (_) => _SubagentSheet(watch: watch),
      );
    } finally {
      if (mounted) watch.closeSheet();
    }
  }

  @override
  void dispose() {
    watch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: watch,
    builder: (context, _) {
      final count = watch.displayAgents.length;
      if (!watch.valid || count == 0 && widget.companions.isEmpty) {
        return const SizedBox.shrink();
      }
      final s = context.strings;
      final label = s.capsuleSubagentsCount(count);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Center(
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              if (count > 0)
                Builder(
                  builder: (anchor) => Semantics(
                    button: true,
                    label: label,
                    excludeSemantics: true,
                    onTap: () => _open(anchor),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        key: const ValueKey('subagents-capsule'),
                        customBorder: const StadiumBorder(),
                        onTap: () => _open(anchor),
                        // Keep the visible capsule small without shrinking its
                        // touch target or clipping larger accessibility text.
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: LiquidGlassSurface(
                            key: const ValueKey('subagents-capsule-surface'),
                            radius: 16,
                            style: LiquidGlassSurfaceStyle.control,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.smart_toy_outlined, size: 16),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    label,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 14,
                                      height: 20 / 14,
                                      fontWeight: FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ...widget.companions,
            ],
          ),
        ),
      );
    },
  );
}

String _status(AppLocalizations s, SubagentSummary value, bool stale) {
  if (stale && value.active) return s.subagentsStale;
  return switch (value.status) {
    'starting' => s.subagentsStarting,
    'running' => s.running,
    'waiting-input' => s.subagentsAnswer,
    'waiting-approval' => s.subagentsApproval,
    'completed' => s.completed,
    'failed' => s.failed,
    'stopped' => s.subagentsStopped,
    _ => s.subagentsUnknown,
  };
}

class _SubagentSheet extends StatefulWidget {
  const _SubagentSheet({required this.watch});
  final SubagentWatch watch;
  @override
  State<_SubagentSheet> createState() => _SubagentSheetState();
}

class _SubagentSheetState extends State<_SubagentSheet> {
  final _scrolls = <String, ScrollController>{};
  final _following = <String, bool>{};
  final _lengths = <String, String>{};
  final _epochs = <String, String?>{};
  SubagentWatch get watch => widget.watch;
  bool _detailIsCurrent() =>
      mounted && (ModalRoute.of(context)?.isCurrent ?? true);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    watch.detailIsCurrent = _detailIsCurrent;
  }

  ScrollController _scroll(String id) => _scrolls.putIfAbsent(id, () {
    final value = ScrollController();
    value.addListener(() {
      if (value.hasClients) {
        final following =
            value.position.extentAfter < conversationBottomThreshold;
        watch.history(id).followLatest = following;
        if (_following[id] != following) {
          _following[id] = following;
          if (mounted) setState(() {});
        }
      }
    });
    return value;
  });

  void _follow(String id, SubagentHistory history) {
    if (_epochs.containsKey(id) && _epochs[id] != history.sourceEpoch) {
      _following[id] = true;
      _lengths.remove(id);
    }
    _epochs[id] = history.sourceEpoch;
    final signature = history.items
        .map((v) => '${v.id}:${v.content.length}')
        .join('|');
    if (_lengths[id] == signature) return;
    _lengths[id] = signature;
    if (_following[id] == false) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scroll = _scrolls[id];
      if (mounted && watch.selectedId == id && scroll?.hasClients == true) {
        scroll!.jumpTo(scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _more(String id) async {
    final scroll = _scroll(id);
    final extent = scroll.hasClients ? scroll.position.maxScrollExtent : 0.0;
    final offset = scroll.hasClients ? scroll.offset : 0.0;
    _following[id] = false;
    await watch.refreshHistory(older: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || watch.selectedId != id || !scroll.hasClients) return;
      scroll.jumpTo(
        (offset + scroll.position.maxScrollExtent - extent).clamp(
          0.0,
          scroll.position.maxScrollExtent,
        ),
      );
    });
  }

  @override
  void dispose() {
    if (watch.detailIsCurrent == _detailIsCurrent) {
      watch.detailIsCurrent = null;
    }
    for (final scroll in _scrolls.values) {
      scroll.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: watch,
    builder: (context, _) {
      final s = context.strings;
      final selected = watch.selected;
      final computer = watch.parent.host.current;
      final subtitle = [
        if (selected != null) agentName(selected.agent),
        if (computer != null) context.computerName(computer),
        if (selected != null) _status(s, selected, watch.stale),
      ].join(' · ');
      final history = selected == null ? null : watch.history(selected.id);
      if (selected != null && history != null) _follow(selected.id, history);
      return SizedBox(
        height: MediaQuery.sizeOf(context).height * .78,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 8),
              child: Row(
                children: [
                  LiquidGlassButton.icon(
                    key: const ValueKey('subagents-close'),
                    id: 'subagents-close',
                    semanticLabel: s.close,
                    sfSymbol: 'xmark',
                    icon: Icons.close,
                    onPressed: () => Navigator.pop(context),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          selected?.name ?? s.subagents,
                          style: AppText.sectionTitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        if (selected != null)
                          Text(
                            subtitle,
                            style: AppText.rowSubtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                      ],
                    ),
                  ),
                  if (selected != null) ...[
                    const SizedBox(width: 12),
                    LiquidGlassButton.icon(
                      key: const ValueKey('subagent-back'),
                      id: 'subagent-back',
                      semanticLabel: s.backToList,
                      sfSymbol: 'list.bullet',
                      icon: Icons.list,
                      onPressed: () => watch.select(null),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            if (!watch.valid)
              Expanded(child: Center(child: Text(s.hostChanged)))
            else if (selected == null)
              Expanded(
                child: _SubagentList(watch: watch, onSelect: watch.select),
              )
            else
              Expanded(child: _conversation(context, selected, history!)),
          ],
        ),
      );
    },
  );

  Widget _conversation(
    BuildContext context,
    SubagentSummary value,
    SubagentHistory history,
  ) {
    final s = context.strings;
    if (!value.readable) return Center(child: Text(s.subagentsUnavailable));
    if (history.loading) {
      return const DelayedSpinner();
    }
    return Stack(
      children: [
        ListView(
          key: PageStorageKey(
            'subagent-history:${value.id}:${history.sourceEpoch}',
          ),
          controller: _scroll(value.id),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 48),
          children: [
            if (history.nextCursor != null)
              Center(
                child: TextButton(
                  key: const ValueKey('subagent-more'),
                  onPressed: history.loadingMore ? null : () => _more(value.id),
                  child: Text(s.loadMore),
                ),
              ),
            if (watch.stale)
              InlineNotice(icon: Icons.sync, text: s.subagentsStale),
            if (history.warnings.contains('SUBAGENT_LIVE_WINDOW'))
              InlineNotice(
                icon: Icons.info_outline,
                text: s.subagentsPartialHistory,
              )
            else if (history.truncated || history.windowed)
              InlineNotice(
                icon: Icons.info_outline,
                text: s.subagentsHistoryWindow,
              ),
            if (history.error != null)
              ErrorNotice(history.error!, retry: () => watch.refreshHistory()),
            if (history.loaded && history.items.isEmpty) Text(s.subagentsEmpty),
            for (final item in history.items)
              if (!isHiddenWrapperTool(item) && !isHiddenBlankMessage(item))
                Padding(
                  key: ValueKey('subagent-item:${item.id}'),
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: item.isCompactionBoundary
                    ? CompactionBoundaryDivider(item: item)
                    : item.tool != null
                    ? ToolDetailRow(item: item)
                    : item.toolName != null || item.kind.contains('tool')
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            item.toolName ?? item.kind,
                            style: AppText.rowSubtitle,
                          ),
                          SelectableText(item.content),
                        ],
                      )
                    : item.kind == 'user-message'
                    ? MessageCard(item: item)
                    : SafeMarkdown(item.content),
              ),
          ],
        ),
        if (_following[value.id] == false)
          Positioned(
            left: 0,
            right: 0,
            bottom: 8,
            child: Center(
              child: LiquidGlassButton.icon(
                key: const ValueKey('subagent-latest'),
                id: 'subagent-latest',
                semanticLabel: s.jumpLatest,
                icon: Icons.arrow_downward,
                sfSymbol: 'arrow.down',
                onPressed: () {
                  _following[value.id] = true;
                  unawaited(watch.jumpToLatest());
                  final scroll = _scroll(value.id);
                  if (scroll.hasClients) {
                    scroll.jumpTo(scroll.position.maxScrollExtent);
                  }
                  setState(() {});
                },
              ),
            ),
          ),
      ],
    );
  }
}

class _SubagentList extends StatelessWidget {
  const _SubagentList({required this.watch, required this.onSelect});
  final SubagentWatch watch;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final agents = watch.displayAgents;
    final byId = {for (final value in agents) value.id: value};
    final catalogIds = {for (final value in watch.agents) value.id};
    bool isActive(SubagentSummary value) =>
        value.active && !watch.isStatusStale(value);
    int depth(SubagentSummary value) {
      var result = 0;
      var parentId = value.parentId;
      final seen = {value.id};
      while (parentId != null &&
          byId.containsKey(parentId) &&
          seen.add(parentId)) {
        result++;
        parentId = byId[parentId]?.parentId;
      }
      return result.clamp(0, 3);
    }

    return ListView(
      key: const PageStorageKey('subagent-list'),
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(vertical: 8),
      children: [
        if (watch.stale)
          Padding(
            padding: const EdgeInsets.all(16),
            child: InlineNotice(icon: Icons.sync, text: s.subagentsStale),
          ),
        for (final (active, title) in [
          (true, s.inProgress),
          (false, s.subagents),
        ])
          if (agents.any((value) => isActive(value) == active)) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                title,
                style: AppText.meta.copyWith(
                  color: AppColors.of(context).textSecondary,
                ),
              ),
            ),
            for (final value in agents.where(
              (value) => isActive(value) == active,
            ))
              ListTile(
                key: ValueKey('subagent:${value.id}'),
                contentPadding: EdgeInsetsDirectional.only(
                  start: 16 + depth(value) * 16,
                  end: 16,
                ),
                leading: ExcludeSemantics(
                  child: SizedBox(
                    width: 16,
                    child: Center(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: _subagentColor(
                            context,
                            value,
                            watch.isStatusStale(value),
                          ),
                        ),
                        child: const SizedBox.square(dimension: 9),
                      ),
                    ),
                  ),
                ),
                title: Text(
                  value.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  _status(s, value, watch.isStatusStale(value)),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: !catalogIds.contains(value.id)
                    ? null
                    : const Icon(Icons.chevron_right),
                onTap: !catalogIds.contains(value.id)
                    ? null
                    : () => onSelect(value.id),
              ),
          ],
        if (watch.truncated)
          Padding(padding: const EdgeInsets.all(16), child: Text(s.truncated)),
      ],
    );
  }
}

Color _subagentColor(BuildContext context, SubagentSummary value, bool stale) {
  final theme = AppColors.of(context);
  if (stale || value.status == 'unknown' || value.status == 'stopped') {
    return theme.neutral.main;
  }
  if (value.status.startsWith('waiting-')) return theme.waiting.main;
  if (value.status == 'failed') return theme.failed.main;
  if (value.status == 'completed') return theme.completed.main;
  // Distinguish concurrent children within the same status.
  final colors = [theme.completed.main, theme.accentPurple, theme.running.main];
  final hash = value.id.codeUnits.fold<int>(
    0,
    (value, unit) => (value * 31 + unit) & 0x7fffffff,
  );
  return colors[hash % colors.length];
}
