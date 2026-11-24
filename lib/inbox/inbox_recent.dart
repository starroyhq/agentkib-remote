import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../conversations/session_activity.dart';
import '../core/strings.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/session_row.dart';
import 'inbox_controller.dart';

/// "Recent": the latest conversations the sections above do not already
/// show, so Home always shows where work stands.
class InboxRecent extends StatelessWidget {
  const InboxRecent({super.key, required this.inbox, required this.shown});
  final InboxController inbox;

  /// Conversations already under Needs you, In progress or To review.
  final Set<String> shown;

  static const limit = 4;

  /// The conversations listed, newest first.
  static List<SessionSummary> sessions(
    InboxController inbox,
    Set<String> shown,
  ) {
    final host = inbox.host, catalog = host.catalog;
    if (catalog == null) return const [];
    return ([
          for (final item in catalog.sessions)
            if (isSessionVisible(item) &&
                !host.isSessionExcluded(item.id) &&
                !shown.contains(item.id))
              item,
        ]..sort(
          (a, b) => (b.updatedAt ?? DateTime(1970)).compareTo(
            a.updatedAt ?? DateTime(1970),
          ),
        ))
        .take(limit)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, catalog = inbox.host.catalog;
    final recent = sessions(inbox, shown);
    if (catalog == null || recent.isEmpty) return const SizedBox.shrink();
    final names = {
      for (final v in catalog.workspaces ?? const <WorkspaceSummary>[]) v.id: v,
    };
    return Column(
      key: const ValueKey('inbox-recent'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSectionTitle(s.recentSessions),
        AppGroup(
          separatorIndent: SessionRow.textInset,
          children: [
            for (final item in recent)
              SessionRow(
                key: ValueKey('inbox-recent:${item.id}'),
                title: displaySessionTitle(item.title, s.untitledSession),
                agent: item.agent,
                status: sessionActivity(item)?.status,
                statusLabel: sessionActivity(item)?.label(s),
                meta: [
                  names[item.workspaceId]?.name ?? '',
                  if (item.updatedAt case final time?)
                    displayTime(context, time.toIso8601String()),
                ].where((part) => part.isNotEmpty).join(' · '),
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
    );
  }
}
