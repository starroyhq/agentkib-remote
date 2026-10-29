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
}
