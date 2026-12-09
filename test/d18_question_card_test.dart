import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/conversation_screen.dart';
import 'package:agentkib_remote/conversations/request_presentation.dart';
import 'package:agentkib_remote/conversations/request_prompts.dart';
import 'package:agentkib_remote/core/preferences.dart';
import 'package:agentkib_remote/core/providers.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/common.dart';
import 'package:agentkib_remote/ui/question_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_adaptive_liquid_glass/flutter_adaptive_liquid_glass.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fakes.dart';

Widget _app(
  Widget child, {
  Locale locale = const Locale('zh'),
  Brightness brightness = Brightness.light,
}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  theme: buildAppTheme(brightness),
  home: Scaffold(
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: child,
    ),
  ),
);

UserQuestionRequest _d18TwoQuestionRequest() => UserQuestionRequest.fromJson({
  'requestId': 'q-d18',
  'turnId': 'turn-d18',
  'method': 'claude/AskUserQuestion',
  'supported': true,
  'questions': [
    {
      'id': 'upgrade',
      'header': '升级提示',
      'question': '首次使用格式 6 能力时如何提示用户？',
      'multiSelect': false,
      'allowCustom': true,
      'options': [
        {
          'label': '确认弹窗并升级 (推荐)',
          'description': '提示旧版将无法打开，确认后再写入格式 6。',
        },
        {
          'label': '静默升级',
          'description': '保存时自动升级，不打断导出。',
        },
      ],
    },
    {
      'id': 'gates',
      'header': '备份策略',
      'question': '本次发版前需要开启哪些门禁检查？',
      'multiSelect': true,
      'allowCustom': true,
      'options': [
        {
          'label': 'Linux 全量测试 (实验)',
          'description': '跑 Linux 分片全量测试',
        },
        {
          'label': 'macOS 专项检查',
          'description': '25 分钟 macOS 专项',
        },
      ],
    },
  ],
});

class _QuestionStateClient extends FakeHostClient {
  _QuestionStateClient(super.connection);

  Future<ControlResult> Function()? onAnswer;
  Future<ControlResult> Function()? onApprove;
  Future<ControlReceipt> Function(String requestId)? onReceipt;
  Future<List<PendingControl>> Function()? onReconcilePending;
  int answerCalls = 0;
  int approveCalls = 0;
  int reconcilePendingCalls = 0;
  final receiptReads = <String>[];

  @override
  Future<ControlResult> answer(
    ControlContext context, {
    required UserQuestionRequest question,
    required Map<String, List<String>> answers,
    Map<String, String>? answerNotes,
  }) async {
    answerCalls++;
    if (onAnswer != null) return onAnswer!();
    return super.answer(
      context,
      question: question,
      answers: answers,
      answerNotes: answerNotes,
    );
  }

  @override
  Future<ControlResult> approve(
    ControlContext context, {
    required Approval approval,
    String? decision,
    Object? nativeDecision,
    bool confirmExtendedScope = false,
  }) async {
    approveCalls++;
    if (onApprove != null) return onApprove!();
    return ControlResult.fromJson({'accepted': true});
  }

  @override
  Future<ControlReceipt> receipt(String requestId) async {
    receiptReads.add(requestId);
    if (onReceipt != null) return onReceipt!(requestId);
    return ControlReceipt.fromJson({'found': false, 'requestId': requestId});
  }

  @override
  Future<List<PendingControl>> reconcilePending() async {
    reconcilePendingCalls++;
    if (onReconcilePending != null) return onReconcilePending!();
    return super.reconcilePending();
  }
}

void main() {
  group('D18 mobile QuestionCard answering layout', () {
    testWidgets(
      'keeps options in a single-column grouped container even on wide screens with >=48pt rows and inline custom row',
      (tester) async {
        tester.view.physicalSize = const Size(640, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _app(
            QuestionCard(
              request: _d18TwoQuestionRequest(),
              onSubmit: (_) {},
              onCustomAnswer: () {},
            ),
          ),
        );

        final group = find.byKey(const ValueKey('question-options-group'));
        expect(group, findsOneWidget);
        final firstOption = find.byKey(
          const ValueKey('question-option-upgrade-0'),
        );
        final secondOption = find.byKey(
          const ValueKey('question-option-upgrade-1'),
        );
        final customRow = find.byKey(const ValueKey('question-custom-row'));
        expect(
          find.descendant(of: group, matching: firstOption),
          findsOneWidget,
        );
        expect(
          find.descendant(of: group, matching: secondOption),
          findsOneWidget,
        );
        expect(
          find.descendant(of: group, matching: customRow),
          findsOneWidget,
        );

        final r1 = tester.getRect(firstOption);
        final r2 = tester.getRect(secondOption);
        final r3 = tester.getRect(customRow);
        // Strictly single column even at 640px width.
        expect(r1.left, closeTo(r2.left, 0.5));
        expect(r2.top, greaterThanOrEqualTo(r1.bottom - 1));
        expect(r3.top, greaterThanOrEqualTo(r2.bottom - 1));
        // Touch target height >= 48pt.
        expect(r1.height, greaterThanOrEqualTo(48));
        expect(r2.height, greaterThanOrEqualTo(48));
        expect(r3.height, greaterThanOrEqualTo(48));
      },
    );

    testWidgets(
      'strips recognized recommended suffixes for display badge while submitting original label, and supports header tab switching + multi-select tag',
      (tester) async {
        Map<String, List<String>>? submitted;
        await tester.pumpWidget(
          _app(
            QuestionCard(
              request: _d18TwoQuestionRequest(),
              onSubmit: (v) => submitted = v,
            ),
          ),
        );

        // Header tabs visible for multi-question request.
        expect(find.byKey(const ValueKey('question-tab-0')), findsOneWidget);
        expect(find.byKey(const ValueKey('question-tab-1')), findsOneWidget);
        expect(find.text('升级提示'), findsOneWidget);
        expect(find.text('备份策略'), findsOneWidget);

        // Recommended suffix stripped into a dedicated badge.
        expect(find.text('确认弹窗并升级'), findsOneWidget);
        expect(find.text('推荐'), findsOneWidget);
        expect(find.text('确认弹窗并升级 (推荐)'), findsNothing);

        // Select option 1 on page 1, switch via tab to page 2.
        await tester.tap(find.byKey(const ValueKey('question-option-upgrade-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-tab-1')));
        await tester.pumpAndSettle();

        // Multi-select tag shown next to 2/2 progress; unrecognized "(实验)" kept intact.
        expect(find.textContaining('多选'), findsOneWidget);
        expect(find.textContaining('2/2'), findsOneWidget);
        expect(find.text('Linux 全量测试 (实验)'), findsOneWidget);
        expect(find.text('推荐'), findsNothing);

        await tester.tap(find.byKey(const ValueKey('question-option-gates-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();

        // Protocol safety: original wire label including "(推荐)" is submitted unchanged.
        expect(submitted, {
          'upgrade': ['确认弹窗并升级 (推荐)'],
          'gates': ['Linux 全量测试 (实验)'],
        });
      },
    );
  });

  group('D18 HistoryQuestionCard default collapsed summary & expand', () {
    testWidgets(
      'defaults to collapsed per-question summary hiding unselected options/descriptions/previews, and expands on tap',
      (tester) async {
        final questionnaire = ConversationQuestionnaire.fromJson({
          'status': 'answered',
          'questions': [
            {
              'id': 'format',
              'header': '导出格式',
              'question': '新的高帧率导出配置会写入旧版无法读取的元数据，怎么处理？',
              'multiSelect': false,
              'options': [
                {
                  'label': '仅在格式 6 开放 (推荐)',
                  'description': '冻结格式 5 结构，使用新能力时提示升级到格式 6。',
                  'preview': 'format: v6\nmigrate: prompt',
                },
                {
                  'label': '格式 5 直接放宽',
                  'description': '上线更快，但旧版打开含新配置的项目会直接报错。',
                },
              ],
              'answer': {
                'selected': ['仅在格式 6 开放 (推荐)'],
                'preview': 'format: v6\nmigrate: prompt',
                'notes': '旧项目保持只读兼容',
              },
            },
            {
              'id': 'gate',
              'header': '发布门禁',
              'question': '发版前全量测试耗时约 75 分钟，门禁策略要调整吗？',
              'multiSelect': true,
              'options': [
                {'label': 'Linux 全量', 'description': 'Linux 分片全量'},
                {'label': 'macOS 专项', 'description': '25 分钟专项'},
                {'label': '保持现状', 'description': '每次发版全跑'},
              ],
              'answer': {
                'selected': ['Linux 全量', 'macOS 专项'],
              },
            },
          ],
        });

        await tester.pumpWidget(
          _app(HistoryQuestionCard(questionnaire: questionnaire)),
        );

        // Collapsed by default: compact summary only.
        expect(find.text('问题已回答'), findsOneWidget);
        expect(find.text('导出格式'), findsOneWidget);
        expect(find.textContaining('仅在格式 6 开放'), findsOneWidget);
        expect(find.text('发布门禁'), findsOneWidget);
        expect(find.text('Linux 全量、macOS 专项'), findsOneWidget);
        // Iron rule: unselected options, descriptions, full question stems, and previews stay hidden.
        expect(find.text('格式 5 直接放宽'), findsNothing);
        expect(find.text('保持现状'), findsNothing);
        expect(find.textContaining('冻结格式 5 结构'), findsNothing);
        expect(find.byType(QuestionPreviewBlock), findsNothing);

        // Tap to expand -> full details appear cleanly.
        await tester.tap(
          find.byKey(const ValueKey('history-question-toggle')),
        );
        await tester.pumpAndSettle();

        expect(
          find.text('新的高帧率导出配置会写入旧版无法读取的元数据，怎么处理？'),
          findsOneWidget,
        );
        expect(find.text('格式 5 直接放宽'), findsOneWidget);
        expect(find.text('保持现状'), findsOneWidget);
        expect(find.byType(QuestionPreviewBlock), findsOneWidget);
        expect(find.text('旧项目保持只读兼容'), findsOneWidget);

        // Tap again -> collapses back.
        await tester.tap(
          find.byKey(const ValueKey('history-question-toggle')),
        );
        await tester.pumpAndSettle();
        expect(find.text('格式 5 直接放宽'), findsNothing);
        expect(find.byType(QuestionPreviewBlock), findsNothing);
      },
    );
  });

  group('U211 expired, handled-elsewhere, and not-delivered states + 4 locales', () {
    test('all 4 locales match D18 section 5 & section 8.2 terminology', () {
      const expected = {
        'zh': (
          recommended: '推荐',
          multiSelect: '多选',
          notDelivered: '未送达',
          expired: '已失效',
          handledElsewhere: '已在别处处理',
        ),
        'zh_Hant': (
          recommended: '推薦',
          multiSelect: '多選',
          notDelivered: '未送達',
          expired: '已失效',
          handledElsewhere: '已在別處處理',
        ),
        'ja': (
          recommended: '推奨',
          multiSelect: '複数選択',
          notDelivered: '未送信',
          expired: '期限切れ',
          handledElsewhere: '他で対応済み',
        ),
        'en': (
          recommended: 'Recommended',
          multiSelect: 'Multi-select',
          notDelivered: 'Not delivered',
          expired: 'Expired',
          handledElsewhere: 'Handled elsewhere',
        ),
      };
      for (final entry in expected.entries) {
        final locale = entry.key == 'zh_Hant'
            ? const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')
            : Locale(entry.key);
        final s = lookupAppLocalizations(locale);
        expect(s.questionRecommended, entry.value.recommended, reason: entry.key);
        expect(s.questionMultiSelectTag, entry.value.multiSelect, reason: entry.key);
        expect(s.questionSendFailed, entry.value.notDelivered, reason: entry.key);
        expect(s.requestExpired, entry.value.expired, reason: entry.key);
        expect(
          s.questionHandledElsewhere,
          entry.value.handledElsewhere,
          reason: entry.key,
        );
      }
    });

    testWidgets(
      'expired and handledElsewhere dim card in place (0.36 light and dark) with neutral top pill and no red banner',
      (tester) async {
        for (final (state, expectedText, keyName) in const [
          (RequestCardState.expired, '已失效', 'request-expired'),
          (
            RequestCardState.handledElsewhere,
            '已在别处处理',
            'request-handled-elsewhere',
          ),
        ]) {
          for (final brightness in Brightness.values) {
            var submitted = 0;
            await tester.pumpWidget(
              _app(
                QuestionCard(
                  request: _d18TwoQuestionRequest(),
                  state: state,
                  onSubmit: (_) => submitted++,
                ),
                brightness: brightness,
              ),
            );
            await tester.pumpAndSettle();
            expect(find.byKey(ValueKey(keyName)), findsOneWidget);
            expect(find.text(expectedText), findsOneWidget);
            expect(find.text('会话已更新'), findsNothing);
            final bodyOpacity = tester.widget<Opacity>(
              find.byKey(const ValueKey('question-disabled-body')),
            );
            expect(bodyOpacity.opacity, 0.36);

            await tester.tap(
              find.byKey(const ValueKey('question-option-upgrade-0')),
              warnIfMissed: false,
            );
            await tester.pump();
            expect(submitted, 0);
          }
        }
      },
    );

    testWidgets(
      'notDelivered keeps selection and allows immediate resend with inline red 未送达 next to Submit',
      (tester) async {
        final singleReq = UserQuestionRequest.fromJson({
          'requestId': 'q-retry',
          'turnId': 'turn-r',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'q1',
              'header': '部署策略',
              'question': '是否启用灰度发布？',
              'multiSelect': false,
              'allowCustom': true,
              'options': [
                {'label': '先灰度 10%'},
                {'label': '直接全量'},
              ],
            },
          ],
        });

        final submissions = <Map<String, List<String>>>[];
        final cardKey = GlobalKey();
        await tester.pumpWidget(
          _app(
            QuestionCard(
              key: cardKey,
              request: singleReq,
              state: RequestCardState.pending,
              onSubmit: submissions.add,
            ),
          ),
        );

        await tester.tap(find.byKey(const ValueKey('question-option-q1-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        expect(submissions, hasLength(1));

        // Simulate host returning confirmed not-dispatched -> state switches to notDelivered.
        await tester.pumpWidget(
          _app(
            QuestionCard(
              key: cardKey,
              request: singleReq,
              state: RequestCardState.notDelivered,
              onSubmit: submissions.add,
            ),
          ),
        );

        expect(find.byKey(const ValueKey('question-not-delivered')), findsOneWidget);
        expect(find.text('未送达'), findsOneWidget);
        // Submit button stays enabled and resends the exact preserved selection.
        final submit = tester.widget<FilledButton>(
          find.byKey(const ValueKey('question-submit')),
        );
        expect(submit.onPressed, isNotNull);
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        expect(submissions, hasLength(2));
        expect(submissions.last, {
          'q1': ['先灰度 10%'],
        });
      },
    );

    testWidgets(
      'ConversationController + QuestionPrompt satisfies shared interaction-refusals.json fixture with 0 automatic retries',
      (tester) async {
        final fixture =
            jsonDecode(
                  File(
                    'packages/agentkib_client/fixtures/interaction-refusals.json',
                  ).readAsStringSync(),
                )
                as Map<String, Object?>;
        final scenarios = (fixture['scenarios']! as List)
            .cast<Map<String, Object?>>();
        expect(scenarios, hasLength(8));
        expect(
          scenarios.any((s) => s['id'] == 'expired-handled-elsewhere'),
          isTrue,
        );
        final unknownScenario = scenarios.singleWhere(
          (s) => s['id'] == 'outcome-unknown',
        );
        expect(
          (unknownScenario['response']! as Map<String, Object?>)['reason'],
          isNull,
        );

        final req = UserQuestionRequest.fromJson({
          'requestId': 'q-ctrl',
          'turnId': 'turn-c',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'q1',
              'header': '门禁',
              'question': '继续合并吗？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '继续'},
                {'label': '暂停'},
              ],
            },
          ],
        });

        RequestCardState expectedStateFor(String raw) => switch (raw) {
          'expired' => RequestCardState.expired,
          'handled-elsewhere' => RequestCardState.handledElsewhere,
          'not-delivered' => RequestCardState.notDelivered,
          'checking' => RequestCardState.checking,
          _ => throw ArgumentError('Unknown fixture cardState: $raw'),
        };

        for (final scenario in scenarios) {
          final id = scenario['id']! as String;
          final res = scenario['response']! as Map<String, Object?>;
          final expected = scenario['expected']! as Map<String, Object?>;
          final expectedState = expectedStateFor(
            expected['cardState']! as String,
          );
          final expectedRetries = expected['automaticRetries']! as int;

          late _QuestionStateClient client;
          final host = HostRepository(
            MemorySecrets(),
            clientFactory: (conn, _, _) {
              client = _QuestionStateClient(conn)
                ..state = LiveState.fromJson({
                  ...idleLive(4).json,
                  'status': 'waiting-input',
                  'turnId': 'turn-c',
                  'questions': [req.json],
                });
              return client;
            },
          );
          await host.connect('https://d18.example.test', name: 'Mac');
          final controller = ConversationController(
            host,
            testSession(agent: 'claude-code'),
            loadHistory: false,
            watch: false,
          );
          await controller.initialize();
          controller.connected = true;

          var attempts = 0;
          client.onAnswer = () async {
            attempts++;
            throw ApiException(
              res['error']! as String,
              statusCode: res['httpStatus']! as int,
              reason: res['reason'] as String?,
              controlOutcome: res['controlOutcome']! as String,
              requestId: 'req-$id',
            );
          };

          await expectLater(
            controller.answer(req, const {
              'q1': ['继续'],
            }),
            throwsA(isA<ApiException>()),
          );

          expect(
            attempts,
            1 + expectedRetries,
            reason: '$id must not trigger automatic retries',
          );
          expect(
            questionCardState(controller, req),
            expectedState,
            reason: '$id card state mismatch',
          );
          expect(
            controller.questionCurrent(req),
            expected['retryable'] == true,
            reason: '$id retryable mismatch',
          );

          await tester.pumpWidget(
            _app(
              QuestionPrompt(
                key: ValueKey('prompt-$id'),
                controller: controller,
                question: req,
                title: '提问',
                subtitle: 'Claude Code',
                onAnswer: (answers, decision, {answerNotes}) async {},
              ),
            ),
          );
          await tester.pumpAndSettle();

          switch (expectedState) {
            case RequestCardState.expired:
              expect(find.byKey(const ValueKey('request-expired')), findsOneWidget);
              expect(find.text('已失效'), findsOneWidget);
              expect(find.byKey(const ValueKey('question-not-delivered')), findsNothing);
              expect(find.text('已在别处处理'), findsNothing);
            case RequestCardState.notDelivered:
              expect(
                find.byKey(const ValueKey('question-not-delivered')),
                findsOneWidget,
              );
              expect(find.text('未送达'), findsOneWidget);
            case RequestCardState.checking:
              expect(find.byKey(const ValueKey('question-not-delivered')), findsNothing);
              expect(find.text('未送达'), findsNothing);
              expect(find.text('核对中'), findsWidgets);
            case RequestCardState.handledElsewhere:
              expect(
                find.byKey(const ValueKey('request-handled-elsewhere')),
                findsOneWidget,
              );
              expect(find.text('已在别处处理'), findsOneWidget);
              expect(
                find.byKey(const ValueKey('question-not-delivered')),
                findsNothing,
              );
              expect(find.byKey(const ValueKey('request-expired')), findsNothing);
            case RequestCardState.pending || RequestCardState.readOnly:
              fail('Unexpected refusal state $expectedState');
          }

          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
          host.dispose();
        }
      },
    );

    testWidgets(
      'unregistered error codes never fabricate handledElsewhere and changing selection clears 未送达',
      (tester) async {
        final req = UserQuestionRequest.fromJson({
          'requestId': 'q-clear',
          'turnId': 'turn-clr',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'q1',
              'header': '门禁',
              'question': '继续合并吗？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '继续'},
                {'label': '暂停'},
              ],
            },
          ],
        });

        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(4).json,
                'status': 'waiting-input',
                'turnId': 'turn-clr',
                'questions': [req.json],
              });
            return client;
          },
        );
        addTearDown(host.dispose);
        await host.connect('https://d18.example.test', name: 'Mac');
        final controller = ConversationController(
          host,
          testSession(agent: 'claude-code'),
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        controller.connected = true;

        // 1. Confirmed not-dispatched via registered operation_busy shows 未送达.
        client.onAnswer = () async => throw ApiException(
          AgentKibRemoteContract.remoteErrorCodes['operationBusy']!,
          statusCode: 409,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        await expectLater(
          controller.answer(req, const {
            'q1': ['继续'],
          }),
          throwsA(isA<ApiException>()),
        );
        expect(questionCardState(controller, req), RequestCardState.notDelivered);

        await tester.pumpWidget(
          _app(
            AnimatedBuilder(
              animation: controller,
              builder: (_, _) => QuestionPrompt(
                controller: controller,
                question: req,
                title: '提问',
                subtitle: 'Claude Code',
                onAnswer: (answers, decision, {answerNotes}) async {},
              ),
            ),
          ),
        );
        expect(
          find.byKey(const ValueKey('question-not-delivered')),
          findsOneWidget,
        );

        // 2. Changing selection clears 未送达 immediately via onSelectionChanged.
        await tester.tap(find.byKey(const ValueKey('question-option-q1-1')));
        await tester.pump();
        expect(questionCardState(controller, req), RequestCardState.pending);
        expect(
          find.byKey(const ValueKey('question-not-delivered')),
          findsNothing,
        );

        // 3. Local SDK duplicate-submission guard (`interaction_already_submitted`)
        // means this device already had its decision accepted elsewhere (e.g.
        // inbox or lock screen): lock the stale card without 未送达 or 已在别处处理.
        client.onAnswer = () async => throw ApiException(
          'interaction_already_submitted',
          statusCode: 409,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        await expectLater(
          controller.answer(req, const {
            'q1': ['暂停'],
          }),
          throwsA(isA<ApiException>()),
        );
        expect(controller.questionResolved(req), isTrue);
        expect(controller.questionCurrent(req), isFalse);
        expect(controller.questionNotDelivered(req), isFalse);
        expect(questionCardState(controller, req), RequestCardState.expired);
        expect(
          questionCardState(controller, req),
          isNot(RequestCardState.notDelivered),
        );
        expect(
          questionCardState(controller, req),
          isNot(RequestCardState.handledElsewhere),
        );

        // 4. Error-text localization: operation_busy uses desktop-aligned
        // 4-locale short copy, and registered interaction-handled-elsewhere
        // maps to handled-elsewhere wording while generic interaction_expired
        // stays expired.
        final zh = lookupAppLocalizations(const Locale('zh'));
        final zhHant = lookupAppLocalizations(
          const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        );
        final ja = lookupAppLocalizations(const Locale('ja'));
        final en = lookupAppLocalizations(const Locale('en'));
        const busyErr = ApiException('operation_busy', statusCode: 409);
        expect(zh.errorText(busyErr), '暂时繁忙');
        expect(zhHant.errorText(busyErr), '暫時忙碌');
        expect(ja.errorText(busyErr), '一時的に混雑しています');
        expect(en.errorText(busyErr), 'Temporarily busy');

        final elsewhereErr = ApiException(
          AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
          statusCode: 409,
          reason: AgentKibRemoteContract
              .remoteErrorCodes['interactionHandledElsewhere']!,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        expect(zh.errorText(elsewhereErr), '已在别处处理');
        expect(en.errorText(elsewhereErr), 'Handled elsewhere');

        final expiredErr = ApiException(
          AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
          statusCode: 409,
          reason: AgentKibRemoteContract
              .remoteErrorCodes['interactionStateChanged']!,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        expect(zh.errorText(expiredErr), '已失效');
        expect(en.errorText(expiredErr), 'Expired');
      },
    );

    testWidgets(
      'accepting a question from another entry locks the stale card without 未送达 or 已在别处处理 and keeps total POSTs at 1',
      (tester) async {
        final req = UserQuestionRequest.fromJson({
          'requestId': 'q-shared',
          'turnId': 'turn-shared',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'q1',
              'header': '门禁',
              'question': '继续合并吗？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '继续'},
                {'label': '暂停'},
              ],
            },
          ],
        });
        final session = testSession(agent: 'claude-code');
        final liveJson = {
          ...idleLive(4).json,
          'sessionId': session.id,
          'runtimeBootId': 'rt-shared',
          'status': 'waiting-input',
          'turnId': 'turn-shared',
          'questions': [req.json],
        };
        final accessJson = approvedAccess().json;
        var answerPosts = 0;
        http.Response jsonRes(Object data) => http.Response(
          jsonEncode(data),
          200,
          headers: const {'content-type': 'application/json'},
        );
        final mockHttp = MockClient((request) async {
          final path = request.url.path.replaceFirst('/api/web/v1/', '');
          if (path == 'info') {
            return jsonRes({
              'protocolVersion': 2,
              'transport': 'local',
              'experimentalEnabled': true,
            });
          }
          if (path == 'access') return jsonRes(accessJson);
          if (path == 'catalog') {
            return jsonRes({
              'sessions': [session.json],
              'workspaces': [
                {'id': 'workspace-test', 'name': 'Synthetic'},
              ],
            });
          }
          if (path == 'live') return jsonRes(liveJson);
          if (path == 'answer' && request.method == 'POST') {
            answerPosts++;
            return jsonRes({'accepted': true});
          }
          return jsonRes({});
        });

        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, creds, pending) => AgentKibClient(
            connection: conn,
            httpClient: mockHttp,
            credentialStore: creds,
            pendingStore: pending,
          ),
        );
        addTearDown(host.dispose);
        await host.connect('https://d18.example.test', name: 'Mac');
        final controller = ConversationController(
          host,
          session,
          loadHistory: false,
          watch: false,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        controller.connected = true;

        // 1. Another surface (e.g. inbox / action panel / lock screen) submits
        // the same question via the shared AgentKibClient and gets accepted.
        final firstResult = await host.client!.answer(
          controller.controlContext,
          question: req,
          answers: const {
            'q1': ['继续'],
          },
        );
        expect(firstResult.accepted, isTrue);
        expect(answerPosts, 1);

        // 2. Conversation page still holds the stale live snapshot containing req.
        await tester.pumpWidget(
          _app(
            AnimatedBuilder(
              animation: controller,
              builder: (_, _) => QuestionPrompt(
                controller: controller,
                question: req,
                title: '提问',
                subtitle: 'Claude Code',
                onAnswer: (answers, decision, {answerNotes}) async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 3. Submitting from the stale conversation controller hits the SDK's
        // local duplicate guard: total POSTs stay at 1, card locks cleanly.
        await expectLater(
          controller.answer(req, const {
            'q1': ['暂停'],
          }),
          throwsA(
            isA<ApiException>().having(
              (e) => e.code,
              'code',
              'interaction_already_submitted',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(answerPosts, 1);
        expect(controller.questionResolved(req), isTrue);
        expect(controller.questionCurrent(req), isFalse);
        expect(controller.questionNotDelivered(req), isFalse);
        expect(questionCardState(controller, req), RequestCardState.expired);
        expect(activeLiveQuestions(controller), isEmpty);
        expect(
          find.byKey(const ValueKey('question-not-delivered')),
          findsNothing,
        );
        expect(find.text('未送达'), findsNothing);
        expect(find.text('已在别处处理'), findsNothing);
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsNothing,
        );
        final submit = tester.widget<FilledButton>(
          find.byKey(const ValueKey('question-submit')),
        );
        expect(submit.onPressed, isNull);
      },
    );

    testWidgets(
      'opening details on a handled-elsewhere question keeps 已在别处处理 and never reverts to 已失效',
      (tester) async {
        final req = UserQuestionRequest.fromJson({
          'requestId': 'q-detail-elsewhere',
          'turnId': 'turn-det',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'q1',
              'header': '门禁',
              'question': '确认发布吗？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '发布'},
                {'label': '取消'},
              ],
            },
          ],
        });

        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(4).json,
                'status': 'waiting-input',
                'turnId': 'turn-det',
                'questions': [req.json],
              });
            return client;
          },
        );
        await host.connect('https://d18.example.test', name: 'Mac');
        final controller = ConversationController(
          host,
          testSession(agent: 'claude-code'),
          loadHistory: false,
          watch: false,
        );
        await controller.initialize();
        controller.connected = true;

        client.onAnswer = () async => throw ApiException(
          AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
          statusCode: 409,
          reason: AgentKibRemoteContract
              .remoteErrorCodes['interactionHandledElsewhere']!,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        await expectLater(
          controller.answer(req, const {
            'q1': ['发布'],
          }),
          throwsA(isA<ApiException>()),
        );

        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: buildAppTheme(Brightness.light),
            builder: (_, child) => LiquidGlassTheme(
              data: const LiquidGlassThemeData(
                reduceTransparency: true,
                reduceMotion: true,
              ),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: QuestionPrompt(
                  controller: controller,
                  question: req,
                  title: '提问',
                  subtitle: 'Claude Code',
                  onAnswer: (answers, decision, {answerNotes}) async {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('request-handled-elsewhere')), findsOneWidget);

        // Tap Details -> sheet must keep 已在别处处理, never show 已失效, and stay non-submittable.
        await tester.tap(find.text('详情'));
        await tester.pumpAndSettle();

        expect(find.text('已在别处处理'), findsWidgets);
        expect(find.text('已失效'), findsNothing);
        expect(find.byKey(const ValueKey('question-expired')), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        host.dispose();
      },
    );

    testWidgets(
      'ConversationScreen retains terminal gray card for 5s across live refresh, unchanged snapshot, and clears early on history handoff',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        Map<String, Object?> makeQuestion(String id, String prompt) => {
          'requestId': id,
          'turnId': 'turn-$id',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'item-$id',
              'header': '门禁',
              'question': prompt,
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '继续'},
                {'label': '暂停'},
              ],
            },
          ],
        };

        final q1 = makeQuestion('q-ret-1', '问题一：已在他处处理？');
        final q2 = makeQuestion('q-ret-2', '问题二：快照不变超 5 秒？');
        final q3 = makeQuestion('q-ret-3', '问题三：历史承接提前清理？');
        final q4 = makeQuestion('q-ret-4', '问题四：切出会话立即清理？');

        late _QuestionStateClient client;
        var answerPosts = 0;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(10).json,
                'status': 'waiting-input',
                'turnId': 'turn-q-ret-1',
                'questions': [q1],
              });
            return client;
          },
        );
        await host.connect('https://d18-retain.example.test', name: 'Mac');
        final session = testSession(agent: 'claude-code');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        expect(find.text('问题一：已在他处处理？'), findsOneWidget);

        // 1. Submit q1 -> host returns interaction_expired + interaction-handled-elsewhere,
        // then live immediately refreshes to contain ONLY q2.
        client.onAnswer = () async {
          answerPosts++;
          throw ApiException(
            AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
            statusCode: 409,
            reason: AgentKibRemoteContract
                .remoteErrorCodes['interactionHandledElsewhere']!,
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
          );
        };
        await tester.tap(find.byKey(const ValueKey('question-option-item-q-ret-1-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(answerPosts, 1);

        var seq = 0;
        void pushLive(
          LiveState nextLive, {
          List<ConversationItem>? historyItems,
        }) {
          seq++;
          client.state = nextLive;
          if (historyItems != null) {
            client.page = ConversationEventPage.fromJson({
              'events': [for (final item in historyItems) item.json],
              'next_cursor': null,
            });
          }
          final type = historyItems != null ? 'snapshot' : 'state';
          final eventJson = <String, Object?>{
            'sessionId': session.id,
            'epoch': 'epoch-1',
            'seq': seq,
            'cursor': 'cur-$seq',
            'type': type,
            'payload': {
              'live': nextLive.json,
              if (historyItems != null)
                'items': [for (final item in historyItems) item.json],
            },
          };
          client.updates.add(
            ConversationUpdate(
              state: ConversationState(
                sessionId: session.id,
                live: nextLive,
                items: historyItems ?? client.page.events,
                seq: seq,
                cursor: 'cur-$seq',
                ready: true,
              ),
              event: HostEvent(type: 'session-event', data: eventJson),
            ),
          );
        }

        // Live refresh replaces q1 with q2 right away.
        final liveWithQ2 = LiveState.fromJson({
          ...idleLive(11).json,
          'status': 'waiting-input',
          'turnId': 'turn-q-ret-2',
          'questions': [q2],
        });
        pushLive(liveWithQ2);
        await tester.pump();

        // q1 gray card MUST stay visible with 已在别处处理 for 5 seconds and block submit.
        expect(find.text('问题一：已在他处处理？'), findsOneWidget);
        expect(find.byKey(const ValueKey('request-handled-elsewhere')), findsOneWidget);
        expect(find.text('已在别处处理'), findsWidgets);
        final q1Submit = tester.widget<FilledButton>(
          find.byKey(const ValueKey('question-submit')),
        );
        expect(q1Submit.onPressed, isNull);

        await tester.pump(const Duration(seconds: 4));
        expect(find.text('问题一：已在他处处理？'), findsOneWidget);

        // Past 5s -> q1 clears automatically and q2 takes over.
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.text('问题一：已在他处处理？'), findsNothing);
        expect(find.text('问题二：快照不变超 5 秒？'), findsOneWidget);

        // 2. Submit q2 -> expired (interaction-state-changed) and live snapshot
        // NEVER changes -> card dims for 5s, then clears automatically at 5s.
        client.onAnswer = () async {
          answerPosts++;
          throw ApiException(
            AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
            statusCode: 409,
            reason: AgentKibRemoteContract
                .remoteErrorCodes['interactionStateChanged']!,
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
          );
        };
        await tester.tap(find.byKey(const ValueKey('question-option-item-q-ret-2-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(answerPosts, 2);

        expect(find.text('问题二：快照不变超 5 秒？'), findsOneWidget);
        expect(find.byKey(const ValueKey('request-expired')), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
        expect(find.text('问题二：快照不变超 5 秒？'), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        await tester.pump();
        expect(find.text('问题二：快照不变超 5 秒？'), findsNothing);

        // 3. Submit q3 -> handled-elsewhere, live clears q3, and 1s later history
        // delivers answered questionnaire for q3 -> retained card clears early.
        final liveWithQ3 = LiveState.fromJson({
          ...idleLive(12).json,
          'status': 'waiting-input',
          'turnId': 'turn-q-ret-3',
          'questions': [q3],
        });
        pushLive(liveWithQ3);
        await tester.pump();
        await tester.pump();
        expect(find.text('问题三：历史承接提前清理？'), findsOneWidget);

        client.onAnswer = () async {
          answerPosts++;
          throw ApiException(
            AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
            statusCode: 409,
            reason: AgentKibRemoteContract
                .remoteErrorCodes['interactionHandledElsewhere']!,
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
          );
        };
        await tester.tap(find.byKey(const ValueKey('question-option-item-q-ret-3-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(answerPosts, 3);
        expect(find.byKey(const ValueKey('request-handled-elsewhere')), findsOneWidget);

        // History records the answered questionnaire at t=1s (well before 5s).
        await tester.pump(const Duration(seconds: 1));
        final answeredEvent = ConversationItem.fromJson({
          'id': 'q-ret-3',
          'turn_id': 'turn-q-ret-3',
          'kind': 'agent-message',
          'content': '',
          'questionnaire': {
            'status': 'answered',
            'questions': [
              {
                'id': 'item-q-ret-3',
                'header': '门禁',
                'question': '问题三：历史承接提前清理？',
                'options': [
                  {'label': '继续'},
                  {'label': '暂停'},
                ],
                'answer': {
                  'selected': ['继续'],
                },
              },
            ],
          },
        });
        pushLive(idleLive(13), historyItems: [answeredEvent]);
        await tester.pump();
        await tester.pump();

        // Retained ghost card is gone immediately; history card has taken over.
        expect(find.byKey(const ValueKey('request-handled-elsewhere')), findsNothing);
        expect(find.byType(HistoryQuestionCard), findsOneWidget);

        // 4. Switching away / unmounting during an active 5s retention cancels
        // timers cleanly without leaking retained cards or pending timers.
        final liveWithQ4 = LiveState.fromJson({
          ...idleLive(14).json,
          'status': 'waiting-input',
          'turnId': 'turn-q-ret-4',
          'questions': [q4],
        });
        pushLive(liveWithQ4);
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-option-item-q-ret-4-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(answerPosts, 4);
        expect(find.byKey(const ValueKey('request-handled-elsewhere')), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'same-turn history item with identical prompt text but different requestId does NOT dismiss retained gray card early',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final q = <String, Object?>{
          'requestId': 'q-same-text-new',
          'turnId': 'turn-shared',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'item-same-text',
              'header': '确认',
              'question': '继续执行下一步？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '同意新方案'},
                {'label': '暂缓'},
              ],
            },
          ],
        };

        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(10).json,
                'runtimeBootId': 'boot-text',
                'status': 'waiting-input',
                'turnId': 'turn-shared',
                'questions': [q],
              });
            return client;
          },
        );
        await host.connect('https://d18-same-text.example.test', name: 'Mac');
        final session = testSession(agent: 'claude-code');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        client.onAnswer = () async => throw ApiException(
          AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
          statusCode: 409,
          reason: AgentKibRemoteContract
              .remoteErrorCodes['interactionHandledElsewhere']!,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        await tester.tap(
          find.byKey(const ValueKey('question-option-item-same-text-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsOneWidget,
        );

        // Deliver an answered history item in the SAME turn with identical
        // question prompt text, but DIFFERENT id and options.
        final otherAnswered = ConversationItem.fromJson({
          'id': 'q-same-text-different-id',
          'turn_id': 'turn-shared',
          'kind': 'agent-message',
          'content': '',
          'questionnaire': {
            'status': 'answered',
            'questions': [
              {
                'id': 'item-other',
                'header': '确认',
                'question': '继续执行下一步？',
                'options': [
                  {'label': '旧选项 A'},
                  {'label': '旧选项 B'},
                ],
                'answer': {
                  'selected': ['旧选项 A'],
                },
              },
            ],
          },
        });
        // Also deliver an answered history item with the SAME requestId
        // ('q-same-text-new') but MISSING turn_id -> cannot prove exact turn
        // handoff, so retained gray card must STILL survive until 5s!
        final missingTurnAnswered = ConversationItem.fromJson({
          'id': 'q-same-text-new',
          'kind': 'agent-message',
          'content': '',
          'questionnaire': {
            'status': 'answered',
            'questions': [
              {
                'id': 'item-same-text',
                'header': '确认',
                'question': '继续执行下一步？',
                'options': [
                  {'label': '缺轮次旧答案'},
                  {'label': '暂缓'},
                ],
                'answer': {
                  'selected': ['缺轮次旧答案'],
                },
              },
            ],
          },
        });
        final idleNext = LiveState.fromJson({
          ...idleLive(11).json,
          'runtimeBootId': 'boot-text',
        });
        client.state = idleNext;
        client.page = ConversationEventPage.fromJson({
          'events': [otherAnswered.json, missingTurnAnswered.json],
          'next_cursor': null,
        });
        client.updates.add(
          ConversationUpdate(
            state: ConversationState(
              sessionId: session.id,
              live: idleNext,
              items: [otherAnswered, missingTurnAnswered],
              seq: 1,
              cursor: 'cur-1',
              ready: true,
            ),
            event: HostEvent(
              type: 'session-event',
              data: {
                'sessionId': session.id,
                'epoch': 'epoch-1',
                'seq': 1,
                'cursor': 'cur-1',
                'type': 'snapshot',
                'payload': {
                  'live': idleNext.json,
                  'items': [otherAnswered.json, missingTurnAnswered.json],
                },
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));

        // Gray card for q-same-text-new MUST still be retained until 5s!
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsOneWidget,
        );
        expect(find.text('同意新方案'), findsOneWidget);

        // After full 5s, it clears automatically.
        await tester.pump(const Duration(seconds: 4));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'new runtimeBootId reusing requestId/turnId is not shadowed by old-boot gray card or late old-boot 409 refusal',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        Map<String, Object?> makeReusedQuestion(
          String prompt,
          String optionLabel,
        ) => {
          'requestId': 'req-reused',
          'turnId': 'turn-reused',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'item-reused',
              'header': '确认',
              'question': prompt,
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': optionLabel},
                {'label': '取消'},
              ],
            },
          ],
        };

        final qBoot1 = makeReusedQuestion('旧启动问题一？', '旧选项一');
        final qBoot2 = makeReusedQuestion('新启动待答题二？', '新选项二');
        final qBoot3 = makeReusedQuestion('重启后待答题三？', '新选项三');

        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(10).json,
                'runtimeBootId': 'boot-1',
                'status': 'waiting-input',
                'turnId': 'turn-reused',
                'questions': [qBoot1],
              });
            return client;
          },
        );
        await host.connect('https://d18-boot.example.test', name: 'Mac');
        final session = testSession(agent: 'claude-code');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        var seq = 0;
        void pushBootLive(LiveState nextLive) {
          seq++;
          client.state = nextLive;
          client.updates.add(
            ConversationUpdate(
              state: ConversationState(
                sessionId: session.id,
                live: nextLive,
                items: client.page.events,
                seq: seq,
                cursor: 'cur-$seq',
                ready: true,
              ),
              event: HostEvent(
                type: 'session-event',
                data: {
                  'sessionId': session.id,
                  'epoch': 'epoch-$seq',
                  'seq': seq,
                  'cursor': 'cur-$seq',
                  'type': 'state',
                  'payload': {'live': nextLive.json},
                },
              ),
            ),
          );
        }

        // 1. boot-1 question gets 409 handled-elsewhere -> retained gray card.
        client.onAnswer = () async => throw ApiException(
          AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
          statusCode: 409,
          reason: AgentKibRemoteContract
              .remoteErrorCodes['interactionHandledElsewhere']!,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        await tester.tap(
          find.byKey(const ValueKey('question-option-item-reused-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(find.text('旧启动问题一？'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsOneWidget,
        );

        // Within 1s, host reboots to boot-2 and reuses requestId/turnId for a new question.
        await tester.pump(const Duration(seconds: 1));
        pushBootLive(
          LiveState.fromJson({
            ...idleLive(1).json,
            'runtimeBootId': 'boot-2',
            'status': 'waiting-input',
            'turnId': 'turn-reused',
            'questions': [qBoot2],
          }),
        );
        await tester.pump();
        await tester.pump();

        // Old boot-1 gray card MUST NOT cover boot-2's pending question, and
        // no body ErrorNotice / stale refusal copy may remain beside boot-2!
        expect(find.text('旧启动问题一？'), findsNothing);
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsNothing,
        );
        expect(find.text('已在别处处理'), findsNothing);
        expect(find.byType(ErrorNotice), findsNothing);
        expect(find.text('新启动待答题二？'), findsOneWidget);

        // 2. Late 409 from boot-2 arriving AFTER boot-3 starts must NOT dim or
        // replace boot-3's pending question, and must NOT show any body error!
        final inflightBoot2 = Completer<ControlResult>();
        client.onAnswer = () => inflightBoot2.future;
        await tester.tap(
          find.byKey(const ValueKey('question-option-item-reused-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();

        // Host reboots to boot-3 while boot-2's POST is still in flight.
        pushBootLive(
          LiveState.fromJson({
            ...idleLive(1).json,
            'runtimeBootId': 'boot-3',
            'status': 'waiting-input',
            'turnId': 'turn-reused',
            'questions': [qBoot3],
          }),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('重启后待答题三？'), findsOneWidget);

        // Late 409 arrives from boot-2 -> must be discarded completely (no gray
        // card, no body ErrorNotice / '已在别处处理') while finishing normally!
        inflightBoot2.completeError(
          ApiException(
            AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
            statusCode: 409,
            reason: AgentKibRemoteContract
                .remoteErrorCodes['interactionHandledElsewhere']!,
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('重启后待答题三？'), findsOneWidget);
        expect(find.text('新启动待答题二？'), findsNothing);
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('request-expired')), findsNothing);
        expect(find.text('已在别处处理'), findsNothing);
        expect(find.byType(ErrorNotice), findsNothing);

        // 3. Control case: SAME runtimeBootId ('boot-3'), ONLY request body
        // changed while reusing requestId/turnId -> late 409 from the replaced
        // body must ALSO be discarded with no gray card and no body error!
        final qBoot3Replaced = makeReusedQuestion('同启动更换请求体四？', '新选项四');
        final inflightSameBoot = Completer<ControlResult>();
        client.onAnswer = () => inflightSameBoot.future;
        await tester.tap(
          find.byKey(const ValueKey('question-option-item-reused-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();

        pushBootLive(
          LiveState.fromJson({
            ...idleLive(2).json,
            'runtimeBootId': 'boot-3',
            'status': 'waiting-input',
            'turnId': 'turn-reused',
            'questions': [qBoot3Replaced],
          }),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('同启动更换请求体四？'), findsOneWidget);

        inflightSameBoot.completeError(
          ApiException(
            AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
            statusCode: 409,
            reason: AgentKibRemoteContract
                .remoteErrorCodes['interactionHandledElsewhere']!,
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('同启动更换请求体四？'), findsOneWidget);
        expect(find.text('重启后待答题三？'), findsNothing);
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsNothing,
        );
        expect(find.byKey(const ValueKey('request-expired')), findsNothing);
        expect(find.text('已在别处处理'), findsNothing);
        expect(find.byType(ErrorNotice), findsNothing);

        // Verify the replaced same-boot question remains genuinely interactive and submittable.
        var boot3Answered = false;
        client.onAnswer = () async {
          boot3Answered = true;
          return ControlResult.fromJson({'accepted': true});
        };
        await tester.tap(
          find.byKey(const ValueKey('question-option-item-reused-0')),
        );
        await tester.pump();
        final boot3Submit = tester.widget<FilledButton>(
          find.byKey(const ValueKey('question-submit')),
        );
        expect(boot3Submit.onPressed, isNotNull);
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(boot3Answered, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'status strip does not report waiting for answer when only a retained terminal gray card remains',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final q1 = <String, Object?>{
          'requestId': 'q-status-1',
          'turnId': 'turn-status-1',
          'method': 'claude/AskUserQuestion',
          'supported': true,
          'questions': [
            {
              'id': 'item-status-1',
              'header': '门禁',
              'question': '确认发布？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '继续'},
                {'label': '取消'},
              ],
            },
          ],
        };

        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(10).json,
                'runtimeBootId': 'boot-status',
                'status': 'waiting-input',
                'turnId': 'turn-status-1',
                'questions': [q1],
              });
            return client;
          },
        );
        await host.connect('https://d18-status.example.test', name: 'Mac');
        final session = testSession(agent: 'claude-code');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        // Before 409, status strip shows 等待你的回答.
        expect(find.text('等待你的回答'), findsOneWidget);

        // Submit -> 409 handled-elsewhere, live still unchanged then refreshes to idle.
        client.onAnswer = () async => throw ApiException(
          AgentKibRemoteContract.remoteErrorCodes['interactionExpired']!,
          statusCode: 409,
          reason: AgentKibRemoteContract
              .remoteErrorCodes['interactionHandledElsewhere']!,
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['notDispatched']!,
        );
        await tester.tap(
          find.byKey(const ValueKey('question-option-item-status-1-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();

        // Even while retained gray card is visible on unchanged snapshot, status
        // strip must NOT report 等待你的回答.
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsOneWidget,
        );
        expect(find.text('等待你的回答'), findsNothing);

        // Live refreshes to idle with no pending questions -> gray card stays
        // for 5s and status strip STILL does not report 等待你的回答.
        final idleAfter = LiveState.fromJson({
          ...idleLive(11).json,
          'runtimeBootId': 'boot-status',
        });
        client.state = idleAfter;
        client.updates.add(
          ConversationUpdate(
            state: ConversationState(
              sessionId: session.id,
              live: idleAfter,
              items: client.page.events,
              seq: 1,
              cursor: 'cur-1',
              ready: true,
            ),
            event: HostEvent(
              type: 'session-event',
              data: {
                'sessionId': session.id,
                'epoch': 'epoch-1',
                'seq': 1,
                'cursor': 'cur-1',
                'type': 'state',
                'payload': {'live': idleAfter.json},
              },
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const ValueKey('request-handled-elsewhere')),
          findsOneWidget,
        );
        expect(find.text('等待你的回答'), findsNothing);
        expect(find.byKey(const ValueKey('conversation-status')), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'status strip does not report waiting for approval after approval is accepted even while live still holds the approval',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        final approval = <String, Object?>{
          'requestId': 'appr-status-1',
          'turnId': 'turn-appr-1',
          'method': 'item/commandExecution/requestApproval',
          'supported': true,
          'command': 'flutter test',
          'availableDecisions': ['accept', 'decline'],
        };

        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(10).json,
                'runtimeBootId': 'boot-appr',
                'status': 'awaiting-approval',
                'turnId': 'turn-appr-1',
                'approvals': [approval],
              });
            return client;
          },
        );
        await host.connect('https://d18-appr-status.example.test', name: 'Mac');
        final session = testSession(agent: 'claude-code');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: find.byKey(const ValueKey('conversation-status')),
            matching: find.text('等待审批'),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(find.text('允许一次'));
        await tester.tap(find.text('允许一次'));
        await tester.pumpAndSettle();

        // Host snapshot still holds the same approval, but controller accepted it:
        // approval card is gone AND status strip must NOT show 等待审批.
        expect(client.approveCalls, 1);
        expect(find.text('允许一次'), findsNothing);
        expect(find.byKey(const ValueKey('conversation-status')), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const ValueKey('conversation-status')),
            matching: find.text('等待审批'),
          ),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'late outcome_unknown with requestId after same-boot question replacement still reconciles original receipt automatically without applying old state to new question',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        Map<String, Object?> makeQuestion(String prompt, String optionLabel) =>
            {
              'requestId': 'req-rcpt-reused',
              'turnId': 'turn-rcpt-reused',
              'method': 'claude/AskUserQuestion',
              'supported': true,
              'questions': [
                {
                  'id': 'item-rcpt',
                  'header': '确认',
                  'question': prompt,
                  'multiSelect': false,
                  'allowCustom': false,
                  'options': [
                    {'label': optionLabel},
                    {'label': '取消'},
                  ],
                },
              ],
            };

        final qOld = makeQuestion('同启动旧题一？', '旧选项一');
        final qNew = makeQuestion('同启动新题二？', '新选项二');
        final qThird = makeQuestion('同启动新题三？', '新选项三');

        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (conn, _, _) {
            client = _QuestionStateClient(conn)
              ..state = LiveState.fromJson({
                ...idleLive(10).json,
                'runtimeBootId': 'boot-rcpt',
                'status': 'waiting-input',
                'turnId': 'turn-rcpt-reused',
                'questions': [qOld],
              });
            return client;
          },
        );
        await host.connect('https://d18-rcpt.example.test', name: 'Mac');
        final session = testSession(agent: 'claude-code');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        var seq = 0;
        void pushLive(LiveState nextLive) {
          seq++;
          client.state = nextLive;
          client.updates.add(
            ConversationUpdate(
              state: ConversationState(
                sessionId: session.id,
                live: nextLive,
                items: client.page.events,
                seq: seq,
                cursor: 'cur-$seq',
                ready: true,
              ),
              event: HostEvent(
                type: 'session-event',
                data: {
                  'sessionId': session.id,
                  'epoch': 'epoch-$seq',
                  'seq': seq,
                  'cursor': 'cur-$seq',
                  'type': 'state',
                  'payload': {'live': nextLive.json},
                },
              ),
            ),
          );
        }

        // 1. Submit qOld (in-flight), then replace with qNew on the SAME boot
        // reusing requestId/turnId.
        final inflightOld = Completer<ControlResult>();
        client.onAnswer = () => inflightOld.future;
        final receiptCheck = Completer<ControlReceipt>();
        client.onReceipt = (requestId) => receiptCheck.future;

        await tester.tap(find.byKey(const ValueKey('question-option-item-rcpt-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        expect(client.answerCalls, 1);

        pushLive(
          LiveState.fromJson({
            ...idleLive(11).json,
            'runtimeBootId': 'boot-rcpt',
            'status': 'waiting-input',
            'turnId': 'turn-rcpt-reused',
            'questions': [qNew],
          }),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('同启动新题二？'), findsOneWidget);

        // Late outcome_unknown with requestId arrives for qOld.
        inflightOld.completeError(
          ApiException(
            'network_timeout',
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['unknown']!,
            requestId: 'rcpt-old-1',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        // Automatic background reconciliation MUST start for 'rcpt-old-1' with
        // ZERO automatic answer replays, while qNew stays clean & interactive
        // (no checking spinner, no unconfirmed tag, no body ErrorNotice).
        expect(client.receiptReads, contains('rcpt-old-1'));
        expect(client.answerCalls, 1);
        expect(find.text('同启动新题二？'), findsOneWidget);
        expect(find.text('正在核对结果…'), findsNothing);
        expect(find.text('结果未确认'), findsNothing);
        expect(find.byType(ErrorNotice), findsNothing);

        // Even when the original receipt resolves as 'accepted', that finished
        // status belongs ONLY to qOld and must NOT hide or disable qNew!
        receiptCheck.complete(
          ControlReceipt.fromJson({
            'found': true,
            'requestId': 'rcpt-old-1',
            'sessionId': session.id,
            'operation': 'answer',
            'status': 'accepted',
          }),
        );
        await tester.pump();
        await tester.pump();
        expect(client.reconcilePendingCalls, greaterThanOrEqualTo(1));
        expect(find.text('同启动新题二？'), findsOneWidget);
        expect(find.text('结果未确认'), findsNothing);
        expect(find.byType(ErrorNotice), findsNothing);

        // 2. Also verify unconfirmed old receipt ('found: false') never marks
        // the replacement question as unconfirmed, and the replacement stays submittable.
        final inflightSecond = Completer<ControlResult>();
        client.onAnswer = () => inflightSecond.future;
        client.onReceipt = (requestId) async => ControlReceipt.fromJson({
          'found': false,
          'requestId': requestId,
        });
        await tester.tap(find.byKey(const ValueKey('question-option-item-rcpt-0')));
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        expect(client.answerCalls, 2);

        pushLive(
          LiveState.fromJson({
            ...idleLive(12).json,
            'runtimeBootId': 'boot-rcpt',
            'status': 'waiting-input',
            'turnId': 'turn-rcpt-reused',
            'questions': [qThird],
          }),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('同启动新题三？'), findsOneWidget);

        inflightSecond.completeError(
          ApiException(
            'network_timeout',
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['unknown']!,
            requestId: 'rcpt-old-2',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();
        expect(client.receiptReads, contains('rcpt-old-2'));
        expect(client.answerCalls, 2);
        expect(find.text('同启动新题三？'), findsOneWidget);
        expect(find.text('结果未确认'), findsNothing);
        expect(find.byType(ErrorNotice), findsNothing);

        // Verify qThird can still be submitted normally!
        client.onAnswer = () async => ControlResult.fromJson({'accepted': true});
        await tester.tap(find.byKey(const ValueKey('question-option-item-rcpt-0')));
        await tester.pump();
        final thirdSubmit = tester.widget<FilledButton>(
          find.byKey(const ValueKey('question-submit')),
        );
        expect(thirdSubmit.onPressed, isNotNull);
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump();
        expect(client.answerCalls, 3);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets(
      'background receipt failure on hidden replaced question shows no ErrorNotice, retains receipt for retry, and reconciles other receipts',
      (tester) async {
        final qOld = {
          'requestId': 'q-busy',
          'turnId': 'turn-busy',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'item-busy',
              'question': '旧题：背景核对繁忙？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '选项一'},
              ],
            },
          ],
        };
        final qOther = {
          'requestId': 'q-other',
          'turnId': 'turn-busy',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'item-other',
              'question': '另一道待核对题？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '选项二'},
              ],
            },
          ],
        };
        final qNew = {
          'requestId': 'q-busy',
          'turnId': 'turn-busy',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'item-busy',
              'question': '新题：替换后的问题？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '新选项'},
              ],
            },
          ],
        };

        final session = testSession();
        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => client =
              _QuestionStateClient(connection)
                ..identity = approvedAccess()
                ..state = LiveState.fromJson({
                  ...idleLive(10).json,
                  'runtimeBootId': 'boot-busy',
                  'status': 'waiting-input',
                  'turnId': 'turn-busy',
                  'questions': [qOther],
                }),
        );
        await host.connect('https://synthetic.example.test');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        var seq = 0;
        void pushLive(LiveState nextLive) {
          seq++;
          client.state = nextLive;
          client.updates.add(
            ConversationUpdate(
              state: ConversationState(
                sessionId: session.id,
                live: nextLive,
                items: client.page.events,
                seq: seq,
                cursor: 'cur-$seq',
                ready: true,
              ),
              event: HostEvent(
                type: 'session-event',
                data: {
                  'sessionId': session.id,
                  'epoch': 'epoch-$seq',
                  'seq': seq,
                  'cursor': 'cur-$seq',
                  'type': 'state',
                  'payload': {'live': nextLive.json},
                },
              ),
            ),
          );
        }

        // First put qOther into an unknown receipt too so we have TWO pending
        // receipts when background reconciliation runs.
        final inflightOther = Completer<ControlResult>();
        client.onAnswer = () => inflightOther.future;
        var failOldReceipt = true;
        client.onReceipt = (requestId) async {
          if (requestId == 'rcpt-old-busy' && failOldReceipt) {
            throw const ApiException('operation_busy', statusCode: 429);
          }
          return ControlReceipt.fromJson({
            'found': true,
            'requestId': requestId,
            'sessionId': session.id,
            'operation': 'answer',
            'status': 'accepted',
          });
        };

        await tester.tap(
          find.byKey(const ValueKey('question-option-item-other-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();

        // Replace live with qOld only and resolve qOther as outcome_unknown.
        pushLive(
          LiveState.fromJson({
            ...idleLive(11).json,
            'runtimeBootId': 'boot-busy',
            'status': 'waiting-input',
            'turnId': 'turn-busy',
            'questions': [qOld],
          }),
        );
        await tester.pump();

        // Submit qOld while delaying qOther's completion until after qOld is
        // replaced too, so both receipts sit pending together.
        final inflightOld = Completer<ControlResult>();
        client.onAnswer = () => inflightOld.future;
        // Complete qOther ONLY after qOld is submitted so both are checked in
        // the same reconciliation wave.
        final holdOtherReceipt = Completer<ControlReceipt>();
        var otherReceiptGate = true;
        client.onReceipt = (requestId) {
          if (requestId == 'rcpt-old-busy' && failOldReceipt) {
            return Future<ControlReceipt>.error(
              const ApiException('operation_busy', statusCode: 429),
            );
          }
          if (requestId == 'rcpt-other-ok' && otherReceiptGate) {
            otherReceiptGate = false;
            return holdOtherReceipt.future;
          }
          return Future.value(
            ControlReceipt.fromJson({
              'found': true,
              'requestId': requestId,
              'sessionId': session.id,
              'operation': 'answer',
              'status': 'accepted',
            }),
          );
        };

        // Finish qOther first as unknown, pause its receipt check, then submit
        // qOld and replace it with qNew.
        inflightOther.completeError(
          ApiException(
            'network_timeout',
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['unknown']!,
            requestId: 'rcpt-other-ok',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));

        await tester.tap(
          find.byKey(const ValueKey('question-option-item-busy-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();

        pushLive(
          LiveState.fromJson({
            ...idleLive(12).json,
            'runtimeBootId': 'boot-busy',
            'status': 'waiting-input',
            'turnId': 'turn-busy',
            'questions': [qNew],
          }),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('新题：替换后的问题？'), findsOneWidget);

        // Release first receipt check as found:false so rcpt-other-ok stays
        // queued alongside rcpt-old-busy on the next reconciliation wave.
        holdOtherReceipt.complete(
          ControlReceipt.fromJson({
            'found': false,
            'requestId': 'rcpt-other-ok',
          }),
        );
        await tester.pump();
        await tester.pump();
        client.receiptReads.clear();

        // Now qOld fails with outcome_unknown -> background reconcile reads
        // rcpt-old-busy (throws 429 operation_busy) AND rcpt-other-ok (accepted).
        inflightOld.completeError(
          ApiException(
            'network_timeout',
            controlOutcome:
                AgentKibRemoteContract.remoteControlOutcomes['unknown']!,
            requestId: 'rcpt-old-busy',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        // 1. Both receipts were checked (failure on hidden rcpt-old-busy did
        // NOT interrupt reconciling rcpt-other-ok or reconcilePending).
        expect(
          client.receiptReads,
          containsAll(['rcpt-old-busy', 'rcpt-other-ok']),
        );
        expect(client.reconcilePendingCalls, greaterThanOrEqualTo(1));

        // 2. NO body ErrorNotice appears above qNew, and qNew stays actionable.
        expect(find.text('新题：替换后的问题？'), findsOneWidget);
        expect(find.byType(ErrorNotice), findsNothing);
        expect(find.text('结果未确认'), findsNothing);

        // 3. rcpt-old-busy was retained for later retry: once the host recovers
        // and another reconcile runs, rcpt-old-busy is checked again and
        // settles cleanly without disturbing qNew (while rcpt-other-ok is
        // already settled and not re-queried).
        failOldReceipt = false;
        client.receiptReads.clear();
        client.updates.add(
          ConversationUpdate(
            connected: false,
            state: ConversationState(
              sessionId: session.id,
              live: client.state,
              ready: false,
            ),
            event: const HostEvent(type: 'disconnected'),
          ),
        );
        await tester.pump();
        client.ready();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        expect(client.receiptReads, contains('rcpt-old-busy'));
        expect(client.receiptReads, isNot(contains('rcpt-other-ok')));
        expect(find.text('新题：替换后的问题？'), findsOneWidget);
        expect(find.byType(ErrorNotice), findsNothing);

        // Drain the recovery-refresh cooldown timer before tearing down.
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    test(
      'real SDK + ConversationController allow submitting same-boot replacement question while old receipt is busy or accepted',
      () async {
        JsonMap makeQuestion(String prompt) => {
          'requestId': 'q-real',
          'turnId': 'turn-real',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'choice',
              'question': prompt,
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '选项 A'},
                {'label': '选项 B'},
              ],
            },
          ],
        };

        final qOld = makeQuestion('真实 SDK 旧题？');
        final qNew = makeQuestion('真实 SDK 新题？');
        final qThird = makeQuestion('真实 SDK 第三题？');

        final session = testSession();
        var currentLive = LiveState.fromJson({
          ...idleLive(10).json,
          'sessionId': session.id,
          'runtimeBootId': 'boot-real',
          'status': 'waiting-input',
          'turnId': 'turn-real',
          'questions': [qOld],
        });

        final accessJson = approvedAccess().json;

        final inflightOldAnswer = Completer<http.Response>();
        var answerPosts = 0;
        var failOldReceipt = true;
        final checkedReceipts = <String>[];

        final mockHttp = MockClient((request) async {
          final path = request.url.path;
          if (path.endsWith('/info')) {
            return http.Response(
              jsonEncode({'transport': 'local'}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path.endsWith('/access')) {
            return http.Response(
              jsonEncode(accessJson),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path.endsWith('/sessions')) {
            return http.Response(
              jsonEncode({'sessions': [session.json]}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path.endsWith('/live')) {
            return http.Response(
              jsonEncode(currentLive.json),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path.endsWith('/history')) {
            return http.Response(
              jsonEncode({'events': const <Object?>[]}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path.endsWith('/capabilities')) {
            return http.Response(
              jsonEncode({'sessionId': session.id}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path.endsWith('/answer')) {
            answerPosts++;
            if (answerPosts == 1) return inflightOldAnswer.future;
            return http.Response(
              jsonEncode({'accepted': true}),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          if (path.contains('/requests/')) {
            final requestId = path.split('/').last;
            checkedReceipts.add(requestId);
            if (failOldReceipt) {
              return http.Response(
                jsonEncode({'code': 'server_busy'}),
                503,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              jsonEncode({
                'found': true,
                'requestId': requestId,
                'sessionId': session.id,
                'operation': 'answer',
                'status': 'accepted',
              }),
              200,
              headers: {'content-type': 'application/json'},
            );
          }
          return http.Response(
            jsonEncode(const <String, Object?>{}),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        late AgentKibClient realClient;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => realClient = AgentKibClient(
            connection: connection,
            httpClient: mockHttp,
            pendingStore: MemoryPendingControlStore(),
            requestTimeout: const Duration(milliseconds: 200),
          ),
        );
        addTearDown(host.dispose);
        await host.connect('https://synthetic.example.test');

        final controller = ConversationController(
          host,
          session,
          watch: false,
          loadHistory: false,
        );
        addTearDown(controller.dispose);
        await controller.initialize();
        controller.connected = true;

        final oldQuestion = controller.live!.questions.single;
        final oldSubmit = controller.answer(oldQuestion, const {
          'choice': ['选项 A'],
        });
        await Future<void>.delayed(Duration.zero);
        expect(answerPosts, 1);

        // Replace live with qNew on the same boot/turn/requestId/method before
        // qOld completes with outcome_unknown.
        currentLive = LiveState.fromJson({
          ...idleLive(11).json,
          'sessionId': session.id,
          'runtimeBootId': 'boot-real',
          'status': 'waiting-input',
          'turnId': 'turn-real',
          'questions': [qNew],
        });
        await controller.refreshLive();
        expect(controller.live!.questions.single.questions.single.question, '真实 SDK 新题？');

        inflightOldAnswer.complete(
          http.Response(
            jsonEncode({
              'code': 'outcome_unknown',
              'controlOutcome': 'unknown',
            }),
            502,
            headers: {'content-type': 'application/json'},
          ),
        );
        final oldOutcome = await oldSubmit;
        expect(oldOutcome.accepted, isFalse);
        expect(controller.error, isNull);

        // Background reconcile with failing receipt read (503) must NOT record
        // controller.error, must retain the old pending receipt, and must STILL
        // let qNew submit via the real SDK.
        await controller.reconcile();
        expect(checkedReceipts, isNotEmpty);
        expect(controller.error, isNull);
        expect(await realClient.pendingControls(), hasLength(1));

        final newQuestion = controller.live!.questions.single;
        final newOutcome = await controller.answer(newQuestion, const {
          'choice': ['选项 B'],
        });
        expect(newOutcome.accepted, isTrue);
        expect(answerPosts, 2);

        // Now let the old receipt settle as accepted; qThird with a third body
        // on the same IDs must STILL submit via the real SDK.
        failOldReceipt = false;
        await controller.reconcile();
        expect(await realClient.pendingControls(), isEmpty);
        expect(controller.error, isNull);

        currentLive = LiveState.fromJson({
          ...idleLive(12).json,
          'sessionId': session.id,
          'runtimeBootId': 'boot-real',
          'status': 'waiting-input',
          'turnId': 'turn-real',
          'questions': [qThird],
        });
        await controller.refreshLive();
        final thirdOutcome = await controller.answer(
          controller.live!.questions.single,
          const {
            'choice': ['选项 A'],
          },
        );
        expect(thirdOutcome.accepted, isTrue);
        expect(answerPosts, 3);
      },
    );

    testWidgets(
      'question swap while reconcilePending waits after old receipt failure suppresses stale ErrorNotice while keeping background retry',
      (tester) async {
        final qOld = {
          'requestId': 'q-midswap',
          'turnId': 'turn-midswap',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'item-midswap',
              'question': '旧题：核对等待期间换题？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '旧选项'},
              ],
            },
          ],
        };
        final qNew = {
          'requestId': 'q-midswap',
          'turnId': 'turn-midswap',
          'method': 'item/tool/requestUserInput',
          'supported': true,
          'questions': [
            {
              'id': 'item-midswap',
              'question': '新题：核对等待期间已替换？',
              'multiSelect': false,
              'allowCustom': false,
              'options': [
                {'label': '新选项'},
              ],
            },
          ],
        };

        final session = testSession();
        late _QuestionStateClient client;
        final host = HostRepository(
          MemorySecrets(),
          clientFactory: (connection, _, _) => client =
              _QuestionStateClient(connection)
                ..identity = approvedAccess()
                ..state = LiveState.fromJson({
                  ...idleLive(10).json,
                  'runtimeBootId': 'boot-midswap',
                  'status': 'waiting-input',
                  'turnId': 'turn-midswap',
                  'questions': [qOld],
                }),
        );
        await host.connect('https://synthetic.example.test');

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              secretStoreProvider.overrideWithValue(MemorySecrets()),
              hostProvider.overrideWith((_) => host),
              preferencesProvider.overrideWith(
                (_) => Preferences()..locale = const Locale('zh'),
              ),
            ],
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: buildAppTheme(Brightness.light),
              builder: (_, child) => LiquidGlassTheme(
                data: const LiquidGlassThemeData(
                  reduceTransparency: true,
                  reduceMotion: true,
                ),
                child: child!,
              ),
              home: ConversationScreen(session: session),
            ),
          ),
        );
        await tester.pumpAndSettle();
        client.ready();
        await tester.pumpAndSettle();

        var seq = 0;
        void pushLive(LiveState nextLive) {
          seq++;
          client.state = nextLive;
          client.updates.add(
            ConversationUpdate(
              state: ConversationState(
                sessionId: session.id,
                live: nextLive,
                items: client.page.events,
                seq: seq,
                cursor: 'cur-$seq',
                ready: true,
              ),
              event: HostEvent(
                type: 'session-event',
                data: {
                  'sessionId': session.id,
                  'epoch': 'epoch-$seq',
                  'seq': seq,
                  'cursor': 'cur-$seq',
                  'type': 'state',
                  'payload': {'live': nextLive.json},
                },
              ),
            ),
          );
        }

        // 1. Submit qOld -> outcome_unknown while qOld is STILL visible.
        //    Receipt GET fails with 429 operation_busy while qOld is STILL
        //    visible, and reconcilePending() pauses on a Completer.
        var failOldReceipt = true;
        final holdReconcilePending = Completer<List<PendingControl>>();
        var holdOnce = true;
        client.onAnswer = () async => throw ApiException(
          'network_timeout',
          controlOutcome:
              AgentKibRemoteContract.remoteControlOutcomes['unknown']!,
          requestId: 'rcpt-midswap-old',
        );
        client.onReceipt = (requestId) async {
          if (requestId == 'rcpt-midswap-old' && failOldReceipt) {
            throw const ApiException('operation_busy', statusCode: 429);
          }
          return ControlReceipt.fromJson({
            'found': true,
            'requestId': requestId,
            'sessionId': session.id,
            'operation': 'answer',
            'status': 'accepted',
          });
        };
        client.onReconcilePending = () {
          if (holdOnce) {
            holdOnce = false;
            return holdReconcilePending.future;
          }
          return Future.value(const <PendingControl>[]);
        };

        await tester.tap(
          find.byKey(const ValueKey('question-option-item-midswap-0')),
        );
        await tester.pump();
        await tester.tap(find.byKey(const ValueKey('question-submit')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        // Receipt read failed while qOld was still visible, and reconcilePending
        // is now paused in flight.
        expect(client.receiptReads, contains('rcpt-midswap-old'));
        expect(client.reconcilePendingCalls, greaterThanOrEqualTo(1));

        // 2. Push same-boot replacement qNew while reconcilePending is held,
        //    then release reconcilePending.
        pushLive(
          LiveState.fromJson({
            ...idleLive(11).json,
            'runtimeBootId': 'boot-midswap',
            'status': 'waiting-input',
            'turnId': 'turn-midswap',
            'questions': [qNew],
          }),
        );
        await tester.pump();
        expect(find.text('新题：核对等待期间已替换？'), findsOneWidget);

        holdReconcilePending.complete(const <PendingControl>[]);
        await tester.pump();
        await tester.pump();

        // Stale error from qOld MUST NOT render next to qNew!
        expect(find.text('新题：核对等待期间已替换？'), findsOneWidget);
        expect(find.byType(ErrorNotice), findsNothing);
        expect(find.text('结果未确认'), findsNothing);

        // 3. Original receipt stays retained and settles cleanly on reconnect
        //    without disturbing qNew.
        failOldReceipt = false;
        client.receiptReads.clear();
        client.updates.add(
          ConversationUpdate(
            connected: false,
            state: ConversationState(
              sessionId: session.id,
              live: client.state,
              ready: false,
            ),
            event: const HostEvent(type: 'disconnected'),
          ),
        );
        await tester.pump();
        client.ready();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 10));
        await tester.pump();

        expect(client.receiptReads, contains('rcpt-midswap-old'));
        expect(find.text('新题：核对等待期间已替换？'), findsOneWidget);
        expect(find.byType(ErrorNotice), findsNothing);

        await tester.pump(const Duration(seconds: 6));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  });
}
