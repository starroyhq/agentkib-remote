import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../files/content_strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/pickers.dart';
import '../ui/settings_row.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';

/// The kinds of history records a search can be narrowed to.
const historyKinds = ['user', 'assistant', 'tool-input', 'tool-output'];

/// What a search is narrowed to. Null means every value; archived
/// conversations are left out unless [includeArchived].
@immutable
class HistoryFilters {
  const HistoryFilters({
    this.workspace,
    this.agent,
    this.kind,
    this.includeArchived = false,
  });
  final String? workspace, agent, kind;
  final bool includeArchived;

  /// How many filters are on. The message type only narrows full-text
  /// results, so it is left out of a title search with [kinds] false.
  int count({bool kinds = true}) => [
    workspace != null,
    agent != null,
    kinds && kind != null,
    includeArchived,
  ].where((on) => on).length;

  HistoryFilters copyWith({
    String? Function()? workspace,
    String? Function()? agent,
    String? Function()? kind,
    bool? includeArchived,
  }) => HistoryFilters(
    workspace: workspace == null ? this.workspace : workspace(),
    agent: agent == null ? this.agent : agent(),
    kind: kind == null ? this.kind : kind(),
    includeArchived: includeArchived ?? this.includeArchived,
  );

  /// The full-text query for [text] within these filters.
  HistorySearchQuery query(String text) => HistorySearchQuery(
    query: text,
    workspaceIds: workspace == null ? null : [workspace!],
    agents: agent == null ? null : [agent!],
    kinds: kind == null ? null : [kind!],
    archived: includeArchived ? null : false,
  );

  /// Whether a conversation in the catalog falls within these filters.
  bool includes(SessionSummary session) =>
      (workspace == null || session.workspaceId == workspace) &&
      (agent == null || session.agent == agent) &&
      (includeArchived || !session.archived);

  @override
  bool operator ==(Object other) =>
      other is HistoryFilters &&
      other.workspace == workspace &&
      other.agent == agent &&
      other.kind == kind &&
      other.includeArchived == includeArchived;

  @override
  int get hashCode => Object.hash(workspace, agent, kind, includeArchived);
}

/// Opens the filter sheet. Each change applies at once through [onChanged];
/// [kinds] adds the message type, which only full-text search uses. The
/// sheet lists the computer's workspaces, so it closes itself when
/// [changes] notifies and the page is no longer [available], such as after
/// the computer revoked access.
Future<void> showHistoryFilters(
  BuildContext context, {
  required HistoryFilters value,
  required Map<String, String> workspaces,
  required List<String> agents,
  required bool kinds,
  required ValueChanged<HistoryFilters> onChanged,
  required Listenable changes,
  required bool Function() available,
}) => showAppSheet<void>(
  context,
  title: context.strings.filters,
  builder: (_) => _FilterSheet(
    value: value,
    workspaces: workspaces,
    agents: agents,
    kinds: kinds,
    onChanged: onChanged,
    changes: changes,
    available: available,
  ),
);

class _FilterSheet extends StatefulWidget {
  const _FilterSheet({
    required this.value,
    required this.workspaces,
    required this.agents,
    required this.kinds,
    required this.onChanged,
    required this.changes,
    required this.available,
  });
  final HistoryFilters value;
  final Map<String, String> workspaces;
  final List<String> agents;
  final bool kinds;
  final ValueChanged<HistoryFilters> onChanged;
  final Listenable changes;
  final bool Function() available;

  @override
  State<_FilterSheet> createState() => _FilterSheetState();
}

class _FilterSheetState extends State<_FilterSheet> {
  late HistoryFilters current = widget.value;
  bool closed = false;

  @override
  void initState() {
    super.initState();
    widget.changes.addListener(_check);
  }

  @override
  void dispose() {
    widget.changes.removeListener(_check);
    super.dispose();
  }

  void _check() {
    if (closed || !mounted || widget.available()) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    closed = true;
    // A picker menu may be open above the sheet; close it too.
    final navigator = Navigator.of(context);
    navigator.popUntil((value) => identical(value, route));
    if (route.isActive) navigator.pop();
  }

  void _update(HistoryFilters next) {
    setState(() => current = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    return AppSheetPage(
      title: s.filters,
      actions: [
        LiquidGlassAction(
          id: 'filters-clear',
          label: s.clear,
          onPressed: current.count(kinds: widget.kinds) == 0
              ? null
              : () => _update(const HistoryFilters()),
        ),
        LiquidGlassAction(
          id: 'filters-done',
          label: s.done,
          onPressed: () => Navigator.pop(context),
        ),
      ],
      children: [
        AppGroup(
          children: [
            AppPickerRow<String>(
              key: const ValueKey('filter-workspace'),
              label: s.workspace,
              value: current.workspace ?? '',
              choices: {'': s.all, ...widget.workspaces},
              onChanged: (v) => _update(
                current.copyWith(workspace: () => v.isEmpty ? null : v),
              ),
            ),
            AppPickerRow<String>(
              key: const ValueKey('filter-agent'),
              label: s.agent,
              value: current.agent ?? '',
              choices: {
                '': s.all,
                for (final v in widget.agents) v: agentName(v),
              },
              onChanged: (v) =>
                  _update(current.copyWith(agent: () => v.isEmpty ? null : v)),
            ),
            if (widget.kinds)
              AppPickerRow<String>(
                key: const ValueKey('filter-kind'),
                label: s.messageKind,
                value: current.kind ?? '',
                choices: {
                  '': s.all,
                  for (final v in historyKinds) v: s.historyKind(v),
                },
                onChanged: (v) =>
                    _update(current.copyWith(kind: () => v.isEmpty ? null : v)),
              ),
            SettingsRow.toggle(
              key: const ValueKey('filter-archived'),
              label: s.includeArchived,
              selected: current.includeArchived,
              onChanged: (v) => _update(current.copyWith(includeArchived: v)),
            ),
          ],
        ),
      ],
    );
  }
}

/// The filters that are on, as chips that each clear their filter, followed
/// by the dimensions left at "All". Empty when no filter is on.
class HistoryFilterChips extends StatelessWidget {
  const HistoryFilterChips({
    super.key,
    required this.value,
    required this.workspaces,
    required this.kinds,
    required this.onChanged,
  });
  final HistoryFilters value;
  final Map<String, String> workspaces;
  final bool kinds;
  final ValueChanged<HistoryFilters> onChanged;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    if (value.count(kinds: kinds) == 0) return const SizedBox.shrink();
    final rest = [
      if (value.workspace == null) s.workspace,
      if (value.agent == null) s.agent,
      if (kinds && value.kind == null) s.messageKind,
    ];
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (value.workspace case final id?)
          _FilterChip(
            id: 'chip-workspace',
            label: s.filterValue(s.workspace, workspaces[id] ?? id),
            onClear: () => onChanged(value.copyWith(workspace: () => null)),
          ),
        if (value.agent case final agent?)
          _FilterChip(
            id: 'chip-agent',
            label: s.filterValue(s.agent, agentName(agent)),
            onClear: () => onChanged(value.copyWith(agent: () => null)),
          ),
        if (kinds && value.kind != null)
          _FilterChip(
            id: 'chip-kind',
            label: s.filterValue(s.messageKind, s.historyKind(value.kind!)),
            onClear: () => onChanged(value.copyWith(kind: () => null)),
          ),
        if (value.includeArchived)
          _FilterChip(
            id: 'chip-archived',
            label: s.includeArchived,
            onClear: () => onChanged(value.copyWith(includeArchived: false)),
          ),
        if (rest.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Align(
              widthFactor: 1,
              child: Text(
                s.filterValue(switch (rest) {
                  [final a] => a,
                  [final a, final b] => s.listAnd2(a, b),
                  _ => s.listAnd3(rest[0], rest[1], rest[2]),
                }, s.all),
                style: AppText.rowSubtitle.copyWith(color: colors.textTertiary),
              ),
            ),
          ),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.id,
    required this.label,
    required this.onClear,
  });
  final String id, label;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final clear = MaterialLocalizations.of(context).deleteButtonTooltip;
    return Semantics(
      button: true,
      label: '$label, $clear',
      excludeSemantics: true,
      onTap: onClear,
      child: InkWell(
        key: ValueKey(id),
        onTap: onClear,
        customBorder: const StadiumBorder(),
        child: ConstrainedBox(
          // The chip is drawn 36 high inside a 48 high target.
          constraints: const BoxConstraints(minHeight: 48),
          child: Center(
            widthFactor: 1,
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: colors.surface,
                shape: const StadiumBorder(),
              ),
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(14, 8, 10, 8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.rowSubtitle.copyWith(
                          fontWeight: FontWeight.w500,
                          color: colors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Icon(
                      Icons.close,
                      size: AppIconSize.tiny,
                      color: colors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [text] with the [ranges] it matched in bold on [background], by default
/// the secondary surface of a card. Ranges that overlap, run backwards or
/// fall outside the text are skipped.
List<TextSpan> highlightSpans(
  BuildContext context,
  String text,
  List<(int, int)> ranges, {
  Color? background,
}) {
  final colors = AppColors.of(context);
  final spans = <TextSpan>[];
  var offset = 0;
  for (final (start, end) in ranges) {
    if (start < offset || end <= start || end > text.length) continue;
    spans.add(TextSpan(text: text.substring(offset, start)));
    spans.add(
      TextSpan(
        text: text.substring(start, end),
        style: TextStyle(
          fontWeight: FontWeight.w700,
          backgroundColor: background ?? colors.surface2,
          color: colors.textPrimary,
        ),
      ),
    );
    offset = end;
  }
  spans.add(TextSpan(text: text.substring(offset)));
  return spans;
}

/// Where [query] occurs in [text], ignoring case: the whole query, or each
/// of its words when the whole query does not occur. For marking a located
/// record, whose matches the computer does not report.
List<(int, int)> queryRanges(String text, String query) {
  final lower = text.toLowerCase();
  // Lower-casing can change the length of some characters; mark nothing
  // rather than the wrong text.
  if (lower.length != text.length) return const [];
  List<(int, int)> find(String needle) {
    final found = <(int, int)>[];
    if (needle.isEmpty) return found;
    var start = lower.indexOf(needle);
    while (start >= 0) {
      found.add((start, start + needle.length));
      start = lower.indexOf(needle, start + needle.length);
    }
    return found;
  }

  final whole = find(query.trim().toLowerCase());
  if (whole.isNotEmpty) return whole;
  final words = query.toLowerCase().split(RegExp(r'\s+'));
  return [for (final word in words) ...find(word)]
    ..sort((a, b) => a.$1.compareTo(b.$1));
}

class HighlightedHistoryText extends StatelessWidget {
  const HighlightedHistoryText({
    super.key,
    required this.text,
    required this.ranges,
    this.style,
    this.maxLines,
  });
  final String text;
  final List<(int, int)> ranges;
  final TextStyle? style;
  final int? maxLines;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(children: highlightSpans(context, text, ranges)),
    style: style,
    maxLines: maxLines,
    overflow: maxLines == null ? null : TextOverflow.ellipsis,
  );
}

/// One full-text match: the agent mark, the conversation's title and time,
/// the matching passage with the match marked, and the agent and record
/// type.
class HistoryHitRow extends StatelessWidget {
  const HistoryHitRow({super.key, required this.hit, this.onTap});
  final HistorySearchHit hit;
  final VoidCallback? onTap;

  /// Separator indent of an `AppGroup` of these rows: the text's start.
  static const double textInset = 16 + 32 + 12;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final time = hit.timestamp;
    final meta = [
      agentName(hit.agent),
      s.historyKind(hit.kind),
      ?hit.toolName,
      if (hit.stale) s.stale,
    ].join(' · ');
    return MergeSemantics(
      child: Semantics(
        button: onTap != null,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox.square(
                  dimension: 32,
                  // The agent is read in the line below the passage.
                  child: Center(
                    child: AgentMark(
                      agent: hit.agent,
                      excludeFromSemantics: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              hit.title.isEmpty
                                  ? agentName(hit.agent)
                                  : hit.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.rowTitle.copyWith(
                                color: colors.textPrimary,
                              ),
                            ),
                          ),
                          if (time != null) ...[
                            const SizedBox(width: 8),
                            Text(
                              displayTime(context, time.toIso8601String()),
                              style: AppText.meta.copyWith(
                                color: colors.textTertiary,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      HighlightedHistoryText(
                        text: hit.snippet,
                        ranges: hit.matchRanges,
                        maxLines: 2,
                        style: AppText.rowSubtitle.copyWith(
                          fontSize: 14,
                          color: colors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppText.meta.copyWith(
                          color: colors.textTertiary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How much of the computer's history the index covers, below the results.
/// Tapping it shows the counts by state, the known limitations and whether
/// the index reached its size budget.
class HistoryCoverageNote extends StatefulWidget {
  const HistoryCoverageNote({super.key, required this.status});
  final HistorySearchStatus status;

  @override
  State<HistoryCoverageNote> createState() => _HistoryCoverageNoteState();
}

class _HistoryCoverageNoteState extends State<HistoryCoverageNote> {
  bool open = false;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final status = widget.status, coverage = status.coverage;
    // A complete index needs no note; only a gap is worth a line.
    if (coverage.ready >= coverage.total) return const SizedBox.shrink();
    final style = AppText.meta.copyWith(color: colors.textTertiary);
    final summary = coverage.ready >= coverage.total
        ? s.indexCoverage(coverage.ready, coverage.total)
        : s.indexCoveragePartial(coverage.ready, coverage.total);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: open,
          child: InkWell(
            key: const ValueKey('history-coverage'),
            onTap: () => setState(() => open = !open),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.storage_outlined,
                    size: AppIconSize.tiny,
                    color: colors.textTertiary,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      status.budgetExceeded
                          ? '$summary · ${s.indexBudget}'
                          : summary,
                      textAlign: TextAlign.center,
                      style: style,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (open)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              children: [
                Text(
                  [
                    for (final (label, count) in [
                      (s.contentReady, coverage.ready),
                      (s.building, coverage.building),
                      (s.partial, coverage.partial),
                      (s.stale, coverage.stale),
                      (s.contentUnavailable, coverage.unavailable),
                    ])
                      '$label $count',
                  ].join(' · '),
                  textAlign: TextAlign.center,
                  style: style,
                ),
                if (coverage.limitations.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      coverage.limitations.join(' · '),
                      textAlign: TextAlign.center,
                      style: style,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
