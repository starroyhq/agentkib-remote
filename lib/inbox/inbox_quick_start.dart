import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/tokens.dart';
import 'inbox_controller.dart';

/// "Quick start" on an idle Home: the workspace and Agent pairs used last,
/// each starting a new conversation there.
class InboxQuickStart extends StatelessWidget {
  const InboxQuickStart({
    super.key,
    required this.inbox,
    required this.onStart,
  });
  final InboxController inbox;
  final void Function(String agent, String workspaceId)? onStart;

  static const limit = 2;

  /// The latest distinct pairs, newest first.
  static List<(String agent, String workspaceId)> pairs(InboxController inbox) {
    final host = inbox.host, catalog = host.catalog;
    if (catalog == null) return const [];
    final sessions =
        [
          for (final item in catalog.sessions)
            if (isSessionVisible(item) &&
                !host.isSessionExcluded(item.id) &&
                AgentKibClient.controlledAgents.contains(item.agent) &&
                item.workspaceId.isNotEmpty)
              item,
        ]..sort(
          (a, b) => (b.updatedAt ?? DateTime(1970)).compareTo(
            a.updatedAt ?? DateTime(1970),
          ),
        );
    final seen = <(String, String)>{};
    for (final item in sessions) {
      seen.add((item.agent, item.workspaceId));
      if (seen.length == limit) break;
    }
    return seen.toList();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, colors = AppColors.of(context);
    final catalog = inbox.host.catalog;
    final starts = pairs(inbox);
    if (catalog == null || starts.isEmpty) return const SizedBox.shrink();
    final names = {
      for (final v in catalog.workspaces ?? const <WorkspaceSummary>[])
        v.id: v.name,
    };
    return Column(
      key: const ValueKey('inbox-quick-start'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSectionTitle(s.quickStart),
        Row(
          children: [
            for (final (index, (agent, workspace)) in starts.indexed) ...[
              if (index > 0) const SizedBox(width: 10),
              Expanded(
                child: Material(
                  color: colors.surface,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    key: ValueKey('quick-start:$agent:$workspace'),
                    onTap:
                        onStart == null ||
                            inbox.host.cachedManagedOptions(agent)?.available ==
                                false
                        ? null
                        : () => onStart!(agent, workspace),
                    child: Semantics(
                      button: true,
                      enabled:
                          onStart != null &&
                          inbox.host.cachedManagedOptions(agent)?.available !=
                              false,
                      label:
                          '${s.newSession}: ${names[workspace] ?? workspace}'
                          ' · ${agentName(agent)}',
                      excludeSemantics: true,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                AgentMark(agent: agent),
                                const Spacer(),
                                Icon(
                                  Icons.add,
                                  size: AppIconSize.small,
                                  color:
                                      onStart == null ||
                                          inbox.host
                                                  .cachedManagedOptions(agent)
                                                  ?.available ==
                                              false
                                      ? colors.textTertiary
                                      : colors.textSecondary,
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Text(
                              names[workspace] ?? workspace,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.rowTitle.copyWith(
                                color: colors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              agentName(agent),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppText.rowSubtitle.copyWith(
                                color: colors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
            if (starts.length < limit) const Expanded(child: SizedBox()),
          ],
        ),
      ],
    );
  }
}
