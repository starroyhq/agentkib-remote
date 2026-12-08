import 'package:agentkib_client/agentkib_client.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Default number of visible session rows per project before collapsing behind
/// the trailing "Show more" control (P17).
const int defaultProjectSessionLimit = 5;

/// Partition of a single project's ordered sessions into initially visible rows
/// and collapsed overflow rows.
class ProjectSessionPartition {
  const ProjectSessionPartition({
    required this.visible,
    required this.hidden,
    required this.hasOverflow,
  });

  final List<SessionSummary> visible;
  final List<SessionSummary> hidden;
  final bool hasOverflow;
}

/// Splits an already ordered list of project [sessions] into at most [limit]
/// regular rows while never hiding any pinned session or any session in
/// [retained] (such as the currently selected session in the iPad sidebar).
ProjectSessionPartition partitionProjectSessions(
  List<SessionSummary> sessions, {
  Set<String> retained = const {},
  int limit = defaultProjectSessionLimit,
}) {
  final visible = <SessionSummary>[];
  final hidden = <SessionSummary>[];
  var hasOverflow = false;
  for (var i = 0; i < sessions.length; i++) {
    final session = sessions[i];
    if (i < limit || session.pinned == true) {
      visible.add(session);
    } else if (retained.contains(session.id)) {
      visible.add(session);
    } else {
      hasOverflow = true;
      hidden.add(session);
    }
  }
  return ProjectSessionPartition(
    visible: visible,
    hidden: hidden,
    hasOverflow: hasOverflow,
  );
}

/// Strictly in-memory tracking of which projects have expanded past the
/// default 5-session limit during the current app run.
///
/// Intentionally never persisted: switching sessions, projects, or tabs within
/// the same run keeps the expansion intact, while restarting the app resets
/// every project back to 5 visible rows.
class CatalogProjectExpansion extends ChangeNotifier {
  final _expanded = <String>{};

  static String _key(String computer, String groupId) => '$computer\n$groupId';

  bool isExpanded(String computer, String groupId) =>
      _expanded.contains(_key(computer, groupId));

  void toggle(String computer, String groupId) {
    final key = _key(computer, groupId);
    if (!_expanded.add(key)) {
      _expanded.remove(key);
    }
    notifyListeners();
  }
}

final catalogProjectExpansionProvider = ChangeNotifierProvider(
  (ref) => CatalogProjectExpansion(),
);
