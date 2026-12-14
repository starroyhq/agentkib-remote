import 'dart:async';
import 'dart:convert';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

import '../core/strings.dart';
import '../files/content_strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/tokens.dart';
import 'history_controller.dart';
import 'history_widgets.dart';

/// One full-text search result in its record: the record's text with the
/// search terms marked, its agent, type, time and workspace, and a toolbar
/// that steps through the results. When choosing a passage to quote, a
/// selection of at most 8 KiB is verified with the computer and returned
/// with `Navigator.pop`.
class HistoryRecordScreen extends StatefulWidget {
  const HistoryRecordScreen({
    super.key,
    required this.history,
    required this.index,
    required this.query,
    this.canReference = false,
    this.conversationLink = true,
  });
  final HistoryController history;

  /// The result shown first, in `history.hits`.
  final int index;

  /// The search, whose terms are marked in the record.
  final String query;
  final bool canReference;

  /// Offers to open the record's conversation when the catalog lists it.
  /// Off while choosing a passage to quote, which must return here.
  final bool conversationLink;

  @override
  State<HistoryRecordScreen> createState() => _HistoryRecordScreenState();
}

class _HistoryRecordScreenState extends State<HistoryRecordScreen> {
  late int index = widget.index;

  /// False while a record next to the result is shown.
  bool onResult = true;
  HistoryLocatedRecord? record;
  final content = _MarkedTextController();

  /// Focus draws the selection, as after "Select all".
  final contentFocus = FocusNode();

  HistoryController get history => widget.history;

  @override
  void initState() {
    super.initState();
    history.addListener(_changed);
    content.addListener(_selectionChanged);
    // After this frame: the search page behind listens to the same
    // controller and cannot rebuild while this page is being built.
    final location = history.hits[index].location;
    scheduleMicrotask(() {
      if (mounted) history.locate(location);
    });
  }

  @override
  void dispose() {
    history.removeListener(_changed);
    content.dispose();
    contentFocus.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final located = history.located;
    if (!history.current) {
      record = null;
    } else if (located != null && !identical(located, record)) {
      record = located;
      content.ranges = queryRanges(located.content, widget.query);
      content.value = TextEditingValue(text: located.content);
    }
    setState(() {});
  }

  void _selectionChanged() {
    if (mounted) setState(() {});
  }

  void _locate(HistoryLocation location, {required bool result}) {
    setState(() {
      onResult = result;
      record = null;
    });
    history.locate(location);
  }

  void _step(int next) {
    if (next < 0 || next >= history.hits.length || history.busy) return;
    index = next;
    _locate(history.hits[next].location, result: true);
  }

  /// The selected text, or null without a selection.
  String? get _selected {
    final value = record, selection = content.selection;
    if (value == null ||
        content.text != value.content ||
        !selection.isValid ||
        selection.isCollapsed) {
      return null;
    }
    return selection.textInside(value.content);
  }

  Future<void> _quote() async {
    if (_selected == null) return;
    final selection = content.selection;
    final value = await history.reference(selection.start, selection.end);
    if (value != null && mounted && history.current) {
      Navigator.pop<HistoryReference>(context, value);
    }
  }

  Future<void> _share(BuildContext anchor) async {
    final value = record;
    if (value == null) return;
    final box = anchor.findRenderObject() as RenderBox?;
    await SharePlus.instance.share(
      ShareParams(
        text: _selected ?? value.content,
        sharePositionOrigin: box == null
            ? null
            : box.localToGlobal(Offset.zero) & box.size,
      ),
    );
  }

  Future<void> _nearby(BuildContext anchor) async {
    final value = record;
    if (value == null) return;
    final s = context.strings;
    final choice = await showLiquidGlassMenu<String>(
      context: context,
      anchorContext: anchor,
      semanticLabel: s.nearbyRecords,
      width: 240,
      fitContent: true,
      items: [
        if (value.before != null)
          LiquidGlassMenuItem(
            value: 'record-before',
            label: s.before,
            icon: Icons.arrow_upward,
            sfSymbol: 'arrow.up',
          ),
        if (value.after != null)
          LiquidGlassMenuItem(
            value: 'record-after',
            label: s.after,
            icon: Icons.arrow_downward,
            sfSymbol: 'arrow.down',
          ),
      ],
    );
    final target = switch (choice) {
      'record-before' => value.before,
      'record-after' => value.after,
      _ => null,
    };
    if (target != null && mounted && history.current) {
      _locate(target, result: false);
    }
  }

  SessionSummary? _conversation(HistoryLocatedRecord value) {
    if (!widget.conversationLink) return null;
    for (final session
        in history.host.catalog?.sessions ?? const <SessionSummary>[]) {
      if (session.id == value.location.sessionId) {
        return session.readable &&
                isSessionVisible(session) &&
                !history.host.isSessionExcluded(session.id)
            ? session
            : null;
      }
    }
    return null;
  }

  String _workspace(HistoryLocatedRecord value) {
    for (final workspace
        in history.host.catalog?.workspaces ?? const <WorkspaceSummary>[]) {
      if (workspace.id == value.workspaceId) return workspace.name;
    }
    return value.workspaceId;
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final hits = history.hits;
    if (!history.current || index >= hits.length) {
      return Scaffold(
        appBar: appNavigationBar(context, title: s.historySearch),
        body: !history.current
            ? const HostChangedState()
            : EmptyState(
                icon: Icons.search_off,
                title: s.invalidReference,
                action: LiquidGlassButton(
                  id: 'record-close-expired',
                  label: s.close,
                  onPressed: () => Navigator.maybePop(context),
                ),
              ),
      );
    }
    final hit = hits[index], value = record;
    final agent = value?.agent ?? hit.agent;
    final title = value?.title ?? hit.title;
    final total = '${hits.length}${history.cursor == null ? '' : '+'}';
    final error = history.error;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            AppPageHeader(
              title: title.isEmpty ? agentName(agent) : title,
              detail: onResult
                  ? '${s.resultPosition(index + 1, total)} · ${agentName(agent)}'
                  : agentName(agent),
              actionsKey: const ValueKey('record-actions'),
              actions: (anchor) => [
                if (value != null &&
                    (value.before != null || value.after != null))
                  LiquidGlassAction(
                    id: 'record-nearby',
                    label: s.nearbyRecords,
                    icon: Icons.notes,
                    sfSymbol: 'text.bubble',
                    onPressed: history.busy ? null : () => _nearby(anchor),
                  ),
                LiquidGlassAction(
                  id: 'record-share',
                  label: s.share,
                  icon: Icons.ios_share,
                  sfSymbol: 'square.and.arrow.up',
                  onPressed: value == null ? null : () => _share(anchor),
                ),
              ],
            ),
            if (history.busy && value != null)
              const DelayedSpinner(padding: EdgeInsets.symmetric(vertical: 8)),
            if (error != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpace.gutter,
                ),
                child:
                    error is ApiException &&
                        error.code == 'invalid_history_reference'
                    ? ErrorNotice(s.invalidReference)
                    : ErrorNotice(error),
              ),
            Expanded(
              child: FloatingBottomBarLayout(
                bottomBar: _RecordToolbar(
                  canReference: widget.canReference,
                  selected: _selected,
                  busy: history.busy,
                  onPrevious: !history.busy && (onResult ? index > 0 : true)
                      ? () => _step(onResult ? index - 1 : index)
                      : null,
                  onNext: !history.busy && index + 1 < hits.length
                      ? () => _step(index + 1)
                      : null,
                  onSelectAll: value == null || history.busy
                      ? null
                      : () {
                          content.selection = TextSelection(
                            baseOffset: 0,
                            extentOffset: content.text.length,
                          );
                          contentFocus.requestFocus();
                        },
                  onQuote: _quote,
                ),
                bodyBuilder: (context, bottomBarHeight) => value == null
                    ? history.busy
                          ? const DelayedSpinner()
                          : const SizedBox.shrink()
                    : LiquidGlassScrollEdgeEffect(
                        bottom: bottomBarHeight + 12,
                        child: _RecordBody(
                          record: value,
                          content: content,
                          focus: contentFocus,
                          workspace: _workspace(value),
                          conversation: _conversation(value),
                          canReference: widget.canReference,
                          onQuote: _quote,
                          bottomPadding: bottomBarHeight + 16,
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Read-only record text that marks the search terms. A text field rather
/// than selectable text, so "Select all" can select programmatically.
class _MarkedTextController extends TextEditingController {
  List<(int, int)> ranges = const [];

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) => TextSpan(
    style: style,
    children: highlightSpans(
      context,
      text,
      ranges,
      background: AppColors.of(context).separator,
    ),
  );
}

class _RecordBody extends StatelessWidget {
  const _RecordBody({
    required this.record,
    required this.content,
    required this.focus,
    required this.workspace,
    required this.conversation,
    required this.canReference,
    required this.onQuote,
    this.bottomPadding = 24,
  });
  final HistoryLocatedRecord record;
  final TextEditingController content;
  final FocusNode focus;
  final String workspace;
  final SessionSummary? conversation;
  final bool canReference;
  final VoidCallback onQuote;
  final double bottomPadding;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final time = record.timestamp;
    final session = conversation;
    return ListView(
      padding: EdgeInsets.fromLTRB(
        AppSpace.gutter,
        8,
        AppSpace.gutter,
        bottomPadding,
      ),
      children: [
        Row(
          children: [
            AgentMark(
              agent: record.agent,
              size: 36,
              excludeFromSemantics: true,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [
                      agentName(record.agent),
                      s.historyKind(record.kind),
                      ?record.toolName,
                    ].join(' · '),
                    style: AppText.rowTitle.copyWith(color: colors.textPrimary),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (time != null)
                        displayTime(context, time.toIso8601String()),
                      if (workspace.isNotEmpty) workspace,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.meta.copyWith(color: colors.textSecondary),
                  ),
                ],
              ),
            ),
            if (session != null)
              TextButton(
                key: const ValueKey('record-open-conversation'),
                onPressed: () => context.push(
                  '/conversation/${Uri.encodeComponent(session.id)}',
                  extra: session,
                ),
                style: TextButton.styleFrom(
                  minimumSize: const Size(48, 48),
                  foregroundColor: colors.textPrimary,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(s.openInConversation),
                    const SizedBox(width: 2),
                    Icon(
                      Icons.chevron_right,
                      size: AppIconSize.small,
                      color: colors.textTertiary,
                    ),
                  ],
                ),
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Divider(height: 1, color: colors.separator),
        ),
        TextField(
          key: const ValueKey('record-content'),
          controller: content,
          focusNode: focus,
          readOnly: true,
          showCursor: false,
          maxLines: null,
          decoration: const InputDecoration.collapsed(hintText: null),
          style: record.kind.startsWith('tool')
              ? appMono.copyWith(fontSize: 14, color: colors.textPrimary)
              : TextStyle(
                  fontSize: 16,
                  height: 1.55,
                  color: colors.textPrimary,
                ),
          contextMenuBuilder: (context, editable) {
            final selection = editable.textEditingValue.selection;
            return AdaptiveTextSelectionToolbar.buttonItems(
              anchors: editable.contextMenuAnchors,
              buttonItems: [
                ...editable.contextMenuButtonItems,
                if (canReference && selection.isValid && !selection.isCollapsed)
                  ContextMenuButtonItem(
                    label: s.quote,
                    onPressed: () {
                      editable.hideToolbar();
                      onQuote();
                    },
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

/// The selection note and the toolbar: previous and next result, and the
/// quote button when choosing a passage.
class _RecordToolbar extends StatelessWidget {
  const _RecordToolbar({
    required this.canReference,
    required this.selected,
    required this.busy,
    required this.onPrevious,
    required this.onNext,
    required this.onSelectAll,
    required this.onQuote,
  });
  final bool canReference, busy;
  final String? selected;
  final VoidCallback? onPrevious, onNext, onSelectAll;
  final VoidCallback onQuote;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final text = selected;
    final tooLong = text != null && utf8.encode(text).length > 8192;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(top: 4, bottom: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (canReference)
            Center(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
                child: LiquidGlassSurface(
                  style: LiquidGlassSurfaceStyle.control,
                  radius: AppRadius.xl,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            tooLong ? Icons.error_outline : Icons.text_fields,
                            size: AppIconSize.tiny,
                            color: tooLong
                                ? colors.failed.main
                                : colors.textTertiary,
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              key: const ValueKey('record-selection'),
                              tooLong
                                  ? s.selectionTooLong
                                  : text == null
                                  ? s.selectText
                                  : s.selectedChars(text.characters.length),
                              style: AppText.meta.copyWith(
                                color: tooLong
                                    ? colors.failed.text
                                    : colors.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                      TextButton(
                        key: const ValueKey('record-select-all'),
                        onPressed: onSelectAll,
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 48),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(s.selectAll),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          AppBottomBar(
            leading: LiquidGlassButtonGroup(
              key: const ValueKey('record-navigation'),
              actions: [
                LiquidGlassAction(
                  id: 'record-previous',
                  label: s.previousResult,
                  onPressed: onPrevious,
                ),
                LiquidGlassAction(
                  id: 'record-next',
                  label: s.nextResult,
                  onPressed: onNext,
                ),
              ],
            ),
            trailing: canReference
                ? LiquidGlassButton(
                    id: 'record-quote',
                    label: s.quoteToConversation,
                    icon: Icons.format_quote,
                    sfSymbol: 'quote.opening',
                    prominent: true,
                    onPressed: busy || text == null || tooLong ? null : onQuote,
                  )
                : null,
          ),
        ],
      ),
    );
  }
}
