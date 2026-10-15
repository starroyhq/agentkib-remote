import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/session_visibility.dart';
import '../core/strings.dart';
import '../history/history_search_screen.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import '../ui/chrome.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/session_row.dart';
import '../ui/tokens.dart';

enum _Scope { titles, fullText }

/// One search for the current computer: conversation titles from the
/// catalog, or the full history text when the computer allows it.
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final query = TextEditingController();
  _Scope scope = _Scope.titles;

  @override
  void dispose() {
    query.dispose();
    super.dispose();
  }

  void _searchHistory(HostRepository host) {
    final text = query.text.trim();
    if (text.isEmpty || host.access?.historySearch != true) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => HistorySearchScreen(host: host, initialQuery: text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final host = ref.watch(hostProvider), s = context.strings;
    final colors = AppColors.of(context);
    final fullText = host.access?.historySearch == true;
    final text = query.text.trim().toLowerCase();
    final workspaces = {
      for (final v in host.catalog?.workspaces ?? <WorkspaceSummary>[])
        v.id: v.name,
    };
    final matches = text.isEmpty
        ? const <SessionSummary>[]
        : ((host.catalog?.sessions ?? const <SessionSummary>[])
              .where(isSessionVisible)
              .where((v) => v.title.toLowerCase().contains(text))
              .toList()
            ..sort(
              (a, b) => (b.updatedAt ?? DateTime(1970)).compareTo(
                a.updatedAt ?? DateTime(1970),
              ),
            ));
    return Scaffold(
      appBar: appNavigationBar(context, title: s('search')),
      body: host.access?.approved != true
          ? EmptyState(icon: Icons.computer, message: s('selectComputer'))
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.gutter,
                8,
                AppSpace.gutter,
                40,
              ),
              children: [
                LiquidGlassSegmentedControl<_Scope>(
                  segments: [
                    LiquidGlassSegment(
                      value: _Scope.titles,
                      label: s('searchTitles'),
                    ),
                    LiquidGlassSegment(
                      value: _Scope.fullText,
                      label: s('searchFullText'),
                    ),
                  ],
                  selected: scope,
                  onChanged: (value) => setState(() => scope = value),
                ),
                const SizedBox(height: 12),
                LiquidGlassSearchField(
                  key: const ValueKey('search-query'),
                  controller: query,
                  autofocus: true,
                  hintText: scope == _Scope.titles
                      ? s('searchTitlesHint')
                      : s('historySearch'),
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) {
                    if (scope == _Scope.fullText) _searchHistory(host);
                  },
                ),
                const SizedBox(height: 16),
                if (scope == _Scope.fullText)
                  if (!fullText)
                    Text(
                      s('fullTextUnavailable'),
                      key: const ValueKey('search-full-text-unavailable'),
                      style: AppText.rowSubtitle.copyWith(
                        color: colors.textSecondary,
                      ),
                    )
                  else if (query.text.trim().isNotEmpty)
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton.icon(
                        key: const ValueKey('search-full-text'),
                        onPressed: () => _searchHistory(host),
                        icon: const Icon(Icons.manage_search),
                        label: Text(
                          s('fullTextGo').replaceAll('{q}', query.text.trim()),
                        ),
                      ),
                    )
                  else
                    const SizedBox.shrink()
                else if (text.isNotEmpty && matches.isEmpty)
                  Text(
                    s('empty'),
                    style: AppText.rowSubtitle.copyWith(
                      color: colors.textSecondary,
                    ),
                  )
                else if (matches.isNotEmpty)
                  AppGroup(
                    separatorIndent: SessionRow.textInset,
                    children: [
                      for (final item in matches)
                        SessionRow(
                          title: item.title.isEmpty ? item.id : item.title,
                          agent: item.agent,
                          meta:
                              '${workspaces[item.workspaceId] ?? item.workspaceId} · ${displayTime(context, item.updatedAt?.toIso8601String())}',
                          onTap: item.readable
                              ? () => context.push(
                                  '/conversation/${Uri.encodeComponent(item.id)}',
                                  extra: item,
                                )
                              : null,
                        ),
                    ],
                  ),
              ],
            ),
    );
  }
}
