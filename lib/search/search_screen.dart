import 'dart:async';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../conversations/session_activity.dart';
import '../core/reason_codes.dart';
import '../core/strings.dart';
import '../history/history_controller.dart';
import '../history/history_record_screen.dart';
import '../history/history_widgets.dart';
import '../hosts/host_repository.dart';
import '../inbox/inbox_controller.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/session_row.dart';
import '../ui/tokens.dart';

enum _Scope { titles, fullText }

/// Search on the current computer, opened from the tab bar's search button.
class SearchScreen extends ConsumerWidget {
  const SearchScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => SearchView(
    host: ref.watch(hostProvider),
    waiting: ref.watch(inboxProvider).waitingSessionIds,
  );
}

/// One search page: conversation titles from the catalog, or the history
/// text when the computer allows it, which also lists the conversations
/// whose titles match. The search field docks at the bottom with a close
/// button, as with the tab bar's search on iOS 26; the scope and filters sit
/// at the top.
///
/// With [fullTextOnly], only history text is searched and the page stays
/// bound to the computer it opened on, as when choosing a passage to quote
/// ([selectReference]); otherwise it follows the current computer.
class SearchView extends StatefulWidget {
  const SearchView({
    super.key,
    required this.host,
    this.fullTextOnly = false,
    this.selectReference = false,
    this.initialQuery,
    this.waiting = const {},
  });
  final HostRepository host;
  final bool fullTextOnly, selectReference;

  /// Conversations the inbox found waiting in their live state, marked like
  /// the ones the catalog reports.
  final Set<String> waiting;

  /// Searched for as soon as the computer reports that search is available.
  final String? initialQuery;

  @override
  State<SearchView> createState() => _SearchViewState();
}

class _SearchViewState extends State<SearchView> with WidgetsBindingObserver {
  final query = TextEditingController();
  // The native and solid surface paths use different parent widgets.
  final _editorKey = GlobalKey();
  late _Scope scope = widget.fullTextOnly ? _Scope.fullText : _Scope.titles;
  HistoryFilters filters = const HistoryFilters();
  HistoryController? history;

  /// The text of the last full-text search, null before the first.
  String? searched;
  Timer? _debounce;
  late int _hostGeneration;

  bool get _fullText => scope == _Scope.fullText;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _hostGeneration = widget.host.generation;
    widget.host.addListener(_hostChanged);
    query.text = widget.initialQuery?.trim() ?? '';
    // A page bound to one computer keeps its controller, which reports the
    // change; the shared page binds a new one when it is needed.
    if (widget.fullTextOnly && _historyAllowed) _bindHistory();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.host.removeListener(_hostChanged);
    _debounce?.cancel();
    _unbindHistory();
    query.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _historyAllowed) {
      unawaited(history?.refreshStatus());
    }
  }

  bool get _historyAllowed =>
      widget.host.client != null &&
      widget.host.access?.approved == true &&
      !widget.host.catalogIsStale &&
      widget.host.routeState != ConnectionRouteState.recovering &&
      widget.host.access?.historySearch == true;

  void _bindHistory() {
    final model = HistoryController(widget.host)..addListener(_historyChanged);
    history = model;
    searched = null;
    model.refreshStatus().then((_) {
      if (mounted && identical(history, model) && searched == null) {
        _search();
      }
    });
  }

  void _unbindHistory() {
    history
      ?..removeListener(_historyChanged)
      ..dispose();
    history = null;
    searched = null;
  }

  /// Binds history search to the current computer when the full-text scope
  /// needs it, replacing a controller that no longer matches the computer.
  void _syncHistory() {
    if (widget.fullTextOnly || !mounted) return;
    final model = history;
    if (!_historyAllowed) {
      if (model != null) _unbindHistory();
      setState(() {});
      return;
    }
    if (model != null && model.current) return;
    if (model != null) _unbindHistory();
    if (_fullText && _historyAllowed) _bindHistory();
    setState(() {});
  }

  void _hostChanged() {
    if (!mounted) return;
    if (!widget.fullTextOnly) {
      if (widget.host.generation != _hostGeneration) {
        _hostGeneration = widget.host.generation;
        filters = const HistoryFilters();
        searched = null;
        _debounce?.cancel();
      }
      if (!_historyAllowed) scope = _Scope.titles;
    }
    if ((history != null && !_historyAllowed) ||
        (!widget.fullTextOnly &&
            _fullText &&
            (history == null || !history!.current))) {
      // Not while the host notifies its listeners: the old controller is
      // one of them.
      scheduleMicrotask(_syncHistory);
    }
    setState(() {});
  }

  void _historyChanged() {
    if (!mounted) return;
    final model = history;
    if (model != null && !model.current) {
      if (widget.fullTextOnly) {
        query.clear();
        filters = const HistoryFilters();
        searched = null;
      } else {
        scheduleMicrotask(_syncHistory);
      }
    }
    setState(() {});
  }

  /// Runs the full-text search for the current text and filters.
  void _search({bool more = false}) {
    _debounce?.cancel();
    final model = history, text = query.text.trim();
    if (!_fullText ||
        !_historyAllowed ||
        model == null ||
        !model.current ||
        model.status?.enabled != true ||
        text.isEmpty) {
      return;
    }
    if (more && searched != text) return;
    if (!more) setState(() => searched = text);
    model.search(filters.query(query.text), more: more);
  }

  void _queryChanged(String _) {
    setState(() {});
    _debounce?.cancel();
    if (_fullText && query.text.trim().isNotEmpty) {
      _debounce = Timer(const Duration(milliseconds: 400), _search);
    }
  }

  void _scopeChanged(_Scope value) {
    if (value == scope || value == _Scope.fullText && !_historyAllowed) return;
    setState(() => scope = value);
    if (value == _Scope.fullText) {
      if (history == null || !history!.current) {
        _syncHistory();
      } else if (searched != query.text.trim()) {
        _search();
      }
    }
  }

  void _filtersChanged(HistoryFilters value) {
    if (!mounted || value == filters) return;
    setState(() => filters = value);
    if (searched != null) _search();
  }

  Map<String, String> get _workspaces => {
    for (final v in widget.host.catalog?.workspaces ?? <WorkspaceSummary>[])
      v.id: v.name,
  };

  List<String> get _agents =>
      (widget.host.catalog?.sessions ?? const <SessionSummary>[])
          .where(
            (item) =>
                isSessionVisible(item) &&
                !widget.host.isSessionExcluded(item.id),
          )
          .map((v) => v.agent)
          .toSet()
          .toList()
        ..sort();

  /// Whether the page shows nothing of the computer's, as after it revoked
  /// access.
  bool get _unavailable => widget.fullTextOnly
      ? !_historyAllowed || history == null || !history!.current
      : !widget.host.hasCatalogSnapshot;

  Future<void> _openFilters() {
    final generation = widget.host.generation;
    return showHistoryFilters(
      context,
      value: filters,
      workspaces: _workspaces,
      agents: _agents,
      kinds: _fullText,
      onChanged: _filtersChanged,
      changes: Listenable.merge([widget.host, ?history]),
      available: () =>
          mounted && !_unavailable && generation == widget.host.generation,
    );
  }

  Future<void> _openHit(int index) async {
    final model = history;
    if (!_historyAllowed ||
        model == null ||
        !model.current ||
        model.busy ||
        searched != query.text.trim() ||
        index < 0 ||
        index >= model.hits.length) {
      return;
    }
    final reference = await Navigator.push<HistoryReference>(
      context,
      MaterialPageRoute(
        builder: (_) => HistoryRecordScreen(
          history: model,
          index: index,
          query: searched ?? query.text,
          canReference:
              _historyAllowed &&
              widget.selectReference &&
              widget.host.access?.device?.send == true,
          conversationLink: !widget.selectReference,
        ),
      ),
    );
    if (!mounted) return;
    if (identical(history, model) && model.current) model.backToResults();
    if (reference != null && widget.selectReference && _historyAllowed) {
      Navigator.pop<HistoryReference>(context, reference);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final model = history, unavailable = _unavailable;
    final dockClearance = MediaQuery.paddingOf(context).bottom + 76.0;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            if (!unavailable) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpace.gutter,
                  8,
                  AppSpace.gutter,
                  0,
                ),
                child: _SearchHeader(
                  title: widget.fullTextOnly
                      ? (widget.selectReference
                            ? s.referenceHistory
                            : s.historySearch)
                      : null,
                  scope: scope,
                  fullTextAvailable: _historyAllowed,
                  onScopeChanged: _scopeChanged,
                  filters: filters.count(kinds: _fullText),
                  onFilters: _openFilters,
                ),
              ),
              if (filters.count(kinds: _fullText) > 0)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpace.gutter,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: HistoryFilterChips(
                      value: filters,
                      workspaces: _workspaces,
                      kinds: _fullText,
                      onChanged: _filtersChanged,
                    ),
                  ),
                ),
              if (_fullText && model != null && model.busy)
                const DelayedSpinner(
                  padding: EdgeInsets.symmetric(vertical: 8),
                ),
            ],
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (unavailable)
                    Padding(
                      padding: EdgeInsets.only(bottom: dockClearance),
                      child: widget.fullTextOnly
                          ? const HostChangedState()
                          : EmptyState(
                              icon: Icons.computer,
                              message: s.selectComputer,
                            ),
                    )
                  else
                    LiquidGlassScrollEdgeEffect(
                      bottom: dockClearance + 12,
                      child: _results(context, bottomPadding: dockClearance + 16),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      top: false,
                      child: _SearchDock(
                        controller: unavailable ? null : query,
                        editorKey: _editorKey,
                        fieldKey: ValueKey(
                          widget.fullTextOnly
                              ? 'history-query'
                              : 'search-query',
                        ),
                        hint: _fullText ? s.historySearch : s.searchTitlesHint,
                        autofocus: !widget.fullTextOnly || query.text.isEmpty,
                        onChanged: _queryChanged,
                        onSubmitted: (_) => _search(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Conversations whose titles match, within the filters.
  List<SessionSummary> _titleMatches(String text) {
    if (text.isEmpty) return const [];
    final lower = text.toLowerCase();
    return (widget.host.catalog?.sessions ?? const <SessionSummary>[])
        .where(
          (item) =>
              isSessionVisible(item) && !widget.host.isSessionExcluded(item.id),
        )
        .where(filters.includes)
        .where((v) => v.title.toLowerCase().contains(lower))
        .toList()
      ..sort(
        (a, b) => (b.updatedAt ?? DateTime(1970)).compareTo(
          a.updatedAt ?? DateTime(1970),
        ),
      );
  }

  Widget _results(BuildContext context, {required double bottomPadding}) {
    final s = context.strings, colors = AppColors.of(context);
    final text = query.text.trim();
    final titles = widget.fullTextOnly
        ? const <SessionSummary>[]
        : _titleMatches(text);
    final workspaces = _workspaces;
    final allSessions =
        widget.host.catalog?.sessions ?? const <SessionSummary>[];
    // 与目录屏一致：为缺失工作区合成占位，再用仓库组标签命名最近会话行。
    final ws = <WorkspaceSummary>[
      ...(widget.host.catalog?.workspaces ?? const <WorkspaceSummary>[]),
      for (final id in {for (final v in allSessions) v.workspaceId})
        if (!workspaces.containsKey(id))
          WorkspaceSummary.fromJson({'id': id, 'name': id, 'path': ''}),
    ];
    final labels = sessionGroupLabels(allSessions, ws);
    // Marked as in the conversation list. 缓存目录的标记要等新读到的目录。
    final current = !widget.host.catalogIsStale && !widget.host.catalogIsCached;
    final activities = {
      for (final item in titles)
        item.id: current
            ? sessionActivity(item, waiting: widget.waiting)
            : null,
    };
    final sessions = titles.isEmpty
        ? null
        : [
            AppSectionTitle(s.matchingSessions, count: '${titles.length}'),
            AppGroup(
              separatorIndent: SessionRow.textInset,
              children: [
                for (final item in titles)
                  SessionRow(
                    key: ValueKey('search-session:${item.id}'),
                    title: displaySessionTitle(item.title, s.untitledSession),
                    agent: item.agent,
                    status: activities[item.id]?.status,
                    statusLabel: activities[item.id]?.label(s),
                    meta: [
                      ?activities[item.id]?.place(s, item),
                      labels[item.id] ??
                          workspaces[item.workspaceId] ??
                          item.workspaceId,
                      if (item.updatedAt case final time?)
                        displayTime(context, time.toIso8601String()),
                    ].join(' · '),
                    onTap: item.readable
                        ? () => context.push(
                            '/conversation/${Uri.encodeComponent(item.id)}',
                            extra: item,
                          )
                        : null,
                  ),
              ],
            ),
          ];
    final padding = EdgeInsets.fromLTRB(
      AppSpace.gutter,
      0,
      AppSpace.gutter,
      bottomPadding,
    );
    if (!_fullText) {
      if (text.isEmpty) {
        return Padding(
          padding: EdgeInsets.only(bottom: bottomPadding),
          child: EmptyState(icon: Icons.search, message: s.searchTitlesHint),
        );
      }
      if (sessions == null) {
        return Padding(
          padding: EdgeInsets.only(bottom: bottomPadding),
          child: EmptyState(
            key: const ValueKey('search-no-titles'),
            icon: Icons.search_off,
            title: s.noTitleMatches,
            message: s.noTitleMatchesHint,
            action: LiquidGlassButton(
              key: const ValueKey('search-clear-titles'),
              id: 'search-clear-titles',
              icon: Icons.close,
              sfSymbol: 'xmark',
              label: s.clearSearch,
              onPressed: () {
                query.clear();
                _queryChanged('');
              },
            ),
          ),
        );
      }
      return ListView(padding: padding, children: sessions);
    }
    final model = history;
    if (!_historyAllowed || model == null) {
      return ListView(padding: padding, children: sessions ?? const []);
    }
    final status = model.status;
    final error = model.error;
    final hits = searched != text || text.isEmpty
        ? const <HistorySearchHit>[]
        : model.hits;
    final noResults =
        searched == text &&
        text.isNotEmpty &&
        !model.busy &&
        error == null &&
        status?.enabled == true &&
        hits.isEmpty &&
        sessions == null;
    return ListView(
      padding: padding,
      children: [
        if (error != null) _searchErrorNotice(context, error, model),
        if (status != null && !status.enabled)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Text(
              s.indexOff,
              style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
            ),
          ),
        ...?sessions,
        if (hits.isNotEmpty) ...[
          AppSectionTitle(
            s.matchingMessages,
            count: '${hits.length}${model.cursor == null ? '' : '+'}',
          ),
          AppGroup(
            separatorIndent: HistoryHitRow.textInset,
            children: [
              for (final (index, hit) in hits.indexed)
                HistoryHitRow(
                  key: ValueKey('search-hit:$index'),
                  hit: hit,
                  onTap: model.busy ? null : () => _openHit(index),
                ),
            ],
          ),
          if (model.limited)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                s.limited,
                style: AppText.rowSubtitle.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ),
          if (model.cursor != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Center(
                child: LiquidGlassButton(
                  id: 'search-more',
                  label: s.more,
                  onPressed: model.busy ? null : () => _search(more: true),
                ),
              ),
            ),
        ],
        if (text.isEmpty && status?.enabled == true)
          EmptyState(icon: Icons.manage_search, message: s.historyStart),
        if (noResults) _noResults(),
        if (status != null && status.enabled)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: HistoryCoverageNote(status: status),
          ),
      ],
    );
  }

  Widget _searchErrorNotice(
    BuildContext context,
    Object error,
    HistoryController model,
  ) {
    final s = context.strings;
    final resolved = resolveReasonCode(
      error,
      Localizations.localeOf(context),
      scope: ReasonScope.search,
    );
    final VoidCallback? onAction = switch (resolved.action) {
      ReasonActionKind.searchAgain || ReasonActionKind.retry => _search,
      ReasonActionKind.refresh => () => unawaited(model.refreshStatus()),
      ReasonActionKind.reconcile ||
      ReasonActionKind.reconnect ||
      ReasonActionKind.none => null,
    };
    return ErrorNotice(
      error,
      key: const ValueKey('search-error-notice'),
      message: resolved.recognized ? resolved.phrase : s.errorText(error),
      actionLabel: reasonActionLabel(resolved.action, s),
      retry: onAction,
    );
  }

  Widget _noResults() {
    final s = context.strings;
    // Leaving archived conversations out narrows the search too.
    final filtered = filters != _widest;
    return EmptyState(
      icon: Icons.manage_search,
      message: s.noHistoryResults,
      action: LiquidGlassButton(
        key: const ValueKey('search-clear'),
        id: 'search-clear',
        icon: filtered ? Icons.filter_alt_off_outlined : Icons.close,
        sfSymbol: filtered ? 'line.3.horizontal.decrease.circle' : 'xmark',
        label: filtered ? s.clearFilters : s.clearSearch,
        onPressed: () {
          if (filtered) {
            _filtersChanged(_widest);
          } else {
            _debounce?.cancel();
            query.clear();
            setState(() => searched = null);
          }
        },
      ),
    );
  }

  /// The widest search: every workspace, agent and type, archived
  /// conversations included.
  static const _widest = HistoryFilters(includeArchived: true);
}

/// The scope segments, or a title on a full-text page, and the filter
/// button. On a narrow screen or with large text the button goes below.
class _SearchHeader extends StatelessWidget {
  const _SearchHeader({
    required this.title,
    required this.scope,
    required this.fullTextAvailable,
    required this.onScopeChanged,
    required this.filters,
    required this.onFilters,
  });
  final String? title;
  final _Scope scope;
  final bool fullTextAvailable;
  final ValueChanged<_Scope> onScopeChanged;
  final int filters;
  final VoidCallback onFilters;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final leading = title != null
        ? Semantics(
            header: true,
            child: Text(
              title!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.sectionTitle.copyWith(color: colors.textPrimary),
            ),
          )
        : !fullTextAvailable
        ? Row(
            children: [
              Expanded(
                child: Semantics(
                  selected: true,
                  child: LiquidGlassButton(
                    label: s.searchTitles,
                    prominent: true,
                    onPressed: () => onScopeChanged(_Scope.titles),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: LiquidGlassButton(
                  key: const ValueKey('search-full-text-disabled'),
                  id: 'search-full-text-disabled',
                  label: s.searchFullText,
                ),
              ),
            ],
          )
        : LiquidGlassSegmentedControl<_Scope>(
            key: const ValueKey('search-scope'),
            segments: [
              LiquidGlassSegment(value: _Scope.titles, label: s.searchTitles),
              LiquidGlassSegment(
                value: _Scope.fullText,
                label: s.searchFullText,
              ),
            ],
            selected: scope,
            onChanged: onScopeChanged,
          );
    final button = LiquidGlassButton(
      key: const ValueKey('search-filters'),
      id: 'search-filters',
      label: filters == 0 ? s.filters : '${s.filters} · $filters',
      icon: Icons.filter_list,
      sfSymbol: 'line.3.horizontal.decrease',
      menuIndicator: true,
      onPressed: onFilters,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final roomy =
            constraints.maxWidth >= 330 &&
            MediaQuery.textScalerOf(context).scale(1) <= 1.3;
        return roomy
            ? Row(
                children: [
                  Expanded(child: leading),
                  const SizedBox(width: 8),
                  button,
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  leading,
                  const SizedBox(height: 8),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: button,
                  ),
                ],
              );
      },
    );
  }
}

/// The search field docked at the bottom and the close button. The page
/// resizes for the keyboard, so the dock rides above it.
class _SearchDock extends StatelessWidget {
  const _SearchDock({
    required this.controller,
    required this.editorKey,
    required this.fieldKey,
    required this.hint,
    required this.autofocus,
    required this.onChanged,
    required this.onSubmitted,
  });

  /// Null hides the field, leaving the close button.
  final TextEditingController? controller;
  final Key editorKey, fieldKey;
  final String hint;
  final bool autofocus;
  final ValueChanged<String> onChanged, onSubmitted;

  // The glass package fixes its search placeholder at .55 opacity.
  Widget _field(BuildContext context, TextEditingController input) {
    final glass = LiquidGlassTheme.of(context);
    final colors = AppColors.of(context);
    final foreground = glass.colors.foreground ?? colors.textPrimary;
    final placeholder = MediaQuery.highContrastOf(context)
        ? colors.textPrimary
        : Theme.of(context).brightness == Brightness.light
        ? colors.textTertiary
        : colors.textSecondary;
    final localizations = MaterialLocalizations.of(context);
    return LiquidGlassSurface(
      key: fieldKey,
      radius: 26,
      style: LiquidGlassSurfaceStyle.control,
      padding: const EdgeInsetsDirectional.only(start: 14, end: 4),
      child: Row(
        children: [
          ExcludeSemantics(child: Icon(Icons.search, color: foreground)),
          const SizedBox(width: 8),
          Expanded(
            child: TextField(
              key: editorKey,
              controller: input,
              autofocus: autofocus,
              onChanged: onChanged,
              onSubmitted: onSubmitted,
              textInputAction: TextInputAction.search,
              style: TextStyle(color: foreground),
              cursorColor: glass.colors.accent ?? colors.prominent,
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: TextStyle(color: placeholder),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                filled: false,
                contentPadding: const EdgeInsets.symmetric(vertical: 14),
              ),
            ),
          ),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: input,
            builder: (context, value, _) => value.text.isEmpty
                ? const SizedBox(width: 10)
                : IconButton(
                    enableFeedback: false,
                    tooltip: localizations.deleteButtonTooltip,
                    onPressed: () {
                      Feedback.forTap(context);
                      input.clear();
                      onChanged('');
                    },
                    color: foreground,
                    icon: const Icon(Icons.cancel_outlined),
                    constraints: const BoxConstraints(
                      minHeight: 48,
                      minWidth: 48,
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    child: Row(
      children: [
        if (controller case final input?)
          Expanded(child: _field(context, input))
        else
          const Spacer(),
        const SizedBox(width: 10),
        LiquidGlassButtonGroup(
          key: const ValueKey('search-close'),
          actions: [
            LiquidGlassAction(
              id: 'search-close',
              label: MaterialLocalizations.of(context).closeButtonLabel,
              icon: Icons.close,
              sfSymbol: 'xmark',
              onPressed: () => Navigator.maybePop(context),
            ),
          ],
        ),
      ],
    ),
  );
}
