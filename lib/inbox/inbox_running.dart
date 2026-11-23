import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../conversations/session_activity.dart';
import '../core/strings.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/session_row.dart';
import 'inbox_controller.dart';
import '../conversations/read_state_repository.dart';
import '../ui/app_theme.dart';

/// "In progress": the conversations with a turn running now, in AgentKib, in
/// a connected terminal or in the Codex app, newest first, including those
/// waiting for the person, whose requests are also under "Needs you". Only what the catalog reports
/// shows, so a cached catalog shows none of them.
class InboxRunning extends StatelessWidget {
  const InboxRunning({super.key, required this.inbox, this.reading});
  final InboxController inbox;
  final ReadStateRepository? reading;

  /// The conversations listed, newest first, with what each is doing.
  static List<(SessionSummary, SessionActivity)> sessions(
    InboxController inbox,
  ) {
    final host = inbox.host, catalog = host.catalog;
    if (catalog == null ||
        (host.catalogIsCached || host.catalogIsStale) &&
            !host.canDisplayConnectedContent) {
      return const [];
    }
    final waiting = inbox.waitingSessionIds;
    return [
      for (final item in catalog.sessions)
        if (isSessionVisible(item) && !host.isSessionExcluded(item.id))
          // Those waiting for the person are listed too, tagged as waiting:
          // their cards above are what to act on, this is everything running.
          if (sessionActivity(item, waiting: waiting) case final activity?
              when activity.isRunning || activity == SessionActivity.waiting)
            (item, activity),
    ]..sort(
      (a, b) => (b.$1.updatedAt ?? DateTime(1970)).compareTo(
        a.$1.updatedAt ?? DateTime(1970),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = context.strings, catalog = inbox.host.catalog;
    final running = sessions(inbox);
    if (catalog == null || running.isEmpty) return const SizedBox.shrink();
    // Rows name their workspace as the conversation list does.
    final names = {
      for (final v in catalog.workspaces ?? const <WorkspaceSummary>[]) v.id: v,
    };
    final labels = sessionGroupLabels(catalog.sessions, [
      ...names.values,
      for (final id in {for (final v in catalog.sessions) v.workspaceId})
        if (!names.containsKey(id))
          WorkspaceSummary.fromJson({'id': id, 'name': id, 'path': ''}),
    ]);
    return Column(
      key: const ValueKey('inbox-running'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSectionTitle(s.inProgress, count: '${running.length}'),
        AppGroup(
          separatorIndent: SessionRow.textInset,
          children: [
            for (final (item, activity) in running)
              SessionRow(
                key: ValueKey('inbox-running:${item.id}'),
                title: displaySessionTitle(item.title, s.untitledSession),
                agent: item.agent,
                status: activity.status,
                statusLabel: activity.label(s),
                trailing: reading?.state(item.id)?.unread == true
                    ? Semantics(
                        label: s.reviewUnread,
                        child: Container(
                          key: ValueKey('running-unread:${item.id}'),
                          margin: const EdgeInsets.only(top: 6),
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: AppColors.of(context).waiting.main,
                            shape: BoxShape.circle,
                          ),
                        ),
                      )
                    : null,
                meta: [
                  ?activity.place(s, item),
                  labels[item.id] ?? names[item.workspaceId]?.name ?? '',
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
