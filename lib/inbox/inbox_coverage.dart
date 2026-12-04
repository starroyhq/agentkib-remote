import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';

import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/sheets.dart';
import '../ui/tokens.dart';
import 'inbox_controller.dart';
import 'inbox_task_groups.dart';

/// A compact status beside the current computer. Source details are opened on
/// demand so temporary coverage changes don't add a banner to the task list.
class InboxCoverage extends StatelessWidget {
  const InboxCoverage({
    super.key,
    required this.inbox,
    required this.onRefresh,
  });

  final InboxController inbox;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final host = inbox.host, summary = host.taskSummary, s = context.strings;
    final partial = summary != null
        ? host.taskSummaryCurrent &&
              !summary.coverage.complete &&
              !(host.hasUsableCatalog &&
                  host.catalog?.hasOnlyScanProgress == true &&
                  summary.coverage.hasOnlyScanProgress)
        : !host.supportsTaskSummary && inbox.unreported;
    if (host.access?.approved != true || !partial) {
      return const SizedBox.shrink();
    }
    final label = s.homeCoveragePartial;
    return TextButton.icon(
      key: ValueKey(
        summary == null && inbox.unreported
            ? 'inbox-unreported'
            : 'home-task-coverage',
      ),
      onPressed: () => _showDetails(context, label),
      icon: const Icon(Icons.info_outline, size: AppIconSize.small),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.of(context).textSecondary,
        textStyle: AppText.meta,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    );
  }

  Future<void> _showDetails(BuildContext context, String label) async {
    final host = inbox.host, generation = host.generation;
    bool authorized() =>
        host.generation == generation && host.access?.approved == true;
    final retry = await showAppSheet<bool>(
      context,
      title: context.strings.homeCoverageDetails,
      builder: (_) => ListenableBuilder(
        listenable: host,
        builder: (context, _) {
          final s = context.strings;
          final current = authorized();
          final coverage = current ? host.taskSummary?.coverage : null;
          final directory = InboxTaskDirectory(host);
          Iterable<String> reasons(Iterable<String> codes) =>
              codes.map((code) => _reason(s, code)).toSet();
          return AppSheetPage(
            title: s.homeCoverageDetails,
            actions: [
              LiquidGlassAction(
                id: 'coverage-close',
                label: s.close,
                onPressed: () => Navigator.pop(context),
              ),
              if (current)
                LiquidGlassAction(
                  id: 'coverage-refresh',
                  label: s.retry,
                  onPressed: host.busy
                      ? null
                      : () => Navigator.pop(context, true),
                ),
            ],
            children: [
              if (!current)
                Text(s.hostChanged)
              else if (coverage == null)
                Text(
                  inbox.unreported
                      ? s.inboxUnreported(InboxController.limit)
                      : label,
                ),
              if (coverage != null) ...[
                for (final reason in reasons(coverage.reasons))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(reason),
                  ),
                for (final source in coverage.sources.where(
                  (item) => !item.complete,
                ))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      [
                        ?directory.workspace(source.workspaceId),
                        agentName(source.agent),
                      ].join(' · '),
                    ),
                    subtitle: Text(
                      source.reasons.isEmpty
                          ? s.homeSourceUnknown
                          : reasons(source.reasons).join(' · '),
                    ),
                  ),
                if (coverage.reasons.isEmpty &&
                    coverage.sources.every((item) => item.complete))
                  Text(label),
              ],
            ],
          );
        },
      ),
    );
    if (retry == true && context.mounted && authorized()) {
      await onRefresh();
    }
  }
}

String _reason(AppLocalizations s, String code) => switch (code) {
  'not-scanned' => s.homeSourceNotScanned,
  'refreshing' => s.homeSourceRefreshing,
  'classification-pending' => s.homeSourceClassifying,
  'source-unavailable' ||
  'antigravity-database-source' ||
  'antigravity-summary-source' ||
  'antigravity-acp-list' ||
  'antigravity-native-list' => s.homeSourceUnavailable,
  'source-partial' ||
  'antigravity-database-record' ||
  'antigravity-summary-record' ||
  'antigravity-trajectory-record' ||
  'antigravity-local-limit' ||
  'antigravity-acp-record' => s.homeSourcePartial,
  'index-disabled' => s.homeSourceIndexDisabled,
  'read-state-stale' => s.homeSourceReadStateStale,
  _ => s.homeSourceUnknown,
};
