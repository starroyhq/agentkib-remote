import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../ui/app_theme.dart';

/// Input describing one Worker in a lead team or report batch.
typedef WorkerDisplayEntry = ({
  String? sessionId,
  String fallbackName,
  String? roleLabel,
});

/// Resolved user-facing name and deduplicated role label for a Worker (P30).
typedef WorkerDisplayInfo = ({
  String displayName,
  String baseName,
  String? disambiguator,
  String? visibleRoleLabel,
});

/// Last 4 characters of a non-empty session ID, used only when disambiguating
/// colliding Workers with the same display name and effective role.
String workerSessionShortId(String sessionId) {
  final clean = sessionId.trim();
  return clean.length <= 4 ? clean : clean.substring(clean.length - 4);
}

String? _deduplicatedRoleLabel(String? roleLabel, String baseName) {
  final trimmed = roleLabel?.trim();
  if (trimmed == null || trimmed.isEmpty) return null;
  if (trimmed.toLowerCase() == baseName.trim().toLowerCase()) return null;
  return trimmed;
}

/// Resolves a single Worker's base conversation title from the authorized
/// [catalog], falling back to 4-locale [AppLocalizations.untitledSession] when
/// the session is found with an empty/internal title, or quietly falling back
/// to [fallbackName] (`worker-N`) when absent from the catalog.
String resolveWorkerBaseName({
  required String? sessionId,
  required String fallbackName,
  required AppLocalizations strings,
  ConversationCatalog? catalog,
  Map<String, SessionSummary>? sessionsById,
}) {
  final id = sessionId?.trim();
  if (id != null && id.isNotEmpty) {
    SessionSummary? session;
    if (sessionsById != null) {
      session = sessionsById[id];
    } else if (catalog != null) {
      for (final item in catalog.sessions) {
        if (item.id == id) {
          session = item;
          break;
        }
      }
    }
    if (session != null) {
      return displaySessionTitle(session.title, strings.untitledSession);
    }
  }
  return fallbackName;
}

/// Resolves display names and deduplicated role labels for a team or batch of
/// Workers.
///
/// Only when at least two distinct non-empty [WorkerDisplayEntry.sessionId]s in
/// [entries] share both the same resolved base display name and the same
/// effective visible role label (ignoring leading/trailing whitespace and case)
/// is ` · <last 4 chars of sessionId>` appended.
List<WorkerDisplayInfo> resolveWorkerDisplayGroup(
  List<WorkerDisplayEntry> entries, {
  required AppLocalizations strings,
  ConversationCatalog? catalog,
}) {
  if (entries.isEmpty) return const [];
  final sessionsById = <String, SessionSummary>{
    for (final session in catalog?.sessions ?? const <SessionSummary>[])
      session.id: session,
  };
  final preliminary =
      <({String? id, String baseName, String? visibleRole, (String, String) key})>[];
  final idsByKey = <(String, String), Set<String>>{};

  for (final entry in entries) {
    final id = entry.sessionId?.trim();
    final nonEmptyId = id != null && id.isNotEmpty ? id : null;
    final baseName = resolveWorkerBaseName(
      sessionId: nonEmptyId,
      fallbackName: entry.fallbackName,
      strings: strings,
      sessionsById: sessionsById,
    );
    final visibleRole = _deduplicatedRoleLabel(entry.roleLabel, baseName);
    final key = (
      baseName.trim().toLowerCase(),
      (visibleRole ?? '').toLowerCase(),
    );
    preliminary.add((
      id: nonEmptyId,
      baseName: baseName,
      visibleRole: visibleRole,
      key: key,
    ));
    if (nonEmptyId != null) {
      idsByKey.putIfAbsent(key, () => <String>{}).add(nonEmptyId);
    }
  }

  return [
    for (final item in preliminary)
      () {
        final needsSuffix =
            item.id != null && (idsByKey[item.key]?.length ?? 0) >= 2;
        final suffix = needsSuffix ? workerSessionShortId(item.id!) : null;
        return (
          displayName:
              suffix == null ? item.baseName : '${item.baseName} · $suffix',
          baseName: item.baseName,
          disambiguator: suffix,
          visibleRoleLabel: item.visibleRole,
        );
      }(),
  ];
}

/// Resolves every active Worker on [lead] as a single team group keyed by
/// `worker.sessionId`.
Map<String, WorkerDisplayInfo> resolveProjectAgentWorkerDisplayMap(
  ProjectAgent lead, {
  required AppLocalizations strings,
  ConversationCatalog? catalog,
}) {
  final workers = lead.workers;
  if (workers.isEmpty) return const {};
  final resolved = resolveWorkerDisplayGroup(
    [
      for (final worker in workers)
        (
          sessionId: worker.sessionId,
          fallbackName: worker.name,
          roleLabel: worker.role?.label,
        ),
    ],
    strings: strings,
    catalog: catalog,
  );
  return {
    for (var i = 0; i < workers.length; i++) workers[i].sessionId: resolved[i],
  };
}

/// Renders a [WorkerDisplayInfo] on a single truncated line, muting any 4-char
/// disambiguator suffix in secondary colour while keeping plain text unified
/// for screen readers.
class WorkerDisplayNameText extends StatelessWidget {
  const WorkerDisplayNameText({
    super.key,
    required this.info,
    required this.style,
    this.disambiguatorColor,
  });

  final WorkerDisplayInfo info;
  final TextStyle style;
  final Color? disambiguatorColor;

  @override
  Widget build(BuildContext context) {
    final suffix = info.disambiguator;
    if (suffix == null) {
      return Text(
        info.baseName,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final colors = AppColors.of(context);
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          TextSpan(text: info.baseName),
          TextSpan(
            text: ' · $suffix',
            style: TextStyle(
              color: disambiguatorColor ?? colors.textSecondary,
              fontWeight: FontWeight.w400,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
