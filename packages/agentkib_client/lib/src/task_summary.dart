enum TaskKind {
  pendingApproval,
  pendingAnswer,
  running,
  needsReview,
  failed,
  completed,
}

/// One complete replacement of a host's home task projection.
class TaskSummary {
  TaskSummary._(this.version, this.groups, this.coverage);

  /// Equality token scoped to the current authorization. It has no ordering.
  final String version;
  final Map<TaskKind, TaskGroup> groups;
  final TaskCoverage coverage;

  TaskGroup group(TaskKind kind) => groups[kind]!;

  TaskSummary withoutProviders(Set<String> disabled) {
    if (disabled.isEmpty) return this;
    final filtered = <TaskKind, TaskGroup>{};
    var changed = false;
    for (final MapEntry(key: kind, value: group) in groups.entries) {
      final entries = group.entries
          .where((entry) => !disabled.contains(entry.agent))
          .toList(growable: false);
      final removed = entries.length != group.count;
      filtered[kind] = removed
          ? TaskGroup._(entries.length, List.unmodifiable(entries))
          : group;
      changed |= removed;
    }
    final sources = coverage.sources
        .where((source) => !disabled.contains(source.agent))
        .toList(growable: false);
    final sourcesChanged = sources.length != coverage.sources.length;
    if (!changed && !sourcesChanged) return this;
    final complete =
        coverage.complete ||
        (coverage.reasons.isEmpty &&
            coverage.sources.any((source) => !source.complete) &&
            sources.every((source) => source.complete));
    return TaskSummary._(
      version,
      Map.unmodifiable(filtered),
      sourcesChanged
          ? TaskCoverage._(
              complete,
              List.unmodifiable(sources),
              coverage.reasons,
            )
          : coverage,
    );
  }

  /// Missing or malformed optional snapshots are unavailable, not empty.
  static TaskSummary? tryFromJson(Object? value) {
    if (value case {
      'version': final String version,
      'groups': final Map<Object?, Object?> groups,
      'coverage': final Object? coverage,
    } when version.isNotEmpty) {
      final decodedCoverage = TaskCoverage._decode(coverage);
      if (decodedCoverage == null) return null;
      final decoded = <TaskKind, TaskGroup>{};
      for (final kind in TaskKind.values) {
        final group = TaskGroup._decode(groups[kind.name]);
        if (group == null) return null;
        decoded[kind] = group;
      }
      return TaskSummary._(version, Map.unmodifiable(decoded), decodedCoverage);
    }
    return null;
  }
}

class TaskGroup {
  TaskGroup._(this.count, this.entries);

  final int count;
  final List<TaskEntry> entries;

  static TaskGroup? _decode(Object? value) {
    if (value case {
      'count': final int count,
      'entries': final List<Object?> entries,
    } when count == entries.length) {
      final decoded = <TaskEntry>[];
      for (final row in entries) {
        final entry = TaskEntry._decode(row);
        if (entry == null) return null;
        decoded.add(entry);
      }
      return TaskGroup._(count, List.unmodifiable(decoded));
    }
    return null;
  }
}

class TaskEntry {
  TaskEntry._({
    required this.sessionId,
    required this.agent,
    required this.workspaceId,
    required this.time,
    required this.summary,
    this.place,
    this.outcome,
  });

  final String sessionId, agent, workspaceId, summary;
  final DateTime? time;
  final String? place, outcome;

  static TaskEntry? _decode(Object? value) {
    if (value case {
      'sessionId': final String sessionId,
      'agent': final String agent,
      'workspaceId': final String workspaceId,
      'time': final Object? time,
      'summary': final String summary,
    } when sessionId.isNotEmpty && agent.isNotEmpty && workspaceId.isNotEmpty) {
      if (time != null && time is! String) return null;
      return TaskEntry._(
        sessionId: sessionId,
        agent: agent,
        workspaceId: workspaceId,
        time: time is String ? DateTime.tryParse(time) : null,
        summary: summary,
        place: switch (value['place']) {
          final String place
              when const {'agentkib', 'terminal', 'external'}.contains(place) =>
            place,
          _ => null,
        },
        outcome: switch (value['outcome']) {
          final String outcome
              when const {'completed', 'failed'}.contains(outcome) =>
            outcome,
          _ => null,
        },
      );
    }
    return null;
  }
}

class TaskCoverage {
  TaskCoverage._(this.complete, this.sources, this.reasons);

  final bool complete;
  final List<TaskSource> sources;

  /// Gaps not attributable to one authorized source.
  final List<String> reasons;

  /// Task summaries report the source reasons rather than the directory hint.
  bool get hasOnlyScanProgress {
    if (complete || reasons.isNotEmpty) return false;
    final unfinished = sources.where((source) => !source.complete);
    const scanReasons = {'not-scanned', 'refreshing', 'classification-pending'};
    return unfinished.isNotEmpty &&
        unfinished.every(
          (source) =>
              source.reasons.every(scanReasons.contains) &&
              source.reasons.any(
                (reason) =>
                    reason == 'refreshing' ||
                    reason == 'classification-pending',
              ),
        );
  }

  static TaskCoverage? _decode(Object? value) {
    if (value case {
      'complete': final bool complete,
      'sources': final List<Object?> sources,
    }) {
      final reasons = _decodeReasons(value['reasons']);
      if (reasons == null) return null;
      final decoded = <TaskSource>[];
      for (final row in sources) {
        final source = TaskSource._decode(row);
        if (source == null) return null;
        decoded.add(source);
      }
      return TaskCoverage._(complete, List.unmodifiable(decoded), reasons);
    }
    return null;
  }
}

class TaskSource {
  TaskSource._(this.workspaceId, this.agent, this.complete, this.reasons);

  final String workspaceId, agent;
  final bool complete;
  final List<String> reasons;

  static TaskSource? _decode(Object? value) {
    if (value case {
      'workspaceId': final String workspaceId,
      'agent': final String agent,
      'complete': final bool complete,
    } when workspaceId.isNotEmpty && agent.isNotEmpty) {
      final reasons = _decodeReasons(value['reasons']);
      if (reasons == null) return null;
      return TaskSource._(workspaceId, agent, complete, reasons);
    }
    return null;
  }
}

List<String>? _decodeReasons(Object? value) {
  if (value == null) return const [];
  if (value is! List<Object?> || value.any((reason) => reason is! String)) {
    return null;
  }
  return List.unmodifiable(value.cast<String>());
}
