import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';
import 'support.dart';

void main() {
  final tools = fixture('toolDetails');
  JsonMap detail(String name) => jsonObject(tools[name]);

  group('ConversationItem.tool / turnMeta', () {
    test('旧 host JSON 不带字段时返回 null，不抛异常', () {
      final plain = item('m1', kind: 'agent-message', content: 'hi');
      expect(plain.tool, isNull);
      expect(plain.turnMeta, isNull);
    });

    test('turn_meta 解析 duration_ms 与 outcome', () {
      final it = item('t1', kind: 'tool-summary', turnMeta: fixture('turnMeta'));
      expect(it.turnMeta!.durationMs, 1500);
      expect(it.turnMeta!.outcome, 'completed');
    });
  });

  group('工具详情内容解析', () {
    test('terminal 条目解析命令、输出、退出码与截断', () {
      final it = item('e1', kind: 'tool-summary', tool: detail('executeFailed'));
      final tool = it.tool!;
      expect(tool.kind, 'execute');
      expect(tool.title, 'npm test');
      final terminal = tool.content.single as ConversationToolTerminalContent;
      expect(terminal.command, 'npm test');
      expect(terminal.output, contains('AssertionError'));
      expect(terminal.exitCode, 1);
      expect(terminal.hasExitCode, isTrue);
      expect(terminal.truncated, isTrue);
    });

    test('diff 条目解析路径、变更、增删与预览', () {
      final it = item('d1', kind: 'tool-summary', tool: detail('editA'));
      final diff = it.tool!.content.single as ConversationToolDiffContent;
      expect(diff.path, 'src/a.ts');
      expect(diff.change, 'update');
      expect(diff.added, 2);
      expect(diff.removed, 1);
      expect(diff.preview, '+x');
      expect(diff.movePath, isNull);
    });

    test('text 条目解析并忽略未知 type 条目', () {
      final it = item('x1', kind: 'tool-summary', tool: detail('mixedContent'));
      final content = it.tool!.content;
      // text + terminal 保留，mystery 被忽略。
      expect(content.length, 2);
      final text = content.first as ConversationToolTextContent;
      expect(text.label, 'output');
      expect(text.text, 'done');
      expect(content[1], isA<ConversationToolTerminalContent>());
    });

    test('exit_code 为显式 null 与字段缺失可区分', () {
      final nullExit =
          item('n1', kind: 'tool-summary', tool: detail('terminalNullExit'))
                  .tool!
                  .content
                  .single
              as ConversationToolTerminalContent;
      expect(nullExit.exitCode, isNull);
      expect(nullExit.hasExitCode, isTrue);

      final noExit =
          item('n2', kind: 'tool-summary', tool: detail('terminalNoExit'))
                  .tool!
                  .content
                  .single
              as ConversationToolTerminalContent;
      expect(noExit.exitCode, isNull);
      expect(noExit.hasExitCode, isFalse);
    });

    test('locations / mcp / agent 解析', () {
      final read = item('r1', kind: 'tool-summary', tool: detail('read')).tool!;
      expect(read.locations.single.path, 'src/a.ts');
      expect(read.locations.single.line, 3);

      final mcp = item('p1', kind: 'tool-summary', tool: detail('mcp')).tool!;
      expect(mcp.mcp!.server, 'files');
      expect(mcp.mcp!.tool, 'list');

      final agent =
          item('a1', kind: 'tool-summary', tool: detail('agentSpawn')).tool!;
      expect(agent.agent!.action, 'spawn');
      expect(agent.agent!.name, 'builder');
    });
  });

  group('isHiddenWrapperTool', () {
    test('children>0 且未失败 => true', () {
      final wrapper =
          item('w1', kind: 'tool-summary', tool: detail('wrapper'));
      expect(isHiddenWrapperTool(wrapper), isTrue);
    });

    test('失败 => false', () {
      final failed = item(
        'w2',
        kind: 'tool-summary',
        tool: detail('wrapper'),
        status: 'failed',
      );
      expect(isHiddenWrapperTool(failed), isFalse);
    });

    test('无 children => false', () {
      final noChildren = item(
        'w3',
        kind: 'tool-summary',
        tool: detail('read'),
      );
      expect(isHiddenWrapperTool(noChildren), isFalse);
    });
  });

  group('isHiddenBlankMessage', () {
    test('隐藏纯空白 agent-message 与空 user-message（对齐桌面 #409）', () {
      expect(
        isHiddenBlankMessage(
          item('b1', kind: 'agent-message', content: ' \n\t '),
        ),
        isTrue,
      );
      expect(
        isHiddenBlankMessage(item('b2', kind: 'user-message', content: '   ')),
        isTrue,
      );
    });

    test('保留含文本、附件、图片、截断标记、提问或汇报卡的消息，以及工具和压缩分界线', () {
      expect(
        isHiddenBlankMessage(item('a1', kind: 'agent-message', content: 'Done')),
        isFalse,
      );
      expect(
        isHiddenBlankMessage(
          ConversationItem.fromJson({
            'id': 'a2',
            'kind': 'agent-message',
            'content': '',
            'attachment_count': 1,
          }),
        ),
        isFalse,
      );
      expect(
        isHiddenBlankMessage(
          ConversationItem.fromJson({
            'id': 'a3',
            'kind': 'agent-message',
            'content': '',
            'truncated': true,
          }),
        ),
        isFalse,
      );
      expect(
        isHiddenBlankMessage(
          ConversationItem.fromJson({
            'id': 'a4',
            'kind': 'agent-message',
            'content': '',
            'questionnaire': {
              'status': 'pending',
              'questions': [
                {'id': 'q1', 'question': 'Pick one?', 'options': <Object>[]},
              ],
            },
          }),
        ),
        isFalse,
      );
      expect(
        isHiddenBlankMessage(
          ConversationItem.fromJson({
            'id': 'u1',
            'kind': 'user-message',
            'content': '',
            'images': [
              {'id': 'img-1', 'mime': 'image/png'},
            ],
          }),
        ),
        isFalse,
      );
      expect(
        isHiddenBlankMessage(
          ConversationItem.fromJson({
            'id': 'u2',
            'kind': 'user-message',
            'content': '',
            'worker_reports': {
              'report_id': 'r1',
              'parts': [
                {
                  'kind': 'completed',
                  'worker_session_id': 'w1',
                  'worker_name': 'api',
                  'agent': 'codex',
                  'occurred_at': '2026-11-27T01:00:00Z',
                },
              ],
            },
          }),
        ),
        isFalse,
      );
      expect(
        isHiddenBlankMessage(
          ConversationItem.fromJson({
            'id': 'c1',
            'kind': 'compaction-boundary',
            'content': '',
          }),
        ),
        isFalse,
      );
      expect(
        isHiddenBlankMessage(item('t1', kind: 'tool-summary', content: '')),
        isFalse,
      );
    });
  });

  group('turnDurationOf', () {
    test('取首个有效值', () {
      final items = [
        item('m1', kind: 'agent-message'),
        item('t1', kind: 'tool-summary', turnMeta: {'duration_ms': 2400}),
        item('t2', kind: 'tool-summary', turnMeta: fixture('turnMeta')),
      ];
      expect(turnDurationOf(items), 2400);
    });

    test('没有有效用时时返回 null', () {
      final items = [
        item('m1', kind: 'agent-message'),
        item('t1', kind: 'tool-summary'),
      ];
      expect(turnDurationOf(items), isNull);
    });
  });

  group('turnFileChanges', () {
    test('按文件合并、收集预览、跳过失败与消息项', () {
      final items = [
        item('a', kind: 'tool-summary', status: 'completed', tool: detail('editA')),
        item('b', kind: 'tool-summary', status: 'completed', tool: detail('editB')),
        item('c', kind: 'tool-summary', status: 'completed', tool: detail('editAagain')),
        item('d', kind: 'tool-summary', status: 'failed', tool: detail('editC')),
        item('m', kind: 'agent-message'),
      ];
      final changes = turnFileChanges(items);
      expect(changes.length, 2);

      // src/a.ts 两次合并：+5/-1，预览收集 '+x'、'+y'。
      final a = changes.firstWhere((c) => c.path == 'src/a.ts');
      expect(a.added, 5);
      expect(a.removed, 1);
      expect(a.previews, ['+x', '+y']);
      expect(a.truncated, isFalse);

      // src/b.ts 无 preview：记 truncated，不可展开。
      final b = changes.firstWhere((c) => c.path == 'src/b.ts');
      expect(b.added, 1);
      expect(b.removed, 0);
      expect(b.previews, isEmpty);
      expect(b.truncated, isTrue);

      // 失败的 src/c.ts 不计入。
      expect(changes.any((c) => c.path == 'src/c.ts'), isFalse);
      // 首现顺序：src/a.ts 在 src/b.ts 之前。
      expect(changes.map((c) => c.path), ['src/a.ts', 'src/b.ts']);
    });

    test('没有文件编辑时返回空', () {
      final items = [item('x', kind: 'tool-summary')];
      expect(turnFileChanges(items), isEmpty);
    });
  });

  group('isFailed', () {
    test('识别失败状态，忽略大小写与空白', () {
      expect(isFailed(' Failed '), isTrue);
      expect(isFailed('ERROR'), isTrue);
      expect(isFailed('errored'), isTrue);
      expect(isFailed('failure'), isTrue);
      expect(isFailed('completed'), isFalse);
      expect(isFailed(null), isFalse);
    });
  });

  group('ConversationItem.questionnaire / cliOutput 与插队消息', () {
    test('旧 host 不带 questionnaire 与 cli_output 时安全回退', () {
      final plain = item('m1', kind: 'agent-message', content: 'hi');
      expect(plain.questionnaire, isNull);
      expect(plain.cliOutput, isFalse);
    });

    test('解析单选、多选、自填、预览与图片关联题号（对齐 #380）', () {
      final event = ConversationItem.fromJson({
        'id': 'toolu-ask-1',
        'kind': 'tool-summary',
        'turn_id': 'turn-1',
        'tool_name': 'AskUserQuestion',
        'tool_status': 'completed',
        'content': 'AskUserQuestion',
        'questionnaire': {
          'status': 'answered',
          'imageQuestionId': 'q2',
          'questions': [
            {
              'id': 'q1',
              'header': '方案',
              'question': '先修哪一项？',
              'multiSelect': false,
              'options': [
                {
                  'label': '工具行展开',
                  'description': '内联展示命令和输出',
                  'preview': '\$ flutter test',
                },
                {'label': '仅清文案'},
              ],
              'answer': {
                'selected': ['工具行展开'],
                'preview': '\$ flutter test',
              },
            },
            {
              'id': 'q2',
              'question': '补充关注点？',
              'multiSelect': true,
              'options': [
                {'label': '历史提问'},
                {'label': '审批流程'},
              ],
              'answer': {
                'selected': ['历史提问', '审批流程'],
                'custom': '附上前后对比截图',
              },
            },
          ],
        },
      });
      final q = event.questionnaire!;
      expect(q.status, 'answered');
      expect(q.imageQuestionId, 'q2');
      expect(q.questions, hasLength(2));
      expect(q.questions[0].header, '方案');
      expect(q.questions[0].multiSelect, isFalse);
      expect(q.questions[0].options.first.preview, '\$ flutter test');
      expect(q.questions[0].answer!.selected, ['工具行展开']);
      expect(q.questions[0].answer!.preview, '\$ flutter test');
      expect(q.questions[1].multiSelect, isTrue);
      expect(q.questions[1].answer!.custom, '附上前后对比截图');
    });

    test('解析 cli_output 与无 turn_id 的插队用户消息（对齐 #369 / #380）', () {
      final cli = ConversationItem.fromJson({
        'id': 'cli-1',
        'kind': 'agent-message',
        'content': 'line1\nline2',
        'cli_output': true,
      });
      final inserted = ConversationItem.fromJson({
        'id': 'queued-1',
        'kind': 'user-message',
        'turn_id': null,
        'content': '顺便补一个断线状态点',
      });
      expect(cli.cliOutput, isTrue);
      expect(inserted.turnId, isNull);
      expect(inserted.kind, 'user-message');

      final history = ConversationHistory();
      history.mergePage(
        ConversationEventPage.fromJson({
          'events': [
            {'id': 'u1', 'kind': 'user-message', 'turn_id': 't1', 'content': 'first'},
            {'id': 'a1', 'kind': 'agent-message', 'turn_id': 't1', 'content': 'working'},
            inserted.json,
            {'id': 'a2', 'kind': 'agent-message', 'turn_id': 't1', 'content': 'done'},
          ],
          'next_cursor': null,
        }),
      );
      expect(history.items.map((e) => e.id), ['u1', 'a1', 'queued-1', 'a2']);
    });
  });
}
