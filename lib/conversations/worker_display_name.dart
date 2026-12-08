import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';

/// Filter determining whether a catalog session is currently visible in the UI.
typedef SessionVisibilityFilter = bool Function(SessionSummary session);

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
/// colliding Workers with the same display name and effective visible role.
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

bool _sessionIncluded(
  SessionSummary session, {
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
}) =>
    isSessionVisible(session) &&
    (host == null || !host.isSessionExcluded(session.id)) &&
    (isVisible == null || isVisible(session));

/// Returns the catalog sessions currently visible to the user, matching the
/// sidebar filter (`isSessionVisible(item) && !host.isSessionExcluded(id)`).
Map<String, SessionSummary> visibleCatalogSessionsById({
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
}) {
  final sessions = (catalog ?? host?.catalog)?.sessions;
  if (sessions == null || sessions.isEmpty) return const {};
  return {
    for (final session in sessions)
      if (_sessionIncluded(session, host: host, isVisible: isVisible))
        session.id: session,
  };
}

/// Resolves a single Worker's base conversation title from the authorized
/// visible [catalog], falling back to 4-locale [AppLocalizations.untitledSession]
/// when the session is found with an empty/internal title, or quietly falling
/// back to [fallbackName] (`worker-N`) when absent or currently excluded.
String resolveWorkerBaseName({
  required String? sessionId,
  required String fallbackName,
  required AppLocalizations strings,
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
  Map<String, SessionSummary>? sessionsById,
}) {
  final id = sessionId?.trim();
  if (id != null && id.isNotEmpty) {
    SessionSummary? session;
    if (sessionsById != null) {
      session = sessionsById[id];
    } else {
      final effective = catalog ?? host?.catalog;
      if (effective != null) {
        for (final item in effective.sessions) {
          if (item.id == id &&
              _sessionIncluded(item, host: host, isVisible: isVisible)) {
            session = item;
            break;
          }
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
/// Additional team or transcript [contextEntries] participate in collision
/// detection without appearing in the returned list. Only when at least two
/// distinct non-empty session IDs across [entries] and [contextEntries] share
/// both the same resolved base display name and the same visible disambiguation
/// role (ignoring leading/trailing whitespace and case; omitted when
/// [useRoleForDisambiguation] is `false`, e.g. on surfaces that hide role pills)
/// is ` · <last 4 chars of sessionId>` appended.
List<WorkerDisplayInfo> resolveWorkerDisplayGroup(
  List<WorkerDisplayEntry> entries, {
  List<WorkerDisplayEntry> contextEntries = const [],
  required AppLocalizations strings,
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
  bool useRoleForDisambiguation = true,
}) {
  if (entries.isEmpty) return const [];
  final sessionsById = visibleCatalogSessionsById(
    catalog: catalog,
    host: host,
    isVisible: isVisible,
  );
  final preliminary =
      <({String? id, String baseName, String? visibleRole, (String, String) key})>[];
  final idsByKey = <(String, String), Set<String>>{};
  final entryIds = <String>{};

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
    final keyRole = useRoleForDisambiguation ? (visibleRole ?? '') : '';
    final key = (baseName.trim().toLowerCase(), keyRole.toLowerCase());
    preliminary.add((
      id: nonEmptyId,
      baseName: baseName,
      visibleRole: visibleRole,
      key: key,
    ));
    if (nonEmptyId != null) {
      entryIds.add(nonEmptyId);
      idsByKey.putIfAbsent(key, () => <String>{}).add(nonEmptyId);
    }
  }

  for (final peer in contextEntries) {
    final id = peer.sessionId?.trim();
    if (id == null || id.isEmpty || entryIds.contains(id)) continue;
    final baseName = resolveWorkerBaseName(
      sessionId: id,
      fallbackName: peer.fallbackName,
      strings: strings,
      sessionsById: sessionsById,
    );
    final visibleRole = _deduplicatedRoleLabel(peer.roleLabel, baseName);
    final keyRole = useRoleForDisambiguation ? (visibleRole ?? '') : '';
    final key = (baseName.trim().toLowerCase(), keyRole.toLowerCase());
    idsByKey.putIfAbsent(key, () => <String>{}).add(id);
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
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
  bool useRoleForDisambiguation = true,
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
    host: host,
    isVisible: isVisible,
    useRoleForDisambiguation: useRoleForDisambiguation,
  );
  return {
    for (var i = 0; i < workers.length; i++) workers[i].sessionId: resolved[i],
  };
}

/// Renders a [WorkerDisplayInfo] on a single line, reserving independent width
/// for any 4-char disambiguator suffix so narrow layouts truncate the base
/// title without losing the distinguishing short ID, while keeping a unified
/// semantic label for screen readers.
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
    return Semantics(
      label: info.displayName,
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Flexible(
            child: Text(
              info.baseName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
          Text(
            ' · $suffix',
            maxLines: 1,
            softWrap: false,
            style: style.copyWith(
              color: disambiguatorColor ?? colors.textSecondary,
              fontWeight: FontWeight.w400,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
