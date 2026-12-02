import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/strings.dart';
import '../ui/group.dart';
import '../ui/session_row.dart';
import '../ui/status_tag.dart';

/// Project Agents whose delegation paused until the person looks at them: at
/// the limit of automatic turns, with a report's delivery unknown, or after
/// the computer restarted. A pause the person chose is not listed.
class InboxDelegation extends StatelessWidget {
  const InboxDelegation({
    super.key,
    required this.catalog,
    this.isSessionExcluded,
  });
  final ConversationCatalog? catalog;
  final bool Function(String)? isSessionExcluded;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final sessions = [
      for (final session in catalog?.sessions ?? const <SessionSummary>[])
        if (!session.archived &&
            isSessionExcluded?.call(session.id) != true &&
            session.orchestration?.needsPerson == true)
          session,
    ];
    if (sessions.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSectionTitle(s.delegationPaused, count: '${sessions.length}'),
        AppGroup(
          key: const ValueKey('inbox-delegation'),
          separatorIndent: SessionRow.textInset,
          children: [
            for (final session in sessions)
              SessionRow(
                key: ValueKey('inbox-delegation:${session.id}'),
                title: displaySessionTitle(session.title, s.untitledSession),
                agent: session.agent,
                status: AppStatus.waiting,
                statusLabel: s.delegationPaused,
                delegation: s.projectAgent,
                delegationLead: true,
                onTap: () => context.push(
                  '/conversation/${Uri.encodeComponent(session.id)}',
                  extra: session,
                ),
              ),
          ],
        ),
      ],
    );
  }
}
