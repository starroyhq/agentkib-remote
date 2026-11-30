import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/request_prompts.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/form_fields.dart';
import 'package:agentkib_remote/ui/question_card.dart';
import 'package:agentkib_remote/ui/request_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

UserQuestionRequest _twoQuestionRequest({
  bool supported = false,
  bool allowCustom = false,
}) => UserQuestionRequest.fromJson({
  'requestId': 'req-term-2q',
  'turnId': 'turn-1',
  'method': 'claude/AskUserQuestion',
  'supported': supported,
  'questions': [
    {
      'id': 'q1',
      'header': '汇报策略',
      'question': '测试失败时，希望子会话怎么处理？',
      'multiSelect': false,
      'allowCustom': allowCustom,
      'options': [
        {'label': '立刻向主控汇报', 'description': '保留当前现场'},
        {'label': '自动重试一次后汇报', 'description': '重跑失败用例'},
      ],
    },
    {
      'id': 'q2',
      'header': '检查范围',
      'question': '交付前要附带哪些验证结果？',
      'multiSelect': true,
      'allowCustom': allowCustom,
      'options': [
        {'label': '单元测试报告', 'description': '记录组件测试结果'},
        {'label': '浅色与深色截图', 'description': '附带双主题渲染图'},
      ],
    },
  ],
});

void main() {
  testWidgets(
    '3a terminal-occupied multi-question card pages 1/2 <-> 2/2 with dimmed options, checkboxes, custom row, and takeover as only active action',
    (tester) async {
      var handedOver = 0;
      var submitted = 0;
      var customTapped = 0;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: QuestionCard(
                request: _twoQuestionRequest(supported: false, allowCustom: false),
                statusLabel: '终端占用中',
                state: RequestCardState.readOnly,
                enabled: false,
                supported: false,
                viewable: true,
                terminalOwned: true,
                onSubmit: (_) => submitted++,
                onCustomAnswer: () => customTapped++,
                footer: TerminalHandoverBar(
                  onHandover: () => handedOver++,
                ),
              ),
            ),
          ),
        ),
      );

      // Page 1/2: only question 1 visible, options & custom row dimmed and inert.
      expect(find.text('1/2'), findsOneWidget);
      expect(find.textContaining('测试失败时，希望子会话怎么处理？'), findsOneWidget);
      expect(find.textContaining('交付前要附带哪些验证结果？'), findsNothing);
      expect(find.text('立刻向主控汇报'), findsOneWidget);
      expect(find.byKey(const ValueKey('question-custom-row')), findsOneWidget);

      await tester.tap(find.text('立刻向主控汇报'));
      await tester.tap(find.byKey(const ValueKey('question-custom-row')));
      await tester.pump();
      expect(customTapped, 0);
      expect(submitted, 0);

      // Next button works even while terminal-occupied, without the weight
      // of a submission.
      final next = tester.widget<OutlinedButton>(
        find.byKey(const ValueKey('question-next-page')),
      );
      expect(next.style?.side?.resolve(const {}), BorderSide.none);
      expect(next.onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('question-next-page')));
      await tester.pumpAndSettle();

      // Page 2/2: multi-select checkboxes visible and inert, submit disabled.
      expect(find.text('2/2'), findsOneWidget);
      expect(find.textContaining('交付前要附带哪些验证结果？'), findsOneWidget);
      expect(find.textContaining('测试失败时，希望子会话怎么处理？'), findsNothing);
      expect(find.byType(AppCheckMark), findsNWidgets(2));
      expect(find.byKey(const ValueKey('question-custom-row')), findsOneWidget);

      await tester.tap(find.text('单元测试报告'));
      await tester.pump();
      final submit = tester.widget<FilledButton>(
        find.byKey(const ValueKey('question-submit')),
      );
      expect(submit.onPressed, isNull);

      // Back button flips back to 1/2.
      await tester.tap(find.byKey(const ValueKey('question-prev-page')));
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);

      // Takeover button is actionable.
      await tester.tap(find.byKey(const ValueKey('card-terminal-handover')));
      expect(handedOver, 1);
    },
  );

  testWidgets(
    '3a terminal ownership and answerability are decoupled: when host marks a terminal question answerable, card works without code changes',
    (tester) async {
      final req = _twoQuestionRequest(supported: true, allowCustom: true);
      final host = HostRepository(
        MemorySecrets(),
        clientFactory: (conn, _, _) {
          final client = FakeHostClient(conn);
          client.identity = Access.fromJson({
            'status': 'approved',
            'bootId': 'boot-3a',
            'protocolVersion': 2,
            'csrfToken': 'csrf',
            'experimentalEnabled': true,
            'device': {
              'id': 'phone',
              'name': 'iPhone',
              'accessMode': 'full',
              'send': true,
              'approve': true,
              'manage': true,
              'advancedControl': true,
            },
          });
          client.state = LiveState.fromJson({
            'sessionId': 'session-test',
            'revision': 4,
            'status': 'waiting-input',
            'executionMode': 'claude-follower',
            'executionLocation': 'terminal',
            'sendEnabled': false,
            'stopEnabled': false,
            'terminalHandover': {'remoteAvailable': true},
            'questions': [req.json],
          });
          return client;
        },
      );
      addTearDown(host.dispose);
      await host.connect('https://3a.example.test', name: 'Studio');
      final controller = ConversationController(
        host,
        testSession(agent: 'claude-code'),
        loadHistory: false,
        watch: false,
      );
      addTearDown(controller.dispose);
      await controller.initialize();

      Map<String, List<String>>? submittedAnswers;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: QuestionPrompt(
                controller: controller,
                question: req,
                title: '提问',
                subtitle: 'Claude Code',
                onAnswer: (answers, _, {answerNotes}) async =>
                    submittedAnswers = answers,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Still displays terminal-owned badge, yet answering works immediately!
      expect(find.text('终端占用中'), findsOneWidget);
      expect(find.byKey(const ValueKey('card-terminal-handover')), findsNothing);
      await tester.tap(find.text('立刻向主控汇报'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('question-next-page')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('单元测试报告'));
      await tester.tap(find.text('浅色与深色截图'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('question-submit')));
      await tester.pump();

      expect(submittedAnswers, {
        'q1': ['立刻向主控汇报'],
        'q2': ['单元测试报告', '浅色与深色截图'],
      });
    },
  );
}
