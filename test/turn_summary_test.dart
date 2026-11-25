import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/turn_summary.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

ConversationItem _item(
  String id,
  String kind, {
  String? turn,
  String? at,
  String content = '',
  String? tool,
  String? status,
  bool truncated = false,
  Map<String, Object?>? toolDetail,
  Map<String, Object?>? turnMeta,
}) => ConversationItem.fromJson({
  'id': id,
  'kind': kind,
  'turn_id': ?turn,
  'timestamp': ?at,
  'content': content,
  'tool_name': ?tool,
  'tool_status': ?status,
  'truncated': truncated,
  'tool': ?toolDetail,
  'turn_meta': ?turnMeta,
});

ConversationItem _user(String id, {String? turn, String? at}) =>
    _item(id, 'user-message', turn: turn, at: at, content: 'Do it');

ConversationItem _agent(
  String id, {
  String? turn,
  String? at,
  Map<String, Object?>? turnMeta,
}) => _item(
  id,
  'agent-message',
  turn: turn,
  at: at,
  content: 'Done',
  turnMeta: turnMeta,
);

ConversationItem _tool(
  String id,
  String name, {
  String? turn,
  String? at,
  String content = '',
  String status = 'completed',
  bool truncated = false,
  Map<String, Object?>? toolDetail,
  Map<String, Object?>? turnMeta,
}) => _item(
  id,
  'tool-summary',
  turn: turn,
  at: at,
  content: content,
  tool: name,
  status: status,
  truncated: truncated,
  toolDetail: toolDetail,
  turnMeta: turnMeta,
);

Map<String, Object?> _diff(
  String path, {
  int added = 0,
  int removed = 0,
  String? preview,
  bool truncated = false,
}) => {
  'type': 'diff',
  'path': path,
  'change': 'update',
  'added': added,
  'removed': removed,
  'preview': ?preview,
  'truncated': truncated,
};

const _patch = '''
diff --git a/lib/a.dart b/lib/a.dart
index 1111111..2222222 100644
--- a/lib/a.dart
+++ b/lib/a.dart
@@ -1,2 +1,3 @@
 one
-two
+three
+four
''';

void main() {
  test('the turn is the items sharing the last turn ID', () {
    final facts = latestTurn([
      _user('u1', turn: 't1', at: '2026-10-15T06:00:00Z'),
      _tool('a', 'apply_patch', turn: 't1', at: '2026-10-15T06:01:00Z'),
      _agent('m1', turn: 't1', at: '2026-10-15T06:02:00Z'),
      _user('u2', turn: 't2', at: '2026-10-15T07:00:00Z'),
      _tool('b', 'exec_command', turn: 't2', at: '2026-10-15T07:00:30Z'),
      _tool('c', 'apply_patch', turn: 't2', at: '2026-10-15T07:03:00Z'),
      _agent('m2', turn: 't2', at: '2026-10-15T07:12:00Z'),
    ])!;
    expect(facts.turnId, 't2');
    // The first turn's file change is not counted again.
    expect(facts.fileChanges, 1);
    expect(facts.duration, const Duration(minutes: 12));
    expect(facts.endedAt, DateTime.parse('2026-10-15T07:12:00Z'));
    expect(facts.failure, isNull);
  });

  test('missing or identical timestamps leave the duration out', () {
    final none = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'Bash', turn: 't'),
      _agent('m', turn: 't'),
    ])!;
    expect(none.duration, isNull);
    expect(none.endedAt, isNull);
    // A history read again stamps every item with the time of the read.
    final same = latestTurn([
      _user('u', turn: 't', at: '2026-10-15T06:00:00Z'),
      _agent('m', turn: 't', at: '2026-10-15T06:00:00Z'),
    ])!;
    expect(same.duration, isNull);
    final one = latestTurn([
      _user('u', turn: 't'),
      _agent('m', turn: 't', at: '2026-10-15T06:00:00Z'),
    ])!;
    expect(one.duration, isNull);
  });

  test('without turn IDs the turn follows the last message and has no '
      'duration', () {
    final facts = latestTurn([
      _user('u1', at: '2026-10-15T06:00:00Z'),
      _tool('a', 'Edit', at: '2026-10-15T06:01:00Z'),
      _user('u2', at: '2026-10-15T07:00:00Z'),
      _tool('b', 'Write', at: '2026-10-15T07:01:00Z'),
      _tool('c', 'Edit', at: '2026-10-15T07:02:00Z'),
      _agent('m', at: '2026-10-15T07:03:00Z'),
    ])!;
    expect(facts.turnId, isNull);
    expect(facts.fileChanges, 2);
    expect(facts.duration, isNull);
    expect(facts.endedAt, DateTime.parse('2026-10-15T07:03:00Z'));
  });

  test('managed Claude restores an ID-less summary from its history item', () {
    const oldSummary = {
      'outcome': 'completed',
      'duration_ms': 2750,
      'summary': {
        'checks': [
          {'name': 'pnpm lint', 'status': 'passed'},
        ],
      },
    };
    // The desktop restores this metadata on the native tool result by its
    // item ID. The persisted item itself has no turn_id.
    final history = [
      _user('older-user'),
      _agent('older-answer', turnMeta: oldSummary),
      _user('latest-user'),
      _tool(
        'toolu_only_history',
        'Bash',
        turnMeta: {
          'outcome': 'completed',
          'duration_ms': 10,
          'summary': {
            'checks': [
              {'name': 'npm test', 'status': 'passed'},
            ],
          },
        },
      ),
    ];
    for (final page in [
      history,
      [history.last],
      [...history.take(2), history.last],
    ]) {
      final facts = latestTurn(page, hasOlder: true)!;
      expect(facts.turnId, isNull);
      expect(facts.outcome, 'completed');
      expect(facts.duration, const Duration(milliseconds: 10));
      expect(facts.report?.checks?.map((check) => check.name), ['npm test']);
      expect(facts.report?.checks?.single.status, TurnCheckStatus.passed);
    }
    expect(
      latestTurn([...history, _user('new-user'), _agent('new-answer')])?.report,
      isNull,
    );
    expect(latestTurn([_agent('new-answer')], hasOlder: true), isNull);
  });

  test('an explicit-ID turn report cannot summarize an ID-less turn', () {
    final facts = latestTurn([
      _user('u'),
      _agent(
        'late-explicit-reply',
        turn: 'earlier',
        turnMeta: {
          'outcome': 'completed',
          'summary': {
            'checks': [
              {'name': 'pnpm lint', 'status': 'passed'},
            ],
          },
        },
      ),
      _agent('latest-reply'),
    ])!;
    expect(facts.turnId, isNull);
    expect(facts.report, isNull);
  });

  test('line counts need a readable patch on every file change', () {
    final none = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'apply_patch', turn: 't'),
      _agent('m', turn: 't'),
    ])!;
    expect(none.fileChanges, 1);
    expect(none.additions, isNull);
    expect(none.deletions, isNull);

    final whole = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'apply_patch', turn: 't', content: _patch),
      _tool('b', 'apply_patch', turn: 't', content: _patch),
    ])!;
    expect((whole.additions, whole.deletions), (4, 2));
    expect(whole.distinctFiles, 1);

    final partial = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'apply_patch', turn: 't', content: _patch),
      _tool('b', 'apply_patch', turn: 't'),
    ])!;
    expect(partial.additions, isNull);

    final cut = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'apply_patch', turn: 't', content: _patch, truncated: true),
    ])!;
    expect(cut.additions, isNull);
  });

  test('a turn that may have begun on an older page is not summarised', () {
    final items = [
      _tool('a', 'exec_command', turn: 't'),
      _agent('m', turn: 't'),
    ];
    expect(latestTurn(items, hasOlder: true), isNull);
    expect(latestTurn(items), isNotNull);
    expect(latestTurn([_agent('m')], hasOlder: true), isNull);
    // The person's message at the top starts the turn.
    expect(
      latestTurn([_user('u', turn: 't'), ...items], hasOlder: true),
      isNotNull,
    );
  });

  test(
    'a scoped host summary survives history paging without guessed totals',
    () {
      final items = [
        _agent(
          'm',
          turn: 't',
          turnMeta: {
            'summary': {
              'checks': [
                {'name': 'swift test', 'status': 'passed'},
              ],
            },
            'outcome': 'completed',
          },
        ),
      ];
      final facts = latestTurn(items, hasOlder: true)!;
      expect(facts.turnId, 't');
      expect(facts.report?.checks?.single.status, TurnCheckStatus.passed);
      expect(facts.distinctFiles, isNull);
      expect(facts.additions, isNull);
      expect(facts.duration, isNull);
    },
  );

  test('nothing after the last message is not a turn yet', () {
    expect(latestTurn(const []), isNull);
    expect(latestTurn([_agent('m'), _user('u')]), isNull);
  });

  test('only a failed last tool call is the failure', () {
    final failed = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'exec_command', turn: 't', status: 'failed'),
      _agent('m', turn: 't'),
    ])!;
    expect(failed.failure?.item.id, 'a');
    // Recovered by a later call.
    final recovered = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'exec_command', turn: 't', status: 'failed'),
      _tool('b', 'exec_command', turn: 't'),
    ])!;
    expect(recovered.failure, isNull);
    // A refused request is the person's decision, not a failure.
    final declined = latestTurn([
      _user('u', turn: 't'),
      _tool('a', 'exec_command', turn: 't', status: 'declined'),
    ])!;
    expect(declined.failure, isNull);
  });

  test('the failure keeps the last three output lines and an exit code', () {
    final failure = ToolFailure(
      _tool(
        'a',
        'shell',
        status: 'failed',
        content:
            'Building com.example.app for device…\n\n'
            'Compiling 12 files\n'
            'Error: No signing certificate "iOS Development" found\n'
            'Encountered error while building for device.\n'
            'Exit code: 1\n',
      ),
    );
    expect(failure.output, [
      'Error: No signing certificate "iOS Development" found',
      'Encountered error while building for device.',
      'Exit code: 1',
    ]);
    expect(failure.exitCode, 1);
    expect(failure.hasLog, isTrue);

    final empty = ToolFailure(_tool('b', 'Bash', status: 'failed'));
    expect(empty.output, isEmpty);
    expect(empty.exitCode, isNull);
    expect(empty.hasLog, isFalse);
  });

  test('turn_meta.duration_ms overrides the timestamp inference', () {
    final facts = latestTurn([
      _user('u', turn: 't', at: '2026-10-15T06:00:00Z'),
      _tool('a', 'exec_command', turn: 't', at: '2026-10-15T06:05:00Z'),
      _agent(
        'm',
        turn: 't',
        at: '2026-10-15T06:12:00Z',
        turnMeta: {'duration_ms': 5000},
      ),
    ])!;
    // 上报的用时优先于时间戳推算出的 12 分钟。
    expect(facts.duration, const Duration(milliseconds: 5000));
  });

  test('turn file changes merge by path and skip failed calls', () {
    final files = turnFileChanges([
      _user('u', turn: 't'),
      _tool(
        'a',
        'apply_patch',
        turn: 't',
        toolDetail: {
          'kind': 'edit',
          'content': [_diff('src/a.ts', added: 2, removed: 1, preview: '+x')],
        },
      ),
      _tool(
        'b',
        'apply_patch',
        turn: 't',
        toolDetail: {
          'kind': 'edit',
          'content': [
            _diff('src/a.ts', added: 3, removed: 0, preview: '+y'),
            _diff('src/b.ts', added: 1, removed: 0),
          ],
        },
      ),
      _tool(
        'c',
        'apply_patch',
        turn: 't',
        status: 'failed',
        toolDetail: {
          'kind': 'edit',
          'content': [_diff('src/c.ts', added: 9, removed: 9, preview: '+z')],
        },
      ),
      _agent('m', turn: 't'),
    ]);
    expect(files.map((file) => file.path), ['src/a.ts', 'src/b.ts']);
    expect((files[0].added, files[0].removed), (5, 1));
    expect(files[0].previews, ['+x', '+y']);
    expect(files[0].truncated, isFalse);
    expect((files[1].added, files[1].removed), (1, 0));
    expect(files[1].previews, isEmpty);
    // 没有预览意味着文件会被列出但无法展开。
    expect(files[1].truncated, isTrue);
  });

  test('turns split by turn ID and fall back to the last message', () {
    final byId = conversationTurns([
      _user('u1', turn: 't1'),
      _tool('a', 'exec_command', turn: 't1'),
      _user('u2', turn: 't2'),
      _tool('b', 'exec_command', turn: 't2'),
    ]);
    expect(byId.map((turn) => turn.map((item) => item.id).toList()), [
      ['u1', 'a'],
      ['u2', 'b'],
    ]);
    final byMessage = conversationTurns([
      _user('u1'),
      _tool('a', 'Edit'),
      _user('u2'),
      _tool('b', 'Edit'),
    ]);
    expect(byMessage.map((turn) => turn.map((item) => item.id).toList()), [
      ['u1', 'a'],
      ['u2', 'b'],
    ]);
  });

  test('additions go after the draft and never replace it', () {
    expect(appendToDraft('', 'Continue'), 'Continue');
    expect(appendToDraft('  ', 'Continue'), 'Continue');
    expect(
      appendToDraft('Fix login', 'Run the tests first'),
      'Fix login\nRun the tests first',
    );
    expect(appendToDraft('Fix login\n', 'Run'), 'Fix login\nRun');
  });

  testWidgets('durations read in whole units', (tester) async {
    late AppLocalizations s;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            s = context.strings;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(turnDuration(s, const Duration(milliseconds: 300)), '1 s');
    expect(turnDuration(s, const Duration(seconds: 45)), '45 s');
    expect(turnDuration(s, const Duration(minutes: 12, seconds: 40)), '12 min');
    expect(turnDuration(s, const Duration(hours: 1, minutes: 5)), '1 h 5 min');
  });
}
