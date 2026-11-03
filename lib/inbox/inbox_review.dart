import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../conversations/read_state_repository.dart';
import '../core/strings.dart';
import '../ui/app_theme.dart';
import '../ui/group.dart';
import '../ui/session_row.dart';
import '../ui/status_tag.dart';
import '../ui/tokens.dart';

String resultLabel(AppLocalizations s, ConversationReadState state) =>
    state.firstUnread?['type'] == 'threadStart'
    ? s.reviewManualUnread
    : switch (state.latestResult?.outcome) {
        'completed' => s.reviewCompleted,
        'failed' => s.reviewFailed,
        'cancelled' => s.reviewCancelled,
        'ended' => s.reviewEnded,
        _ => s.reviewManualUnread,
      };

class InboxReview extends StatelessWidget {
  const InboxReview({
    super.key,
    required this.repository,
    required this.running,
  });
  final ReadStateRepository repository;
  final Set<String> running;
  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final sessions = repository.unreadSessions
        .where((session) => !running.contains(session.id))
        .toList();
    final colors = AppColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sessions.isNotEmpty) ...[
          AppSectionTitle(s.reviewTitle, count: '${sessions.length}'),
          AppGroup(
            key: const ValueKey('inbox-review'),
            separatorIndent: SessionRow.textInset,
            children: [
              for (final session in sessions)
                SessionRow(
                  key: ValueKey('inbox-review:${session.id}'),
                  title: displaySessionTitle(session.title, s.untitledSession),
                  agent: session.agent,
                  status: switch (repository
                      .state(session.id)!
                      .latestResult
                      ?.outcome) {
                    'failed' => AppStatus.failed,
                    'completed' => AppStatus.completed,
                    _ => null,
                  },
                  statusLabel: resultLabel(s, repository.state(session.id)!),
                  subtitle: [
                    resultLabel(s, repository.state(session.id)!),
                    if (!repository.current ||
                        !repository.state(session.id)!.current)
                      s.reviewStale,
                  ].join(' · '),
                  onTap: session.readable
                      ? () => context.push(
                          '/conversation/${Uri.encodeComponent(session.id)}',
                          extra: ConversationReviewLaunch(
                            session,
                            repository.state(session.id)!,
                          ),
                        )
                      : null,
                ),
            ],
          ),
        ],
        if (repository.hasUnsupported ||
            repository.hasUnconfirmed ||
            repository.hasFallback)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              repository.hasUnsupported
                  ? s.reviewUnsupported
                  : repository.hasUnconfirmed
                  ? s.reviewUnknown
                  : s.reviewFallback,
              key: ValueKey(
                repository.hasUnsupported
                    ? 'review-unsupported'
                    : repository.hasUnconfirmed
                    ? 'review-unknown'
                    : 'review-fallback',
              ),
              style: AppText.rowSubtitle.copyWith(color: colors.textSecondary),
            ),
          ),
      ],
    );
  }
}
