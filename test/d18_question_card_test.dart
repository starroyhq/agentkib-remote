import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:agentkib_remote/conversations/conversation_controller.dart';
import 'package:agentkib_remote/conversations/request_presentation.dart';
import 'package:agentkib_remote/conversations/request_prompts.dart';
import 'package:agentkib_remote/core/strings.dart';
import 'package:agentkib_remote/hosts/host_repository.dart';
import 'package:agentkib_remote/ui/app_theme.dart';
import 'package:agentkib_remote/ui/question_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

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
  int answerCalls = 0;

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
  });
}
