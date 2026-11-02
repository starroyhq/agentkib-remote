import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/session_activity.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/ui/status_tag.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

SessionSummary _session({
  String agent = 'codex',
  bool archived = false,
  bool pending = false,
  JsonMap? continuation,
  JsonMap? externalTurn,
}) => SessionSummary.fromJson({
  'id': 'synthetic-session',
  'workspace_id': 'synthetic-workspace',
  'agent': agent,
  'archived': archived,
  'pendingInteraction': pending,
  'continuation': ?continuation,
  'externalTurn': ?externalTurn,
});

void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  test('an approval or answer takes priority over a running indicator', () {
    for (final session in [
      _session(pending: true, continuation: {'status': 'running'}),
      _session(
        continuation: {'status': 'awaiting-approval'},
        externalTurn: {'status': 'running'},
      ),
      _session(continuation: {'status': 'waiting-input'}),
    ]) {
      expect(sessionActivity(session), SessionActivity.waiting);
      expect(reportsWaiting(session), isTrue);
    }
    final liveWaiting = _session(continuation: {'status': 'starting'});
    expect(
      sessionActivity(liveWaiting, waiting: {liveWaiting.id}),
      SessionActivity.waiting,
    );
    expect(
      sessionActivity(liveWaiting, waiting: {'another-session'}),
      SessionActivity.running,
    );
  });

  test('archived conversations never display stale live activity', () {
    final session = _session(
      archived: true,
      pending: true,
      continuation: {'status': 'running', 'executionLocation': 'terminal'},
      externalTurn: {'status': 'running'},
    );
    expect(sessionActivity(session, waiting: {session.id}), isNull);
  });

  test('an unconfirmed operation does not look like a running turn', () {
    for (final continuation in [
      {'status': 'outcome-unknown'},
      {'status': 'running', 'reason': 'control-outcome-unconfirmed'},
    ]) {
      expect(
        sessionActivity(
          _session(
            continuation: continuation,
            externalTurn: {'status': 'running'},
          ),
        ),
        isNull,
      );
    }
  });

  test('running activity distinguishes a connected terminal from the app', () {
    final terminal = _session(
      continuation: {'status': 'running', 'executionLocation': 'terminal'},
    );
    final app = _session(
      continuation: {'status': 'starting', 'executionLocation': 'agentkib'},
    );
    expect(sessionActivity(terminal), SessionActivity.running);
    expect(sessionActivity(terminal)!.place(en, terminal), en.inTerminal);
    expect(sessionActivity(app), SessionActivity.running);
    expect(sessionActivity(app)!.place(en, app), isNull);
    expect(SessionActivity.running.status, AppStatus.running);
    expect(SessionActivity.running.isRunning, isTrue);
  });

  test(
    'external activity requires an active turn and identifies the agent',
    () {
      final session = _session(
        agent: 'claude-code',
        externalTurn: {'status': 'running'},
      );
      final activity = sessionActivity(session)!;
      expect(activity, SessionActivity.external);
      expect(activity.place(en, session), en.inAgent('Claude Code'));
      expect(activity.status, AppStatus.running);
      expect(activity.isRunning, isTrue);
      for (final status in ['idle', 'completed', 'starting']) {
        expect(
          sessionActivity(_session(externalTurn: {'status': status})),
          isNull,
        );
      }
    },
  );

  test('an idle Claude terminal is identified without implying execution', () {
    final session = _session(
      agent: 'claude-code',
      continuation: {'status': 'idle', 'executionLocation': 'terminal'},
    );
    final activity = sessionActivity(session)!;
    expect(activity, SessionActivity.terminal);
    expect(activity.status, AppStatus.idle);
    expect(activity.isRunning, isFalse);
    expect(activity.label(en), en.terminalBadge);
    expect(activity.place(en, session), isNull);
    expect(
      sessionActivity(
        _session(
          continuation: {'status': 'idle', 'executionLocation': 'terminal'},
        ),
      ),
      isNull,
    );
  });

  test(
    'older hosts and clients that only have a conversation open stay unmarked',
    () {
      expect(sessionActivity(_session()), isNull);
      expect(
        sessionActivity(
          _session(
            continuation: {
              'status': 'idle',
              'executionLocation': 'external',
              'ownershipReason': 'external-client',
            },
          ),
        ),
        isNull,
      );
    },
  );
}
