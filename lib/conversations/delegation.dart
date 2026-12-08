import 'package:agentkib_client/agentkib_client.dart';

import '../core/strings.dart';
import '../hosts/host_repository.dart';
import 'worker_display_name.dart';

/// How a list or a conversation page names a Project Agent or a Worker: a
/// short [text] for the mark, and a fuller [label] for screen readers and
/// tooltips. A Worker names the Project Agent it works for.
typedef DelegationMark = ({String text, String label, bool lead});

DelegationMark? delegationMark(
  SessionOrchestration? role,
  AppLocalizations s, {
  ConversationCatalog? catalog,
  HostRepository? host,
  SessionVisibilityFilter? isVisible,
}) {
  if (role == null) return null;
  if (role.isLead) {
    final text = switch (role) {
      _ when role.recovering => '${s.projectAgent} · ${s.delegationRecovering}',
      _ when role.needsPerson => '${s.projectAgent} · ${s.delegationPaused}',
      _ => s.projectAgent,
    };
    return (text: text, label: text, lead: true);
  }
  if (!role.isWorker) return null;
  final visibleSessions = visibleCatalogSessionsById(
    catalog: catalog,
    host: host,
    isVisible: isVisible,
  );
  final lead = role.leadId == null ? null : visibleSessions[role.leadId!];
  final leadTitle = lead == null
      ? s.projectAgent
      : displaySessionTitle(lead.title, s.untitledSession);
  final label = s.workerOf(leadTitle);
  return (text: label, label: label, lead: false);
}
