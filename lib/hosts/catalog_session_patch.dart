import 'package:agentkib_client/agentkib_client.dart';

/// Apply the host's existing Web catalog projection only to known rows.
/// Additions, removals and changes of identity or scope use a full read.
({ConversationCatalog catalog, bool needsReadState})? applyCatalogSessionPatch(
  ConversationCatalog catalog,
  Object? value,
) {
  if (value is! Map || value['updates'] is! List) return null;
  final updates = value['updates'] as List;
  if (updates.length > 256) return null;
  final bySession = <(String, String), Map>{};
  for (final update in updates) {
    if (update is! Map ||
        update['sessionId'] is! String ||
        update['workspaceId'] is! String ||
        update['auxiliary'] != false ||
        update.keys.any(
          (key) => !{
            'sessionId',
            'workspaceId',
            'auxiliary',
            'activityVersion',
            'continuation',
            'externalTurn',
            'updatedAt',
            'title',
            'archived',
            'row',
          }.contains(key),
        )) {
      return null;
    }
    final version = update['activityVersion'];
    final hasActivity =
        update.containsKey('continuation') ||
        update.containsKey('externalTurn');
    if ((update.containsKey('activityVersion') &&
            (!_validActivityVersion(version) ||
                !update.containsKey('continuation') ||
                !update.containsKey('externalTurn'))) ||
        (!hasActivity &&
            ![
              'updatedAt',
              'title',
              'archived',
              'row',
            ].any(update.containsKey)) ||
        !_validContinuation(update['continuation']) ||
        !_validExternalTurn(update['externalTurn']) ||
        (update['updatedAt'] != null && update['updatedAt'] is! String) ||
        (update['title'] != null && update['title'] is! String) ||
        (update.containsKey('archived') && update['archived'] is! bool) ||
        (update.containsKey('row') && update['row'] is! Map<String, Object?>)) {
      return null;
    }
    final key = (
      update['workspaceId'] as String,
      update['sessionId'] as String,
    );
    if (bySession.containsKey(key)) return null;
    bySession[key] = update;
  }
  if (bySession.isEmpty) return (catalog: catalog, needsReadState: false);

  final rows = [...catalog.sessions];
  var changed = false, needsReadState = false;
  for (var i = 0; i < rows.length; i++) {
    final row = rows[i];
    final update = bySession.remove((row.workspaceId, row.id));
    if (update == null) continue;
    if (row.origin == 'auxiliary') return null;
    final oldVersion = row.json['activityVersion'];
    final replacement = update['row'];
    final next = {...row.json};
    if (replacement is Map<String, Object?>) {
      if (!_matchesRow(row, replacement)) return null;
      next
        ..clear()
        ..addAll(replacement);
      // The wire projection omits read and interaction state. A new result
      // still gets a verified full read on the normal five-second cadence.
      for (final key in ['readState', 'pendingInteraction']) {
        if (row.json.containsKey(key)) next[key] = row.json[key];
      }
      if (_olderActivity(next['activityVersion'], oldVersion)) {
        for (final key in ['activityVersion', 'continuation', 'externalTurn']) {
          if (row.json.containsKey(key)) {
            next[key] = row.json[key];
          } else {
            next.remove(key);
          }
        }
      }
    }
    final version = update['activityVersion'];
    final newActivity = !_olderActivity(version, next['activityVersion']);
    if (newActivity &&
        (update.containsKey('continuation') ||
            update.containsKey('externalTurn'))) {
      if (version == null) {
        next.remove('activityVersion');
      } else {
        next['activityVersion'] = version;
      }
      for (final key in ['continuation', 'externalTurn']) {
        if (update.containsKey(key)) next[key] = update[key];
      }
    }
    if (update.containsKey('updatedAt')) {
      next['updated_at'] = update['updatedAt'];
    }
    for (final key in ['title', 'archived']) {
      if (update.containsKey(key)) next[key] = update[key];
    }
    needsReadState |= next['updated_at'] != row.json['updated_at'];
    if (!sameJson(next, row.json)) {
      rows[i] = SessionSummary.fromJson(next);
      changed = true;
    }
  }
  if (bySession.isNotEmpty) return null;
  return (
    catalog: changed ? catalog.withSessionRows(rows) : catalog,
    needsReadState: needsReadState,
  );
}

bool _validActivityVersion(Object? value) =>
    value is int && value >= 0 && value <= 9007199254740991;

bool _olderActivity(Object? candidate, Object? current) =>
    candidate is int && current is int && candidate < current;

bool _matchesRow(SessionSummary existing, JsonMap row) =>
    row['id'] == existing.id &&
    row['workspace_id'] == existing.workspaceId &&
    row['agent'] == existing.agent &&
    row['origin'] == existing.origin &&
    (row['availability'] == 'readable' ||
        row['availability'] == 'metadata-only') &&
    row['archived'] is bool &&
    row['sidechain'] is bool &&
    (!row.containsKey('activityVersion') ||
        _validActivityVersion(row['activityVersion'])) &&
    !row.containsKey('readState') &&
    !row.containsKey('pendingInteraction') &&
    _validContinuation(row['continuation']) &&
    _validExternalTurn(row['externalTurn']);

bool _validContinuation(Object? value) =>
    value == null ||
    value is Map &&
        value['status'] is String &&
        (value['executionLocation'] == null ||
            {
              'agentkib',
              'terminal',
              'external',
            }.contains(value['executionLocation'])) &&
        (value['ownershipReason'] == null ||
            value['ownershipReason'] is String) &&
        (value['reason'] == null || value['reason'] is String) &&
        (value['backgroundTasks'] == null ||
            value['backgroundTasks'] is int &&
                (value['backgroundTasks'] as int) >= 0);

bool _validExternalTurn(Object? value) =>
    value == null ||
    value is Map &&
        value['status'] == 'running' &&
        value.containsKey('startedAt') &&
        (value['startedAt'] == null || value['startedAt'] is String) &&
        (value['turnId'] == null || value['turnId'] is String);
