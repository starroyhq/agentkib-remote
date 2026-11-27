import 'dart:convert';
import 'dart:io';

import 'package:agentkib_client/agentkib_client.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  final sample = jsonObject(
    jsonDecode(
      File('fixtures/session-question-preview.json').readAsStringSync(),
    ),
  );
  final liveRequestJson = jsonObject(sample['live']);

  Future<({Harness harness, UserQuestionRequest question, ControlContext ctx})>
  setupHarness({
    int? answerNotesVersion = 1,
    JsonMap? customQuestionJson,
    bool withPendingInteraction = false,
  }) async {
    final requestJson = customQuestionJson ?? liveRequestJson;
    final access = <String, Object?>{
      ...fixture('access'),
      'answerNotesVersion': ?answerNotesVersion,
      if (withPendingInteraction) 'pendingInteractions': {'version': 1},
    };
    if (answerNotesVersion == null) {
      access.remove('answerNotesVersion');
    }
    final live = <String, Object?>{
      ...fixture('live'),
      'sessionId': 's1',
      'revision': 5,
      'runtimeBootId': 'boot-runtime',
      'status': 'waiting-input',
      'turnId': requestJson['turnId'],
      'questions': [requestJson],
      if (withPendingInteraction)
        'pendingInteractions': [
          {
            'version': 1,
            'kind': 'question',
            'binding': {
              'sessionId': 's1',
              'runtimeBootId': 'boot-runtime',
              'revision': 5,
              'turnId': requestJson['turnId'],
              'requestId': requestJson['requestId'],
            },
            'questions': requestJson['questions'],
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
    };
    final harness = Harness(access: access, live: live);
    final ctx = await harness.ready();
    final currentLive = await harness.client.live('s1');
    return (
      harness: harness,
      question: currentLive.questions.single,
      ctx: ctx,
    );
  }

  test('Access parses answerNotesVersion and gates supportsAnswerNotes', () {
    expect(
      Access.fromJson({'status': 'approved', 'answerNotesVersion': 1})
          .supportsAnswerNotes,
      isTrue,
    );
    expect(
      Access.fromJson({'status': 'approved'}).supportsAnswerNotes,
      isFalse,
    );
    expect(
      Access.fromJson({
        'status': 'approved',
        'pendingInteractions': {'version': 1},
      }).supportsAnswerNotes,
      isFalse,
    );
    expect(
      Access.fromJson({'status': 'approved', 'answerNotesVersion': 2})
          .supportsAnswerNotes,
      isFalse,
    );
    expect(
      Access.fromJson({'status': 'approved', 'answerNotesVersion': '1'})
          .answerNotesVersion,
      isNull,
    );
  });

  test('answer sends trimmed answerNotes for selected previewed option', () async {
    final (:harness, :question, :ctx) = await setupHarness();
    addTearDown(harness.client.close);

    final qId = question.questions.single.id;
    await harness.client.answer(
      ctx,
      question: question,
      answers: {
        qId: ['By status'],
      },
      answerNotes: {qId: '  Put open entries first.  '},
    );

    final body = requestBody(harness.requests.last);
    expect(body['answers'], {
      qId: ['By status'],
    });
    expect(body['answerNotes'], {qId: 'Put open entries first.'});
  });

  test(
    'answer omits answerNotes when empty, non-preview, custom, or multiSelect',
    () async {
      final qId = (jsonObject((liveRequestJson['questions'] as List).single))['id']
          as String;

      // Blank note omitted
      final blank = await setupHarness();
      addTearDown(blank.harness.client.close);
      await blank.harness.client.answer(
        blank.ctx,
        question: blank.question,
        answers: {
          qId: ['By status'],
        },
        answerNotes: {qId: '   \n\t  '},
      );
      expect(
        requestBody(blank.harness.requests.last).containsKey('answerNotes'),
        isFalse,
      );

      // Selected option has no preview -> omitted
      final noPreview = await setupHarness();
      addTearDown(noPreview.harness.client.close);
      await noPreview.harness.client.answer(
        noPreview.ctx,
        question: noPreview.question,
        answers: {
          qId: ['By date'],
        },
        answerNotes: {qId: 'Should not be attached'},
      );
      expect(
        requestBody(noPreview.harness.requests.last).containsKey('answerNotes'),
        isFalse,
      );

      // Custom answer -> omitted
      final custom = await setupHarness();
      addTearDown(custom.harness.client.close);
      await custom.harness.client.answer(
        custom.ctx,
        question: custom.question,
        answers: {
          qId: ['Group by owner instead'],
        },
        answerNotes: {qId: 'Should not be attached'},
      );
      expect(
        requestBody(custom.harness.requests.last).containsKey('answerNotes'),
        isFalse,
      );

      // Multi-select with preview -> omitted
      final multi = await setupHarness(
        customQuestionJson: {
          ...liveRequestJson,
          'questions': [
            {
              ...jsonObject((liveRequestJson['questions'] as List).single),
              'multiSelect': true,
            },
          ],
        },
      );
      addTearDown(multi.harness.client.close);
      await multi.harness.client.answer(
        multi.ctx,
        question: multi.question,
        answers: {
          qId: ['By status'],
        },
        answerNotes: {qId: 'Not allowed on multi-select'},
      );
      expect(
        requestBody(multi.harness.requests.last).containsKey('answerNotes'),
        isFalse,
      );
    },
  );

  test('answer rejects notes over 8192 UTF-8 bytes before sending', () async {
    final (:harness, :question, :ctx) = await setupHarness();
    addTearDown(harness.client.close);
    final qId = question.questions.single.id;
    final sentBefore = harness.requests.length;

    // 2731 CJK chars = 8193 UTF-8 bytes > 8192
    final tooLong = '备' * 2731;
    await expectLater(
      () => harness.client.answer(
        ctx,
        question: question,
        answers: {
          qId: ['By status'],
        },
        answerNotes: {qId: tooLong},
      ),
      throwsA(apiError('invalid_answers', outcome: 'not-dispatched')),
    );
    expect(harness.requests.length, sentBefore);

    // 2730 CJK chars = 8190 UTF-8 bytes <= 8192 succeeds
    final atLimit = '备' * 2730;
    await harness.client.answer(
      ctx,
      question: question,
      answers: {
        qId: ['By status'],
      },
      answerNotes: {qId: atLimit},
    );
    expect(requestBody(harness.requests.last)['answerNotes'], {qId: atLimit});
  });

  test('answerInteraction forwards answerNotes with interaction binding', () async {
    final (:harness, :question, :ctx) = await setupHarness(
      withPendingInteraction: true,
    );
    addTearDown(harness.client.close);
    final live = await harness.client.live('s1');
    final decision = live
        .interactionFor(
          InteractionKind.question,
          question.requestId,
          question.turnId,
        )!
        .decisions
        .single;
    final qId = question.questions.single.id;

    await harness.client.answerInteraction(
      ctx,
      question: question,
      answers: {
        qId: ['By status'],
      },
      answerNotes: {qId: 'Keep open first'},
      interactionDecision: decision,
    );

    final body = requestBody(harness.requests.last);
    expect(body['interactionDecisionId'], 'answer');
    expect(body['answerNotes'], {qId: 'Keep open first'});
  });
}
