import 'package:agentkib_client/agentkib_client.dart';

import '../core/strings.dart';
import '../ui/agent_identity.dart';
import '../ui/status_tag.dart';

/// What a conversation in a list is doing, as the computer reports it.
enum SessionActivity {
  /// An approval or a question waits for the person.
  waiting,

  /// A turn runs in AgentKib, or in a terminal connected to it.
  running,

  /// A turn runs in an app outside AgentKib, such as the Codex app or CLI.
  external,

  /// A terminal connected to AgentKib has the conversation, idle.
  terminal;

  /// The tag's status family.
  AppStatus get status => switch (this) {
    waiting => AppStatus.waiting,
    running || external => AppStatus.running,
    terminal => AppStatus.idle,
  };

  /// Whether a turn runs now, in AgentKib or elsewhere.
  bool get isRunning => this == running || this == external;

  /// The tag's text; null keeps the status's own label. Rows keep to three
  /// short labels: needs you, running and terminal.
  String? label(AppLocalizations s) =>
      this == terminal ? s.terminalBadge : null;

  /// Where the turn of [session] runs, for the start of its row's detail
  /// line: the Codex app or a connected terminal. Null in AgentKib itself.
  String? place(AppLocalizations s, SessionSummary session) => switch (this) {
    external => s.inAgent(agentName(session.agent)),
    running when session.continuation?.executionLocation == 'terminal' =>
      s.inTerminal,
    _ => null,
  };
}

/// Whether the catalog itself says [session] waits for the person: by its
/// mark, or by the status of its continuation.
bool reportsWaiting(SessionSummary session) =>
    session.pendingInteraction ||
    const {
      'awaiting-approval',
      'waiting-input',
    }.contains(session.continuation?.status);

/// What a list shows [session] doing. [waiting] holds the conversations whose
/// live state the inbox found holding an approval or a question.
///
/// Only what the computer reports counts: a request waiting for the person,
/// and a turn running in AgentKib, in a connected terminal or in the Codex
/// app. A conversation that another client only has open, a runner that
/// stays after its turn, and an outcome to verify show nothing, as on the
/// desktop. Archived conversations show nothing either; callers leave out
/// a cached catalog, whose states are old.
SessionActivity? sessionActivity(
  SessionSummary session, {
  Set<String> waiting = const {},
}) {
  if (session.archived) return null;
  if (reportsWaiting(session) || waiting.contains(session.id)) {
    return SessionActivity.waiting;
  }
  final state = session.continuation;
  if (state?.status == 'outcome-unknown' ||
      state?.reason == 'control-outcome-unconfirmed') {
    return null;
  }
  if (state?.status == 'running' || state?.status == 'starting') {
    return SessionActivity.running;
  }
  if (session.externalTurn?.running == true) return SessionActivity.external;
  if (state?.executionLocation == 'terminal' &&
      session.agent == 'claude-code') {
    return SessionActivity.terminal;
  }
  return null;
}
