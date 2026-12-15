import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/material.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import '../ui/app_theme.dart';
import 'worker_identity_case.dart';

export 'worker_identity_case.dart' show normalizeWorkerIdentityKey;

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

/// Last 4 characters of a non-empty canonical session ID, used only when
/// disambiguating colliding Workers resolved to distinct catalog rows.
String workerSessionShortId(String sessionId) {
  final clean = sessionId.trim();
  return clean.length <= 4 ? clean : clean.substring(clean.length - 4);
}

/// Returns [roleLabel] trimmed when non-empty and not contained in [baseName]
/// under deterministic ECMAScript-compatible Unicode normalization
/// ([normalizeWorkerIdentityKey]), or `null` when absent or already contained
/// in [baseName].
String? deduplicateWorkerRoleLabel(String? roleLabel, String baseName) {
  if (roleLabel == null) return null;
  final trimmed = trimEcmaWhitespace(roleLabel);
  if (trimmed.isEmpty) return null;
  final nameKey = normalizeWorkerIdentityKey(baseName);
  final roleKey = normalizeWorkerIdentityKey(trimmed);
  if (roleKey.isEmpty) return null;
  return nameKey.contains(roleKey) ? null : trimmed;
}

bool _sessionIncluded(
  SessionSummary session, {
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
}) =>
    isSessionVisible(session) &&
    (host == null || !host.isSessionExcluded(session.id)) &&
    (isVisible == null || isVisible(session));

/// Sidebar-visible session lookup index for a single host, matching canonical
/// `session.id` first and then validated unique aliases from both singular
/// `indexedSessionId` and plural `indexedSessionIds`.
///
/// Does not filter by `session.readable`: metadata-only rows visible in the
/// sidebar still resolve their conversation title.
///
/// An alias is ignored if it equals any visible row's canonical ID or is
/// claimed by two or more distinct visible rows.
class VisibleCatalogSessionIndex {
  const VisibleCatalogSessionIndex._(this.byId, this._byAlias);

  factory VisibleCatalogSessionIndex.fromCatalog({
    ConversationCatalog? catalog,
    HostRepository? host,
    SessionVisibilityFilter? isVisible,
  }) {
    final sessions = (catalog ?? host?.catalog)?.sessions;
    if (sessions == null || sessions.isEmpty) {
      return const VisibleCatalogSessionIndex._({}, {});
    }
    final byId = <String, SessionSummary>{};
    for (final session in sessions) {
      if (!_sessionIncluded(session, host: host, isVisible: isVisible)) {
        continue;
      }
      final canonicalId = session.id.trim();
      if (canonicalId.isEmpty) continue;
      byId[canonicalId] = session;
    }

    final aliasOwners = <String, Set<String>>{};
    for (final entry in byId.entries) {
      final canonicalId = entry.key;
      final session = entry.value;
      final aliases = <String>{
        if (session.indexedSessionId != null) session.indexedSessionId!.trim(),
        for (final raw in session.indexedSessionIds) raw.trim(),
      };
      for (final alias in aliases) {
        if (alias.isEmpty || byId.containsKey(alias)) continue;
        aliasOwners.putIfAbsent(alias, () => <String>{}).add(canonicalId);
      }
    }

    final byAlias = <String, SessionSummary>{
      for (final entry in aliasOwners.entries)
        if (entry.value.length == 1) entry.key: byId[entry.value.single]!,
    };
    return VisibleCatalogSessionIndex._(byId, byAlias);
  }

  /// Visible sessions keyed strictly by canonical `session.id`.
  final Map<String, SessionSummary> byId;
  final Map<String, SessionSummary> _byAlias;

  Iterable<SessionSummary> get sessions => byId.values;

  /// Resolves [sessionId] first by canonical `id`, then by valid unique alias.
  SessionSummary? resolve(String? sessionId) {
    final id = sessionId?.trim();
    if (id == null || id.isEmpty) return null;
    return byId[id] ?? _byAlias[id];
  }

  /// Maps [sessionId] (canonical or alias) to its canonical visible row's ID,
  /// or returns the trimmed [sessionId] when not present in this index.
  String? canonicalId(String? sessionId) {
    final id = sessionId?.trim();
    if (id == null || id.isEmpty) return null;
    return resolve(id)?.id ?? id;
  }
}

/// Returns the catalog sessions currently visible to the user, matching the
/// sidebar filter (`isSessionVisible(item) && !host.isSessionExcluded(id)`).
Map<String, SessionSummary> visibleCatalogSessionsById({
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
}) => VisibleCatalogSessionIndex.fromCatalog(
  catalog: catalog,
  host: host,
  isVisible: isVisible,
).byId;

String _workerTitle(SessionSummary session, AppLocalizations strings) =>
    displaySessionTitle(
      session.title,
      strings.untitledSession,
      trimTitle: trimEcmaWhitespace,
    );

/// Resolves a single Worker's base conversation title from the authorized
/// visible [catalog] (matching canonical `id` first, then validated unique
/// aliases), falling back to 4-locale [AppLocalizations.untitledSession] when
/// the session is found with an empty/internal title, or quietly falling back
/// to [fallbackName] (`worker-N`) when absent, ambiguous, or excluded.
String resolveWorkerBaseName({
  required String? sessionId,
  required String fallbackName,
  required AppLocalizations strings,
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
  VisibleCatalogSessionIndex? sessionIndex,
  Map<String, SessionSummary>? sessionsById,
}) {
  final id = sessionId?.trim();
  if (id != null && id.isNotEmpty) {
    SessionSummary? session;
    if (sessionIndex != null) {
      session = sessionIndex.resolve(id);
    } else if (sessionsById != null) {
      session = sessionsById[id];
    } else {
      session = VisibleCatalogSessionIndex.fromCatalog(
        catalog: catalog,
        host: host,
        isVisible: isVisible,
      ).resolve(id);
    }
    if (session != null) {
      return _workerTitle(session, strings);
    }
  }
  return fallbackName;
}

/// Resolves display names and deduplicated role labels for a team or batch of
/// Workers.
///
/// Only entries resolved to a visible catalog row participate in collision
/// detection; unresolved `worker-N` fallbacks never receive a suffix and never
/// act as collision peers. Additional team [contextEntries] participate in
/// collision detection without appearing in the returned list.
///
/// Only when at least two distinct canonical catalog rows share both the same
/// resolved base display name and the same visible disambiguation role
/// (ignoring leading/trailing whitespace and case) is
/// ` · <last 4 chars of canonical id>` appended.
List<WorkerDisplayInfo> resolveWorkerDisplayGroup(
  List<WorkerDisplayEntry> entries, {
  List<WorkerDisplayEntry> contextEntries = const [],
  required AppLocalizations strings,
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
  VisibleCatalogSessionIndex? sessionIndex,
}) {
  if (entries.isEmpty) return const [];
  final index =
      sessionIndex ??
      VisibleCatalogSessionIndex.fromCatalog(
        catalog: catalog,
        host: host,
        isVisible: isVisible,
      );
  final preliminary = <({
    String? canonicalId,
    String baseName,
    String? visibleRole,
    (String, String)? key,
  })>[];
  final canonicalIdsByKey = <(String, String), Set<String>>{};
  final entryCanonicalIds = <String>{};

  for (final entry in entries) {
    final session = index.resolve(entry.sessionId);
    if (session == null) {
      final baseName = entry.fallbackName;
      final visibleRole = deduplicateWorkerRoleLabel(entry.roleLabel, baseName);
      preliminary.add((
        canonicalId: null,
        baseName: baseName,
        visibleRole: visibleRole,
        key: null,
      ));
      continue;
    }
    final canonicalId = session.id;
    final baseName = _workerTitle(session, strings);
    final visibleRole = deduplicateWorkerRoleLabel(entry.roleLabel, baseName);
    final key = (
      normalizeWorkerIdentityKey(baseName),
      normalizeWorkerIdentityKey(visibleRole),
    );
    preliminary.add((
      canonicalId: canonicalId,
      baseName: baseName,
      visibleRole: visibleRole,
      key: key,
    ));
    entryCanonicalIds.add(canonicalId);
    canonicalIdsByKey.putIfAbsent(key, () => <String>{}).add(canonicalId);
  }

  for (final peer in contextEntries) {
    final session = index.resolve(peer.sessionId);
    if (session == null) continue;
    final canonicalId = session.id;
    if (entryCanonicalIds.contains(canonicalId)) continue;
    final baseName = _workerTitle(session, strings);
    final visibleRole = deduplicateWorkerRoleLabel(peer.roleLabel, baseName);
    final key = (
      normalizeWorkerIdentityKey(baseName),
      normalizeWorkerIdentityKey(visibleRole),
    );
    canonicalIdsByKey.putIfAbsent(key, () => <String>{}).add(canonicalId);
  }

  return [
    for (final item in preliminary)
      () {
        final needsSuffix =
            item.canonicalId != null &&
            item.key != null &&
            (canonicalIdsByKey[item.key!]?.length ?? 0) >= 2;
        final suffix = needsSuffix
            ? workerSessionShortId(item.canonicalId!)
            : null;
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
  VisibleCatalogSessionIndex? sessionIndex,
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
    sessionIndex: sessionIndex,
  );
  return {
    for (var i = 0; i < workers.length; i++) workers[i].sessionId: resolved[i],
  };
}

/// Resolves the user-facing Worker name for a role-change log row:
/// 1. Current team member (matched by raw ID or canonical row): resolved
///    conversation title, or its `worker-N` slot name if unavailable.
/// 2. Not a current member, but present in the visible catalog (canonical ID
///    or valid unique alias): resolved conversation title.
/// 3. Neither found: generic 4-locale Worker label ([AppLocalizations.worker]).
///
/// Never exposes raw session IDs or appends a short-ID suffix.
String resolveRoleChangeWorkerName({
  required String workerSessionId,
  required List<ProjectAgentWorker> workers,
  required AppLocalizations strings,
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
  VisibleCatalogSessionIndex? sessionIndex,
}) {
  final index =
      sessionIndex ??
      VisibleCatalogSessionIndex.fromCatalog(
        catalog: catalog,
        host: host,
        isVisible: isVisible,
      );
  final changeId = workerSessionId.trim();
  final changeSession = index.resolve(changeId);
  final changeCanonicalId = changeSession?.id;

  ProjectAgentWorker? currentMember;
  for (final worker in workers) {
    final workerId = worker.sessionId.trim();
    if (workerId == changeId) {
      currentMember = worker;
      break;
    }
    if (changeCanonicalId != null &&
        index.resolve(workerId)?.id == changeCanonicalId) {
      currentMember = worker;
      break;
    }
  }

  if (currentMember != null) {
    final session = changeSession ?? index.resolve(currentMember.sessionId);
    if (session != null) {
      return _workerTitle(session, strings);
    }
    final slotName = currentMember.name.trim();
    return slotName.isNotEmpty ? slotName : strings.worker;
  }

  if (changeSession != null) {
    return _workerTitle(changeSession, strings);
  }
  return strings.worker;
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
