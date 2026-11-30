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

void main() {
  test('only a failed last tool in the latest turn is diagnosed', () {
    final failed = _tool('a', 'exec_command', turn: 't', status: 'failed');
    final user = _user('u', turn: 't');
    final response = _agent('m', turn: 't');

    final diagnosis = latestTurnFailure([user, failed, response]);
    expect(diagnosis?.turnId, 't');
    expect(diagnosis?.failure.item.id, 'a');
    expect(
      latestTurnFailure([user, failed, _tool('b', 'exec_command', turn: 't')]),
      isNull,
    );
    expect(
      latestTurnFailure([
        user,
        failed,
        _user('next-u', turn: 'next'),
        _agent('next-m', turn: 'next'),
      ]),
      isNull,
    );
    expect(
      latestTurnFailure([
        user,
        _tool('c', 'exec_command', turn: 't', status: 'declined'),
      ]),
      isNull,
    );
  });

  test('an older page needs evidence from the same turn for diagnostics', () {
    final failed = _tool('failed', 'Bash', status: 'failed');
    const report = {
      'summary': {
        'checks': [
          {'name': 'dart test', 'status': 'failed'},
        ],
      },
    };
    expect(latestTurnFailure([failed], hasOlder: true), isNull);
    expect(
      latestTurnFailure([
        _agent('old-reply', turn: 'old', turnMeta: report),
        failed,
      ], hasOlder: true),
      isNull,
    );
    expect(
      latestTurnFailure([_user('u'), failed], hasOlder: true)?.failure.item.id,
      'failed',
    );
    final sameTurn = latestTurnFailure([
      failed,
      _agent('error', turnMeta: {...report, 'outcome': 'failed'}),
    ], hasOlder: true);
    expect(sameTurn?.outcome, 'failed');
    expect(sameTurn?.failure.item.id, 'failed');
    expect(
      latestTurnFailure([
        failed,
        _agent('completed', turnMeta: {...report, 'outcome': 'completed'}),
      ], hasOlder: true),
      isNull,
    );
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
