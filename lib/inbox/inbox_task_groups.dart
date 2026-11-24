import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../conversations/read_state_repository.dart';
import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/common.dart';
import '../ui/group.dart';
import '../ui/session_row.dart';
import '../ui/status_tag.dart';

typedef InboxTask = (TaskKind kind, TaskEntry entry);

Iterable<InboxTask> pendingTasks(TaskSummary summary) =>
    _mergeTasks(summary, [TaskKind.pendingApproval, TaskKind.pendingAnswer]);

List<InboxTask> _mergeTasks(TaskSummary summary, List<TaskKind> kinds) =>
    [
      for (final kind in kinds)
        for (final entry in summary.group(kind).entries) (kind, entry),
    ]..sort((a, b) {
      final aTime = a.$2.time, bTime = b.$2.time;
      if (aTime != null && bTime != null) {
        final byTime = bTime.compareTo(aTime);
        if (byTime != 0) return byTime;
      } else if (aTime != bTime) {
        return aTime == null ? 1 : -1;
      }
      return a.$2.sessionId.compareTo(b.$2.sessionId);
    });

/// The task projection supplies the status and title. Opening a conversation
/// still requires the same authorized directory entry as the catalog.
class InboxTaskDirectory {
  InboxTaskDirectory(HostRepository host)
    : _sessions = {
        for (final item in host.catalog?.sessions ?? const <SessionSummary>[])
          if (isSessionVisible(item) && !host.isSessionExcluded(item.id))
            item.id: item,
      },
      _workspaces = {
        for (final item
            in host.catalog?.workspaces ?? const <WorkspaceSummary>[])
          item.id: item.name,
      };

  final Map<String, SessionSummary> _sessions;
  final Map<String, String> _workspaces;

  SessionSummary? session(TaskEntry entry) {
    final item = _sessions[entry.sessionId];
    return item?.workspaceId == entry.workspaceId && item?.agent == entry.agent
        ? item
        : null;
  }

  String? workspace(String id) => _workspaces[id];
}

class InboxTaskGroups extends StatelessWidget {
  const InboxTaskGroups({
    super.key,
    required this.summary,
    required this.directory,
    required this.reading,
  });

  final TaskSummary summary;
  final InboxTaskDirectory directory;
  final ReadStateRepository reading;

  @override
  Widget build(BuildContext context) {
    final s = context.strings;
    final running = summary.group(TaskKind.running);
    final review = summary.group(TaskKind.needsReview);
    final recent = _mergeTasks(summary, [TaskKind.failed, TaskKind.completed]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (running.count != 0) ...[
          AppSectionTitle(s.inProgress, count: '${running.count}'),
          InboxTaskList(
            key: const ValueKey('inbox-running'),
            tasks: [
              for (final item in running.entries) (TaskKind.running, item),
            ],
            directory: directory,
          ),
        ],
        if (review.count != 0) ...[
          AppSectionTitle(s.reviewTitle, count: '${review.count}'),
          InboxTaskList(
            key: const ValueKey('inbox-review'),
            tasks: [
              for (final item in review.entries) (TaskKind.needsReview, item),
            ],
            directory: directory,
            reading: reading,
          ),
        ],
        if (recent.isNotEmpty) ...[
          AppSectionTitle(s.recentSessions, count: '${recent.length}'),
          InboxTaskList(
            key: const ValueKey('inbox-recent'),
            tasks: recent,
            directory: directory,
          ),
        ],
      ],
    );
  }
}

class InboxTaskList extends StatefulWidget {
  const InboxTaskList({
    super.key,
    required this.tasks,
    required this.directory,
    this.reading,
  });

  final List<InboxTask> tasks;
  final InboxTaskDirectory directory;
  final ReadStateRepository? reading;

  @override
  State<InboxTaskList> createState() => _InboxTaskListState();
}

class _InboxTaskListState extends State<InboxTaskList> {
  static const _pageSize = 8;
  int _limit = _pageSize;

  @override
  Widget build(BuildContext context) => AppGroup(
    separatorIndent: SessionRow.textInset,
    children: [
      for (final (kind, task) in widget.tasks.take(_limit))
        _TaskRow(
          key: ValueKey(('home-task', kind, task.sessionId)),
          task: task,
          kind: kind,
          directory: widget.directory,
          reading: widget.reading,
        ),
      if (widget.tasks.length > _limit)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: () => setState(() => _limit += _pageSize),
            child: Text(context.strings.homeMoreTasks),
          ),
        ),
    ],
  );
}

class _TaskRow extends StatelessWidget {
  const _TaskRow({
    super.key,
    required this.task,
    required this.kind,
    required this.directory,
    required this.reading,
  });

  final TaskEntry task;
  final TaskKind kind;
  final InboxTaskDirectory directory;
  final ReadStateRepository? reading;

  @override
  Widget build(BuildContext context) {
    final s = context.strings, session = directory.session(task);
    final (status, label) = switch (kind) {
      TaskKind.pendingApproval => (AppStatus.waiting, s.awaitingApproval),
      TaskKind.pendingAnswer => (AppStatus.waiting, s.awaitingAnswer),
      TaskKind.running => (AppStatus.running, s.inProgress),
      TaskKind.failed => (AppStatus.failed, s.reviewFailed),
      TaskKind.completed => (AppStatus.completed, s.reviewCompleted),
      TaskKind.needsReview => switch (task.outcome) {
        'completed' => (AppStatus.completed, s.reviewCompleted),
        'failed' => (AppStatus.failed, s.reviewFailed),
        _ => (AppStatus.waiting, s.reviewTitle),
      },
    };
    final read = reading?.state(task.sessionId);
    return SessionRow(
      title: displaySessionTitle(task.summary, s.untitledSession),
      agent: task.agent,
      status: status,
      statusLabel: label,
      meta: [
        if (task.place == 'terminal') s.terminalBadge,
        ?directory.workspace(task.workspaceId),
        if (task.time case final time?)
          displayTime(context, time.toIso8601String()),
      ].where((part) => part.isNotEmpty).join(' · '),
      onTap: session?.readable == true
          ? () => context.push(
              '/conversation/${Uri.encodeComponent(task.sessionId)}',
              extra: read == null
                  ? session
                  : ConversationReviewLaunch(session!, read),
            )
          : null,
    );
  }
}
