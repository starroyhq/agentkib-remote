import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/interaction_screen.dart';
import 'package:agentkib_remote/conversations/request_prompts.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/inbox/inbox_controller.dart';
import 'package:agentkib_remote/inbox/inbox_items.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/question_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';
import 'support/sheet_actions.dart';

UserQuestionRequest _twoPagePreviewRequest({
  bool supported = true,
  bool allowCustom = true,
  String? firstPreview,
}) => UserQuestionRequest.fromJson({
  'requestId': 'req-preview-1',
  'turnId': 'turn-1',
  'method': 'claude/AskUserQuestion',
  'supported': supported,
  'questions': [
    {
      'id': 'grouping',
      'header': '分组方式',
      'question': '任务清单应如何分组展示？',
      'multiSelect': false,
      'allowCustom': allowCustom,
      'options': [
        {
          'label': '按状态分组',
          'description': '未完成项优先展示',
          'preview':
              firstPreview ??
              '进行中\n  审阅发布说明草稿\n  <script>alert("untrusted")</script>\n已完成\n  合并协议字段更新',
        },
        {
          'label': '按模块分组',
          'description': '按目录结构聚类',
          'preview': 'lib/\n  ui/\n    question_card.dart',
        },
        {'label': '按日期排序', 'description': '最新更新排在最前'},
      ],
    },
    {
      'id': 'checks',
      'header': '验收项',
      'question': '需要附带哪些检查项？',
      'multiSelect': true,
      'allowCustom': allowCustom,
      'options': [
        {'label': '单元测试', 'preview': 'flutter test --reporter compact'},
        {'label': '模拟器截图'},
      ],
    },
  ],
});

Future<({HostRepository host, FakeHostClient client, ConversationController c})>
_makeController({
  required UserQuestionRequest request,
  int? answerNotesVersion,
  bool pendingInteractions = false,
  bool terminalOwned = false,
}) async {
  late FakeHostClient client;
  final host = HostRepository(
    MemorySecrets(),
    clientFactory: (conn, _, _) {
      client = FakeHostClient(conn);
      client.identity = Access.fromJson({
        ...approvedAccess().json,
        'answerNotesVersion': ?answerNotesVersion,
        if (pendingInteractions) 'pendingInteractions': {'version': 1},
        'device': {
          ...approvedAccess().device!.json,
          'advancedControl': true,
        },
      });
      client.state = LiveState.fromJson({
        ...idleLive(4).json,
        'runtimeBootId': 'boot-runtime',
        'status': 'waiting-input',
        'turnId': request.turnId,
        'executionMode': terminalOwned ? 'claude-follower' : 'claude-managed',
        if (terminalOwned) 'executionLocation': 'terminal',
        if (terminalOwned) 'terminalHandover': {'remoteAvailable': true},
        'questions': [request.json],
        if (pendingInteractions)
          'pendingInteractions': [
            {
              'version': 1,
              'kind': 'question',
              'binding': {
                'sessionId': 'session-test',
                'runtimeBootId': 'boot-runtime',
                'revision': 4,
                'turnId': request.turnId,
                'requestId': request.requestId,
              },
              'questions': [for (final q in request.questions) q.json],
              'decisions': [
                {
                  'id': 'answer',
                  'kind': 'answer',
                  'scope': 'once',
                  'label': 'Submit',
                  'available': true,
                },
              ],
            },
          ],
      });
      return client;
    },
  );
  await host.connect('https://preview.example.test', name: 'Mac Studio');
  final c = ConversationController(
    host,
    testSession(agent: 'claude-code'),
    loadHistory: false,
    watch: false,
  );
  await c.initialize();
  return (host: host, client: client, c: c);
}

Widget _wrap(Widget child, {Locale locale = const Locale('zh')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildAppTheme(Brightness.light),
  home: Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: child,
    ),
  ),
);

void main() {
  testWidgets(
    'previewed single-choice stays on current page, renders untrusted plain text, clears note on reselection/custom/expiry, and submits notes',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final req = _twoPagePreviewRequest();
      Map<String, List<String>>? submittedAnswers;
      Map<String, String>? submittedNotes;
      var customTapped = 0;
      final cardKey = GlobalKey();

      await tester.pumpWidget(
        _wrap(
          QuestionCard(
            key: cardKey,
            request: req,
            allowAnswerNotes: true,
            onCustomAnswer: () => customTapped++,
            onSubmitWithNotes: (answers, notes) {
              submittedAnswers = answers;
              submittedNotes = notes;
            },
          ),
        ),
      );

      // Tap option 1 (with preview): MUST stay on page 1/2 (no auto-advance).
      await tester.tap(find.text('按状态分组'));
      await tester.pumpAndSettle();
      expect(find.text('1/2'), findsOneWidget);
      expect(find.textContaining('任务清单应如何分组展示？'), findsOneWidget);
      expect(find.byType(QuestionPreviewBlock), findsOneWidget);
      // Untrusted literal HTML tags and indentation are preserved verbatim.
      expect(
        find.text(
          '进行中\n  审阅发布说明草稿\n  <script>alert("untrusted")</script>\n已完成\n  合并协议字段更新',
        ),
        findsOneWidget,
      );
      final noteField = find.byKey(const ValueKey('question-note-grouping'));
      expect(noteField, findsOneWidget);

      // Type a note, then switch to another option -> note MUST clear.
      await tester.enterText(noteField, '先看进行中任务');
      await tester.pump();
      expect(find.text('先看进行中任务'), findsOneWidget);

      await tester.tap(find.text('按日期排序'));
      await tester.pumpAndSettle();
      // Option without preview hides preview & note field.
      expect(find.byType(QuestionPreviewBlock), findsNothing);
      expect(noteField, findsNothing);

      // Switch back to option 1 -> old note must be gone!
      await tester.tap(find.text('按状态分组'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(noteField).controller!.text,
        isEmpty,
      );

      // Type a note, switch to option 2 (different preview) -> old note clears.
      await tester.enterText(noteField, '旧备注');
      await tester.pump();
      await tester.tap(find.text('按模块分组'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(noteField).controller!.text,
        isEmpty,
      );

      // Type a note, tap custom answer row -> note clears.
      await tester.enterText(noteField, '将被清掉');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('question-custom-row')));
      await tester.pump();
      expect(customTapped, 1);
      expect(
        tester.widget<TextField>(noteField).controller!.text,
        isEmpty,
      );

      // Re-select option 1, enter final note, manually tap Next -> page 2/2.
      await tester.tap(find.text('按状态分组'));
      await tester.pumpAndSettle();
      await tester.enterText(noteField, '  未完成项置顶  ');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('question-next-page')));
      await tester.pumpAndSettle();

      // Page 2/2 is multi-select: preview shows on selection, NO note input.
      expect(find.text('2/2'), findsOneWidget);
      await tester.tap(find.text('单元测试'));
      await tester.pumpAndSettle();
      expect(find.byType(QuestionPreviewBlock), findsOneWidget);
      expect(find.byKey(const ValueKey('question-note-checks')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('question-submit')));
      await tester.pump();
      expect(submittedAnswers, {
        'grouping': ['按状态分组'],
        'checks': ['单元测试'],
      });
      expect(submittedNotes, {'grouping': '未完成项置顶'});

      // Expire the card -> clears selection & note.
      await tester.pumpWidget(
        _wrap(
          QuestionCard(
            key: cardKey,
            request: req,
            allowAnswerNotes: true,
            state: RequestCardState.expired,
            onSubmitWithNotes: (_, _) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('question-note-grouping')), findsNothing);
    },
  );

  testWidgets(
    'host without answerNotesVersion hides note input and sends legacy payload even when pendingInteractions is v1',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final req = UserQuestionRequest.fromJson({
        'requestId': 'req-no-notes',
        'turnId': 'turn-1',
        'method': 'claude/AskUserQuestion',
        'supported': true,
        'questions': [
          {
            'id': 'q1',
            'question': '如何分组？',
            'multiSelect': false,
            'allowCustom': true,
            'options': [
              {'label': '按状态', 'preview': 'Open\n  Draft'},
              {'label': '按日期'},
            ],
          },
        ],
      });
      final (:host, :client, :c) = await _makeController(
        request: req,
        answerNotesVersion: null,
        pendingInteractions: true,
      );
      addTearDown(() {
        c.dispose();
        host.dispose();
      });

      await tester.pumpWidget(
        _wrap(
          QuestionPrompt(
            controller: c,
            question: req,
            title: '提问',
            subtitle: 'Claude Code',
            onAnswer: (answers, decision, {answerNotes}) async {
              await c.answer(
                req,
                answers,
                answerNotes: answerNotes,
                interactionDecision: decision,
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Preview still shows, but note input MUST be hidden.
      await tester.tap(find.text('按状态'));
      await tester.pumpAndSettle();
      expect(find.byType(QuestionPreviewBlock), findsOneWidget);
      expect(find.byKey(const ValueKey('question-note-q1')), findsNothing);
      expect(find.text('备注'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('question-submit')));
      await tester.pumpAndSettle();
      expect(client.lastAnswers, {
        'q1': ['按状态'],
      });
      expect(client.lastAnswerNotes, isNull);
    },
  );

  testWidgets(
    'unsupported answerNotesVersion: 2 hides notes; answerNotesVersion: 1 enables notes in QuestionSheet and InboxItems',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final req = UserQuestionRequest.fromJson({
        'requestId': 'req-sheet',
        'turnId': 'turn-1',
        'method': 'claude/AskUserQuestion',
        'supported': true,
        'questions': [
          {
            'id': 'q1',
            'question': '如何分组？',
            'multiSelect': false,
            'allowCustom': true,
            'options': [
              {'label': '按状态', 'preview': 'Open\n  Review'},
              {'label': '按日期'},
            ],
          },
        ],
      });

      // Version 2 unsupported -> hides note input in sheet.
      final unsupported = await _makeController(
        request: req,
        answerNotesVersion: 2,
      );
      addTearDown(() {
        unsupported.c.dispose();
        unsupported.host.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: InteractionScreen(controller: unsupported.c),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('如何分组？'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按状态'));
      await tester.pumpAndSettle();
      expect(find.byType(QuestionPreviewBlock), findsOneWidget);
      expect(find.byKey(const ValueKey('question-note-q1')), findsNothing);
      await tapSheetAction(tester, 'question-cancel');
      await tester.pumpAndSettle();

      // Version 1 supported -> sheet shows preview + note, clears on custom, submits note.
      final supported = await _makeController(
        request: req,
        answerNotesVersion: 1,
      );
      addTearDown(() {
        supported.c.dispose();
        supported.host.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('zh'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: buildAppTheme(Brightness.light),
          home: InteractionScreen(controller: supported.c),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('如何分组？'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按状态'));
      await tester.pumpAndSettle();
      final sheetNote = find.byKey(const ValueKey('question-note-q1'));
      expect(sheetNote, findsOneWidget);
      await tester.enterText(sheetNote, '临时备注');
      await tester.pump();
      // Switching to custom clears old note and hides preview/note.
      await tester.tap(find.byKey(const ValueKey('question-custom-q1')));
      await tester.pumpAndSettle();
      expect(sheetNote, findsNothing);
      // Switching back to previewed option starts with empty note.
      await tester.tap(find.text('按状态'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(sheetNote).controller!.text, isEmpty);
      await tester.enterText(sheetNote, '从弹层提交的备注');
      await tester.pump();
      await tapSheetAction(tester, 'question-submit');
      await tester.pumpAndSettle();
      expect(supported.client.lastAnswers, {
        'q1': ['按状态'],
      });
      expect(supported.client.lastAnswerNotes, {'q1': '从弹层提交的备注'});

      // Pending page (InboxItems) also supports previews + notes.
      final inbox = InboxController(supported.host);
      addTearDown(inbox.dispose);
      await inbox.refresh();
      await tester.pumpWidget(_wrap(InboxItems(inbox: inbox)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('按状态'));
      await tester.pumpAndSettle();
      expect(find.byType(QuestionPreviewBlock), findsOneWidget);
      expect(find.byKey(const ValueKey('question-note-q1')), findsOneWidget);
    },
  );

  testWidgets(
    'non-preview single-choice stays unchanged, long preview bounds height, and note > 8192 UTF-8 bytes blocks submit',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(420, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      // Non-preview single-choice: no preview block, no note input.
      final plain = UserQuestionRequest.fromJson({
        'requestId': 'req-plain',
        'turnId': 'turn-1',
        'method': 'claude/AskUserQuestion',
        'supported': true,
        'questions': [
          {
            'id': 'plain',
            'question': '继续吗？',
            'multiSelect': false,
            'allowCustom': true,
            'options': [
              {'label': '继续'},
              {'label': '取消'},
            ],
          },
        ],
      });
      Map<String, String>? plainNotes;
      await tester.pumpWidget(
        _wrap(
          QuestionCard(
            request: plain,
            allowAnswerNotes: true,
            onSubmitWithNotes: (_, notes) => plainNotes = notes,
          ),
        ),
      );
      await tester.tap(find.text('继续'));
      await tester.pump();
      expect(find.byType(QuestionPreviewBlock), findsNothing);
      expect(find.byKey(const ValueKey('question-note-plain')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('question-submit')));
      await tester.pump();
      expect(plainNotes, isNull);

      // Long preview bounds height + note > 8192 UTF-8 bytes disables submit/next.
      final longPreview = List.generate(
        50,
        (i) => 'line ${i + 1}: const step_${i + 1} = "preview content";',
      ).join('\n');
      final longReq = _twoPagePreviewRequest(firstPreview: longPreview);
      await tester.pumpWidget(
        _wrap(
          QuestionCard(
            request: longReq,
            allowAnswerNotes: true,
            onSubmitWithNotes: (_, _) {},
          ),
        ),
      );
      await tester.tap(find.text('按状态分组'));
      await tester.pumpAndSettle();

      final blockSize = tester.getSize(find.byType(QuestionPreviewBlock));
      expect(blockSize.height, lessThan(340));

      final noteField = find.byKey(const ValueKey('question-note-grouping'));
      await tester.enterText(noteField, '备' * 2731);
      await tester.pump();
      expect(
        find.byKey(const ValueKey('question-note-error-grouping')),
        findsOneWidget,
      );
      final nextBtn = tester.widget<FilledButton>(
        find.byKey(const ValueKey('question-next-page')),
      );
      expect(nextBtn.onPressed, isNull);
    },
  );

  testWidgets(
    'terminal-occupied question still renders dimmed preview without note input',
    (tester) async {
      final req = _twoPagePreviewRequest(supported: false, allowCustom: false);
      final (:host, :client, :c) = await _makeController(
        request: req,
        answerNotesVersion: 1,
        terminalOwned: true,
      );
      addTearDown(() {
        c.dispose();
        host.dispose();
      });

      await tester.pumpWidget(
        _wrap(
          QuestionPrompt(
            controller: c,
            question: req,
            title: '提问',
            subtitle: 'Claude Code',
            onAnswer: (_, _, {answerNotes}) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('终端占用中'), findsOneWidget);
      final previews = find.byType(QuestionPreviewBlock);
      expect(previews, findsNWidgets(2));
      expect(
        find.descendant(of: previews, matching: find.byType(Opacity)),
        findsNothing,
      );
      for (final text in tester.widgetList<SelectableText>(
        find.descendant(of: previews, matching: find.byType(SelectableText)),
      )) {
        expect(text.style!.color, AppColors.light.textTertiary);
      }
      expect(find.byKey(const ValueKey('question-note-grouping')), findsNothing);
      expect(find.byKey(const ValueKey('card-terminal-handover')), findsOneWidget);
    },
  );

  testWidgets(
    'HistoryQuestionCard displays preview + notes and keeps legacy records without notes intact',
    (tester) async {
      final withNotes = ConversationQuestionnaire.fromJson({
        'status': 'answered',
        'questions': [
          {
            'id': '1',
            'header': '分组方式',
            'question': '任务清单应如何分组展示？',
            'multiSelect': false,
            'options': [
              {
                'label': '按状态分组',
                'preview': '进行中\n  审阅发布说明草稿',
              },
              {'label': '按日期排序'},
            ],
            'answer': {
              'selected': ['按状态分组'],
              'preview': '进行中\n  审阅发布说明草稿',
              'notes': '未完成项置顶，同时保留状态小标题。',
            },
          },
        ],
      });
      await tester.pumpWidget(
        _wrap(HistoryQuestionCard(questionnaire: withNotes)),
      );
      // Collapsed by default per D18: summary is visible, preview is hidden.
      expect(find.byType(QuestionPreviewBlock), findsNothing);
      await tester.tap(find.byKey(const ValueKey('history-question-toggle')));
      await tester.pumpAndSettle();
      expect(find.byType(QuestionPreviewBlock), findsOneWidget);
      expect(find.text('进行中\n  审阅发布说明草稿'), findsOneWidget);
      expect(find.text('备注'), findsOneWidget);
      expect(find.text('未完成项置顶，同时保留状态小标题。'), findsOneWidget);

      // Legacy record without notes renders preview only when expanded, no note row.
      final legacy = ConversationQuestionnaire.fromJson({
        'status': 'answered',
        'questions': [
          {
            'id': '1',
            'question': '旧记录问题？',
            'multiSelect': false,
            'options': [
              {'label': '选项 A', 'preview': 'Legacy preview'},
            ],
            'answer': {
              'selected': ['选项 A'],
              'preview': 'Legacy preview',
            },
          },
        ],
      });
      await tester.pumpWidget(
        _wrap(
          HistoryQuestionCard(
            key: const ValueKey('legacy-history'),
            questionnaire: legacy,
          ),
        ),
      );
      expect(find.text('Legacy preview'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('history-question-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Legacy preview'), findsOneWidget);
      expect(find.text('备注'), findsNothing);
    },
  );
}
